# 5. Decisions already made: do not silently revert

Each section is a decision in force on the Pi: what it is, why it stands and
what a naive change would break. The estate's own decisions are in
[../../docs/decisions.md](../../docs/decisions.md), and the standby's, which
share many of these, in [its
docs/decisions.md](../../standby/docs/decisions.md).

A change to behaviour a section describes updates that section in the same
commit. A decision that is reversed is replaced, with the reason, so the page
holds only what is in force. Earlier wordings, the page's one wide table among
them, are in its history up to commit 6e0eafe. A bare § names a section of
AGENTS.md, and §8 there points to docs/failure-modes.md.

## What is public

### Nothing is public but WireGuard (2026-10-03)

The router forwards `${WG_PORT}/udp` alone. The DMZ's hosts, Authentik and every
other route answer the LAN and WireGuard peers only, a peer through Traefik
alone.

**Why.** Every service here has a household audience that WireGuard already
reaches, with a key held on the device. A public route adds an attack surface
and a login page to the internet for no one who could not use the tunnel.
WireGuard answers nothing to a packet it cannot authenticate, so the internet
sees no service at all.

**What a naive change would break.** Forwarding 80/443 again publishes nothing
by itself, since invariant 3 and `gateway.nft`'s drop stop it, but a route put
on a chain without an allowlist would then be live. Publishing anything reverses
this section rather than editing it.

### A new WireGuard handshake comes from `GEO_ALLOW`'s countries alone (2026-10-07)

A new handshake is admitted from `GEO_ALLOW`'s countries (`AU` by default) and
the private ranges, never over IPv6. The geoblock fails open to every country
until a list loads.

**Why.** WireGuard is silent to anything it cannot authenticate, so the geoblock
hides nothing a scanner could see. It narrows where a stolen peer key, or a flaw
in the handshake, can be used from, and an Australian VPS still passes
(docs/03-security.md).

`geo.nft`, rendered only with `GEO_ALLOW` set, declares `geo_allow` as
`0.0.0.0/0` and one chain, `geo_input`, which `input` jumps to below
`ct state established` and above WireGuard's accept, so a list that changes cuts
no tunnel. `geo-allow.sh` fills the set from DB-IP's IP to Country Lite
(monthly, CC BY 4.0, attributed in docs/03-security.md) in one `nft -f`
transaction, kept under `/var/lib/gateway-geo` with its checksum. Every ruleset
load resets the set, so `gateway-geo-restore.service` and `dmz-setup.sh` after
`keep` put it back.

Fail-open is chosen: a DB-IP outage or a broken file costs the geoblock, never
the household's tunnel. A list naming no address for a country, a changed
format, a `/0` or one under half the last for the same countries is refused and
the last kept, which `make geo FORCE=1` overrides. `gateway-geo.timer` runs
weekly, downloading only for a month not yet loaded, and reports to a push
monitor. It fails, alerting, with nothing to fall back on or with a list whose
month began more than 45 days ago.

The private ranges are the LAN's own handshakes through NAT loopback. IPv6 is
dropped there because the list places none and IPv6 stays off (IPv6 is off end
to end). Each of these was run in network namespaces, and the restore unit under
a systemd user manager beside a stand-in `nftables.service` (docs/records.md,
under The geoblock's list).

**What a naive change would break.** Moving the jump above
`ct state established` cuts every tunnel when the list changes. Moving it below
WireGuard's accept makes it decide nothing, which `make validate` fails.
Declaring the set empty, or failing closed, turns a DB-IP outage, a format
change or a first boot into a household with no VPN, and only the LAN could fix
it. Dropping the private exemption refuses the LAN's own handshakes through
`WG_HOST`.

The restore unit needs each of `WantedBy=`, `PartOf=`, `ReloadPropagatedFrom=`
and `RemainAfterExit=`: without one, a start, a restart or a reload of nftables
leaves every country admitted. A traveller whose country is not listed is
refused by design. Adding it is `make geo` before leaving, never from abroad.

### The one public record, `${WG_HOST}`, is never proxied (2026-10-03)

The one public record, `${WG_HOST}`, is DNS-only.

**Why.** A proxied record resolves, so every check at home passes, while
WireGuard peers dial a Cloudflare anycast address that does not listen: UDP does
not traverse the proxy at all. The private zone has no address record to proxy.
DNS-01 writes only `_acme-challenge` TXT, so certificates are indifferent.

**What a naive change would break.** Turning the orange cloud on for "DDoS
protection" leaves the tunnel unreachable from everywhere but home, and nothing
inside the house can see it. `make smoke` compares the record with the WAN
address for exactly this reason, and with the address the DDNS updater last set
while that runs. The updater creates the record DNS-only but leaves a proxy
status as it finds it (`${WG_HOST}`'s A record is kept by a DDNS client with a
token of its own), so it does not undo the orange cloud either. The vpn step of
`make setup` and `make reload` does, with the updater's token
(`scripts/wg-record.py`), and the record is the operator's to keep grey while
that token is empty.

### `${WG_HOST}`'s A record is kept by a DDNS client with a token of its own (2026-10-03)

favonia/cloudflare-ddns 1.18.0, optional, keeps the record. It holds a token of
its own on `${WG_HOST}`'s zone and runs with `PROXIED "false"`, IPv4 alone and
unprivileged on a read-only root, from a bridge of its own, `gw_ddns`, that
reaches public HTTPS and DNS alone.

**Why.** The WAN address is dynamic, so the record goes stale at the next lease
while every check at home passes.

Two updaters were read. timothymiller/cloudflare-ddns resets a record's proxy
status, but its Docker tag is not a pin: its workflow re-pushes the `Cargo.toml`
version from every push to master, so the image under `2.2.0` was 21 commits
past the `v2.2.0` tag. It also runs as root by default. favonia's semver tags
are built on a release alone, the image's revision label is the release's
commit, and it publishes linux/arm64 and runs from scratch, writing nothing.

It learns the address from Cloudflare's own `/cdn-cgi/trace`, over IPv4 alone,
and takes the first answer whose `h` is the host asked, whose `warp` is not `on`
and whose address is outside Cloudflare's ranges. The party trusted with the
address is the one that holds the record, with no third-party echo service. It
accepts a private or CGNAT address as global, but under CGNAT no inbound
WireGuard works anyway.

It lists and writes `A` records named exactly `IP4_DOMAINS` and nothing else, so
`${WG_HOST}`'s record and its duplicates are all it touches. It reads that name
as UTS #46 maps it, so `validate.sh` holds `WG_HOST` to labels of ASCII letters,
digits and inner hyphens with a final dot at most, which the mapping changes
only in case.

A Cloudflare token cannot be narrower than a zone, so the token is
`Zone:DNS:Edit` and `Zone:Zone:Read` on `${WG_HOST}`'s zone. It is never
`CF_DNS_API_TOKEN`: one token would give each container the other's zone, and
revoking it would stop both.

Proxy status and TTL are fallbacks at this tag, not rules. A record it creates
is DNS-only at automatic TTL, while one that exists keeps its own. A difference
is only logged. No candidate both forces DNS-only and can be pinned. This one
never makes a record proxied. `validate.sh` refuses any `PROXIED` but `"false"`,
and `make smoke` fails a proxied `${WG_HOST}`.

`COMPOSE_PROFILES` in `.env` names the profile `ddns` together with
`CF_DDNS_API_TOKEN`, both or neither, and a unit whose profile is switched off
is stopped and removed by every command that installs the units. `gw_ddns` has
no other member. `gateway.nft` drops every private destination from it, accepts
443 and 53 out of `${LAN_IF}` and drops the rest, above the VPN and bridge
accepts. `validate.sh` walks all three. The rules do not depend on the token,
and the firewall step restarts the updater whenever it loads a ruleset
(`setup.sh` `step_firewall`), since a first cycle run before the rules reached
nothing.

Nothing on `gw_ddns` reaches Uptime Kuma, so the updater does not push. Kuma
asks `1.1.1.1` for `${WG_HOST}` instead, and `validate.sh` requires that monitor
while the updater runs. `make smoke` reads the updater's log for the address it
last set and whether its newest cycle finished.

It runs as `65534:2587` exactly: nobody, not the image's 1000:1000, which on
Raspberry Pi OS is the first login account, with a group of its own for the file
its token is in (Secrets reach their containers as files, below). `validate.sh`
compares the whole string, since a uid read as text passes `00` or `0000`, which
the engine runs as root. It has no capability, and `DELETE_ON_STOP "false"`.

**What a naive change would break.** Reusing `CF_DNS_API_TOKEN` hands the
updater the private zone's `_acme-challenge` and Traefik the public zone. A
proxied `PROXIED` makes a new record proxied, which WireGuard cannot cross, and
nothing then puts it back. Moving to timothymiller "to force DNS-only" trades it
for a tag that moves under the pin. On `gw_edge` it would reach wg-easy's login
and every routed service.

`DELETE_ON_STOP` on deletes `${WG_HOST}` at every `make down`, and `QUIET` on
blinds `make smoke`. Without the removal of a switched-off unit, a cleared token
leaves the updater running with it. Without the firewall step's restart, a
reload that turns it on and loads its rules in the same run fails its own
`make smoke` on the updater's first cycle.

### Two zones, and `${DOMAIN}` is private (2026-10-03)

`${DOMAIN}` is private: AdGuard answers every name in it, and publicly it holds
no address records. `${WG_HOST}` sits in a public zone of its own and is the
only public record.

**Why.** A public wildcard pointed the internet at a gateway that now serves it
nothing, and the only thing it still did was confirm each name existed. The
wildcard certificate needs the zone on Cloudflare for DNS-01, never an address
record.

**What a naive change would break.** A `${WG_HOST}` inside `${DOMAIN}` needs the
public record the zone exists not to have. `validate.sh` refuses it, and
`make smoke` fails a private zone that resolves publicly.

### security.txt on `${DOMAIN}` and `www.${DOMAIN}` alone (2026-10-07)

security.txt (RFC 9116) is served at `/.well-known/security.txt` on `${DOMAIN}`
and `www.${DOMAIN}` alone. It is rendered from `SECURITY_CONTACT` and
`SECURITY_EXPIRES` and served by busybox `httpd` 1.38.0, as nobody, read-only,
from the rendered directory.

**Why.** The contact stays in `.env`, never in the repository. Traefik serves no
file of its own, so a container must. busybox's `httpd`, 0.9 MB with nothing to
execute, serves `.txt` as `text/plain; charset=utf-8`, which RFC 9116 requires,
and answers 404 for every other path and 400 for a traversal. The directory is
mounted, not the file, because `render.sh` replaces a file by renaming it, so
each render is served at once with nothing restarted.

The apex and `www` are where a reader asks. A path on every host would answer on
the admin routes' hosts from a looser chain, which the access check refuses. On
`chain-internal`, as `www` is, it reaches the LAN and the peers like every route
here, so nobody outside (docs/gaps.md, item 31). Nothing gives `${DOMAIN}`
itself an address, since AdGuard's `*.<domain>` rewrite does not match it and
the public zone has none, so `www` is where it answers. A rewrite of the apex
was weighed and left, because the standby seeds the wildcard alone and
`standby-sync.sh`'s guard checks the wildcard alone.

It has no `Canonical`, since a reader distrusts a copy fetched from anywhere one
does not name, and the copy published where the domain is public is the one that
matters. It has no signature without a key. `make validate` fails an expiry
passed and notes one within 30 days or beyond a year. `make smoke` fails one
within 14.

**What a naive change would break.** Mounting the file instead of its directory
keeps serving the render before the last until a restart. Widening the router to
every host fails `make validate`. A placeholder contact fails it too. An
`Expires` left to lapse makes the file stale for every reader, which is why
`make smoke` fails two weeks ahead.

### Email aliases forward through Cloudflare Email Routing (2026-12-22)

Optional, while `EMAIL_ALIAS_DOMAIN` is set. Cloudflare Email Routing receives
that domain's mail and forwards each alias's to `EMAIL_FORWARD_TO`.
`../tools/email-aliases.py` keeps it to `.env` with a token of its own: routing
on with subaddressing, the mailbox a verified destination, the catch-all as
`EMAIL_CATCH_ALL` says and a rule for each of the gateway's own addresses at
the domain, `SECURITY_CONTACT`'s and `ACME_EMAIL`. An alias is a literal rule,
and a burnt one is a rule that drops its mail. On the Pi only the tool runs, in
setup's last step, `make email`, the alias targets and `make smoke`.

**Why.** The household wanted disposable addresses: one for each service, so a
leak names its source and costs one address. A mail server here would need port
25 and an MX record at the WAN, which Nothing is public but WireGuard rules out,
and mail from a residential address is widely refused. The zones are already on
Cloudflare, and Email Routing forwards without storing, at no cost. SimpleLogin
forwards too, and also replies from an alias, but for a fee and with a third
party holding the routing. Replying was not asked for.

A burnt alias keeps a rule that drops. Cloudflare discards the message and the
address still looks valid, which its documentation gives as the action's
purpose. A deleted rule falls through to the catch-all, which under `forward`
delivers the spam again. Subaddressing is on, so `shop+x@` reaches `shop@`'s
rule and is burnt with it.

Cloudflare's catch-all covers a zone's own domain alone, so
`EMAIL_ALIAS_DOMAIN` is a zone, never a subdomain, and the tool's zone lookup
refuses anything else. `forward` is the default, since an address made up at a
counter, before its alias, still arrives, and the household burns whatever
draws spam. The gateway's own addresses at the domain get rules of their own,
so `drop` or `reject` never loses security.txt's contact, and the tool refuses
to burn one.

The token is a third Cloudflare token: `Zone:Zone:Read`,
`Zone:Zone Settings:Edit` and `Zone:Email Routing Rules:Edit` on that zone, and
`Account:Email Routing Addresses:Edit` on its account. It edits no DNS record
but those Email Routing adds, and neither other token reaches the routing, so
revoking one costs nothing the others hold. It travels in a header alone. The
tool never deletes a rule, a destination or routing itself. It leaves a rule
that forwards to another mailbox, or to a Worker, as it is, until
`make email MOVE=1` points every alias on another mailbox at `EMAIL_FORWARD_TO`.

`make smoke` asks `1.1.1.1` for the domain's MX records, which must all be
Cloudflare's, and reads the routing through the tool, whose lines name no alias
and no mailbox, since the daily smoke test's output stays in the journal. Uptime
Kuma asks `1.1.1.1` for them every two minutes, and passes while any one ends in
`.mx.cloudflare.net`, as Kuma judges an MX monitor by any record
(server/monitor-types/dns.js at 2.5.13). A stray record beside Cloudflare's is
the smoke test's alone to find.

**What a naive change would break.** Deleting a burnt alias's rule hands its
mail back to the catch-all. A subdomain as `EMAIL_ALIAS_DOMAIN` has no
catch-all, so every address made up on the spot is refused. Reusing
`CF_DNS_API_TOKEN` gives the alias tool the private zone's records and Traefik
the routing. `EMAIL_FORWARD_TO` at the alias domain sends each message back to
itself. Another provider's MX record beside Cloudflare's splits the domain's
mail between them, which `make smoke` fails. An alias forwarded to another
mailbox by hand stays there until `MOVE=1`, which moves every such alias at
once.

### Password recovery by email through Cloudflare (2026-12-23)

Optional, while `EMAIL_SEND_FROM` is set, and only with the email aliases on.
`recovery.yaml` declares Authentik's recovery flow, `gateway-recovery`, and
links the sign-in page and the brand to it. A member gives their username or
address, opens the link mailed to the account's own address, proves their
second factor and chooses a password. Authentik's worker sends the mail through
Cloudflare Email Sending's relay, `smtp.mx.cloudflare.net` on port 465, logging
in as `api_token` with `CF_EMAIL_SEND_TOKEN`, which it reads from a file.
`make email` keeps Email Sending on for `EMAIL_ALIAS_DOMAIN` with no copy of
what it sends, gives `EMAIL_SEND_FROM` an alias that forwards to
`EMAIL_FORWARD_TO` and makes each active member's address a destination.

**Why.** A forgotten password otherwise waits for an administrator. The link
alone resets nothing: the flow asks for the account's own second factor and
turns away an account with none, so a member's mailbox, if taken, is not their
account too. It logs nobody in, so the new password then meets the sign-in
page's checks like any other, and it never activates a deactivated account,
which Authentik's email stage does by default. A name that matches no one is
answered as one that does, and no mail is sent. Three mails an hour for one
address stop a stranger filling a member's inbox.

The mail cannot come from the Pi, for the reasons the aliases give: port 25,
and a residential address that providers refuse. The domain is already
Cloudflare's, and Email Sending signs for it (`cf-bounce._domainkey`), so a
DMARC record of `p=reject` passes Authentik's mail and refuses a forger's.
Cloudflare adds that record itself where the domain has none.

While the account is on Workers Free, Cloudflare sends only to destination
addresses verified on it. Any other recipient is refused with
`550 5.7.1` at `RCPT TO`, and the whole message with `554 5.7.1` if it goes
on. So `make email` reads each active member's address from Authentik, as
root, and adds it, and Cloudflare mails each a link to confirm it. Workers
Paid lifts the limit. The addresses travel in a pipe and are counted, never
printed, since `make smoke`'s output stays in the journal.

The token is a fourth Cloudflare token, with `Account:Email Sending:Edit`
alone. Authentik's worker holds it, so it holds nothing more, and revoking it
costs nothing the others hold. Email Sending's activity log keeps a copy of
each message for some days by default, reset links among them, which
`make email` turns off. A mailed link opens on a page that asks to continue,
and only continuing spends it (stages/email/flow.py at 2026.11.1), so a mail
scanner that opens links spends nothing. The link opens on the LAN or over
WireGuard alone, as everything here does.

Emptying `EMAIL_SEND_FROM` deletes the flow, its stages and its prompts, each
entry's `state` an `!If` on it, and Authentik then clears both links. The flow
entry applies only while recovery is on or the flow still exists: at
2026.11.1, an absent entry with nothing to delete fails the whole file
(`_validate_single` and `_apply_models` in blueprints/v1/importer.py), and the
worker retries it without end. The prompt stage names its fields by `!Find`,
since a `!KeyOf` to a deleted prompt cannot resolve, and Authentik keeps an
entry it cannot resolve.

**What a naive change would break.** A login stage at the end lets the link
start a session that never meets the sign-in page's reputation check. Without
the MFA stage, or with `not_configured_action: skip`, the mailbox alone takes
the account. The email stage at upstream's defaults activates a deactivated
account and sends five mails in five minutes. Dropping the flow entry's
condition fails every apply of `recovery.yaml` once recovery is off and the
flow is gone. Cloudflare refuses a sender outside `EMAIL_ALIAS_DOMAIN` with
`550 5.7.1 Sender denied`. Reusing `CF_EMAIL_API_TOKEN` as the relay's password
puts the routing token in Authentik's worker. Turning the activity log's copies
back on keeps every reset link in Cloudflare's dashboard.

### Rejected: the router's own VPN (2026-10-03)

The ER7206 has a VPN of its own, and it stays off.

**Why.** Peers must keep their `${WG_SUBNET}` addresses for `lan-only` and
CrowdSec's attribution, and a tunnel the router ends lands on the LAN without
crossing the firewall, the bouncer or any chain.

**What a naive change would break.** Enabling it creates a second remote-access
path, governed by a policy this repository neither describes nor validates.

### Rejected: tunnel brokers (2026-10-03)

No tunnel broker, Pangolin for one.

**Why.** A broker needs a public VPS to be useful, and exists to publish
services, which this gateway no longer does.

**What a naive change would break.** Adding one back reintroduces a dependency
removed on purpose, and reopens an ingress closed on purpose (Nothing is public
but WireGuard).

## WireGuard

### A WireGuard peer reaches AdGuard, Traefik and the internet alone (2026-10-06)

A peer reaches AdGuard, Traefik and the internet. It reaches nothing at home
directly: no LAN, VM, Proxmox, router, standby or DMZ address by any protocol,
SSH included, no other peer, no published port but AdGuard's and Traefik's and
no host service. Nothing opens a connection into `wg0`, and nothing on `wg0` may
send from outside `${WG_SUBNET}`.

**Why.** No peer reaches the LAN, and the tunnel stays full. A peer is a device
away from home, and its key is a credential with no second factor, carried by a
phone lost unlocked or a laptop copied. The firewall masquerades it to
`${PI_LAN_IP}`, the address the VMs, Proxmox and the standby admit, so whatever
it reached at home it would reach as the Pi.

`forward` grants `wg0` what it grants the DMZ: AdGuard's and Traefik's published
ports by `ct status dnat`, then the internet out `${LAN_IF}` with every private
range dropped first. It drops the rest. `input` admits nothing from `wg0` but
ICMP and replies, and Squid's `http_access` does not list the VPN.

Both chains drop anything on `wg0` from outside `${WG_SUBNET}` ahead of every
grant, since a site-to-site range in wg-easy would otherwise pose as
`${ADMIN_SUBNET}` to sshd and `admin-only`. Next they drop IPv6 from `wg0`
whole. wg-easy gives no peer an IPv6 address, the rules that hold a source to
account are IPv4's, and `forward`'s accept to the internet names no family, so
were the Pi to route IPv6, a peer given an IPv6 range by hand would pass it to
the LAN.

Through Traefik each chain still judges a peer by its own `10.8.0.x` address.
`validate.sh` walks both chains: a peer must reach AdGuard, Traefik and the
public internet over TCP and UDP, and nothing else by TCP, UDP or ICMP. Nothing
may open a connection into `wg0`, nor send on it from outside `${WG_SUBNET}`.
IPv6 from `wg0`, in any conntrack state, must reach no accept in either chain.
The rendered ruleset has also run in network namespaces (docs/records.md, under
What a WireGuard peer reaches).

**What a naive change would break.** An accept for `wg0` above the private drop,
or `iifname "wg0" accept` back in `input`, hands every key the house, since the
VMs, Proxmox and the standby admit `${PI_LAN_IP}`. Without the closing
`iifname "wg0" drop`, a peer reaches every published port through the bridge
accept, Squid's among them. SSH back for peers "for administration" gives a key
on a phone a shell with no second factor. Administration from away is
`chain-admin` from `WG_ADMIN_SUBNET` (Administration from away is `chain-admin`,
from `WG_ADMIN_SUBNET` alone).

Site-to-site went with the source check, and `make smoke` fails a peer whose
Server Allowed IPs reach into `${WG_SUBNET}`, where they are a disguise. Without
the IPv6 drop, IPv6 a peer sends meets rules written for IPv4, WireGuard's own
port among them.

### Every WireGuard peer holds a preshared key of its own (2026-12-01)

wg-easy makes each peer's key with `wg genpsk` as it creates the peer, and
writes it into both ends. `wg-easy-config.sh --check`, which `make smoke` runs,
fails a peer in wg-easy's database whose key is missing, is not 32 bytes or is
another peer's. Asking WireGuard itself, it also fails a peer `wg0` holds with
no key or that wg-easy does not list.

**Why.** WireGuard's handshake rests on Curve25519, which a quantum computer
would break, and a tunnel recorded today would then be read. The key, mixed into
every handshake (Noise IKpsk2), keeps it unreadable while the key stays secret.
It reaches each device inside its configuration, over HTTPS whose exchange is
itself post-quantum (TLS agrees the post-quantum hybrid with any client that
offers it), or by the QR code, which crosses no network. A peer made by hand,
through Hooks or `wg set`, has none, and nothing here would otherwise see it.

Rosenpass, which replaces the key every two minutes by a post-quantum exchange
of its own, was weighed and set aside: it needs its own daemon on each end, and
no phone has one. To rotate a peer's key, delete the peer, create it again and
import the new configuration.

**What a naive change would break.** Importing a configuration with no
`PresharedKey`, or sharing one device's configuration with another, leaves those
tunnels resting on Curve25519 alone, or on a key both devices hold.

### Administration from away is `chain-admin`, from `WG_ADMIN_SUBNET` alone (2026-10-06)

`admin-only` lists `ADMIN_PEERS`, which is `WG_ADMIN_SUBNET`, or
`${ADMIN_SUBNET}` again while that is empty, so that no peer is admitted.

**Why.** Peers may administer only where that adds no risk, and an address
inside `${WG_SUBNET}` is a credential only while no other peer can take it.
Every peer belongs to wg-easy's first user, and only an admin edits one.
Addresses are unique and inside the CIDR, and `wg0` takes a source from a peer
only within its AllowedIPs, its own `/32` and its Server Allowed IPs.

`wg-easy-config.sh --check`, which `make smoke` runs, reads every peer's Server
Allowed IPs from the database. It fails one that reaches into `${WG_SUBNET}` or
cannot be read, notes one outside it as carrying nothing and names every enabled
peer inside `WG_ADMIN_SUBNET`. It also asks WireGuard for the sources `wg0`
takes from each peer (`wg show wg0 allowed-ips`) and fails one wg-easy does not
give it, since the firewall takes any address in `${WG_SUBNET}` from `wg0`, and
a hook or a `wg set` widens a peer's allowed IPs past the database
(docs/gaps.md, item 53).

Its remedy is a restart of the container, which writes `wg0.conf` from the
database before `wg-quick` runs. Restart Interface would run `wg-quick` again on
the file as it stands. The check notes a source given and missing and an enabled
peer `wg0` does not hold. It names every enabled peer with no handshake in 90
days, or none since it was made that long ago, as a key a device lost or sold
may still hold.

A new peer takes the lowest free address from `.2`, and a CIDR change
re-addresses every peer the same way, so `validate.sh` requires the range
strictly inside `${WG_SUBNET}`, in its upper half, and holds config-render's
`ADMIN_PEERS` to the host's. The range buys `chain-admin`'s routes, behind
Authentik's second factor and `gateway-admins` as from home, and nothing else:
no shell, no recovery tool and nothing at home directly.

**What a naive change would break.** Admitting `${WG_SUBNET}` whole makes every
key an administrator's network position. A range in the lower half fills with
ordinary peers as they are made. After `make reload RENUMBER=1` the device is
outside the range until its address is set again, and `make smoke`'s note shows
it.

### wg-easy is seeded once, then converged (2026-10-27)

wg-easy runs at 15.5.0, seeded once by `INIT_*` and then converged by
`wg-easy-config.sh`.

**Why.** v14 is no longer rebuilt. Its dependencies are frozen, and it writes an
unvalidated client name into `wg0.conf`, the pattern CVE-2026-72603 names, which
15.4.0 fixed. v15 keeps its configuration in `/etc/wireguard/wg-easy.db` rather
than the environment.

`INIT_*` seeds the CIDR, DNS, allowed IPs, host, port and the `admin` account
and closes setup at the first start, and reaches wg-easy no further: a restart
with changed values logs "Setup already done" and keeps the old ones. So
`wg-easy-config.sh`, which `make reload` runs, sets through the API the host,
the port, the DNS peers are given and wg0's listen port. It sets the CIDR only
with `RENUMBER=1`, because that re-addresses every peer. The interface's device
and the peer keepalive have no `INIT_*` variable, and it sets those too, before
the first peer, because each peer copies the keepalive when made. First, in the
database with wg-easy stopped, it empties wg-easy's hooks (wg-easy's hooks are
empty, and the firewall masquerades peers) and sets its routing table, which has
no `INIT_*` variable either, to `off` (wg-easy's routing table is off).

It reads the database first and logs in only when something differs and `admin`
has no TOTP, because wg-easy answers a TOTP account's Basic login with the same
401 as a wrong password. With TOTP on it does not ask, and names each value and
where in the UI to set it, so a re-run after setting them reads a database that
agrees. `make smoke` runs the same read, as `--check`, names every value that
disagrees and fails while TOTP is off (wg-easy's admin account has its TOTP on).

`WG_INTERFACE` names the interface, `wg0` by default, and wg-easy fills it into
the stored hooks, so `validate.sh` fails any other name, since `gateway.nft` and
`wg-easy-config.sh` name `wg0`. A client's `GET /api/client/:id` carries neither
its private key nor its preshared key. The session cookie is `HttpOnly; Secure`.

**What a naive change would break.** Leaving `PASSWORD_HASH` in the stack file
stops the container at start with "You are using an invalid Configuration". An
incomplete first group of `INIT_*` is worse than drift: with `INIT_PORT` empty,
setup was never closed, and an anonymous `POST /api/setup/2` created the
administrator. That is why `WG_PORT` carries `:?` and `validate.sh` requires all
four. `INIT_IPV4_CIDR` without its IPv6 pair is ignored and 10.8.0.0/24 kept.

Dropping `DISABLE_IPV6`, or spelling it anything but `"true"`, gives every peer
IPv6 and an ip6tables masquerade out of `${LAN_IF}`, which `wg0`'s internet
accept admits in `table inet`, since it names no family while its private drop
and source check are IPv4's alone. That is a path to be ruled out (IPv6 is off
end to end). `INSECURE: "true"` "to make the raw port work" strips `Secure` from
the cookie the Traefik route uses. A floating `15` tag moves the software under
the verification, and upstream's `latest` has pointed at v14.

Dropping the database read in front of the login makes every reload fail at the
vpn step once TOTP is on, and it always is (wg-easy's admin account has its TOTP
on). Renumbering without being asked breaks every peer's imported configuration
at once.

### wg-easy's admin account has its TOTP on (2026-10-03)

The wg-easy admin account is root on the host network namespace, so its TOTP is
on.

**Why.** v15's Hooks tab stores arbitrary shell that `wg-quick` evaluates as
root, in a container with `NET_ADMIN`, `network_mode: host` and an `nft` binary.
Anyone holding that session can delete `table ip crowdsec` or empty
`inet gateway`, which invariant 9 exists to prevent. `make wg-easy-totp` turns
TOTP on after `wg-easy-config.sh` has run once more (docs/01-install.md,
Post-install step 3), since Basic authentication, which that script uses, is
refused for a TOTP account.

`make smoke` fails while an enabled admin account with a password has
`users_table.totp_verified` 0, read through `wg-easy-config.sh --check`, and
names the steps. The read needs root, so the daily run and `sudo make smoke`
make it. An unprivileged run without a sudo that does not ask skips it and says
so. It reads the flag because the API cannot tell: Basic authentication answers
a TOTP account and a wrong password alike, and only the password login answers
`TOTP_REQUIRED`, to the right password alone. Setup stores the key with
`totp_verified` 0, and only a confirming code sets it, so a key never confirmed
reads as off.

TOTP slows a holder of the password and does not stop one, since wg-easy limits
no attempt. A wrong code leaves the pending login standing for five minutes, so
one cookie carries guesses in parallel, and three codes pass at any moment.
Against a build of 15.4.0, 3000 wrong codes took under nine seconds, which puts
an even chance at about 11 minutes. The Pi's rate is not measured.

So the same command gives the account a new random password, shown once on the
terminal that ran it. It works through wg-easy's own API. Setup makes the key,
shown once as a QR code from `qrencode` and as text, and a code from the app is
checked against that key here before anything changes. The password changes
next, since the Basic authentication that call needs is refused once a code
confirms the key. Then wg-easy confirms the code, and a fresh one is asked for
while it refuses. Passwords and codes reach `curl` and Python through the
environment or a file descriptor, never an argument, and are printed only to a
terminal. Until a code is confirmed TOTP stays off, so a run that stops partway
is run again, with the password it showed if it got that far.

The new password leaves the copy in the container's environment inert, though
readable through container inspect. `WG_ADMIN_PASSWORD` goes stale, which is
harmless while a reload never logs in under TOTP. `.env` keeps the old value,
since a changed one would recreate the container with the live password in its
environment at the next reload. `make smoke` holds both:
`wg-easy-config.sh --check-password` puts the copy in the environment to the
password login, and `WG_ADMIN_PASSWORD` as well where it differs. It fails on
either if it is the live password. It fails on any other answer or none, and
drops the session it is handed, so asking leaves nothing in wg-easy.

The `input` chain admits the API from `@trusted_admin` and from `gw-edge` to
`${PI_LAN_IP}`, where Traefik's route and Uptime Kuma's monitor ask it. Traefik
is on `gw_security` as well and leaves by `gw_edge`, the first by name of its
two networks that are not internal, since each network's default route carries a
metric of 100 and its place by name (`stack_route_metric`, tools/podman.sh).
`make validate` walks `input` with a packet from every container bridge,
`podman0`, the DMZ and outside the LAN and the VPN to 22 and 51821 at any of the
Pi's addresses, and fails any rule that may admit one but `gw_edge`'s to
`${PI_LAN_IP}`:51821.

Every `gw_edge` container still reaches the login: Squid, AdGuard, Authentik's
server and Vector, which can read the password through its socket proxy. Telling
Traefik and Kuma from them needs their addresses pinned, an `--ip-range` and a
recreated `gw_edge`. TOTP was chosen instead.

**What a naive change would break.** Treating it as "just the VPN panel" and
leaving it on a short password protects the firewall with that password. Turning
TOTP off, or `cli db:admin:reset`, which clears it, reopens that password to
every `gw_edge` container, and the daily `make smoke` fails until it is on
again. A limit on new connections to 51821 would not bound the guessing, since
one kept-alive connection carried some 375 guesses. Confirming the code first
would leave the old password in place, since the change would then need a login
wg-easy refuses. Changing the password before a code is checked here lets a key
mistyped into the app stop a run halfway. A password taken as an argument is
readable from `/proc` by every local account while the command runs.

Authentik's OpenID login is possible, but pairing it with
`DISABLE_PASSWORD_AUTH` breaks §4's recovery property for a tool on
`chain-internal`. One-time links (`/cnf/*`) are an unauthenticated surface with
a 1000-candidate token per peer and no rate limit (CVE-2026-63089, only partly
fixed at 15.4.0). Here they are reachable only from `lan-only` sources, and from
`gw_edge`'s containers for about five minutes after an admin creates one, so
downloading the `.conf` is preferred.

### wg-easy drops every capability but `NET_ADMIN` (2026-12-19)

wg-easy drops `ALL` and adds `NET_ADMIN` alone, for `wg0`'s link, addresses and
routes in the host's namespace.

**Why.** `SYS_MODULE` in the host network namespace is host root by another
name, since it can load an arbitrary kernel module. `host-prep.sh` inserts the
wireguard module and pins it in `/etc/modules-load.d`, so the capability bought
nothing.

`NET_RAW` served the hooks wg-easy 15.5.0 seeds, whose legacy iptables opens a
raw socket. Those hooks are empty here, and the firewall masquerades peers in
their place (wg-easy's hooks are empty, and the firewall masquerades peers), so
nothing in wg-easy opens one. The engine's other defaults served nothing either:
wg-easy runs as root and writes only its own volume. With `ALL` dropped and
`NET_ADMIN` alone, on wireguard-go in a namespace of its own, wg-easy brought
`wg0` up, handshook with a peer that reached its UI through the tunnel and
restarted (docs/records.md, under capabilities). `make smoke` fails hooks that
are not empty, which this set relies on.

**What a naive change would break.** Adding `SYS_MODULE` back to "fix" a
module-loading error hands a container the kernel. Load the module on the host
instead. Putting the seeded hooks back stops `wg0` at their first `iptables`
call: on the Pi for want of legacy tables, and anywhere for want of `NET_RAW`.

### wg-easy's hooks are empty, and the firewall masquerades peers (2026-12-11)

`wg-easy-config.sh` empties wg-easy's four hooks, and `gateway_nat` in
`gateway.nft` masquerades `${WG_SUBNET}` out of `${LAN_IF}`, as the seeded
PostUp did.

**Why.** wg-easy 15.5.0 seeds hooks that run legacy iptables, and the Pi's
kernel, 6.18.65+rpt-rpi-v8, has no legacy tables: `modprobe` found none of
`ip_tables`, `iptable_filter` and `iptable_nat`. So `wg-quick up` failed at the
`nat` table and wg-easy exited at every start (docs/records.md, the Pi's install
under Podman). The hooks' other rules were already the firewall's: it admits
`${WG_PORT}` and judges what `wg0` forwards. With the firewall off, wg-easy
calls iptables only to remove its per-client firewall's rules, and tolerates
each failure. The hooks are emptied in the database with wg-easy stopped,
because while they fail wg-easy exits before its API can change them.

On a new volume the vpn step comes too late. The stack step before it waits for
every unit, and gives up one that systemd has restarted five times. So it runs
`wg-easy-config.sh --first-start` ahead of that wait: wg-easy starts once to
make its database, and the hooks it seeded are emptied. The stack step after a
restore does the same for a backup that held no database of wg-easy's, or one
from before. It knows the seeded hooks by their text and leaves any other to the
vpn step, so on a gateway whose hooks are empty it says nothing and stops
nothing. Where wg-easy has made no database in three minutes, it says so and the
wait goes on.

**What a naive change would break.** Putting the seeded hooks back, or adding
one in Admin > Hooks that runs iptables, stops wg-easy at its next start on the
Pi, and `make smoke` fails hooks that are not empty. Turning on wg-easy's
per-client firewall does the same, since it is built on iptables. Leaving the
seeded hooks to the vpn step stops a first install at its stack step, and again
at each run from there.

### wg-easy's routing table is off (2026-12-22)

`wg-easy-config.sh` sets wg-easy's routing table, `Table` in `wg0.conf`, to
`off`, in its database with wg-easy stopped, as it empties the hooks.
`make smoke` fails any other value, and any route through `wg0` to an address
outside `${WG_SUBNET}`, in any table.

**Why.** wg-easy 15.5.0 seeds `auto`, under which wg-quick routes every peer's
Server Allowed IPs through `wg0`, for the Pi's own traffic and all it forwards.
A peer given `0.0.0.0/0` there takes everything bound for the internet: wg-quick
adds a default route through `wg0` in table 51820, and two rules that send there
all but the packets it marks as WireGuard's own. The image's wg-quick sets
`src_valid_mark` only when it is not 1 already, and `host-prep.sh` sets it to 1,
so on the Pi nothing fails. That peer, a phone or a laptop, forwards none of it,
so `git pull` and image pulls time out while the LAN and SSH answer. wg-easy's
own `wg syncconf`, after every start and save, also clears the mark, so
WireGuard's own packets follow the same route into `wg0`, and no peer away from
home can connect (docs/records.md, wg-easy's routing table).

With `off`, wg-quick adds no route and no rule. `wg0`'s address gives the
connected route to `${WG_SUBNET}`, which is all peers need, since the firewall
takes nothing from `wg0` but that range's own addresses (docs/02-networking.md,
WireGuard configuration). A route through `wg0` to anywhere else could only
carry the Pi's own traffic to a peer.

The table is set in the database, as the hooks are, because the API refuses the
script's login while TOTP is on, as it always is. The fix must also reach a Pi
that reaches nothing beyond its LAN, and the script needs neither a login nor
the internet. Stopping wg-easy takes `wg0` and every route through it away.
wg-quick's rules usually stay until the next boot, because `wg-quick down`
removes them only while `wg0` keeps the mark that `wg syncconf` clears. They
send nothing anywhere while table 51820 is empty, and with the table `off`
nothing fills it.

**What a naive change would break.** Setting Routing Table back to `auto` in
Admin > Interface, or to a number, routes peers' Server Allowed IPs through
`wg0` again at the next start or Restart Interface, and `0.0.0.0/0` among them
cuts the Pi off from the internet. `make smoke` fails the table and each such
route, and `wg-easy-config.sh` sets `off` again. Converging the table through
the API instead fails while TOTP is on, and a Pi cut off can fail an earlier
step of `make reload` before its `vpn` step runs.

## The firewall and the DMZ

### The DMZ is a VLAN sub-interface, not macvlan (2026-10-03)

**Why.** macvlan containers cannot reach the host. The VLAN is enforced by the
switch.

**What a naive change would break.** A macvlan "DMZ" is not a security boundary.

### The router carries VLAN 20 but holds no address in it (2026-10-03)

**Why.** A router with an interface in `${DMZ_SUBNET}` routes between the DMZ
and the LAN itself, around the Pi. The DMZ keeps working and stops isolating,
with nothing to show the difference.

**What a naive change would break.** Creating a VLAN interface on the router "so
the DMZ has DHCP" silently voids every DMZ rule in `gateway.nft`.

### Traffic from the DMZ is judged by source as well as interface (2026-10-03)

The first rule of `input` and of `forward` drops anything on `${DMZ_IF}` not
from `${DMZ_SUBNET}`, ahead of `ct state established` and every grant. The LAN's
accept into the DMZ names `@lan_nets`.

**Why.** Nothing checks a source address on its way in: rp_filter is off at the
kernel default and loose under systemd's `50-default.conf`, and nothing here
sets it. A DMZ host could otherwise send DNS as any LAN address, exhaust that
device's share of AdGuard's per-client rate limit and cut it off, with
keepalived's probe, which uses TCP, never noticing. It could also ride a LAN
client's established flow. A rule rather than rp_filter applies when the ruleset
loads, and `validate.sh` reads it.

In the other direction, the router reaches the DMZ through its static route via
this Pi and keeps the source, so a port forward or "DMZ host" setting there
would publish a DMZ host past Traefik, CrowdSec and Authentik. The accept admits
`@lan_nets` alone, the DMZ's equivalent of the drop that keeps the routes
private. Peers arrive on `wg0`, which has its own accept. Both directions were
walked in namespaces (docs/records.md, under The rendered firewall, walked in
namespaces).

**What a naive change would break.** Moving the source drop below
`ct state established` admits forged packets that match a LAN flow, and
`validate.sh` fails that and its absence. Dropping `ip saddr @lan_nets` from the
LAN's accept reopens the DMZ to a forward put back on the router. So does any
other accept towards `${DMZ_IF}`, such as an `oifname` one beside `wg0`'s.
`validate.sh` walks `forward` with callers from outside the LAN, a worn DMZ
address among them, to every DMZ port over TCP and UDP, and fails any rule that
may admit them. A DMZ host configured outside `${DMZ_SUBNET}` reaches nothing,
which is the point.

### The DMZ reaches DNS and Traefik through `forward`, by `ct status dnat` (2026-10-03)

The DMZ's grants to AdGuard and Traefik live in `forward`, against
`@docker_nets`, and each requires `ct status dnat`.

**Why.** Those services are containers with published ports, so their traffic is
DNAT'd and forwarded, and grants in `input` could never match. `ct status dnat`
keeps a DMZ host, whose default route is this Pi, from addressing a container
directly on the same ports, which netavark would let through (Into the container
bridges, `forward` admits only what was DNAT'd). Unbound at `172.28.1.53` would
otherwise answer it around AdGuard's filtering.

**What a naive change would break.** Moving the grants to `input` leaves a DMZ
with no DNS and no route to Traefik, and a ruleset that reads as though it has
both. Dropping `ct status dnat` from them opens every container to the DMZ by
its own address. Spelling it `ct status == dnat` or `ct status { dnat }` loses
the DMZ its DNS and Traefik outright, since nft then compares the whole status
word, which never equals `dnat` alone on a DNAT'd flow (Into the container
bridges, `forward` admits only what was DNAT'd), and `make validate` fails it.

### The DMZ may resolve only through AdGuard (2026-10-03)

**Why.** The DMZ is the one segment the Pi actually routes, so it is the only
place AdGuard can be enforced rather than advertised. `gateway.nft` drops DMZ
traffic to 53 and 853 anywhere but AdGuard, above the blanket egress accept,
which has no port match and is terminal.

**What a naive change would break.** Removing the two drops restores a segment
where the least trusted hosts pick their own resolver. Even with them, DoH on
443 is out of reach here, as everywhere else.

### Into the container bridges, `forward` admits only what was DNAT'd (2026-11-27)

Into the container bridges `forward` admits only what netavark DNAT'd:
`oifname { <the eight> } ct status dnat accept`, the same on `podman0` and on
the DMZ's grants. Above them all it drops what was addressed to loopback,
`ct original ip daddr 127.0.0.0/8 drop`. From an internal network it lets
nothing DNAT'd through, `iifname { <the internal three> } ct status dnat drop`,
ahead of that accept. `wg0` is granted by port and out-interface, AdGuard's and
Traefik's published ports and `${LAN_IF}` to public addresses, and dropped
otherwise (A WireGuard peer reaches AdGuard, Traefik and the internet alone).

**Why.** A host that routes `${DOCKER_SUBNET}` via this Pi, a peer or a DMZ
host, whose default route is the Pi, can address a container directly, and
netavark stops none of it. Its own `forward` chain accepts what nothing in it
drops, an unpublished port and an internal network's address alike, and it has
no `raw` rule. So `ct status dnat` is the boundary, and the only one.

The loopback publish has a second way in. netavark DNATs it in its `PREROUTING`
for a packet to a local address from any interface (`fib daddr type local`), so
a host that sends `127.0.0.1:808` with this Pi as next hop reaches the LAPI as a
DNAT'd flow, which `ct status dnat` passes. The loopback drop above it is what
takes it. Nothing the Pi forwards was legitimately addressed to loopback, since
the host's own connections to the LAPI leave by `output`.

Every other published port is DNAT'd from a real address, so `ct status dnat`
passes all of them, a peer's and the DMZ's included. Container egress,
same-bridge traffic and a container's connection to another's published port
arrive on a bridge and keep the `iifname` accept.

An internal network's bridge has an address, its gateway (the estate's
docs/podman.md), so a container on one can send to it as to a published port,
and netavark DNATs that as any. netavark sets the bridge's forwarding to 0 each
time a container joins, but a change of `ip_forward` from 0 to 1 sets every
interface's to 1 until a container next joins, so the drop is the boundary, not
the sysctl.

`make validate` walks `forward` with TCP, UDP and ICMP that was not DNAT'd, from
the LAN, from outside it, from the peers and from the DMZ, to every bridge
`host-prep.sh` creates and `podman0`. It walks flows DNAT'd from `127.0.0.0/8`
from those and from every bridge. It walks DNAT'd Traefik, AdGuard and Squid
traffic from the LAN, and Traefik's and AdGuard's alone from the peers, with
every other published port refused them. It reads `ct status` with an operator
or braces as unknown, and refuses a `nat` chain on `prerouting` in the gateway's
own ruleset, whose DNAT it would take for netavark's.

**What a naive change would break.** Taking `ct status dnat` off any of them, or
giving `wg0` an unbounded accept, leaves no boundary at all. Without the
loopback drop, or with it below the `iifname` accept, the LAPI answers a LAN
host that sends `127.0.0.1:808`, and a container that keeps `NET_RAW` could
forge the packet.

Spell the test `ct status dnat` alone. nft 1.0.9 and 1.1.3 compile `!= dnat`,
`== dnat`, `eq dnat` and `{ dnat }` as a compare of the whole status word with
`0x20`, not as a bit test, and a DNAT'd flow at `forward` holds other bits
besides. So the first matches every DNAT'd flow, as it did when it cut peers off
Traefik on a testbed, and the others match none.

Without the internal drop, or with it below the accept, a container on an
internal network reaches every port published on all addresses, Traefik's 80 and
443 among them, at its bridge's address once `ip_forward` has gone from 0 to 1.
`make validate` fails the drop missing, short of a bridge or below the accept.

### `forward` accepts container traffic by named bridge (2026-10-03)

The `forward` chain accepts container traffic by named bridge, never by a
wildcard such as `br-*`.

**Why.** A wildcard matches any bridge the engine happens to create, another
project's default network or a hand-made one, and hands its containers the same
trust as the gateway's own eight.

`host-prep.sh` pins each bridge's name with `--interface-name`, since a
generated name can change on every recreate and so cannot be named in a rule.
`config-render` runs with `network_mode: none`, so the set is closed.
`validate.sh` fails if the two lists drift, rule by rule: a set that names any
bridge names all eight, so a drop such as the router's cannot exempt one, and no
accept names an interface by wildcard, by exclusion or by a name nothing here
creates.

All eight are accepted, the internal ones included, because same-bridge traffic
still crosses this chain with `iifname == oifname`. Omitting `gw-identity` would
cut Authentik off from its own database, and `gw-logs` Traefik off from Dozzle.
`gw-ddns` meets drops of its own first, which leave it public HTTPS and DNS
alone (`${WG_HOST}`'s A record is kept by a DDNS client with a token of its
own), and so does `gw-dozzle`, which leaves it the VMs on 7007 and 2375 (Dozzle
is kept apart). `gw-dns` and `gw-security` meet theirs too (AdGuard, Unbound and
CrowdSec reach no private address). The `oifname` accept also requires
`ct status dnat` (Into the container bridges, `forward` admits only what was
DNAT'd), and the check counts it only in that shape.

**What a naive change would break.** A bridge's name is fixed at creation and
Podman cannot rename one, so a network made under another name refuses to work
with this ruleset. `host-prep.sh` detects that and prints the recreate, rather
than leave a ruleset that looks applied. A wildcard back reopens the hole
silently, and the validate check is what makes that visible. `podman0`
deliberately stays, since it is one named interface rather than a pattern, and
an ad hoc `podman run` for troubleshooting lands there, as does each step of an
image this Pi builds itself. No script puts a container on it: `backup.sh`,
`restore.sh` and the rest that copy a volume run theirs with no network.

### AdGuard's 53 refuses every source outside the private ranges (2026-12-02)

A drop in `forward` refuses AdGuard's 53 to every source outside the private
ranges arriving on `LAN_IF`. It sits beside the one that keeps Traefik from
callers outside `lan_nets`, above the bridges' accept.

**Why.** The router forwards WireGuard's port alone. A forward of 53 put on it
by mistake would bring the internet to AdGuard on `PI_LAN_IP`, published and
admitted as the LAN's own queries are, and hand it the household's rewrites and
filtering, an open resolver for anyone's amplification. `lan_nets` cannot be the
test, because a routed segment asks from outside it: the IoT network does, with
no change here, while `IOT_SUBNET` is unset (docs/09-iot.md §7). Every segment
the router routes is private, as `make validate` holds `IOT_SUBNET` to be.

So the drop takes every source outside 10.0.0.0/8, 172.16.0.0/12 and
192.168.0.0/16, CGNAT's 100.64.0.0/10 among them. `validate.sh` walks it both
ways: callers from outside every private range stop before the bridges' accept,
and a routed segment's queries pass.

**What a naive change would break.** A drop of 53 from outside `lan_nets` takes
the IoT network's DNS. Below the bridges' accept, or gone, the drop lets a
forward of 53 make AdGuard an open resolver.

### Squid's 3128 refuses every source outside `lan_nets` (2026-12-03)

A drop in `forward` refuses Squid's 3128 to every source outside `lan_nets`
arriving on `LAN_IF`, beside AdGuard's and Traefik's, above the bridges' accept.

**Why.** Squid is published on `PI_LAN_IP` for the LAN and the containers, and
its own rules refuse every other source. Without this drop, a forward of 3128
put on the router by mistake would leave Squid's rules alone in the way. Squid
serves no routed segment, unlike AdGuard, so `lan_nets` is the test.
`validate.sh` walks the rendered rules for a caller from outside the LAN to 3128
and fails one that gets through.

**What a naive change would break.** Without the drop, a forward of 3128 leaves
the internet to Squid's own rules.

### `${PI_LAN_IP}` as a source stands for all the Pi masquerades (2026-10-03)

On the LAN, `${PI_LAN_IP}` as a source stands for the Pi and everything it
masquerades, so the Pi drops what it would forward to the standby's 22, 3000 and
3443.

**Why.** `gateway_nat` masquerades peers with no protocol match, and netavark
masquerades every container on a bridge that is not internal. Both leave as
`${PI_LAN_IP}`. The standby accepts SSH from `${ADMIN_SUBNET}`, and from
`${PI_LAN_IP}` to `${STANDBY_LAN_IP}` only. It accepts AdGuard's HTTPS on 3443
from `${PI_LAN_IP}` alone, and its plain 3000 from nothing on the LAN.
Unguarded, that would admit a compromised Traefik or Authentik container.
AdGuard also counts failed logins per source before it checks the credentials,
and blocks a source for 15 minutes after five, so anything behind the address
could lock the sync out indefinitely.

The Pi's `forward` chain therefore drops `tcp dport 22` to `${STANDBY_LAN_IP}`
and to `${DNS_VIP}`, which is the standby's address while it holds it. It drops
`tcp dport 3000` to `${STANDBY_LAN_IP}` from everything, the sync included, so a
sync pointed back at plain HTTP stops at this Pi. It drops `tcp dport 3443` to
`${STANDBY_LAN_IP}` from all but the sync, which it knows by its source on
`gw-dns`: the sync alone takes an address from `172.28.1.128/25`, the range
Podman gives them out of there. AdGuard's and Unbound's are fixed below it, and
a container without `NET_RAW` or `NET_ADMIN` sends from no other. All of it sits
in `standby_forward`, which `standby.nft` fills while failover is on and
`forward` jumps to above the `wg0` rules, the drops of every private address and
the bridge accepts, and `make validate` asserts each of them and its order.

At the standby, `${PI_LAN_IP}` on 22 then means the Pi host: an `ssh -J` hop, or
a process in the host's network such as wg-easy. On 3443 it means the Pi host or
the sync, so an Unbound or AdGuard taken over on the Pi can neither lock the
sync out with bad logins nor reach the wizard during a standby rebuild.

The reverse holds too. The Pi's `input` chain drops the standby's address to 22
and 51821 above `trusted_admin`, and its `forward` chain drops it to everything
Traefik publishes, TCP 80 and 443 and UDP 443, because `lan-only` would
otherwise hand it wg-easy's login through `vpn.${DOMAIN}`. It drops it to every
DMZ host as well (The VMs are dropped from the Pi's sshd and wg-easy's API). The
standby's containers reach the internet alone.

**What a naive change would break.** Moving those drops below the bridge accepts
reads the same and admits every container masqueraded to the Pi. Dropping the
`${DNS_VIP}` rule changes nothing until the first takeover, and then leaves only
the standby's own `ip daddr` test between every such container and its sshd. A
rule on another LAN host that treats `${PI_LAN_IP}` as "the Pi" repeats the
mistake. Pointing the standby's `ALERT_URL` at a service behind this Pi's
Traefik loses every alert it sends. Another range for `gw_dns` in `host-prep.sh`
without `standby.nft` stops the sync, and `make validate` fails it.

### The router's management answers `${ADMIN_SUBNET}` alone (2026-10-03)

`make smoke` probes the router from the Pi for UPnP, NAT-PMP or PCP, SNMP on
`public`, SSH, Telnet and the web UI.

**Why.** Everything on the Pi reaches the LAN as `${PI_LAN_IP}`: the host and
every masqueraded container. WireGuard peers leave as it too, for the internet
alone, since the Pi drops them to every private address. So the router cannot
tell a compromised container from the Pi, and must refuse that address all of
it.

UPnP is probed by unicast M-SEARCH, because the replies to a multicast one come
from the router's own address, which conntrack does not match to the group, so
the Pi's input chain drops them and the check could never fail. A router that
answers nothing and has no ARP entry is a skip, not a pass. The probes were
verified against a namespace playing the router, exposed, closed, silently
dropping and absent.

**What a naive change would break.** Probing by multicast passes whatever the
router runs. Admitting the Pi to the router's UI hands it to every container,
whose masquerade makes them the Pi.

### Containers never reach the router itself (2026-10-03)

`forward` drops what the `gw-*` bridges and `podman0` send to `${ROUTER_IP}` and
to `100.64.0.0/10`, beside the DMZ's.

**Why.** No container has a reason to reach the router: their DNS goes to public
resolvers, and their traffic only passes through it. The router's own
restriction is the control that covers the host and the peers too. This one does
not depend on the router getting it right, but only as far as an address can
name the router. Under CGNAT its WAN address is in `100.64.0.0/10`, which the
containers' drop and the DMZ's private-range drop both cover. A public WAN
address cannot be named when the ruleset renders, so a router that answers its
management on that address to LAN-side traffic is reachable from every container
and DMZ host, and only a restriction by source on the router refuses them
(docs/05-router.md §11).

`100.64.0.0/10` is a tailnet's range too, and the drop stays whole, since an
exception would let every container on the bridge reach whatever answers there,
not only the one that wanted it. So `validate.sh` refuses a literal address in
it for `ALERT_URL`, `LOG_REMOTE_URL`, `DOZZLE_REMOTE_HOSTS`,
`DOZZLE_REMOTE_AGENTS`, `PROXMOX_HOST`, every VM (invariant 15), the DMZ hosts,
`${STANDBY_LAN_IP}` and `${DNS_VIP}`, an IPv4-mapped IPv6 one included. Uptime
Kuma, Vector, Dozzle, Traefik and adguardhome-sync would otherwise meet it only
when it was first needed. It refuses a `${LAN_SUBNET}` that overlaps the range,
and notes a `*.ts.net` name, which it does not resolve. `HEARTBEAT_URL` is not
refused, since only `heartbeat.sh` sends to it, from the host, which the drop
does not cover.

A container on `gw_edge` still reaches every other LAN host, arriving as
`${PI_LAN_IP}`, and the Pi's own connection to the router, which `make smoke`
makes, is untouched. `validate.sh` walks `forward` with every TCP and UDP port
and ICMP from each bridge and `podman0` to both, so it fails the rule's absence,
its placement below the accepts and a rule narrowed to the ports someone thought
of.

**What a naive change would break.** Removing it leaves the router's web UI, and
whatever its next advisory fixes, to any container on the Pi.

### AdGuard, Unbound and CrowdSec reach no private address (2026-12-25)

`forward` drops what `gw-dns` and `gw-security` send out `${LAN_IF}` or
`${DMZ_IF}` to a private, shared or link-local address, above the bridges'
accept. It drops the same from AdGuard's two addresses on `gw-edge`. The one way
left is the sync's to the standby's 3443, which `standby_forward` grants first.

**Why.** Unbound reads answers from any server on the internet, AdGuard those
answers, every device's queries and the lists it fetches, and CrowdSec what
Traefik is sent. The bridges' accept would let one of them, taken over, open any
port on Proxmox, the VMs, the IoT and work networks and every DMZ host. It would
arrive as `${PI_LAN_IP}`, which Proxmox's own firewall admits to its web UI and
SSH, and each VM's but the Renovate VM's to every port. None of the three needs
a private address. Unbound asks public servers, AdGuard asks Unbound on their
own bridge and fetches public lists, and CrowdSec fetches its hub and the
community blocklist.

AdGuard is on `gw_edge` as well, where Traefik, Squid, Homepage and Uptime Kuma
find it. It leaves by `gw_dns`, the first by name, but a process may bind its
socket to the other interface with no capability, so its addresses are held to
the same there. The rest of `gw_edge` keeps its way to the LAN, since Traefik,
Homepage and Uptime Kuma ask the VMs and Proxmox. Traefik is on `gw_security` as
well, for the LAPI, and leaves by `gw_edge`.

`make validate` walks `forward` with every protocol from the two bridges, and
from AdGuard's addresses on `gw-edge`, to every private address by either
interface, and fails one that may get through. It fails a public address refused
on 443 or 53 too, and the sync refused the standby. The rendered ruleset ran in
network namespaces (docs/records.md, under The rendered firewall, walked in
namespaces).

**What a naive change would break.** An upstream, a list or a log target at home
set in AdGuard or CrowdSec is never reached. AdGuard at other addresses, or one
of the three on another network, leaves the drop behind, and `make validate`
fails the first of these. A default route for Traefik by `gw_security` costs it
every VM and DMZ host.

### The VMs are dropped from the Pi's sshd and wg-easy's API (2026-10-06)

`input` drops every VM `.env` names, `VM_HOSTS` in the templates, at TCP 22 and
51821, to every address of the Pi's, above the `trusted_admin` accepts.
`forward` drops them on the way to the DMZ, above the accept by which the LAN
administers it, and the standby with them, in `standby_forward`.

**Why.** Each VM sits inside `trusted_admin` while it is the whole LAN, and
inside `lan_nets` always, as the standby does, and runs what answers the
internet. None administers anything, and no DMZ host serves one. Each VM's
Proxmox firewall, which its own repository prints, already keeps it from the
Pi's two ports and the DMZ, since it grants the VM nothing at home but the Pi's
DNS, 443 and 3128. That firewall is loaded by hand on another host, though, and
a drop on the Pi holds the VM whether or not it was.

`make validate` walks `input` for each VM at each port to any address, with the
whole LAN in the set as the switch cleared would load it. It fails a VM address
that is not a dotted quad, since nft loads `192.168.0.022` as `192.168.0.18` and
resolves a name. `dmz-setup.sh`, which runs no validate, refuses anything but a
dotted quad. The check was planted with eight breakages, among them the drop
below the accepts, 51821 left out and a VM left out, and each failed it. It
walks `forward` for each VM and the standby at every port of the DMZ, and fails
the rest of the LAN refused there.

**What a naive change would break.** Removing the drop, or moving it below the
accepts, hands every VM sshd and wg-easy's login, which is root on this Pi's
host network, while `trusted_admin` is the LAN. A VM address that nft misreads
drops some other host, perhaps the administrator's, and leaves the VM in. SSH
from a VM to the Pi is refused by design: administer from the LAN or
`${ADMIN_SUBNET}`.

### `dmz-setup.sh` reverts the addressing as well as the ruleset (2026-10-03)

**Why.** Switching `${LAN_IF}` from DHCP to static is the likelier way to lose a
headless box, and enabling systemd-networkd can drop the link by itself. A
revert of nftables alone would leave that half one-way.

**What a naive change would break.** Narrowing the revert back to the ruleset
leaves the more dangerous half of the change one-way.

### `dmz-setup.sh` reverts on any failure or signal (2026-10-03)

**Why.** A revert reachable only from the prompt leaves a failing `nft -f`, or a
Ctrl-C, to exit under `set -e` with the addressing already switched and no
ruleset loaded, on a headless box. The revert itself ignores `INT`, `TERM`,
`HUP` and `PIPE` and attempts every step under `set +e`, because a second
Ctrl-C, a hang-up delivered twice or an echo into a dead terminal would
otherwise stop it half way.

**What a naive change would break.** Removing the `ERR INT TERM HUP` trap
restores a window in which the box is unreachable and nothing puts it back.
Resetting the signals in `revert` rather than ignoring them lets the next one
cut it short.

### The revert and the firewall's stop touch the gateway's two tables alone (2026-10-03)

`dmz-setup.sh`'s revert and `nftables.service`'s stop touch `table inet gateway`
and `table ip gateway_nat` alone, and the revert takes down what its units
brought up.

**Why.** A snapshot of `nft list ruleset` put back after `nft flush ruleset`
reloads without error, yet leaves iptables-nft calling the engine's `nat` table
incompatible, and brings the bouncer's ban set back as it was at the snapshot, a
ban made in the window gone and a lifted one back. So the two tables are listed,
checked with `nft -c` before anything changes and restored in one transaction,
and a failure leaves the candidate loaded rather than nothing. The candidate
itself is checked before the trap.

Debian's unit stops with `nft flush ruleset`, and its package runs
`try-restart nftables.service` on every upgrade. The first apt run that upgraded
nftables would take every kernel ban and netavark's table, every published port
with it, until `podman network reload --all` and the bouncer's restart. The
drop-in clears that stop and runs `/etc/nftables-gateway-stop.nft`, which
deletes the two tables.

networkd never deletes a netdev, nor an address or route it added, so a first
run's revert would leave the DMZ's VLAN up and addressed with no policy on it,
and a wrong `ROUTER_IP`'s static default route in place. The revert deletes the
VLAN link if it is new, and `${PI_LAN_IP}/24`, `${DMZ_PI_IP}/24` and a static
default via `${ROUTER_IP}` if each was absent before, and names any step that
failed rather than report success. This was observed against the script in
namespaces, with systemd stubbed. It has not run on trixie's nftables 1.1.3, nor
on the Pi.

**What a naive change would break.** Flushing the ruleset again brings both
breakages back. `validate.sh`'s tripwire (invariant 9) fails a flush spelt out
in a script or nftables file, and any line in the drop-in beside its two
`ExecStop=`. Taking down "every new address" instead removes `${DNS_VIP}`
whenever keepalived re-adds it in the window. Removing the drop-in makes the
next nftables upgrade a gateway outage that nothing reports before `make smoke`,
which fails on it.

### `dmz-setup.sh` proves the gateway before it offers `keep` (2026-10-03)

It also refuses a `ROUTER_IP` off `PI_LAN_IP`'s /24 before touching anything.

**Why.** SSH from the LAN needs no gateway, so the check the prompt asks of the
operator passes a wrong `ROUTER_IP`. The Pi answers and `keep` is typed, but the
Pi has lost everything past the LAN: its own lookups, and with them every image
pull, which fails as `lookup ghcr.io …` and reads like a bad image URL. So after
applying, the default route must go via `ROUTER_IP` and the router must answer
ARP there, or the change reverts. `ping` only provokes the ARP, so a router that
ignores echo requests still passes.

The /24 test comes first, because the revert is a risk of its own (The revert
and the firewall's stop touch the gateway's two tables alone). `validate.sh`
enforces the same /24 on the file. `setup.sh`'s preflight compares `LAN_SUBNET`
and `ROUTER_IP` with the host's own address and default route, because a file
that agrees with itself can still describe another network.

**What a naive change would break.** Removing the check hands the decision back
to someone looking at a terminal that still works. Replacing the ARP test with a
ping reply reverts on every router that drops echo requests. Dropping the
preflight comparison lets an `.env` copied from another network through every
check that reads only the file.

### `dmz-setup.sh` refuses a taken `PI_LAN_IP` and a terminal the switch would freeze (2026-12-11)

Before it changes anything, it refuses a `PI_LAN_IP` that another host answers
ARP for. It also refuses a run whose SSH login reached the Pi at another address
on `${LAN_IF}`, unless the run is inside tmux or screen.

**Why.** On the Pi's install under Podman, the step reverted twice for these
reasons (docs/records.md, The Pi's install under Podman). Another host held
192.168.0.2, so the fresh login the step asks for reached that host instead.
Then the switch removed 192.168.0.10, which NetworkManager held with no expiry
and the operator's terminal used, and the prompts froze with it. The switch
leaves `${LAN_IF}` holding `${PI_LAN_IP}` and keepalived's `${DNS_VIP}` alone.
The check of the gateway cannot see a second holder, since the router answers
either way. Under a multiplexer the run outlives the frozen terminal, and the
step says before `Proceed?` how to reach it again. sudo drops `SSH_CONNECTION`,
`TMUX` and `STY`, so the step reads them from its own ancestry, as root may.

**What a naive change would break.** Probing without flushing the neighbour
entry first counts a host that has since left. Reading `SSH_CONNECTION` from
the step's own environment finds nothing under sudo, so every run passes. A
warning in place of the refusal leaves a run nobody can answer.

### `trusted_admin` narrows only behind `TRUSTED_ADMIN_NARROW=1` (2026-10-03)

`trusted_admin` is the LAN, and no WireGuard peer. It narrows to
`${ADMIN_SUBNET}` only behind `TRUSTED_ADMIN_NARROW=1`, which is off by default.

**Why.** Every LAN device can open a login on sshd and on wg-easy's API at
51821, whose account is root on the host network namespace (wg-easy's admin
account has its TOTP on). Narrowed, they answer `${ADMIN_SUBNET}` and loopback,
besides `gw_edge`'s accept to `${PI_LAN_IP}`:51821. `vpn.${DOMAIN}`, Traefik's
route to the same login, is on `chain-recovery` for §4's recovery property.

The narrowing can lock the operator out where nothing here sees it. The session
that applies it is established and survives the reload, so the 120-second
auto-revert passes and the lockout appears at the next login (docs/gaps.md, item
10). So it lands off, and is turned on only once a second path is proved, a
console on the Pi, since no WireGuard peer reaches sshd whatever the set holds.

`.env` never holds the set's LAN half. `scripts/trusted-admin.sh` derives
`TRUSTED_ADMIN_LAN` from the switch for every script that renders `nftables`
(`dmz-setup.sh`, `lan-inventory.sh` and `validate.sh`), so none renders a set
`make validate` did not see. It is kept out of `lib.sh`, which is byte-identical
with the standby's. `render.sh` fails a rendering without the value rather than
blank the set, and `make validate` fails any other script that sets it.

`dmz-setup.sh` refuses any value but 1, 0 or empty. Since `make dmz` runs no
validate, it also refuses 1 with an `${ADMIN_SUBNET}` that is not a dotted quad,
with or without a prefix, strictly inside `${LAN_SUBNET}`: nft resolves a name
in the set, and loads a mistyped prefix or a leading zero as what it names,
`192.168.0.224/2` as `192.0.0.0/2`. It lists the candidate's set from a network
namespace of its own (`unshare`, which it requires). When that differs from the
loaded one, or cannot be listed, it warns before `Proceed?` and, within the same
120 seconds, asks for a fresh SSH login from `${LAN_SUBNET}`, or from
`${ADMIN_SUBNET}` with the switch on, reverting on anything but `y`.

`make validate` refuses the switch with an `${ADMIN_SUBNET}` apart from
`${LAN_SUBNET}` or holding all of it, holds the rendered set to exactly the one
range for the setting and walks `input`. `${ADMIN_SUBNET}` must reach 22 and
51821, and an accept that may match only part of them passes the rest on.
Narrowed, every other LAN address must stop. A peer must stop at either port,
and at every other port of the host's but `${WG_PORT}`. The standby needs no
member, since `standby_input` drops it either way, and neither do the VMs, which
`input` drops at both ports above the accepts. `make validate` judges those
drops and the standby's jump with the whole LAN in the set in both settings,
since §8's way back from a lockout clears the switch through `make dmz`, which
runs no validate.

**What a naive change would break.** Defaulting it on, or applying it outside
`dmz-setup.sh`, delivers the lockout the auto-revert cannot see. Deriving
`TRUSTED_ADMIN_LAN` a second time lets that script render a set `make validate`
never saw. Typing `keep` on the strength of the session that applied it proves
nothing about the next login. A second accept on 22 or 51821 for `@lan_nets`
undoes the narrowing while the set still reads right, which is why `validate.sh`
walks the chain rather than reading the set alone. Judged with the narrowed set,
a `jump standby_input` below the accepts passes, since the policy stops the
standby, and clearing the switch then hands it sshd and wg-easy's API.

### IPv6 is off end to end (2026-10-03)

No IPv6 ruleset is written but a drop of all IPv6 from `wg0` and the DMZ. The
router offers the LAN none, and the Pi routes none.

**Why.** Nothing here filters or resolves IPv6. AdGuard publishes 53 on IPv4
addresses, Unbound is `do-ip6: no` and the host bouncer's `ipv6` block is
disabled. `gateway.nft`'s `inet` table sees IPv6 only through rules written for
IPv4, among them the DMZ's `iifname "${DMZ_IF}" oifname "${LAN_IF}" accept` and
the peers' `iifname "wg0" oifname "${LAN_IF}" accept`, which name no family.
`input` and `forward` drop IPv6 from both ahead of every grant, since either can
bring it by hand where no rule here would judge it: a peer's allowed IPs widened
to an IPv6 range, or an address a DMZ host gives itself, once a tool or an
operator turns the Pi's forwarding on. Turning it on means all of that at once.

Keeping it off is a router setting that no file here renders (docs/05-router.md
§1). `12-lan.network` sets `IPv6AcceptRA=no`, without which networkd solicits
and acts on advertisements whatever the kernel's forwarding sysctl says, and
networkd sets the kernel's own `accept_ra` to 0 on every link it manages. So
from `dmz-setup.sh` on, the Pi takes no IPv6 address or route whatever the
router offers.

Its input chain drops the advertisements besides. It admits no ICMPv6, and
conntrack leaves router advertisements and neighbour discovery untracked, so
they meet the policy drop ahead of the socket networkd would read them from.
That holds only once the ruleset is loaded, and `dmz-setup.sh` hands networkd
the link before it loads the ruleset. What NetworkManager took from an
advertisement before then, networkd removes as it takes the link over, unless it
was advertised without expiry.

So the tripwire asks past both. `make smoke` sends one router solicitation
through a packet socket, which sees the answer before the input chain does
(`tools/router-adverts.py`), and fails on a router that offers a way out, a
public prefix or a DNS server. The solicitation names no sender, so the router
keeps nothing of it (RFC 4861 §6.2.6), and its answer is the advertisement every
device gets from it anyway. A counter on the dropped advertisements would read
clean, since every load of the ruleset restarts it at zero. `client-check.sh`
fails an IPv6 resolver from a client. `host-prep.sh` writes
`net.ipv6.conf.all.forwarding=0`, and `make smoke` fails any other value, on
which the kernel forwards. Nothing needs forwarding, since wg-easy runs with
`DISABLE_IPV6` and no network here has IPv6 for netavark to forward.

**What a naive change would break.** IPv6 on at the router, or an ISP prefix
reaching the LAN, gives every device a resolver AdGuard never sees and a path no
rule here was written for, while everything at home keeps working. Without the
drop, a Pi that forwards IPv6 passes a DMZ host's to the LAN through that
family-less accept, once `IPv6AcceptRA=no` is gone or an ICMPv6 accept gives it
a route or a neighbour there. `make validate` sends IPv6 from both segments
through both chains and fails any that may be admitted.

Enabling IPv6 is a project of its own: IPv6 rules in `gateway.nft` and the drop
of IPv6 from `wg0` and the DMZ out of it, ICMPv6 in its input chain,
`IPv6AcceptRA=no` out of `12-lan.network`, the bouncer's `ipv6` block,
`geo_input`'s drop of WireGuard over IPv6 while `GEO_ALLOW` is set and AdGuard
and Unbound on IPv6. This section would be rewritten with them.

### Every service drops every capability and adds back what its start needs (2026-12-19)

Every service drops `ALL` and adds back only what a run of its start, with
every other capability gone, showed it needs:

| Service | Adds back | For |
|---|---|---|
| Traefik | `NET_BIND_SERVICE` | binding 80 and 443 as root |
| AdGuard Home | `NET_BIND_SERVICE` | binding 53 as root |
| Unbound | `NET_BIND_SERVICE`, `SETGID`, `SETUID` | binding 53 as root, then becoming its own user |
| Authentik's Postgres | `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETGID`, `SETUID` | its entrypoint, which gives the cluster to `postgres` and becomes it |
| `config-render` | `DAC_OVERRIDE` | writing into `config/rendered`, which the operator's checkout owns |
| wg-easy | `NET_ADMIN` | `wg0`'s link, addresses and routes, in the host's namespace |

The rest add none.

Every service also has a read-only root, with a tmpfs where it writes, but
AdGuard Home, Unbound, CrowdSec, Squid, wg-easy and Authentik's server, worker
and Postgres, which have not been run on one.

**Why.** A root process with the engine's set reads and writes any file in its
mounts whatever its mode, takes any file's ownership and becomes any user.
AdGuard Home, CrowdSec and Vector run as root for good, so a compromise of any
of them held all of that. With every capability dropped, root in each keeps
only what its own files' modes give it. `NET_RAW` lets a container craft
packets on every network it shares: a compromised Authentik, CrowdSec or Vector
could spoof ARP on `gw_edge`, `gw_security` or `gw_socket` and sit between
Traefik and what it reaches. Podman's default set leaves it out, and dropping
`ALL` keeps it out whatever a host's settings grant.

Each set is the image's to say, so each was found by a run of its pinned image
(docs/records.md, under capabilities). Postgres without `CHOWN` cannot make a
cluster, and without `SETGID` or `SETUID` cannot become `postgres`. Without
`DAC_OVERRIDE` its entrypoint cannot read the cluster at a restart and stops,
and `start.sh` cannot see another major's `PG_VERSION`, so its guard against an
empty cluster would pass unseen. Without `FOWNER` every start logs the
entrypoint's `chmod` failing. Authentik runs as uid 1000 and Squid as 584792,
users that hold no capability, so dropping them all empties only a bounding set
that `no-new-privileges` already kept unusable.

Every set here is part of the engine's default set. `DAC_READ_SEARCH` would read
the cluster too, but the default leaves it out: with it, `open_by_handle_at`
opens any file on a filesystem that one of the container's mounts comes from,
outside that mount. That was 2014's Shocker escape, from a Docker whose default
set held it.

Traefik, Vector and `config-render` run as root, which owns every file of their
images, so on a writable root whatever got into one could replace its program,
its plugin or its script where it lay. Each writes only to its volumes, but for
`config-render`'s script, which works in `/tmp` (docs/records.md, under
Capabilities at each root start).

Nothing on the gateway opens a raw socket: wg-easy's hooks run no iptables
(wg-easy drops every capability but `NET_ADMIN`), Squid's pinger is off
(`pinger_enable off`), AdGuard serves no DHCP and no health check pings.

`validate.sh` holds each service to its row, in its table `HELD`. It fails a
service that does not drop `ALL`, that adds a capability its row does not name
or that lacks one its row names, and any service without `no-new-privileges` or
that is privileged. It fails a writable root on any service but the eight. The
standby's holds its two services the same, at the gateway's sets.

The Postgres servers that `pg-upgrade.sh` and the restore drill start beside
the stack hold the same set. `pg_caps` in `scripts/pg-lib.sh` reads it from
the service's `cap_add`, as `pg_image` reads its image, so neither copy can
hold more than the other.

**What a naive change would break.** Re-adding a capability to quiet an error
widens a container for good. A new release that needs one more fails at the step
that needs it, with "Operation not permitted" or "Permission denied" in its log,
which names it. Find it with a run of the new image with every other capability
dropped, and add that alone, to the stack and to `HELD`. `config-render` without
its tmpfs at `/tmp` renders nothing, so nothing that waits for it starts.
Swapping `DAC_OVERRIDE` for `DAC_READ_SEARCH`, which reads as the narrower,
hands a container that way out.

### Every service has a PID limit of 2048 (2026-11-16)

The limit counts processes and threads together, and `validate.sh` fails a
service without a limit from 1 to 2048.

**Why.** Podman's 2048 is a setting a host may change (`pids_limit`,
containers.conf(5)), so without the stacks' own, a fork bomb or a thread leak in
one container could take every process the Pi can start, sshd's, systemd's and
DNS's with them. Measured on a test host with 4 vCPUs, as the Pi has,
Authentik's worker held 20 at rest and 26 while it migrated an empty database,
its Postgres 20 and its server 18, Traefik and CrowdSec 9, AdGuard Home 8,
Vector 6 and Unbound 2. The most at rest in the estate was Dispatcharr's 65, and
the most seen at all FlareSolverr's 128 while it loaded a page, so 2048 is
sixteen times that. `gateway-health.timer` names any container past
`HEALTH_PIDS_PCT`, 75 per cent, of its limit, so one held there is reported, not
only contained.

Memory limits stay unset but the standby's AdGuard's. No service's peak is
measured on the Pi, and a limit under it is an OOM kill of DNS, Authentik or
Postgres, where the kernel's own OOM killer already takes the largest process
(docs/gaps.md, item 44).

**What a naive change would break.** Removing a limit hands one container the
Pi's whole process table again. Lowering one under a service's peak fails its
forks and threads: Postgres refuses connections, and a Go or Python process
aborts. Raise one only with its peak measured on the Pi, recorded here.

## DNS: AdGuard and Unbound

### DHCP advertises one resolver (2026-10-03)

DHCP advertises `${DNS_VIP}` with failover on, and `${PI_LAN_IP}` with it off.

**Why.** Clients choose freely between advertised resolvers, so a public
secondary sends roughly half of internal lookups past AdGuard's split-horizon
rewrite. With failover on, the one address floats, held by whichever of this Pi
and the standby is healthy (the floating address, below), so the rule keeps its
meaning and gains a failover. With it off (the optional failover, below), the
one address is `${PI_LAN_IP}` and has no failover, by choice.

**What a naive change would break.** Adding `1.1.1.1` as a "backup" makes
internal names resolve to public addresses intermittently, per device, with no
pattern. Advertising `${PI_LAN_IP}` with failover on still works, and silently
removes the failover. Advertising `${STANDBY_LAN_IP}` beside `${DNS_VIP}` runs
part of every device's lookups through the standby's lean lists all the time.
`client-check.sh` fails all three.

### AdGuard's upstream is Unbound by fixed address (2026-10-03)

AdGuard's upstream is `172.28.1.53:53` on both hosts.

**Why.** AdGuard resolves an upstream hostname through `bootstrap_dns`, which,
left empty, is a public resolver's, and never through a network's name service,
which none has. dnsproxy falls back to the system resolver only when it is given
no bootstrap at all, and AdGuard always gives it one. So `unbound:53` would send
the container's service name to a public resolver. Both hosts pin Unbound at the
same address on the same subnet (`gw_dns`, `sb_dns`), so the upstream the sync
mirrors is right on both, with no bootstrap involved. keepalived's Unbound probe
asks the same address.

**What a naive change would break.** `unbound:53` breaks every public lookup on
the Pi, and the sync carries it to the standby within 15 minutes.

### AdGuard answers 1000 queries a second from each device (2026-12-25)

`adguard-setup.sh` holds `ratelimit` at 1000 and `ratelimit_subnet_len_ipv4`
at 32. The standby's seeds both, the sync mirrors them and `make smoke` fails
anything else on either host.

**Why.** AdGuard drops a UDP query over the limit with no answer, before its
query log sees it, so nothing records the loss (`internal/dnsforward/config.go`
at v1.0.3 and `ratelimit/ratelimit.go` in the dnsproxy it builds on). Its
default of 20 a second suits a public resolver, which cannot tell a household
from a stranger. One browser's page load passes it: 30 names asked as A and
AAAA in half a second had 40 of 60 queries dropped (docs/records.md, AdGuard's
rate limit). The client waits and asks again, and one with a second resolver
turns to it and keeps it, which is how a public "backup" in the router can seem
to fix a browser. A VM is also one address for every container on it. At 1000,
900 queries in one second were all answered.

**Why not 0, which turns the limit off.** The DMZ resolves through the same
AdGuard, and the limit acts before filtering. At 1000, 5100 queries sent at
once from one address had 1000 answered, so one flooding host cannot take
Unbound from the LAN. Only UDP is limited, so the cap bounds a flood and is no
security boundary.

**What a naive change would break.** AdGuard's default makes lookups fail now
and then on every busy device, with a clean query log, and sends devices with a
second resolver past the split horizon. `ratelimit_subnet_len_ipv4` back at 24
makes the whole LAN share one budget of 1000.

### Unbound is `klutchell/unbound` (2026-10-03)

Unbound is `klutchell/unbound`, not `mvance/unbound`.

**Why.** `mvance/unbound` published `linux/amd64` alone and its `-rpi` sibling
only `arm/v7`. It has not been committed to since 2024. It could never have run
natively on the Pi, while `make check-tags` reported it current, since a
repository that stops publishing never looks behind. klutchell publishes amd64,
arm/v6, arm/v7 and arm64 for every NLnet Labs release, checks the tarball's
SHA-256 and ships `FROM scratch`.

1.26.2 is the floor while `unbound.conf` sets `unwanted-reply-threshold` to
10000000, here and on the standby: CVE-2026-109125 is cache poisoning through a
side channel that a threshold other than zero opens. It also fixes
CVE-2026-96405, chains of compression pointers in a crafted answer burning CPU,
which any recursive resolver takes in.

The image's entrypoint is bare `unbound` with no `-d`, hence `do-daemonize: no`.
The daemon binds 53 and drops to its own user, 101:102, with no effective
capability. The trust anchor is baked into `/var/unbound`, which that user owns,
and `chroot: ""` is the image's own setting. The health check puts options
before operands, because this `drill` is built on musl and ignores a trailing
`-p`. It exits 0 on SERVFAIL, since healthy means answering and `make smoke`
proves recursion, and 1 with nothing listening. Inherited from the image and
deliberately kept: `serve-expired-client-timeout` 1800 (RFC 8767), `so-sndbuf` 4
MiB, `val-clean-additional: no` and a `module-config` without `subnetcache`.

**What a naive change would break.** Removing `do-daemonize: no` makes Unbound
fork and exit 0 with an empty log, and `restart: unless-stopped` loops it
silently. Mounting a volume or tmpfs at `/var/unbound` either starts empty or
masks the fresher anchor each image bump carries, and an anchor directory UID
101 cannot write is fatal at the first RFC 5011 update. Adding `NET_ADMIN` to
silence the socket-buffer warnings hands the resolver the network stack.
Re-adding `root-hints:` points at a file the compiled-in hints make unnecessary.
Returning to mvance restores an image that cannot run on arm64.

### Unbound tries a silent server again, and asks without 0x20 (2026-12-23)

`unbound.conf`, here and in the standby's copy, sets `infra-keep-probing: yes`,
`use-caps-for-id: no` and `harden-referral-path: no`.

**Why.** While the WAN is down every nameserver goes silent, and Unbound's
infrastructure cache doubles each one's timeout until it is marked down. A
server marked down is not asked again until its entry expires,
`infra-host-ttl`, 900 s, after it was made, unless `infra-keep-probing` lets a
probe through once its backoff has passed (`services/cache/infra.c` at
1.26.3). Without it, names not yet cached fail for up to a quarter of an hour
after the WAN returns, and the router reboots every week. Behind a stand-in
root that stopped answering for 431 s, Unbound with the setting answered new
names the moment it answered again, and without it 446 s later
(docs/records.md, Unbound's recursion).

Unbound's manual calls `use-caps-for-id` an experimental draft, off by
default. It randomises the case of each question and wants that case echoed.
An authority that answers in lower case, as some load balancers do, sends
Unbound to its fallback, which asks every server, and two answers that differ
fail the name with SERVFAIL. Behind a stand-in that lower-cased its answers
and picked one of four addresses, ten names of ten failed with it on and
resolved with it off. Source ports and query IDs stay random, and DNSSEC
validates what a signed zone answers.

It calls `harden-referral-path` experimental as well, off by default for the
load it puts on others' servers. It looks up each nameserver met on the way, and
its address, by itself. Behind a stand-in root and its zones, half the sites
signed, twenty new names behind a CDN cost 425 questions upstream with it on and
179 with it off, and ten names with four nameservers each 350 and 88. It
stopped nothing: with the referral for a zone forged, or for its TLD, a signed
name failed to validate either way, and an unsigned one gave the forged address
either way.

**What it costs.** A server that is truly down is probed again each time its
backoff passes, two minutes at most, rather than left alone for fifteen. An
unsigned zone's answers lose the few bits of guard against forgery that the
case of their letters added.

**What a naive change would break.** Turning `use-caps-for-id` back on fails
names whose authority does not echo case and varies its answers, now and then
and per name, and `caps-exempt` lists only the ones already known. Turning
`harden-referral-path` on asks two to four times as much for each new name, most
of all after the weekly reboot has emptied the cache. Removing
`infra-keep-probing` brings back a quarter of an hour of SERVFAIL for new
names after each outage, which the cache hides by answering the names already
asked (Recursion is proved by a name no cache holds, below). The standby's
`gateway.conf` must stay a copy of this file, which `make validate` compares.

### Recursion is proved by a name no cache holds (2026-12-23)

`gateway-recursion.timer` runs `scripts/recursion.sh` every five minutes, and
`make smoke` runs it too. It asks Unbound at `172.28.1.53` for a random label
under `${DOMAIN}` and passes on NOERROR or NXDOMAIN. Each success reports to
Uptime Kuma's push monitor *DNS, recursion of a name no cache holds*, in the
gateway group, which is down once 1200 s pass silent. The monitor that asks
`example.com` through AdGuard is named *DNS, a public name through AdGuard*.

**Why.** Unbound keeps an answer `cache-min-ttl`, 300 s, at least, and with
`serve-expired` hands it out for `serve-expired-ttl`, 3600 s, more. So
`example.com` resolves for up to an hour after recursion stops, as does every
name the household asked in that hour, while each new one fails. Behind a
stand-in root that stopped answering, a name asked before the outage answered
throughout it from the cache, served expired with a TTL of 30 once its 300 s
had run, and 33 names of 33 asked during it failed. A random label is in no
cache, so only recursion can answer it. Under `${DOMAIN}` it goes only to the
root, the registry and the domain's own nameservers, and qname-minimisation
shows the first two no more than the zone. Unbound is asked directly, since
AdGuard answers `*.${DOMAIN}` with its rewrite.

The unit has no `OnFailure=`, since a WAN outage fails it by design. The push
monitor's group is held through the router's and the Pi's weekly reboots, so a
reboot pages nobody, while recursion down for twenty minutes does.

**What a naive change would break.** A fixed name, public or under
`${DOMAIN}`, is cached after the first run and proves nothing for the next
hour. Asking through AdGuard meets its rewrite. A probe in keepalived's
`dns-health.sh` would move `${DNS_VIP}` at every WAN outage, which both nodes
share. The shared unit sandbox refuses the `podman exec` that reports to Uptime
Kuma, so the unit runs without it, as `gateway-health.service` does.

### The containers resolve through `1.1.1.1`, then `9.9.9.9` (2026-11-27)

The gateway's containers resolve through `1.1.1.1`, then `9.9.9.9`, with
`timeout:5 attempts:2`, from the estate's Podman settings, `dns_servers` and
`dns_options`, never through the Pi's own list.

**Why.** Unset, a container inherits the host's servers (`${PI_LAN_IP}`,
`${STANDBY_LAN_IP}` and `1.1.1.1`) and its `options` line,
`timeout:1 attempts:1` included. On a fresh install AdGuard runs no DNS server
until its wizard is done, and the standby may not exist yet. Every lookup would
first wait on two addresses that do not answer, and every client in a container
would give up after one second. CrowdSec's first start is where it shows:
`cscli hub update` asks `version.crowdsec.net`, the entrypoint exits under
`set -e`, the LAPI never listens and `bouncer-setup.sh` refuses.

Under Podman no network has a name service, so each container's `resolv.conf`
names these two itself, and a lookup leaves the container's own namespace by
masquerade like other egress. `timeout:5` gives a silent first resolver time to
fail over to the second. No container needs the `*.${DOMAIN}` rewrite, and
Squid, the one consumer meant to use AdGuard, pins it with `dns_nameservers`. So
CrowdSec's hub waits on neither AdGuard, its wizard nor the standby.

**What a naive change would break.** Removing the keys brings the failure back
on every install without a standby, and ties every container to AdGuard's health
at each restart. Pointing them at `127.0.0.1` to reach "our own Unbound" reaches
the container's own loopback and answers SERVFAIL. Dropping the options leaves
the second resolver unused.

The cost is accepted: Cloudflare and Quad9 see the containers' infrastructure
lookups (the hub, ACME and the plugin registry), as the host's last-resort line
already allowed, and `LOG_REMOTE_URL` must be a public name or an address. They
do not see the household's addresses. AdGuard sends a reverse lookup of a
private address to its container's resolvers, one for each device it meets, so
`adguard-setup.sh` holds `use_private_ptr_resolvers` off, and AdGuard answers
NXDOMAIN itself, as they did. A container keeps the resolver settings it was
created with, so a change needs each restarted, which `make up` does for every
one that started before the settings last changed.

### AdGuard is configured through its API (2026-10-03)

AdGuard is configured through its API, never by seeding `AdGuardHome.yaml`, and
both hosts' wizards are completed from the host.

**Why.** AdGuard owns that file and rewrites it, so seeding it means fighting
for ownership and pinning a schema version that moves. The wizard is one
unauthenticated `POST /control/install/configure`, which exists only until the
first account is made, so whoever posts first owns the resolver
(docs/07-standby.md §7).

`scripts/adguard-setup.sh` completes it from the host, at AdGuard's own address
on `gw_dns`, with `ADGUARD_USER` and the `ADGUARD_PASSWORD` that setup's env
step generates. Traefik's `adguard-install-refused` router answers
`/control/install` on `dns.${DOMAIN}` with 418 to everyone, so the window is
shut at the edge rather than by timing. AdGuard refuses those routes itself once
the wizard is done. The script then holds what the gateway depends on: the
upstream, Unbound, the rate limit, the cache and the `*.${DOMAIN}` rewrite, with
filtering and rewrites on. `--check` compares them, as `make smoke` does daily.

**What a naive change would break.** Writing the YAML directly works until
AdGuard migrates the schema, then silently reverts or refuses to start. A wizard
left to a browser leaves a window in which whoever reaches it first owns the
resolver, and a step every reinstall repeats.

### Scripts on the Pi call AdGuard at its `gw_dns` address (2026-10-03)

Scripts on the Pi call AdGuard's API at `http://<gw_dns address>:3000`, never
through Traefik. `ADGUARD_URL` overrides it for a run from another machine.

**Why.** Through Traefik a script would need Traefik, its certificate and the
rewrite AdGuard serves for that name, and the credentials would leave the local
bridge. `adguard-filters.sh`, `lan-inventory.sh`, `smoke.sh` and
`failover-setup.sh` all ask `gw_dns`, so the credentials cross only the local
bridge.

AdGuard answers a login four ways, and the scripts name each: 302 before its
wizard, 403 for a wrong name or password, 200 for the right ones and 429 once an
address has failed five times, for `block_auth_min` (15 minutes by default).

A script that asks more than a question or two signs in once, sends the session's
cookie with each question and signs out, over one connection
(`scripts/adguard.py`). AdGuard checks a password sent with a request against
its bcrypt hash each time, and keeps a session nobody ends for 30 days.

**What a naive change would break.** Going back to the public name ties every
run on the Pi to Traefik and its certificate, and `make validate` fails a script
that does. Widening `lan-only` to a bridge's address to make it work hands every
route on it, Jellyfin's included, to every process on the Pi and every container
in the host's network, wg-easy among them.

### AdGuard's work volume is 0700 and mounted `nocopy` (2026-10-03)

AdGuard's work volume is 0700 and mounted `nocopy`, and its wizard suggests port
3000.

**Why.** AdGuard checks its work directory at every start and warns unless it is
0700, but tightens it only while migrating a configuration file whose mode is
not 0600. It writes its own file at 0600, so a fresh install would warn at every
start, indefinitely. The image makes `/opt/adguardhome/work` 0755 and owned by
`nobody`, and the engine copies an image directory's mode and ownership onto an
empty named volume at its first mount, over whatever the host set. `nocopy`
stops the copy, so `host-prep.sh`'s `chmod 0700` survives the first start, and
`restore.sh` sets it again because tar restores the volume root's mode from the
archive. AdGuard runs as root in the container, so the directory owned by root
is still writable.

The wizard suggests admin port 80 unless `ADGUARD_HOME_DEFAULT_WEB_PORT` is set,
and the image leaves it unset. Nothing here listens on 80.

**What a naive change would break.** Dropping `nocopy` brings the warning back
on every fresh volume, and `make validate` fails it. Unsetting the variable puts
80 back in the wizard. Accepted, that leaves `dns.${DOMAIN}` answering 502 and
the container unhealthy, with `make smoke`, the sync and `failover-setup.sh`
finding nothing on 3000. `make validate` fails a suggestion that differs from
the port Traefik routes to. A wizard already finished on 80 is repaired in
`AdGuardHome.yaml` (§8).

### No browser filter lists in AdGuard's default set (2026-10-03)

**Why.** uBlock's lists are browser lists. AdGuard Home applies only their
network rules and ignores the cosmetic ones, so they cost memory and download
time at every refresh for little the DNS lists do not already block.
`client-check.sh`'s probe names rely on HaGeZi Multi and the AdGuard DNS filter.
uBlock Origin's Badware risks is in the set as AdGuard's registry builds it,
`filter_50`, which holds the rules AdGuard applies and no other (One more
blocklist, of eleven measured).

**What a naive change would break.** Adding them for "more blocking" buys mostly
rules AdGuard skips. An AdGuard that took them keeps them until they are deleted
in its UI, because the script only adds.

### The blocklist file is a default set, and the standby a replica (2026-10-03)

The blocklist file is the default set, not an enforced one, and the standby is a
replica for everything the Pi mirrors.

**Why.** The script adds what is missing and never removes or enables anything,
so a list the operator disabled in the UI stays disabled. A list deleted there
is missing by URL, and comes back the next time the script runs, by hand or in
`setup.sh`'s filters step, so disable a list rather than delete it. The AdGuard
DNS filter counts as present at either of its addresses, AdGuard's own
`filter_1` and the list's source address, so a `filter_1` deleted beside a copy
held at the source address is not added back. That copy is the one list the
script disables, and only while `filter_1` is enabled too. An enforcing sync
would silently undo a deliberate change on the next run. The topics' lists in
`topics.tsv` are the exception, and follow `ADGUARD_BLOCK` (The household's
blocked topics follow `.env`).

The standby sync is an enforcing sync, deliberately and in one direction. For
the settings docs/07-standby.md §5 lists, the Pi's rewrites, rules, allowlists,
clients and DNS settings replace the standby's within 15 minutes, and a rewrite
or allowlist that exists only on the standby is deleted. The divergence guard
keeps that from becoming a recurring mystery for what it compares: rewrites and
their switch, custom rules, allowlists, the filtering switch and interval,
client names and IDs, blocked-service IDs, access lists and thirteen DNS
settings. A change to one of those made on the standby since the last push makes
the push refuse and alert, naming the difference, until the change is made on
the Pi or discarded with `make standby-sync FORCE=1`.

Any other mirrored setting changed there, a client's other fields, the
blocked-services schedule, the remaining DNS settings, parental control, safe
browsing or safe search, is overwritten silently (docs/07-standby.md §5).
Blocklists are not mirrored, but the guard records the standby's at each push
and refuses while they differ, until `FORCE=1` records the new set. The
standby's own `filters.tsv` is additive too, though its script re-adds a list
removed only in the UI, so a removal there is also a comment in that file.

**What a naive change would break.** Making the file authoritative turns "I
turned that list off because it broke a site" into a recurring mystery. Editing
a compared setting on the standby works until the Pi's next push, which then
refuses every 15 minutes until someone decides. Removing the guard makes the
edit vanish silently instead, which is already the fate of every setting it does
not compare. Naming the AdGuard DNS filter by its source address again, or
`filter_1` by another spelling of its own, loads it a second time beside
`filter_1`, and `make validate` refuses both.

### Nine more blocklists (2026-12-01)

Phishing Army, ShadowWhisperer's Malware, Dandelion Sprout's Anti-Malware,
URLHaus, the Stalkerware Indicators, NoCoin and DurableNapkin's scam list from
AdGuard's own registry, and HaGeZi's Pop-Up Ads and Badware Hoster.

**Why.** Each was measured against the union of the nine lists before it,
1,356,184 domains, and each blocks domains those did not, from Phishing Army's
70,650 to the scam list's 72 (`filters.tsv`). Each is maintained and published
in AdGuard's registry or by HaGeZi, whose lists the file already trusted, and
blocks harm, not taste: malware, phishing, scams, stalkerware, cryptominers and
pop-ups. Together they cost the Pi 266,402 rules and about 78 MiB of AdGuard's
memory.

**What a naive change would break.** HaGeZi's Multi PRO in Multi NORMAL's place
adds 34,094 domains, a stricter tier that breaks more sites. Lists that block
whole services, dynamic DNS, URL shorteners or abused top-level domains block
what a household may use. DNS rebinding protection can catch the household's own
names, as HaGeZi warns.

### One more blocklist, of eleven measured (2026-12-09)

uBlock Origin's Badware risks, in the DNS form AdGuard's registry builds of it,
`filter_50`.

**Why.** Eleven candidates were measured on 2026-12-09 against the union of the
eighteen lists then in `filters.tsv`, 1,413,463 names. Badware risks blocks 461
names that union lets through, of sites that push harmful downloads or scams, in
3,571 rules. It is uBlock Origin's own list, kept in AdGuard's registry as the
rules AdGuard Home applies, so it is no browser list.

**What a naive change would break.** Each of the other ten costs more than it
gives.

- The Big List of Hacked Malware Web Sites, `filter_9`, 12,572 new names, has
  not changed since 2021, so it refuses sites long since cleaned.
- The Curben phishing list, `filter_30`, adds no name.
- ShadowWhisperer's Tracking adds 57,463 names and is strict enough to break
  sites.
- The Smart-TV blocklist, `filter_7`, refuses Samsung's sign-in and update
  hosts, `www.samsungotn.net` among them, to every device. The television's
  own rules refuse what it sends instead (The television's refusals are its
  own).
- The native tracker lists of Apple, Microsoft, Xiaomi and Amazon, 68, 316, 219
  and 105 new names, can each break its maker's services on the household's
  devices.
- Dandelion Sprout's push notification list, `filter_39`, 240 new names, and
  AdGuard's pop-up hosts list, `filter_59`, 34, block annoyances, not harm.

### The household's blocked topics follow `.env` (2026-12-09)

`ADGUARD_BLOCK` names what AdGuard blocks for the whole household beyond its
blocklists, comma-separated. `.env.example` ships the topics `tiktok`,
`dating`, `gambling`, `delivery` and `ps5_updates`, and 52 services the
household does not use (The services the household does not use are refused
by default). A word that is a topic of
`config/static/adguard/topics.tsv`, `tiktok`, `dating`, `gambling` or `adult`,
blocks that topic's services in AdGuard's own catalogue and adds the topic's
list for the names the catalogue misses. `delivery` and `ps5_updates` refuse
the names of their own files instead (Food delivery and PlayStation 5 updates
are topics of names). Any other word is a service or a group of that catalogue,
as its Blocked services page lists them, such as `roblox` or `ai`.

`adguard-filters.sh` applies it at the filters step of setup and of every
reload. The household's blocked services become exactly what it gives, and the
page's schedule is kept. A topic's list is added and enabled while the topic is
named, and disabled, never deleted, once it is not. The script proves the result
with `check_host`: each blocked service's own address refused, and Facebook's,
Reddit's, X's and Steam's resolving unless the value names them. Steam's is
there because the Steam Machine and every stream to the Quest run on it (Steam
Link streams within the LAN). `make smoke` holds AdGuard to it daily. The latest
run is in docs/records.md, under The household's blocked topics.

**Why.** The catalogue is AdGuard's own maintained record of each service's
addresses, and what it blocks shows on the page the operator looks at. It is
narrow, though: four dating apps and five gambling operators. Each topic's list
covers the rest, measured on 2026-12-09 against the default set:
ShadowWhisperer's Dating List 1,425 names that set lets through, HaGeZi's
Gambling medium 110,443 and its NSFW 102,577, and HaGeZi's TikTok Extended
Tracker 372 that the catalogue's TikTok rules miss, TikTok's US and EU hosts
among them. None of the four blocks a name of Facebook, Instagram, Reddit, X or
YouTube, but one typo of Facebook's address in the NSFW list. The default's
three lists add about 118,000 rules, some 24 MiB of AdGuard's memory. Gambling's
full tier would add 699,519, about 140 MiB.

AdGuard asks its lists before its blocked services and stops at the first that
decides (`internal/filtering/filtering.go`), so a name both hold is the list's,
and an exception rule stops a service too. The page's schedule pauses the
services alone: `tiktok.com` resolves while it does, and the lists' names stay
refused. The check notes a name the schedule lets through, judged as AdGuard
judges the schedule, and fails one an exception lets through at any time.
AdGuard refuses a request that names one unknown service whole, with 422
(`internal/filtering/blocked.go`), so every word is resolved against the
catalogue before anything changes, and a mistyped word changes nothing.

The services follow `.env` exactly, unlike `filters.tsv`, because one line is
the household's whole choice, and a choice kept on the page alone is lost at a
rebuild. The standby sync carries the services, which its guard compares, and
not the lists, so the standby blocks the topics of lists by their services alone
while it holds `${DNS_VIP}`. The work network's client has blocked services off,
and its exception lifts the lists, so no topic reaches a work device.

**What a naive change would break.** A service ticked on the page is unticked at
the next reload, so a lasting change goes in `ADGUARD_BLOCK`. A topic's list
named in `filters.tsv` too would follow no `.env` value, and the script refuses
it. Gambling's full tier in the medium's place costs the Pi 140 MiB. Applying
the words before resolving them would turn one typo into a refusal of the whole
request, after the lists had already moved.

### Food delivery and PlayStation 5 updates are topics of names (2026-12-14)

`ADGUARD_BLOCK`'s `delivery` refuses the household the food delivery services,
and `ps5_updates` the PlayStation 5's system software updates. Both are in
`.env.example`'s default. Each is a topic whose source in `topics.tsv` is a file
of names beside it, `delivery.txt` and `ps5_updates.txt`, not a list's address.
`adguard-filters.sh` writes the names of every such topic the value names into
one block of Custom filtering rules, from `! BEGIN selfhost-gateway topics` to
its END mark, as plain `||name^` rules. The block is written whole at each run
and removed once the value names no such topic, and every names file is read
either way, so a malformed one fails `make validate` before it is named. The
script proves the block with `check_host`: each name refused the household and,
with `WORK_SUBNET` set, the first answered for the work network. `make smoke`
holds AdGuard to it daily. The latest run is in docs/records.md, under The
topics of names files.

**Why.** AdGuard v1.0.3's catalogue of 296 services holds no delivery service,
and its `playstation` service refuses the whole of PSN, sign-in and the store
among it. No maintained list of delivery services was found on 2026-12-14, and
HaGeZi's native lists name no Sony host. A names file is the repository's own
list, reviewed with the rest of it. Custom filtering rules reach the standby
whole with the sync, so the standby refuses these names too while it holds
`${DNS_VIP}`, as it refuses no topic's list. A plain rule is outranked by an
exception, so the work network's exception keeps its devices out of the block,
and one line of the operator's own lets a single name back. None of the
household's lists held an exception for any of these names that day.

The PlayStation 5 asks a host for its region under
`ps5.update.playstation.net`, and every region tried resolved, so the block
refuses the name above them all rather than a list of regions.

**What a naive change would break.**

- `uber.com` in `delivery.txt` would refuse Uber's rides too. Without it, the
  Uber Eats app may still reach the servers it shares with them.
- An `$important` rule would outrank the work network's exception, and refuse
  its devices the household's choices.
- A list of the update hosts by region misses each region it leaves out.
- With `ps5_updates` named, PSN's online features wait for the latest system
  software once Sony releases it: take `ps5_updates` out of `ADGUARD_BLOCK`,
  reload, update the console, then put it back. Game patches come from the game
  download network, which stays open, and a game disc may carry a system update,
  which no DNS rule stops.
- An `.env` that sets `ADGUARD_BLOCK` keeps its own value, so the two topics
  reach that house only once its line names them.

### The services the household does not use are refused by default (2026-12-25)

`.env.example`'s `ADGUARD_BLOCK` names 52 services of AdGuard's catalogue
beside its five topics, each by its ID: social networks and messengers from
4chan to Zhihu, streaming services from Bilibili to Voot, shops from Lazada to
Temu, the AI assistants Dola, Grok, Manus, Meta AI, Perplexity and QuestionAI,
and Flickr, Mail.ru and Valorant. The household uses none of them. Each ID is
the one AdGuard v1.0.3's catalogue gives, and the line itself is the list. The
latest run is in docs/records.md, under The services the household does not
use.

**Why.** A service blocked by its catalogue entry shows on AdGuard's Blocked
services page, follows AdGuard's own record of its addresses and is proved by
the probes the topics' services have. No host or device of the estate relies
on one. SearXNG's engines for Bilibili, Flickr, iQIYI and Odysee are off by
default. Meta AI's one rule is `ai.meta.com`, so the Quest still reaches Meta.
QQ's rule spares WeChat's hosts. Valorant's rules name its own hosts on Riot's
network, so Riot's other games stay open.

**What a naive change would break.**

- An ID a later release of AdGuard drops makes `make reload` change nothing
  until it leaves the line, as any unknown word does. Check each against the
  new catalogue before AdGuard's pin moves.
- Samsung TV Plus is among them, so the television's channels of that name
  stop.
- A member who turns on one of those SearXNG engines in Preferences meets an
  error from it.
- An `.env` that sets `ADGUARD_BLOCK` keeps its own value, so the services
  reach that house only once its line names them.

### The game consoles' trackers are a default list (2026-12-14)

Dandelion Sprout's Game Console Adblock List, `filter_6`, is the twentieth list
of `filters.tsv`, applied to the whole household whatever `.env` says.

**Why.** It refuses the PlayStation 5's two telemetry hosts, the Nintendo
Switch's telemetry and error reports, and the advertising and telemetry hosts of
the Xbox and the PlayStation 3. Measured on 2026-12-14 against the union of the
nineteen lists then in the file, 1,437,633 names, it is 18 rules, 16 of them
names that union lets through, and none of its exceptions touches them. It is
the one list for consoles in AdGuard's registry, and no other maintained list
for the PlayStation 5 was found.

**What a naive change would break.** Its rule for `arc.msn.com`, the Xbox's
advertising, spares only a client AdGuard knows as a Windows PC by its tags, and
the house tags none, so Windows Spotlight's lock screen pictures stop changing
and the Xbox's Game Pass Perks go empty. An exception for that one name in
Custom filtering rules brings both back. Its maintainer marks one Switch host,
`sprofile-lp1.cdn.nintendo.net`, as of unknown use, so a game that fails on the
Switch at home may need it excepted too.

### AdGuard wears the household's liquid glass (2026-12-25)

AdGuard's look is the household's liquid glass, set by its design tokens, with
its menu found by what the menu's markup means. `gw-adguard-theme` serves it at
AdGuard's own stylesheet addresses, failing over to AdGuard's own.

The menu is the page's navigation layer, so it alone is Apple's Liquid Glass,
in the regular variant: a pane tinted to 76 per cent, blurred 28 pixels with its
colours saturated, lit along its upper edge and lifted by a shadow. It floats
inset from the window's edges, its rows inset again with concentric corners,
and the page's own link sits in a violet capsule. From 1200 pixels wide it is
the column `#menu` beside the page. Narrower, it is the drawer in `#header`,
which dims the page beneath it as Apple's sheets do. Reduced transparency and
more contrast make the pane opaque, the latter with outlines, and reduced motion
stops the drawer's slide. The latest run is in docs/records.md, under AdGuard's
menu in liquid glass.

**Why.** AdGuard names its classes anew at every build, so a theme written
against them breaks at the next release. It sets 224 design tokens, and its dark
theme by `data-theme` on `<html>`, which a stylesheet after its own overrides as
they are, and it offers no setting for one. So Traefik sends `/main.<hash>.css`
and `/login.<hash>.css` to a busybox server holding the theme under the names
`adguard-setup.sh` reads from AdGuard's pages. The theme's first line imports
AdGuard's own from the same address with `?original`, which the router leaves to
AdGuard. Any 4xx or 5xx from the theme server, or its health check failing,
sends the request to AdGuard, so after an update renames the stylesheets, or
with the theme server down, the page loses only its look.

The menu needs more than tokens. Its drawer took the sidebar's tint, which the
tokens had made white at 5 per cent in the dark theme and 42 per cent in the
light, so the page's text read through it at 1:1 where it crossed the menu's. A
token cannot blur, round or float a pane. So the menu is found by the ids
AdGuard's templates give it, `nav`, `aria-current="page"` on the page's own link
and Log out's address, which name what the markup is for and outlive a release's
new class names. `adguard-setup.sh --check`, and so `make smoke`, fails while
AdGuard's script gives no element either id. Apple keeps glass to the navigation
layer, and gives the regular variant, with a dimming layer over busy content,
for legibility.

**What a naive change would break.** A theme written against AdGuard's classes
breaks at every release. One fixed file at a rewritten path cannot fail over,
since the fallback is asked for that path too and AdGuard answers 401. A browser
extension styles one person's browser alone. A menu tinted below about 70 per
cent lets the dashboard's figures through the drawer. `aria-current` matched
outside `nav` reaches the logo, which AdGuard marks as the page's link too. The
pane's blur on the page's own panes would put glass on glass.

### `make vacuum-report` names no `limit` when it pages the query log (2026-12-02)

Each request names the vacuum's quoted address, and each after the first names
`older_than`, the oldest entry the page before read.

**Why.** AdGuard then answers its default of 500 entries a page and scans at
most 50,000 of the log for them, so no page costs more however long the log is
kept. A request naming `limit` or `offset` lifts that bound, and a page short of
500 then reads to the end of the log. Over a test log of 800,000 queries in 45
days, the report took 0.53 s without the limit and 1.07 s with it, and its
output was the same.

**What a naive change would break.** With `limit=500` back, or more asked for a
page, every page short of the limit reads the whole log, so the report slows as
the log grows, whatever the days asked for. Paging by `offset` lifts the same
bound.

### The media stack resolves through the commercial tunnel (2026-10-03)

The media stack resolves through gluetun's DNS over TLS, in media/.

**Why.** Resolving through AdGuard would leak every tracker hostname from the
home address while the traffic left by VPN.

**What a naive change would break.** Pointing it at AdGuard for "consistent
filtering" reconstructs exactly what the tunnel hides.

### gluetun's outbound exceptions: none by default, and never the Pi (2026-10-03)

An exception is a `/32` at most.

**Why.** A download client is the most likely to be exploited and the least
entitled to reach a NAS, and the Pi is a resolver, so an exception to it is a
DNS path outside the tunnel. The media VM's `validate.sh` refuses both.

**What a naive change would break.** Widening an exception to the LAN's `/24`
gives a compromised client the whole network.

## DNS failover and the standby

### DNS failover is one floating address (2026-10-03)

keepalived moves `${DNS_VIP}` between this Pi and a standby. No second resolver
is advertised.

**Why.** Clients choose freely between advertised resolvers (DHCP advertises one
resolver), so a second advertised address carries a share of every device's
lookups all the time, not only when the Pi fails. The standby's blocklists are
deliberately lean, so that share would be filtered differently from the rest,
per device and per query, with no pattern. How soon a client gives up on an
advertised resolver that stopped answering is the client's own timeout,
different on every operating system. One advertised address, held by whichever
node is healthy, keeps DHCP's single resolver and moves the failover decision
onto two machines this repository configures. docs/07-standby.md is the runbook
for both repositories.

**What a naive change would break.** Advertising `${STANDBY_LAN_IP}` beside
`${DNS_VIP}` looks like belt and braces, and runs part of the household on the
lean lists permanently. `client-check.sh` fails it.

### DNS failover is optional (2026-10-03)

Failover is off while `DNS_VIP` and `STANDBY_LAN_IP` are both empty, as
`.env.example` ships them.

**Why.** The standby is hardware that may never be built, and the install must
not fail without it. The pair is one switch. Off, `keepalived.conf.tmpl` and
`nftables/standby.nft.tmpl` do not render
(`# requires: DNS_VIP STANDBY_LAN_IP`), and AdGuard's `${DNS_VIP:-${PI_LAN_IP}}`
entries repeat `${PI_LAN_IP}` and are merged. `failover-setup.sh` stops and
removes what an earlier run installed, never a keepalived configuration it did
not write, and the router advertises `${PI_LAN_IP}`. The standby's rules live in
three chains `gateway.nft` declares empty and jumps to, so one template serves
both modes with each rule where it must be judged. `make validate` refuses one
address without the other.

**What a naive change would break.** Making the two addresses required fails
every install without a standby. Filling in only one renders nothing and tells
the sync, the router and every check that a standby exists. Putting the
standby's rules back inline renders them with blank addresses when failover is
off, and `make validate` fails a standby template that renders then. Turning
failover on without `make up`, `make dmz` and `make failover`, in that order,
leaves AdGuard off `${DNS_VIP}` or keepalived refusing for want of the VRRP
accept (docs/07-standby.md §8).

### `${DNS_VIP}` is a secondary address beside `${PI_LAN_IP}` (2026-10-03)

keepalived adds `${DNS_VIP}` as a `/24` secondary, and `${PI_LAN_IP}:53` stays
published.

**Why.** The static consumers keep a fixed address and do not fail over, by
decision (docs/07-standby.md §1). They are DMZ hosts, WireGuard peers, Squid,
the probes and the Pi's own resolver. Each depends on the Pi itself anyway.
Added inside the interface's own prefix, the VIP is a secondary address, and
Linux never chooses a secondary as a source. A `/32` would be its own primary
and could become the source of this Pi's traffic, whose replies would then go to
whichever node held the VIP. `make smoke` asserts that `ip route get 1.1.1.1`
leaves from `${PI_LAN_IP}`.

**What a naive change would break.** Unpublishing `${PI_LAN_IP}:53` "because
DHCP uses the VIP now" cuts the DMZ, every peer and Squid off from DNS. A `/32`
VIP makes this Pi's source address depend on the order the addresses were added.

### `net.ipv4.ip_nonlocal_bind=1` on both hosts (2026-10-03)

The sysctl is load-bearing.

**Why.** Podman's conmon binds every published host address. While the other
node holds `${DNS_VIP}`, that bind fails with `EADDRNOTAVAIL` for UDP and TCP
alike, the whole port group rolls back and the container does not start,
`${PI_LAN_IP}:53` with it. With the sysctl the bind succeeds, and netavark's
DNAT, keyed on `fib daddr type local`, starts matching the moment keepalived
adds the address.

The cost is that a publish on a mistyped address succeeds and listens on
nothing, which is why `make smoke` checks that `${PI_LAN_IP}` is really on
`${LAN_IF}`. `make validate` fails on the gateway unless the sysctl is 1 or the
VIP is local. With failover off AdGuard publishes `${PI_LAN_IP}` alone, so the
check is a note. `host-prep.sh` sets the sysctl anyway, so that turning failover
on is not a trap.

**What a naive change would break.** Dropping it works for exactly as long as
this Pi holds the VIP. The first `make restart` during a takeover then leaves
the Pi with no AdGuard at all, on either address.

### VRRP is unicast, judged per packet, with no authentication (2026-10-03)

VRRP is unicast, checked on TTL 255 and source address and judged per packet
ahead of conntrack. It carries no authentication.

**Why.** keepalived checks neither the TTL nor the source of a unicast advert by
default, and `unicast_peer { … min_ttl 255 max_ttl 255 }` turns on both. Adverts
leave with TTL 255, so anything routed to a node, by a VPN peer, a container or
a DMZ host, arrives with 254 or less and fails.

Each firewall's `input` chain accepts protocol 112 only from the peer's address
on `${LAN_IF}` at TTL 255, above `ct state established`, because generic
conntrack pairs the peer's portless adverts with this node's own, and below that
line they would be accepted as replies without either test. On the Pi that
accept is the one rule in `standby_vrrp`, which `standby.nft` fills only while
failover is on. `input` jumps to it second, after the drop of forged sources on
`${DMZ_IF}`, which no advert arriving on `${LAN_IF}` can match, and ahead of
`ct state established` and every grant. Every other VRRP packet is dropped in
`input`, and the Pi's `forward` chain drops any it would route.

There is no authentication, because it could not stop the attack that matters.
v2's `PASS` is eight cleartext bytes, visible to anyone positioned to read the
adverts, and `AH` would change the protocol number to 51 and bypass these rules.
Any LAN host can already claim `${DNS_VIP}` with a single gratuitous ARP,
without speaking VRRP at all. The residual risk is a LAN host forging adverts at
TTL 255 from a spoofed source, which is the trust every LAN host already has
over ARP.

keepalived binds its read socket to `${LAN_IF}` with `SO_BINDTODEVICE`, so an
advert arriving on a bridge, `podman0`, the DMZ or `wg0` never reaches it, and
the drop there is defence in depth. One that a process on the Pi sends to
`${PI_LAN_IP}` does reach it, over `lo`, which the kernel reports as arriving on
the device that holds the address.

`make validate` judges the catch-all drop by what it stops, never by its
spelling. It fails one that is missing, or sits below an accept that could take
VRRP from another source, `ct state established` among them. It fails one that
spares any interface, destination, conntrack state or TTL, `lo`, the DMZ,
`podman0` and any `br-*` bridge included, or that spares the standby's own
address anywhere but on `${LAN_IF}` at TTL 255, since nothing checks a source on
its way in and a container may hold `CAP_NET_RAW`. It fails one that holds only
for an output interface, which no packet has in `input`. It reads protocol 112
as nftables' scanner does, `0x70`, the octal `0160` and a set member as well as
`112` and `vrrp`. It fails a jump to a standby chain that is missing or below
the rules it must precede, and a jump above the DMZ's forged-source drop.
`failover-setup.sh` refuses to install unless the accept is the first VRRP rule
loaded, jumps read in place.

**What a naive change would break.** Moving the accept below
`ct state established` reads the same and checks nothing. `make validate` fails
that, and a VRRP drop placed above the accept as well. Dropping `min_ttl` drops
the source check with it. Adding `authentication` buys a secret in `.env`,
`render.sh`'s `is_secret` and a 0600 `keepalived.conf`, but no protection.

### Health moves weights, never FAULT (2026-10-03)

The probes are local and deterministic, and the WAN never moves the VIP.

**Why.** An unweighted tracker puts a node in FAULT, which releases the VIP
whether or not anything else can take it. On a lone Pi, a misfiring probe would
then end the LAN's DNS while AdGuard was serving it. With weights a lone node
always holds the VIP, and only a link going down faults it. The effective
priority is clamped to the range 1 to 254, and docs/07-standby.md §3 tables the
order the weights produce.

There are three probes. The first is AdGuard's own answer to
`vrrp-probe.${DOMAIN}`, the rewrite, asked over TCP because AdGuard's rate
limiter acts on UDP only. The second is `alive.gw-health`, a `local-data` record
with a TTL of 0 asked of Unbound directly, which a cache can never serve,
because dnsproxy never caches an answer carrying such a record while
`cache_ttl_min` is 0, which `make smoke` asserts. The third is that NTP has set
the clock, because Unbound checks signature times against it, allowing a skew of
10% of the signature's lifetime, clamped to between one hour and one day. It
goes by the file timesyncd leaves in `/run` at each adjustment, which stays
until the reboot or timesyncd's restart. `NTPSynchronized` lapses 32,000 s after
a node's last poll, once the kernel's `maxerror` reaches 16 s (systemd 257's
`timedated.c`), so it answers only where that file is gone. Asked alone, it
would let an outage of nine hours move the VIP and back, as the two nodes poll
up to 34 minutes apart. It also started a `timedatectl` every 10 s and kept
`systemd-timedated` running for it.

A public-name probe was rejected: each node's cache expires the answer at a
different moment, so a WAN outage would move the VIP to the lean-list standby
and back, with alerts both ways. `make smoke` reports the WAN instead. Every
script is `init_fail`, so a booting node counts as failed until each probe has
risen.

**What a naive change would break.** Making the AdGuard probe unweighted turns a
probe bug into a LAN outage. A public-name probe makes every WAN outage a pair
of failovers. `cache_ttl_min` above 0 lets a dead Unbound pass its probe for
that many seconds.

### Planned maintenance is a track-file handover (2026-10-03)

`make restart`, `make update` and `restore.sh` wrap it automatically.

**Why.** `make handover` writes 1 to `/etc/keepalived/handover`, a `track_file`
with a weight of minus 100, which takes the Pi from 150 to 50. A healthy standby
(100) takes over with both nodes answering throughout. A standby with any fault
is at 40 or less and does not, so the Pi keeps the VIP rather than hand it to a
resolver that cannot serve. Stopping keepalived instead would release the VIP
whether or not anything could take it. `failover-ctl.sh` probes the standby
first and refuses unless `FORCE=1`.

It then waits 15 s for the VIP to leave, and puts the flag back to 0 if it has
not, or if it is interrupted meanwhile. `init_file 0 overwrite` resets the flag
at every keepalived start, but not on a reload or a config test, so a reboot in
the middle of maintenance reclaims by itself. The Makefile wrappers print a
refused handover and carry on, and reclaim from an `EXIT` trap in the shell that
runs the units, so a Ctrl-C or a dropped SSH session reclaims too. `restore.sh`
refuses instead, unless `--no-standby`.

**What a naive change would break.** A handover by `systemctl stop keepalived`
turns "no healthy standby" into "no DNS". A flag that survived restarts would
leave the Pi demoted indefinitely after one interrupted piece of work. Splitting
the wrappers into one shell per step loses the reclaim when the work is
interrupted.

### Rejected: the standby on the Proxmox host (2026-10-03)

The standby is a Pi Zero 2 W, wired through a USB Ethernet adapter, running
`standby/`.

**Why.** The gateway must not depend on the thing it is a gateway to (Authentik
runs on the Pi, not a VM). A VM standby puts the LAN's resolver on the
virtualisation host and ties its availability to that host's maintenance. The
standby is also the one thing in the house positioned to report the Pi's
absence, which needs a box of its own. With `HEARTBEAT_URL` set, healthchecks.io
reports it from outside as well (An off-box heartbeat on healthchecks.io).

**What a naive change would break.** A Proxmox standby shares every Proxmox
outage, and adds a hypervisor and a VM to the path the LAN's DNS takes during a
Pi failure.

### Rejected: the standby taking over `${PI_LAN_IP}` (2026-10-03)

**Why.** `${PI_LAN_IP}` is far more than a resolver. It is the target of every
port forward, the WireGuard endpoint, Squid, sshd, the next hop of the router's
static route to the DMZ and the answer to the `*.${DOMAIN}` rewrite. A standby
holding it would receive all of that and serve none of it. A split brain on it
would take the Pi's own address away from the Pi, the SSH session needed to
repair it included. A second address, for DNS alone, moves without moving
anything else.

**What a naive change would break.** Floating `${PI_LAN_IP}` turns a DNS
failover into a whole-gateway failover onto a box that has no gateway on it.

### `KeepConfiguration=static`, and NetworkManager kept off the LAN (2026-10-03)

`12-lan.network` sets `KeepConfiguration=static` on both hosts, and
NetworkManager is kept off `${LAN_IF}`, with `dns=none`.

**Why.** systemd-networkd removes every address it did not configure whenever it
configures a link, on a start, a restart, `networkctl reconfigure` or a `reload`
of a changed file, unless `KeepConfiguration=` keeps it. `static` keeps
addresses with an infinite lifetime, which keepalived's VIP has. Raspberry Pi OS
runs NetworkManager, whose reapply, `con up` and `con down` remove addresses it
did not add, and which rewrites `/etc/resolv.conf` on lease events unless
`dns=none`. `dmz-setup.sh` writes the unmanaged-devices file inside its revert,
and the standby's `firewall-setup.sh` does the same and also disables
cloud-init's network configuration. keepalived re-adds a stripped VIP, but only
through a flap between BACKUP and MASTER.

**What a naive change would break.** Removing either brings back a DNS flap at
every networkd restart, package upgrade or `dmz-setup.sh` revert. On the
standby, `resolv.conf` would also end up pointing wherever the last lease said.

### The standby's AdGuard is pushed from the Pi (2026-10-03)

adguardhome-sync pushes it, run as a profiled oneshot behind a wrapper that
decides success, with `API_PORT "0"` and global feature switches.

**Why.** A push needs the standby's account on the Pi. A pull would need the
Pi's admin account on the Zero, a lesser box running the same parsers that face
the internet.

The tool exits 0 on every sync failure: an unreachable origin, a refused login,
a failed action or an abandoned replica. At the default API port it serves on
8080 and never exits. So the service sets `API_PORT "0"`, `RUN_ON_START "true"`,
no `CRON` and `LOG_FORMAT json`, and reaches the standby at
`https://${STANDBY_LAN_IP}:3443` with `SSL_CERT_FILE` and `SSL_CERT_DIR` both on
the standby's certificate (The standby's AdGuard API is HTTPS on 3443). It runs
read-only with every capability dropped, since it writes nothing, and
`validate.sh` fails either missing.

`standby-sync.sh` holds the push if this Pi fails its own probe or lacks the
`*.${DOMAIN}` rewrite, because the tool deletes rewrites that exist only on the
replica. It refuses to push over edits made on the standby to the sections it
compares, or while the standby's blocklists differ from the last push. A standby
holding only `adguard-setup.sh`'s seeds, where the last push left more, is taken
as freshly rebuilt and pushed. It then judges the tool's log, and reads both
AdGuards back, section by section. `make validate` proves the log verdict
against canned logs.

It starts the tool only when there may be something to push. It first reads, of
each side, all that the tool reads to decide what it writes. It pushes when
either side is not as the last push that passed left it, when `.env`,
`stacks/dns.yaml` or the script itself has changed since, with `FORCE=1`, and
once a day whatever it finds. It compares the two and asks the standby for a
name every 15 minutes all the same. A push costs each AdGuard over ten times the
processor time of those reads, because the tool sends its password with each of
its 26 requests and AdGuard hashes it afresh every time.

The switches are set globally, as a literal `"false"`. Any `REPLICA1_FEATURES_*`
variable, even an empty one, turns every feature back on for that replica, and
an empty value means on. Every interpolation is `${VAR:-}`, because a `:?` in a
service whose profile is off aborts every command that reads the stack. The tool
reads `NAME_FILE`, the content of the file named, as `NAME` for every setting,
so a setting spelt that way passes every rule here that reads names.
`make validate` fails any `*_FILE` variable but `SSL_CERT_FILE`, which is Go's
and names no setting of the tool's. It never runs with `LOG_LEVEL=debug` or
`PRINT_CONFIG_ONLY`, since both write the passwords to the journal.

The DNS settings are pushed whole, and the filtering switch and update interval
ride with the user rules, so the Pi owns those. The standby owns only what the
switches leave it, its blocklists, query log and statistics, as
docs/07-standby.md §5 tables.

**What a naive change would break.** Trusting the container's exit status gives
a unit that succeeds while the standby drifts. Holding the push back while the
compared sections alone are unchanged would never push a change to a client's
own settings, safe browsing or the services' schedule, and would keep one made
on the standby. A switch per replica, or
`FEATURES_*: ${VAR:-}`, pushes the Pi's 2.3 million blocklist rules onto 512 MB.
A pull would put the Pi's admin password on the Zero.

### The standby's AdGuard API is HTTPS on 3443 (2026-10-03)

The sync reaches `${STANDBY_LAN_IP}:3443`, trusting the standby's own
certificate and nothing else, with a password of its own.

**Why.** adguardhome-sync authenticates with HTTP Basic on every request, so the
channel is the password's only protection. The standby's `adguard-setup.sh`
makes a self-signed certificate for `${STANDBY_LAN_IP}` alone and applies it
through `/control/tls/configure` on 3443, because AdGuard refuses HTTPS on its
web port (the standby's docs/decisions.md). Only the certificate comes here, by
hand over SSH, to the file `STANDBY_ADGUARD_CERT` names. The key stays inside
the standby's AdGuard, and this Pi's wildcard key never goes there.

The sync's client takes the system roots, and Go reads `SSL_CERT_FILE` in place
of the bundle file but still reads every file in `/etc/ssl/certs` unless
`SSL_CERT_DIR` names another directory. So `stacks/dns.yaml` sets both to
`/etc/standby-adguard`, where the one file is mounted read-only. A CA mounted
into `/etc/ssl/certs` was trusted with `SSL_CERT_FILE` alone and refused with
both. `standby-sync.sh`'s own reads use Python's `ssl` with that file as the
only CA, and refuse an `http://` URL. An unset `STANDBY_ADGUARD_CERT` mounts
`/dev/null`, so the sync trusts nothing rather than everything.

`make validate` fails an `http://` or other `REPLICA1_URL` and a missing
`SSL_CERT_DIR`. It also fails any `*_INSECURE_SKIP_VERIFY` and
`REDIRECT_POLICY_NO_OF_REDIRECTS`, either spelt with `_FILE` as well. It fails a
`command` or `entrypoint`, because the image's CMD reads
`/config/adguardhome-sync.yaml` when it exists, and that file or
`--replica-insecure-skip-verify` switches verification off. It fails any mount
but the certificate's and the passwords', whether another volume,
`volumes_from`, `configs` or `secrets`.

With the sync configured, it fails a `STANDBY_ADGUARD_CERT` that is unset,
relative, unreadable or not readable by all, since the tool reads it as the
image's user 1001. It fails one holding no PEM certificate or more than one, a
CA, a key or a name but `${STANDBY_LAN_IP}`. Expiry is a note there, as are its
last 30 days, because the sync and both daily `make smoke` runs already fail on
it, and a failure in validate would hold up this Pi's `make up`, `restart` and
`update` for a lapse on the optional standby. It cannot tell a replaced
certificate that is still valid from the one the standby serves. Only the
SHA-256 it prints, against the one the standby's `adguard-setup.sh` printed,
does.

Its parity check fails a standby checkout that does not publish `REPLICA1_URL`'s
port on `${STANDBY_LAN_IP}`, grant it from `${PI_LAN_IP}` and give it to AdGuard
as `port_https`. `make smoke` on both hosts fails from 30 days before expiry.
There is no fallback: an expired or replaced certificate fails every sync,
loudly, until the new one is copied here, and plain HTTP is refused at three
places, `make validate`, this Pi's `standby_forward` and the standby's
`forward`.

The password opens only the standby's AdGuard. `make validate` and every sync
refuse it if it equals `ADGUARD_PASSWORD`, because the standby holds it and the
Pi's own password never leaves the Pi. Both reach the sync's container as files
(Secrets reach their containers as files, below). `standby-sync.sh` writes them
from `.env` at each run, so a password changed there is the one the next push
sends, reloaded or not.

The password's blast radius is the resolver the LAN uses during a takeover. A
change made with it to a section the divergence guard compares, or to the
standby's blocklists, fails the next sync rather than being pushed over. Other
mirrored settings are silently reverted within 15 minutes, and the standby's
query log and statistics settings are not compared at all, so a change to them
persists until someone looks. People reach the UI through `ssh -L`, never across
the LAN.

**What a naive change would break.** Reusing the Pi's password puts the
gateway's AdGuard admin on the Zero. `SSL_CERT_FILE` without `SSL_CERT_DIR`
reads as pinned and trusts every public root, and
`REPLICA1_INSECURE_SKIP_VERIFY`, the `--replica-insecure-skip-verify` flag or
`insecureSkipVerify` in a mounted configuration file trusts anyone. Copying this
Pi's wildcard certificate and key to the standby "to have a real certificate"
puts the key for every `*.${DOMAIN}` name on a lesser box. Pointing the sync
back at `http://…:3000` "while the certificate is sorted out" would send the
password in clear, if anything still let it through.

### The standby carries lean blocklists of its own (2026-10-03)

The standby carries about 320,000 rules of its own, and owns them.

**Why.** AdGuard builds a second filter engine beside the first on every refresh
and every filtering write. The fix, AdGuardHome PR #8498, is not in the release
pinned. At 2.1 million rules that PR measured 273 MiB steady and 830 to 880 MiB
at the rebuild's peak, and issue #8491 is the same list OOM-killing a router
with 1 GB. The Pi's set includes HaGeZi TIF, 2.29 million rules, and HaGeZi's
own README asks at least 2 GB of AdGuard for it.

The standby runs HaGeZi's low-memory recipe, Pro mini with TIF mini, plus the
bypass list, with AdGuard's default filter switched off. It sets `GOGC` to 20
and a memory limit of 300 MB with no swap, and its smoke test fails above
380,000 rules (the standby's docs/decisions.md).
`FEATURES_FILTERS_BLACKLIST: "false"` keeps the Pi's lists off it. Filtering
during a takeover is therefore narrower than the Pi's, which is the second
reason the standby is never advertised beside `${DNS_VIP}`.

**What a naive change would break.** Mirroring blocklists, or copying this
`filters.tsv` there, OOM-kills the standby's AdGuard at its first refresh, which
may well come during a takeover, when it is the LAN's only resolver.

### The standby is a directory of its own (2026-11-06)

The Zero checks out `standby/` alone, and parity is checked from here.

**Why.** The Zero's sparse checkout carries none of this directory, its secrets
or its scripts. Everything the two must agree on is compared by this directory's
`validate.sh`, against `standby/` beside it (`STANDBY_REPO` overrides). It
compares the AdGuard and Unbound pins and, byte for byte, `gateway.conf` against
`unbound.conf`, and the two `dns-health.sh`, `lib.sh` and `render.sh`, the last
a link on each to `tools/render-pi.sh`.

It compares keepalived's `vrrp_version`, VRID, `advert_int`, VIP block and
scripts, and the priority order docs/07-standby.md §3 sets out: each instance's
priority, `preempt_delay` and probe weights, no `nopreempt`, the same scripts
tracked, the Pi's handover at minus 100 and each `unicast_peer` at TTL 255. It
compares the sync's port too, which the standby must publish on
`STANDBY_LAN_IP`, grant from `PI_LAN_IP` and give to AdGuard's HTTPS as
`REPLICA1_URL` names it. Without the checkout it says "not checked", and never
passes.

With failover off it compares nothing and says the comparison is not needed:
there is then no keepalived, sync or standby to drift, the Pi is not held to
files no host runs, and turning failover on compares them before anything takes
the address. CI runs the gateway both ways, the run with failover off without
`standby/` beside it, so the Pi never comes to need the Zero. The standby's own
`validate.sh` cannot see this tree, and says so.

**What a naive change would break.** A drifted `advert_int` is not an error in
either node's log. VRRP v2 drops an advert whose interval differs, so the result
is two MASTERs. A drifted pin fails every sync. Validating without the sibling
directory reports nothing wrong while both happen.

### NTP is configured by address (2026-10-03)

The Pi resolves through `${PI_LAN_IP}`, then `${STANDBY_LAN_IP}` while failover
is on, then `1.1.1.1`. The standby resolves through itself, then `1.1.1.1`,
never through the Pi. NTP is configured by address on both.

**Why.** An AdGuard restart on the Pi then costs its own lookups a second rather
than every internal name, and depends on no keepalived state. The public line is
load-bearing. Before the stack exists nothing answers locally. After a long
power cut both Unbounds fail DNSSEC against a stale clock until NTP runs, since
neither board has a real-time clock. NTP's server names need DNS. So
`FallbackNTP=` lists address literals, those of time.cloudflare.com and
time.google.com. `timeout:1` keeps the public line out of normal operation. The
standby never names the Pi or `${DNS_VIP}`, so it can serve when the Pi is gone.
NetworkManager's `dns=none` keeps the file this repository's.

**What a naive change would break.** Deleting the public line "to fail closed"
leaves a Pi that cannot resolve NTP's names after a power cut, whose Unbound
then rejects every signed answer. Pointing the standby at `${DNS_VIP}` makes it
resolve through itself, or through the Pi it exists to outlive.

## Authentik: its state, declared

### Authentik runs on the Pi, not a VM (2026-10-03)

**Why.** The gateway must not depend on the thing it is a gateway to.

**What a naive change would break.** On a VM, Proxmox's downtime breaks sign-in,
the route used to fix Proxmox included.

### Authentik's pin (2026-12-18)

Authentik runs at 2026.11.1, pinned in `stacks/identity.yaml` for the server and
the worker alike.

**Why.** It is the newest release, no advisory names it, and it keeps the fixes
of 2026.8.7, three of which reach every deployment, this one included. Flow
stages that policies decide could be skipped while a policy errored, a full
database disk for one, so anyone who knew a username could sign in without its
password or second factor (GHSA-jw8g-8f5p-9pwm). Forwarded hop-by-hop headers
could smuggle a request (GHSA-hp5v-fgcf-jhrh). A SAML message was decompressed
without a bound (GHSA-pcqx-8jx6-68x4). The proxy outpost refuses a URL with a
dot segment before its unauthenticated paths are matched (GHSA-j3px-vjgh-6p6f),
which reaches nothing here, since every provider's `skip_path_regex` is empty,
as `validate.sh` requires. 2026.11.1 brings fixes alone and no migration. A
user's attributes merged from the brand and their groups no longer change the
brand's or a group's own, and a unique attribute left blank no longer clashes
with another left blank.

What 2026.11.0 changed beneath the estate is met where the estate meets it, and
cited there. A password is a device of its own, which no check counts as a
second factor, and the tenant's settings are now the system settings
(`authentik-blueprints.sh`). A blueprint's hash covers what its `!File` and
`!Env` tags read (`look.yaml`). The admin interface draws its Markdown without
script built from a string (`authentik-csp-admin`). The upgrade rebuilds the
event log's indexes, and PostgreSQL holds writes to it meanwhile: upstream
measured 12 seconds at a million events and 66 at ten million.

The tag lives in the stack beside the digests, not in `.env`'s `AUTHENTIK_TAG`
as upstream's compose file has it, so a host runs what the repository pins.
`backup.sh` and `restore.sh` read it from the server's line, and `make validate`
holds the server and the worker to one pin and notes an `AUTHENTIK_TAG` left in
`.env`.

The server and the worker are given IPv4 listeners: `AUTHENTIK_LISTEN__HTTP`
`0.0.0.0:9000`, `__HTTPS` `0.0.0.0:9443` and `__METRICS` `0.0.0.0:9300`.
`default.yml`'s own are `[::]:9000`, `[::]:9443` and `[::]:9300`, which bind
nothing on a kernel booted without IPv6, so the server answers no request and
the worker applies no blueprint. `gw_edge` and `gw_identity` carry IPv4 alone.

Each move reads the release's changes against the files cited here, and runs it
from empty and over the last release's database (docs/records.md, under From
empty, and upgraded in place).

**What a naive change would break.** `restore.sh` refuses a dump into an older
pin, since Authentik supports no downgrade: an older release's
`lifecycle.migrate` over a newer schema logs "Unsupported downgrade detected"
and exits 0, leaving a migration section the code does not know. No minor
release can be skipped: `ensure_allowed_version` starts a release only on a
database last migrated by its own minor or the one before it.
`AUTHENTIK_LISTEN__TRUSTED_PROXY_CIDRS` replaces the default rather than adding
to it, and set empty trusts no proxy (Authentik trusts `X-Forwarded-For` from
loopback and Traefik alone). Without `AUTHENTIK_WEB__BASE_URL` nothing sets the
base URL, and Authentik, once set up, does not start without one
(core/setup/signals.py at 2026.11.1). Putting the tag back in `.env` lets a host
run another Authentik than the one pinned, unseen. Without the IPv4 listeners, a
Pi booted without IPv6 has no Authentik.

### Postgres 19, carried between majors by `pg-upgrade.sh` (2026-12-09)

Postgres runs at 19, with its volume mounted at `/var/lib/postgresql`. A new
major reaches the data through `scripts/pg-upgrade.sh`, which setup's stack step
runs, and `make up`, `make restart` and `make update` before they start
anything. Every start goes through `config/static/postgres/start.sh`
(../../docs/decisions.md, Every Postgres starts through one start script).

**Why.** Authentik 2026.11.1 documents PostgreSQL 14 to 18
(website/docs/install-config/configuration/configuration.mdx), but nothing in
its code sets a ceiling: Django 5.2.20 asks for 14 or newer, and Authentik
checks no version of its own. On 19.0 it applied every migration to an empty
cluster and every blueprint, and an 18 install carried to 19 kept every row
and signed in as before (docs/records.md, PostgreSQL 19 on the Pi). None of
19's incompatibilities reaches it: no RADIUS, MD5 password, `btree_gist` index
on `inet` or `standard_conforming_strings` off. The estate then runs one major,
the VMs' and the Pi's alike.

The image changed its layout at 18. `PGDATA` is
`/var/lib/postgresql/<major>/docker`, and the entrypoint refuses to start with
anything mounted at `/var/lib/postgresql/data`, empty or not, so the volume
goes on the parent, which lets each major's cluster sit beside the last.
`restore.sh` reads the mount as well as the image from the stack, and
`validate.sh` fails a pairing of the two that disagrees.

`pg-upgrade.sh` does nothing while the newest cluster on `gw_authentik_db` is
the pinned image's major. When the image is newer, it stops Authentik's server
and worker, dumps the old cluster with its own major's image, replays the dump
in one transaction into a new cluster made under `<major>/upgrade` on no
network, and compares every table's row count with the old cluster's. Only then
does it move the new cluster to `<major>/docker`, where the image looks, so a
run stopped at any point leaves the old cluster in use, and the units it stopped
start again on it. The old cluster and the dump, in
`/var/lib/gateway-pg-upgrade`, stay until `make pg-upgrade DROP_OLD=1`, and
`make smoke` notes them meanwhile. A dump and replay, not `pg_upgrade`: that
needs both majors' binaries in one image, which upstream's are not, and the
replay is the path `restore.sh --drill` proves every week. It also rebuilds
every index, so no release's call for a `REINDEX` outlives the move.

New clusters initdb with data checksums on. On an SD card that is the point: a
damaged heap page fails `pg_dump` with `invalid page in block`, which fails
`gateway-backup.service` and alerts, where 16's default dumped the same page
with exit 0.

**What a naive change would break.** Moving the tag and starting the stack by
hand, past `pg-upgrade.sh`, used to initdb an empty cluster beside the full one.
Authentik migrated it, made `akadmin` from the bootstrap password and applied
the blueprints, and it looked like a working install with every household
account gone, while a dump of it passed the drill. `start.sh` now refuses that
start and names the cluster it found. Putting the old tag back after the move
is refused too, by both scripts, since it would serve the data as it stood
before the upgrade: going back is the procedure in docs/failure-modes.md.
Mounting the volume back at `.../data` stops Postgres starting at all.

The move is one-way once there is data. `pg_dump` 18 emits
`SET transaction_timeout = 0;` unconditionally and 16 rejects it, and a newer
major's dump is not promised to replay into an older one. `backup.sh` records
`postgres_major` in the `MANIFEST`, and `restore.sh` refuses a dump from a
newer major before it stops anything.

### Redis is removed (2026-10-03)

Authentik has not used Redis since 2025.10.

**Why.** `AUTHENTIK_REDIS__*` is absent from `authentik/lib/default.yml` and
from the configuration reference, and upstream's own compose file ships no Redis
service. A container whose every option is ignored by the software beside it is
§6's failure exactly: indistinguishable from one that works, and costing a
health check, a volume, a `depends_on` and memory on the Pi. Upstream notes
Postgres carries roughly 50% more connections after the change. This deployment
keeps `max_connections` at Postgres's own 100 (Every Postgres starts through one
start script, in ../../docs/decisions.md), which is the thing to watch.

**What a naive change would break.** Re-adding it "because the docs used to say
so" restores a dependency the identity provider cannot see.

### Secrets reach their containers as files (2026-11-06)

Authentik's secret key, database password and mail token, the ACME token, ntfy's
two passwords, the DDNS updater's token and the standby sync's two AdGuard
passwords reach their containers as files, never through their environment.
`scripts/secret-files.sh` writes each from `.env` under
`/etc/selfhost-gateway/secrets/<consumer>/`, owned by root and readable by that
container's group alone: 1000 for Authentik, 70 for its Postgres, root for
Traefik, and for ntfy, the updater and the sync 2586, 2587 and 2588, which
nothing else uses. The host step runs it, and so does everything else that
starts one of them, `make up` and each sync among them. Each consumer binds its
directory read-only at `/run/secrets` and reads it through its own setting:
Authentik's `file://`, `POSTGRES_PASSWORD_FILE`, lego's `CF_DNS_API_TOKEN_FILE`,
ntfy's start script, the updater's `CLOUDFLARE_API_TOKEN_FILE` and the sync's
`ORIGIN_PASSWORD_FILE` and `REPLICA1_PASSWORD_FILE`. Authentik reads its mail
token again for each message it sends (stages/email/models.py at 2026.11.1), so
a new one needs no restart.

**Why.** Container inspect returns a container's environment to whatever reads
Podman's socket through a proxy that allows it, Vector and Dozzle here. Either
could otherwise read the key every Authentik session is signed with, the token
that edits `${WG_HOST}`'s zone and the password of the AdGuard that answers
every name in the house. A directory, not a file, is bound, since a rename
leaves a file bind on the old inode.

`make validate` fails an environment that carries any of them, and
`make smoke` a running container that does. The stacks expand a `$` in `.env`,
`$$` included, which the files hold as written, so `make validate` fails a `$`
in the three the stacks once carried, as it fails quotes, blanks and comments
around any value.
The file would otherwise hold other bytes than the container was given, and
Postgres keeps the password its role was made with.

**What a naive change would break.** Put back in an environment, a secret
reaches every socket reader through inspect. A bound file rather than its
directory leaves the container the old value after a rotation. Leaving the
writing to the host step alone means `make up` after a pull creates none of the
directories, and starts Authentik and Traefik on a value `.env` no longer holds.
A group shared with another service, or `nogroup`, which apt's downloads run as,
lets that read the files too.

The other secrets stay in environments because their applications read them
nowhere else (docs/secrets.md), but for each client's secret and each
provider's, which Authentik's blueprints could read from files. An empty file
would leave a client with an empty secret, and Authentik then takes a token
request that carries none, where an empty variable stops the stack and the
apply. The server, which every browser reaches, shares the worker's directory
and is never given them, so they would need one of the worker's own. None opens
anything alone: a client trades only a code Authentik sent to its own address,
and a provider's secret only a code sent to Authentik.

### `akadmin` comes from the bootstrap password, and is deactivated, never deleted (2026-10-03)

Authentik's own bootstrap blueprint makes `akadmin` from
`AUTHENTIK_BOOTSTRAP_PASSWORD`, which is required. `akadmin` is deactivated,
never deleted or renamed.

**Why.** On an empty database the worker applies the bootstrap blueprint as it
starts, while Authentik has not recorded its setup, and before it takes any
task, so `akadmin` exists before a blueprint here first applies. Started with
the value empty, the worker skips it, `akadmin` is made with no usable password,
and `/` sends every visitor to the initial-setup flow, which offered an
anonymous client `akadmin`'s password. So the stacks require the value,
`.env.example` ships a placeholder `make validate` refuses, the env step removes
an `.env` it could not fill, and `--check` fails while the setup is unrecorded.

Nothing here applies the bootstrap blueprint, and the script disables its
instance, because applying it made a deleted `akadmin` again, a superuser with
this password and no device. A blueprint cannot disable it, since an entry for
the instance must name its path, and the serializer then waits on a worker task
the open transaction hides, so the script writes that one row by itself.
Disabled is not enough either. Authentik's own
`Default - Events Transport & Rules` blueprint applies it by path as its first
entry, and never asks whether the instance is enabled. So an upgrade that
changes that file, or a restore of an older dump into a newer image, makes a
deleted or renamed `akadmin` again, in `authentik Admins` alone, with the
password from the worker's environment and no device.

Its user entry is `state: created`, so an account still named `akadmin` is left
alone whatever it holds. Deactivated, it signs nobody in and keeps the name
taken. The converge and `--check` name any active account that can sign in as a
superuser and is not in `gateway-admins`, which is what a remade `akadmin` is
and nothing here makes. Both also name one with no device, which an install
leaves until its first sign-in, and anyone with none in `gateway-admins`,
`jellyfin-admins` or `personal`: whoever has that account's password would enrol
the first. A role made in Authentik is named with whoever holds it, since one
that may reset a password or read every token makes a member an administrator no
group shows. `validate.sh` fails a blueprint here that applies the bootstrap or
the events blueprint, by name or by path, or an instance it names any other way.
The password and the Jellyfin secret are in the worker's environment alone,
since the server applies no blueprint.

**What a naive change would break.** Generating the value into an existing
install's `.env` records a password `akadmin` never had, which is harmless while
an account named `akadmin` exists, and is the remade one's password if none
does. Making it optional reopens the initial-setup flow on the next empty
database. Deleting or renaming `akadmin` invites it back at the next upgrade, a
superuser whoever holds the password can enrol a device for. Applying the
bootstrap blueprint from a file here, or enabling its instance, brings it back
at once.

### `akadmin`'s password is changed by command, shown once (2026-12-07)

`make authentik-password` gives `akadmin` a new random password, shown once on
the terminal that ran it, and puts a random value that opens nothing in
`.env`'s `AUTHENTIK_BOOTSTRAP_PASSWORD`.

**Why.** The bootstrap password is `akadmin`'s first, and Authentik never reads
it again while the account exists. Until it changes, a superuser's password sits
in `.env`, in every copy of `.env` and in the worker's environment, which
container inspect shows through the socket proxies. Changed in the interface, it
left that copy working until someone also edited `.env`, which nothing checked.
The command does both at once, through `ak shell` in the worker. 2026.11.1 keeps
each password in a `PasswordDevice` and `User.set_password` raises, so it calls
`PasswordDevice.set_password`. The password reaches the worker through
`podman exec`'s environment, never an argument, and is printed only to a
terminal, so no redirect or log keeps it. `.env` is written only after Authentik
has taken the password and confirmed that it opens `akadmin`, so a failure
leaves `.env` as it was. The old value in the worker's environment opens nothing
either, until a reload replaces it.

A lock Authentik put on the password after failed sign-ins is lifted in the
same transaction, and the same event is recorded as the API's unlock records.
Setting a password keeps a lock on purpose, but the password the sign-ins were
guessing is gone, and 2026.11.1's admin interface offers no unlock. A
deactivated `akadmin` stays deactivated. With no account named `akadmin`, the
command changes nothing, since a new password would have no account to open.

From 2026-12-24 `make smoke` and the daily run fail while `.env`'s value, or
the worker's copy, opens an active `akadmin`, as they do for wg-easy's admin.
`authentik-password.sh --check` only compares: `User.check_password` writes
only to upgrade a correct password's hash, and the password stage alone counts
failed attempts. Setup's `accounts` step offers the command on a terminal while
the check fails.

**What a naive change would break.** A password taken as an argument is
readable from `/proc` by every local account while the command runs. One
written to a file or the journal keeps a superuser's password where backups and
log readers find it. Writing `.env` first loses the password that works if
Authentik then refuses the new one. Emptying `AUTHENTIK_BOOTSTRAP_PASSWORD`
stops every render, since the stacks require it.

### Authentik is declared in blueprints (2026-12-02)

`access.yaml`, `enrollment.yaml`, `require-mfa.yaml`, `sources.yaml`,
`recovery.yaml`, `alerts.yaml` and `look.yaml` declare it, and
`scripts/authentik-blueprints.sh` converges them on every install and reload.

**Why.** Clicked together, the providers, bindings and outpost are state no file
records, lost on a rebuild and unreviewable. The worker applies a blueprint only
on its first sight of the file and after the file changes, so what the files
read from the worker's environment, `DOMAIN` in every host and the OpenID
clients' secrets, would reach nothing on a change. An edit in the UI would
stand. The worker's file watcher is not relied on either, since neither a
changed nor a new file under `/blueprints` was acted on within minutes.

The script reads Authentik back, compares it with the files as they resolve
against `.env` and applies only the ones that differ, and `make smoke` runs the
comparison daily. It also holds Authentik's record of its last apply of each
file to success, since an apply that dies inside a nested apply leaves its
status `unknown` and what it declares unmade, while a comparison of the files
alone would say Authentik matched.

**What a naive change would break.** An edit in the UI lasts until the next
reload. Applying every file on every reload costs minutes each time.

### `authentik-blueprints.sh` holds every OpenID client by its provider's name (2026-10-04)

It also names a live OpenID provider that no blueprint declares.

**Why.** The declared and the live state each map a provider's name to its
client. Every client is compared on the same keys, its secret by hash and named
by the `.env` variable its `!Env` reads, and the profile-scope rules
(`profile_drift`) and `validate.sh`'s Jellyfin checks read Jellyfin's by name.
Every live OAuth2 provider but the forward-auth ones is read, so one made in the
UI is named until it is deleted there or declared, since an apply never deletes
one. A proxy provider is an OAuth2 provider in Authentik's models, so the read
leaves out every one the forward-auth comparison reads, or every forward-auth
provider would be named an undeclared client and the converge would never finish
clean.

**What a naive change would break.** Reading one provider by name leaves every
other client unchecked, and a second `oauth2provider` in `access.yaml` would
replace Jellyfin's in every check.

### A blueprint's `!KeyOf` names only an entry above it (2026-10-04)

`--expected`, and so `make validate` and the `authentik` step, refuses one that
does not.

**Why.** Authentik resolves `!KeyOf` only to an entry it has already applied in
that run, walking the file in order, and otherwise refuses the whole file.
Without the check, a forward-auth provider placed in a section below the outpost
that lists it would pass every check and be refused by the Pi's next apply.

**What a naive change would break.** A forward reference passes `make validate`
and fails the `authentik` step on the Pi, with every change in the file held
back.

### `state: absent` is guarded by a `!Find` (2026-12-02)

A blueprint entry with `state: absent` is guarded by a `!Find` of what it
removes, so it applies only while that exists.

**Why.** For an absent entry that finds nothing, Authentik builds an unsaved
object to delete. A flow-stage binding has a key of its own, set as it is built,
so the delete is attempted and fails, taking with it the whole apply and every
file that requires it. An application's or provider's key is its parent's, unset
on a new object, so those entries are spared.

**What a naive change would break.** An absent entry without the guard fails the
apply of its file, and of every file that requires it, on any gateway where the
thing is already gone.

### An apply detaches the outpost's providers in its own transaction (2026-10-03)

An apply detaches the embedded outpost's providers inside its own transaction,
and runs in the live worker.

**Why.** Each save of a provider an outpost serves rebuilds that outpost's
permissions for every provider, and queues the worker another rebuild. Applying
`access.yaml` with `ak apply_blueprint` took 9½ minutes and then died of a
deadlock against those queued rebuilds. Detached, the file applied in about a
minute, and the three blueprints there then were in under two together. The
outpost is never seen empty, because `access.yaml` reattaches the providers
before the commit. Stopping the worker instead avoided the deadlock but lost
applies it had queued on a first start.

A deadlock still comes when the worker is busy with the same sections, after its
file watcher acts on an edit or right after a first start. It is an
`OperationalError`, which the importer does not catch, so the apply names it and
is tried twice more, a minute apart. Each apply is bounded at `APPLY_TIMEOUT`,
an hour, inside the worker and out, and a paused Postgres ended one in seconds
past its bound. An `access.yaml` apply took about two and a half minutes on an
x86 host, and the three blueprints there then were 27 minutes on a Pi's first
install.

**What a naive change would break.** Replacing the script's apply with
`ak apply_blueprint` brings back both the minutes and the deadlock. An unbounded
apply holds the authentik step for ever against a database that stops answering.

### The `authentik` step waits on progress, not a clock (2026-10-03)

**Why.** A first start runs some 800 migrations, which take minutes on an x86
host and around ten on a Pi 4, so a fixed timeout is too short there and far too
long for a crash. The step reads the migration count and Authentik's own state
every ten seconds and reports each minute. It stops, with the log lines that say
why, at the first sign it will not arrive: a container gone or stopped, two
restarts or ten minutes without a change (`STALL_TIMEOUT`). A command that is
not one, and a worker given the wrong database password, both restart in a loop
and are caught within a minute. Every probe is bounded and time is wall-clock,
because `ak shell` against a database that accepts and never answers waits for
ever.

**What a naive change would break.** A fixed fifteen minutes can fail a slow
first start, and lets a crash loop cost a quarter of an hour. An unbounded probe
hangs the install, and every `make smoke` after it.

### A command under `timeout` never reads the terminal (2026-11-27)

A container command under `timeout` gets its stdin from `/dev/null` or a pipe.

**Why.** `timeout` runs its command outside the terminal's foreground process
group, and `podman exec -i` and `podman run -i` read stdin. From a terminal,
which is how `setup.sh` runs, such a command is stopped by SIGTTIN when it
reads, and lasts until `timeout` kills it. Every Authentik probe would take its
whole timeout, print bash's `Killed` report and read as a database that was not
answering. Kuma's readiness probe could never pass. The same calls from systemd,
which has no terminal, and from a test harness without one are instant, so only
a run from a terminal shows the stall. `validate.sh` fails any such call left
reading the terminal.

**What a naive change would break.** Dropping the redirect passes every test run
without a terminal, and hangs every install that has one.

### The embedded outpost's `authentik_host` is set by `access.yaml` (2026-10-03)

**Why.** With it empty, the embedded outpost redirects the browser to
`http://localhost/application/o/authorize/`, whatever `AUTHENTIK_WEB__BASE_URL`
says.

**What a naive change would break.** Clearing it breaks every forward-auth
sign-in while every check of the routes still passes.

### The Authentik worker is on `gw_edge` as well (2026-12-02)

The worker is on `gw_edge` as well as `gw_identity`, with no fixed address.

**Why.** Authentik fetches a provider's published configuration and signing keys
whenever it saves the source, and the worker applies the blueprints and fetches
the keys again every three hours. On `gw_identity` alone, which is internal, it
can reach none of Apple, Google and GitHub, so a save of any of them fails. The
server, which exchanges a provider's code for the person's identity, was on
`gw_edge` already. The worker runs the server's image with its key and database,
so `gw_edge` gives it nothing the server lacks.

**What a naive change would break.** Taking it off `gw_edge` makes every apply
of `sources.yaml` with a provider set fail, and leaves Apple's keys to go stale,
so Apple's answers fail their signature check once Apple rotates them.

### Authentik's media volume is mounted `nocopy` (2026-10-03)

The volume is mounted at `/data`, and its root is owned by 1000.

**Why.** Authentik keeps uploads below `/data/media`, and its image links
`/data/media` to `/media`. The engine copies an image directory's contents onto
an empty named volume at its first mount, the link included, so every upload
would go into the container's own layer, lost at its next recreate and in no
backup, while the volume held the link alone. `nocopy` keeps the link out, and
so leaves the volume's root to root. `host-prep.sh` gives it to the image's
user, 1000, which creates `/data/media` itself, and removes a link an earlier
copy left. `restore.sh` does the same once it has restored the volume, since an
older archive may hold the link, which tar puts back.

**What a naive change would break.** Dropping `nocopy` sends uploads back into
the container's layer, and `make validate` fails it. Without the `chown`
Authentik cannot create `/data/media` on a fresh volume, and no upload succeeds.

### Scripts keep driving Authentik's and Uptime Kuma's internals (2026-11-30)

`authentik-blueprints.sh` and `uptime-kuma.sh` drive the two applications'
internals, walked again on scratch state at every move of either pin.

**Why.** Neither upstream offers a stable interface for what they do:
`ak apply_blueprint` records nothing and deadlocked, and Kuma has no API but its
interface's socket.io events. Each move walks the internals its script drives,
and a change fails the install step and `make smoke` as a service that could not
be read, so it cannot pass silently. The cost is that walk at each move.

**What a naive change would break.** Replacing either with upstream's documented
paths loses the converge: no record of what was applied, or no monitors at all.
Skipping the walk at a move lets a changed internal fail on the Pi first.

### A route retired declares its forward-auth provider `absent` (2026-12-01)

`authentik-blueprints.sh` reports a retired provider Authentik still holds,
until the converge deletes it.

**Why.** Counted as declared, a retired entry would look for a router that no
longer exists, and its provider would stay for someone to delete by hand. Read
as retired, an apply deletes it, its application freed for whatever the file
gives it next.

**What a naive change would break.** Leaving the entry out leaves the provider
in Authentik, served by nothing, until it is deleted by hand.

### `actual-bot` is kept by a deactivated account (2026-12-01)

`access.yaml` keeps the name `actual-bot` in Authentik with an account that is
deactivated, in no group and with no usable password.

**Why.** The personal VM's household job is `actual-bot` in Actual, and Actual
signs in whoever Authentik names `actual-bot` as that account, which opens both
partners' budgets. The job's `make household` makes it in Actual alone, and the
invitation flow's username prompt refuses a name already held.
`authentik-blueprints.sh` fails the name held by no deactivated account.

**What a naive change would break.** Without it, a guest may enrol as
`actual-bot` and, once added to `personal`, sign in to Actual as the job.

### Each VM's client secrets are derived from one seed (2026-12-04)

`.env` holds a seed for each VM with clients here, `PERSONAL_SSO_SEED` and
`MEDIA_SSO_SEED`, 64 hexadecimal characters each. A client's secret is
HMAC-SHA256, in hex, of the label `estate-sso-v1/` and the client's ID under its
VM's seed, by `tools/sso-secret.py`, which the env step and the `sso` step of
`make reload` run here and each VM's setup runs there. The operator copies each
seed once into its VM's `.env` as `SSO_SEED`, and nothing else.

**Why.** Until 2026-12-04 the env step generated eight client secrets, and the
operator copied each into its VM's `.env`. A client added later meant another
copy, or a sign-in refused as `invalid_client` until it was made. With a seed
per VM, a client added to `access.yaml` and to the tool's list is given the same
secret on both sides by their next reload, and nothing is copied. A seed per VM,
rather than one for the estate, keeps the media VM, which runs downloaders and
household apps, from deriving the couple's secrets. HMAC under a versioned label
makes each secret independent of the others, so one that leaks gives no other
and not the seed, and a later scheme can take another label.

A secret already in `.env` is kept, since one from before the seeds was copied
by hand and still matches its VM's copy. The tool writes only where `.env` holds
none or the example's placeholder, by a rename that keeps the file's owner and
mode, and prints the names it wrote, never a value. `make validate` holds the
seeds to the secrets' `[A-Za-z0-9._~-]{32,}`, since each still reaches its VM by
hand. No container is given a seed: the worker reads the client secrets alone.
In a reload the `sso` step runs before `validate`, so a client added by an
update has its secret before anything requires it.

**What a naive change would break.** Changing the label, the hash or a client's
ID on one side only refuses every sign-in of that client as `invalid_client`,
until both sides derive alike. A new `.env` makes new seeds, and with them a new
secret for every client: each VM's `SSO_SEED` must follow, with its derived
secrets emptied, or the old seeds go back here (docs/01-install.md, under A new
`.env` over an old install). Giving the media VM the personal seed lets it
derive every one of the couple's secrets.

## Authentik: who signs in, and how

### Every Authentik login presents a second factor (2026-10-03)

`require-mfa.yaml` sets the default flow's MFA stage to force enrolment of a
passkey or TOTP.

**Why.** Authentik's default flow skips its MFA stage for anyone without a
device, which makes the second factor optional per account. A first login is
made to enrol before it completes. The stage's settings are only half of it, so
the comparison also reads what decides whether it runs. The brand that answers
for `auth.${DOMAIN}` must sign people in through `default-authentication-flow`,
which `require-mfa.yaml` states because upstream's brand blueprint sets it once.
That flow must run the stage before any login stage. Every policy on the flow or
its stages must be the one upstream's own blueprint binds there, compared by
name and the hash of its code, since a deleted binding, a policy edited to
`return False` or a brand pointed at another flow would each leave every login
without a second factor.

The stage's `last_auth_threshold` is stated as `seconds=0`, and judged as well
as compared, as `not_configured_action` is. Above zero, a browser that presented
a factor within it skips the stage on a cookie.

**What a naive change would break.** An edit in the UI stands until the file
changes, because Authentik re-applies a blueprint only on a new hash.
`make smoke` reads the live stage with the rest of what the blueprints declare,
and `make reload` applies them again. An apply never removes an extra policy
binding, so `make smoke` names it until someone does.

### Passkeys sign in alone, with user verification required (2026-12-01)

`require-mfa.yaml` gives the sign-in page's identification stage
`gateway-passkey-sign-in`, a validation stage of WebAuthn alone with
`webauthn_user_verification: required`, and no passwordless flow.
`authentik-blueprints.sh` holds it there, and fails, whatever a blueprint says,
a page that takes passkeys through any other stage or without user verification,
or links a passwordless flow.

**Why.** Authentik offers a passkey in the username field's autofill once the
stage names one, and upstream's default flow then skips the password and the
second factor. A passkey stands for both only when the device also proves its
user, by PIN or biometric, so verification is required, which the assertion
check enforces exactly then. Without the comparison, a stage added in the UI
without verification would let a bare security key skip the second factor.

**What a naive change would break.** Setting verification to preferred, or
sending the page's passkeys through the second-factor stage, lets a key with no
PIN sign in with one factor. A passwordless flow is a second way in that no
check reads.

### Passkeys are offered by default (2026-12-01)

Enrolment offers "Passkey" or "Authenticator app", the gateway's own stages
`gateway-passkey-setup` and `gateway-app-setup`. `gateway-passkey-setup`
requires a resident key and user verification. After a sign-in by password and
code, an account with no passkey is asked "Sign in with a passkey next time?",
with now, next time or never. A never is kept in its attributes.

**Why.** Authentik shows a setup stage's `friendly_name` at enrolment, and
upstream's setup stages are upstream's blueprints' to name, which put their own
names back after the gateway's on a first start. The offer is three stages on
the brand's sign-in flow, after the second factor and before the login, each run
only where its policy passes at that point in the flow, never judged when the
plan is made: the account has no passkey, did not sign in with one and has not
answered never. `authentik-blueprints.sh` compares the stages, their policies
and where each is judged, and fails a setup stage that asks less than required.

**What a naive change would break.** Left to each user's settings, passkeys are
found by few. Asking at every sign-in with no way to decline makes a prompt
people learn to dismiss. Renaming upstream's stages fails, since their
blueprints rename them back.

### `gateway-admins` gates every `chain-admin` application (2026-10-03)

`akadmin` joins the group once, when the blueprint creates it.

**Why.** An application with no binding admits every authenticated user, and
once invitations exist every household member is one, inside `admin-only`
whenever they are on WireGuard. `state: created` leaves later membership to the
UI. The `!If` keeps a deleted `akadmin` from failing the blueprint, which
Authentik validates even for an entry it skips.

A group binding also admits the members of every group below the bound one, and
a group's parents can be set from a blueprint or the UI. So `validate.sh` fails
a household group at or under `gateway-admins`, and `make smoke` one put there
in the UI. The bindings are read as Authentik reads them, whether negated,
disabled or deleted, under whatever name the application has. An application's
bindings live in `access.yaml` beside it, the file a differing comparison
applies. One in another blueprint, or bound only under a condition, is refused
rather than guessed at.

**What a naive change would break.** Removing a binding, or binding a household
group, gives the household the \*arrs, Proxmox and Dozzle's logs, where Dozzle
has no login of its own. So does giving a household group a parent under
`gateway-admins` "to organise the groups", with every binding still reading
`gateway-admins` alone.

### `personal` gates the couple's applications and clients (2026-10-09)

`personal` gates every `chain-personal` application and each of the personal
VM's OpenID clients. It is given by hand, never by an invitation, and no
administrator is in it unless added by hand, as each partner is.

**Why.** The couple's budget, investments, subscriptions, bookmarks, contacts
and where they have been are theirs, not the household's. An invitation lands in
`jellyfin-users` unless it names other groups marked for invitations, so a group
of their own is the only binding that keeps an invited member out. Unbound, or
bound to `jellyfin-users`, every invitee passes. An invitation that granted it
would open the finances to whoever held a leaked or forwarded link, and the
couple are two accounts that rarely change. Each partner joins by invitation
like anyone, then is added under Directory, Groups, `personal`. Administering
the network is no reason to read the budget, so neither `akadmin` nor
`gateway-admins` is in it, and an administrator who is one of the couple is
added like the other partner.

The blueprint declares the group with no users, so an apply never changes who is
in it, and with no parents. It sits under no group and holds none, because a
binding admits the members of the bound group's descendants: under
`gateway-admins` the couple would pass every admin route, and any group under it
would pass the couple's. The same group decides Wallos's shared-account claim.
`make validate` fails the group missing, a blueprint that lets an invitation put
people in it, a parent on it and any group under it (invariant 14). The
invitation policy refuses it as well, whatever its mark. `make smoke`, through
`authentik-blueprints.sh`, names a parent given to it in the UI, and `personal`
among the ancestors of `gateway-admins` or of any group a household binding or
the invitation names.

**What a naive change would break.** Binding the couple's apps to
`jellyfin-users`, or to nothing, gives every invited member the budget. Granting
`personal` by invitation does the same through one leaked link. Putting
`personal` under `gateway-admins` "to tidy the groups" gives the couple every
admin route, and the reverse gives the administrators the finances. The admin
dashboard's Actual Budget tile answers an administrator outside `personal` with
Authentik's refusal, by design. Adding them to make it open is a decision about
who reads the budget, not a fix.

### Invitations replace Wizarr (2026-10-03)

`make invite` makes a single-use, expiring link to `household-enrollment`.

**Why.** Wizarr made local Jellyfin accounts, with passwords of their own and no
second factor, outside Authentik. The flow refuses anyone without a valid
invitation, by a policy on the flow itself, before anything is shown. It writes
the account into the groups the invitation names and no other (An invitation
names the groups its account joins), holds the password to the default
password-change policy, and runs the shared MFA stage before the login stage, so
no session exists without a second factor.

The invitation stage takes the invitation after the person's details and before
the write, because a sign-in by Apple, Google or GitHub leaves the flow and
starts it again, and an invitation taken at the start would be gone by the
provider's return. So opening the link spends nothing, and whoever finishes
first gets the account. `make validate` fails an invitation stage after the
write, or with a policy on its binding that could skip it. Every policy on the
flow or its stages is compared too, and any the blueprints do not declare is a
fault, since a policy that skips the invitation stage skips it for everyone. An
invitation never grants `personal`: the flow refuses one that names it,
`make validate` fails a blueprint that would let one, and `make invite` refuses
to make one and says the group is given by hand.

**What a naive change would break.** Letting the flow continue without an
invitation, or making it the brand's enrolment flow, opens sign-up to anyone who
reaches `auth.${DOMAIN}`. Pointing it at `personal` hands the couple's finances
to whoever holds a leaked link.

### An invitation names the groups its account joins (2026-12-03)

`make invite GROUPS=a,b` names groups from those marked `gateway_invitable`, and
an invitation that names none gives `jellyfin-users`. It never gives
`gateway-admins`, `jellyfin-admins`, `personal`, a superuser group or any group
beneath one, whatever its mark. One policy, `household-enrollment-invited`,
judges it as the link is opened, again as the account is about to be written,
and as `make invite` makes the link.

**Why.** A link puts a member straight into the groups they need, without a
change by hand once they have joined. A group a link may name is one the
blueprints or an administrator mark, so a typing slip or a new group grants
nothing until someone decides it is for invitations. The exclusions sit in the
policy's code rather than among the marks, since a mark is one click in the UI,
and a marked `gateway-admins` would hand the network to whoever held a link. A
group beneath one of them is refused as well, since a binding admits the members
of every group beneath the bound one.

The policy hands the groups to the write through the flow's plan, judged at the
write itself, so the account joins exactly what was judged. A group that stopped
qualifying while the person was at Apple, Google or GitHub stops the join before
anything is written, and the deny stage `household-enrollment-not-joined` then
says "This invitation no longer lets anyone join. Ask for a new one." The write
stage gives no group of its own. `make invite` runs the same policy on the link
it makes, and deletes the link if refused, so the command and the flow cannot
disagree. An invitation made in Authentik's own pages names no group and gets
`jellyfin-users`.

`make validate` fails a marked or default group among the three, one beneath a
superuser group or `jellyfin-admins`, a default group Jellyfin does not admit
and a write with a group of its own. It fails the policy bound otherwise than to
the flow and to its write judged as the write is reached, and the policy's code
losing any of the names it refuses by. The two blueprints that declare
`jellyfin-users` must declare it alike, since an apply sets a group's attributes
whole. `make smoke` names a mark the blueprints declare and Authentik lacks, and
a group marked in the UI that the policy would refuse. Each refusal was run in
the sandbox (docs/records.md, under Groups by invitation).

**What a naive change would break.** Marks alone, without the exclusions in
code, let one click make `gateway-admins` reachable by a link. Judging only as
the link is opened leaves the time at a provider for a group to change. A group
set on the write stage gives every account that group, whatever its link names.

### Sign in with Apple, Google and GitHub (2026-12-03)

Each provider is optional, and on while `.env` holds all of its values
(`sources.yaml`). Each has a button on the invitation's page and the sign-in
page. Accounts are linked by the provider's own identifier alone
(`user_matching_mode: identifier`), join through `household-enrollment` and sign
in again through `household-source-authentication`, the second factor and then
the session. A provider whose values leave `.env` is switched off, never
deleted.

**Why.** Joining the household is easier, and the invitation still decides. A
provider's sign-in arrives as a new start of the enrolment flow, whose policy
refuses it without a valid invitation, and a mapping carries the invitation from
the page the person left. The flow asks a new member for a username and a name,
which Apple never gives Authentik, and needs no password. The second factor is
asked of a provider's sign-in as of any other, so a stolen Apple, Google or
GitHub account is not enough. `make validate` refuses a provider with some
values set and not all, which Authentik would leave off without a word, and
holds each to its provider's form, Apple's key to P-256. It refuses a
`household-source-authentication` with no second factor ahead of the session, or
one that opens without a provider's sign-in, and `make smoke` compares that flow
in Authentik with `sources.yaml`, whether or not a provider is on.

Authentik links a new account to its provider after the flow's last stage, which
someone who closes the page at the second factor never reaches. Their account
then opened by no provider, password or recovery link, and held a username no
other invitation could take. So the enrolment links it as soon as it is written,
in the policy of the stage that turns away an account not written. Their next
sign-in by the provider asks for the second factor.

**What a naive change would break.** Matching by e-mail address, or a provider's
own enrolment flow, admits whoever holds a member's address at the provider, or
anyone at all. Deleting a provider deletes every member's link to it, so they
cannot sign in with it again even once it returns. Pointing the sources at the
brand's enrolment flow, or giving `household-source-authentication` no second
factor, opens a door the invitation and the second factor close.

### Sign in with GitHub is by an OAuth App (2026-12-03)

GitHub's sign-in is an OAuth App, not a GitHub App, linked by GitHub's number
for the account, never its login or address. Its code is bound by PKCE (`S256`),
and a new member's username is suggested from the login, in lower case.

**Why.** It stands on the same terms as Apple and Google: an invitation to join
and the second factor on every sign-in. It is switched off, never deleted, when
`.env` drops it. An OAuth App takes the scopes Authentik's GitHub type asks for,
`read:user` and `user:email`, and nothing of the person's repositories. A GitHub
App takes permissions instead, and `make validate` refuses its client ID, which
begins `Iv`. A login can change, and a freed one can be taken by another
account. The source therefore only suggests the username, which the person may
change at the prompt and which links nothing. PKCE proves to GitHub that the
code goes back to the sign-in that asked for it, so a code caught on its way
back is no use elsewhere.

Authentik's GitHub type also fetches GitHub Actions' published keys, whenever it
saves the source and every three hours. A provider that named the source in
`jwt_federation_sources` would then take any workflow's token, from any
repository, as a client's proof, since Authentik checks no audience there. None
does, and `authentik-blueprints.sh`, which `make smoke` runs, fails one that
does.

**What a naive change would break.** Linking by login hands a member's account
to whoever takes their old login. A GitHub App's client ID is refused before it
can fail at the first sign-in. Naming the source for federation on any provider
admits every GitHub workflow anywhere.

### Jellyfin knows an SSO account as `sso-<username>` (2026-10-03)

An invitee's username is in lower case, and unique ignoring case.

**Why.** The media VM's SSO plugin signs `preferred_username` in as whichever
Jellyfin account bears that name, ignoring case, and links the two for good.
With the bare username, an invitee who typed `Alex` beside `alex`, or the name
of the local administrator media/ keeps for a lost device, would sign in as that
account. Jellyfin's client has a profile scope of its own, upstream's code
verbatim, comment included, with the prefix on its `preferred_username` line,
compared by the hash of its code. `household-enrollment` refuses a username
outside `[a-z0-9][a-z0-9._-]{0,39}` or equal to an existing one ignoring case,
and `--check` names usernames that differ only in case, which only an
administrator can now make.

The converge and `--check` also judge the declaration (`profile_drift` in
`authentik-blueprints.sh`), so a fault in it stops the `authentik` step. The
client must list that scope and no other profile scope, since Authentik merges
every profile scope a client lists, ordered by scope name alone, so a second one
may decide the claim. The copy's `preferred_username` line, found by its key
however that is quoted, must put `"sso-" + ` before its value.

`--check` also holds the copy to upstream's as Authentik runs it, the row
managed as `goauthentik.io/providers/oauth2/scope-profile`, and names the lines
that differ. The `preferred_username` line must be upstream's with `"sso-" + `
inserted after its colon. The rest must hash the same, with only line endings
and trailing whitespace set aside, since a comment or an indentation upstream
changes is still a change to copy. Authentik rewrites that row as the worker
starts on an image whose file changed and on every apply of `access.yaml`. Until
one of those, `--check` reads the previous version's. A converge does not stop
on that comparison, since only an edit to `access.yaml` follows upstream.
`make smoke` names it.

It depends on media/, which this checkout cannot see: its plugin must read
`preferred_username`, its default, and no local Jellyfin account may be named
`sso-` anything.

**What a naive change would break.** Mapping the bare username again hands an
invitee whichever Jellyfin account their chosen name matches, the local
administrator included. Relaxing the enrolment rule to mixed case or Unicode
lets through two names that Python and .NET fold differently.

### Five failed sign-ins within the hour turn a device away (2026-12-03)

A deny stage first in the sign-in flow, `gateway-sign-in-turned-away`, is gated
by the reputation policy `gateway-sign-in-reputation` on the address alone, and
judged as each device reaches it. A failure is kept an hour
(`AUTHENTIK_REPUTATION__EXPIRY` 3600), and a name's score at one address stays
between -1000 and 0 (`reputation_lower_limit` and `reputation_upper_limit`, set
by `authentik-blueprints.sh`).

**Why.** Authentik's hardening guide offers the policy bound to a CAPTCHA or,
negated, to the flow. A stage rather than the flow's own binding lets the page
say why and for how long. It comes first, so a device turned away tries no
password. It scores the address alone, since the stage runs before a name is
given, and a guesser who typed a member's name would otherwise turn that member
away on every device. Authentik keeps one plan of the sign-in for every visitor
not yet signed in, so the stage is judged on reaching it. An hour, where
Authentik keeps a day, makes a member's own mistyping cost little. A name that
matches no one scores twice, at the name and at the password.

Authentik's own limits are -5 and +5, and each undid this. The password stage
ends a sign-in once the name's score has fallen five since that sign-in began,
so a score already at -5 let one sign-in guess without end. A good sign-in
scored 1 more each time, for failures under another name to use up. A script
that opens many password pages before its first failure still has one password
judged on each, which the second factor and the refusal of breached passwords
answer.

**What a naive change would break.** A CAPTCHA would put Google's or
Cloudflare's script on the page and send them every visitor. Judged in the plan,
the stage would turn away every device or none. Scored by name as well, one
guesser could lock a member out everywhere. The policy bound to the password
stage or the second factor's instead would open what it guards: Authentik skips
a stage whose policy fails. Traefik moved without
`AUTHENTIK_LISTEN__TRUSTED_PROXY_CIDRS` following makes every device one address
(Authentik trusts `X-Forwarded-For` from loopback and Traefik alone).

### The sign-in page shows no matched account (2026-12-03)

`show_matched_user` is off and `pretend_user_exists` on, in `require-mfa.yaml`
and `sources.yaml` alike, so a name that matches no one goes on to a password.

**Why.** Authentik's hardening guide advises against account enumeration.
Upstream shows the matched account's username and avatar and echoes a name it
did not match, so the two cases differ. Both files declare the stage, and each
apply would undo the other's, so `authentik-blueprints.sh` refuses to run while
they differ. Email and username both stay, as members sign in by either, and
turning a device away after five failures bounds the guesses.

**What a naive change would break.** Shown, the matched account tells anyone on
the LAN which names have accounts.

### A password found in a breach is refused (2026-12-03)

`default-password-change-password-policy`, which joining and every change are
held to, asks Have I Been Pwned and allows no password found there.

**Why.** The guide takes it for NIST's check against compromised values. Only
the first five hex digits of the password's SHA-1 leave the Pi. It fails closed:
with `api.pwnedpasswords.com` unreachable no password can be chosen, while a
join through Apple, Google or GitHub, which sets none, goes on. Upstream's eight
characters stand, as the guide allows where the second factor is mandatory,
which it is here.

**What a naive change would break.** Failing open would accept any password
while the service is down. Fifteen characters would add little to a mandatory
second factor, and cost every member.

### `gateway-admins` are told of failures and warnings in Authentik alone (2026-12-03)

`alerts.yaml`, with a local transport of its own, tells `gateway-admins` in
Authentik of failed sign-ins, suspicious requests, configuration errors,
configuration warnings and expressions that raised.

**Why.** The guide asks for rules on `login_failed` and `suspicious_request`.
Upstream's own rules for the rest name their group by `group`, which Authentik
renamed `destination_group`, so they tell no one. The transport is its own,
since the blueprint that makes upstream's applies Authentik's bootstrap
blueprint first. Nothing is mailed: Cloudflare's relay is there for password
resets alone, and neither it nor `ALERT_URL`'s service should hold members'
names and addresses.

**What a naive change would break.** Upstream's rules alone tell nobody. Mailed,
each would hand a member's name and address to the relay and to every
administrator's mailbox.

### Impersonation is off (2026-12-03)

`authentik-blueprints.sh` sets it off, and a reason required were it on, outside
any apply.

**Why.** No one here needs to act as a member. The system settings are managed
internally, so no blueprint can reach them: the script saves the two fields as
Authentik's settings page does and compares them with the rest, and `make smoke`
reports a change.

**What a naive change would break.** On, a stolen administrator's session
reaches every member's apps as that member.

### Avatars are drawn from initials alone (2026-12-03)

`authentik-blueprints.sh` sets it outside any apply, beside impersonation.

**Why.** Upstream's `gravatar,initials` has the server ask Gravatar about a
SHA-256 of each member's address and hand the browser Gravatar's link where one
exists. Gravatar then learns which addresses the household's Authentik holds,
and anyone with a list of addresses can match such a hash. Initials are drawn on
the Pi, as `data:`, which lets `authentik-csp` keep images to Authentik and
`data:`. `make smoke` reports a change.

**What a naive change would break.** A member's own picture is not shown. An
avatar from Gravatar, or any other host, would need `img-src` widened past
`data:`.

### What runs code inside Authentik is changed on disk alone (2026-12-03)

Traefik's `authentik-refused` answers 418 to every write to the API for
expression policies, property mappings, permission checks, prompts, blueprints,
CAPTCHA stages and redirect stages, in any case, and with an encoded slash
wherever a slash can stand. `authentik-blueprints.sh` holds the flag
`rbac_custom_permissions` off and the footer's links to none.

**Why.** The guide advises restricting configuration changes. The gateway's own
are all in blueprints, which the worker applies from disk through `ak shell`,
never the API. Traefik routes `%2F` still encoded and Authentik passes it on for
Django to decode, so a pattern of plain slashes would let
`/api/v3/policies%2Fexpression/` through. Reads stay, for the admin interface's
lists.

The guide names neither permission checks, new in 2026.11, nor redirect stages.
A permission check is Python the server runs, with its secret key, database
password and mail token in reach, once the flag is on, for each request to the
part of the API it is bound to (`authentik/rbac/evaluator.py`). A redirect stage
hands the browser its target unchecked, `javascript:` included, so one first in
the sign-in flow runs a script for everyone who opens the page
(`authentik/stages/redirect/models.py`). A footer link does it for whoever
follows it. The flag and the links are settings, whose one form holds others an
administrator may want, so its writes pass, and the script and `make smoke` hold
the two instead.

**What a naive change would break.** The admin interface's forms for these fail,
and so do its Apply and Import for blueprints. An emergency change goes through
`ak shell` on the Pi. A release that stores another kind of code is not covered
until the pattern names it.

### Authentik trusts `X-Forwarded-For` from loopback and Traefik alone (2026-12-03)

`AUTHENTIK_LISTEN__TRUSTED_PROXY_CIDRS` is `127.0.0.0/8,::1/128,172.28.0.10/32`
on the server.

**Why.** The guide advises trusting only the proxies in front of Authentik. The
default trusts `10.0.0.0/8`, `172.16.0.0/12` and `192.168.0.0/16`, every
container here among them, and Authentik takes the leftmost address of a trusted
peer's `X-Forwarded-For` as the client: the address it logs, scores for
reputation and matches policies against. Homepage and Uptime Kuma dial the
server directly (`observability.yaml`), so either, or any container that reached
it, could name any client. Traefik is at a fixed address on `gw_edge`
(`core.yaml`), and it overwrites whatever `X-Forwarded-For` a caller sends,
since no entry point trusts one. The list replaces the default, so loopback is
named for the server's own calls.

**What a naive change would break.** The default lets any container name the
address a sign-in is logged and judged by. Leaving out Traefik's address logs
every sign-in as Traefik, so the reputation policy would count every failure
against one address and lock the household out together. Moving Traefik off
`172.28.0.10` without changing this does the same.

### Authentik's pages carry a content security policy (2026-12-03)

`authentik-csp` on `chain-identity` is the guide's minimum with frames from
nowhere and Apple's one script. Its connections go to Authentik and its
WebSocket alone, and its images come from Authentik and `data:` alone.
Authentik's uploads keep Authentik's own sandbox on `authentik-files`. The admin
interface's page alone carries `authentik-csp-admin`, on `chain-identity-admin`
through `authentik-admin`: the same without Apple's script. No page allows
script built from a string.

**Why.** Authentik sets no policy on its pages and leaves one to the proxy. The
guide's `frame-ancestors 'self'` serves same-origin framing in the flow executor
and SAML's POST binding. Nothing here uses SAML, and `security-headers` sends
`X-Frame-Options: DENY`, which `'self'` would loosen. The guide's
`img-src https:` would let an injected page send what it read to any host in an
image's address, which `connect-src` is there to stop, so images are narrowed:
avatars are drawn from initials, as `data:`, and the providers' buttons and the
brand's logo are Authentik's own files. Traefik sets the header over any the
backend sent, so the uploads take a route without it.

The admin interface's page is where an administrator's session works, and it
loads nothing from Apple, so it alone, `/if/admin/` on a router of its own,
takes a policy without Apple's script. A browser holds a page to the policy its
own response carried, so the API and the static files, the sign-in, every other
flow and the user interface keep `authentik-csp`. Its documentation panels once
compiled their Markdown to a function in the page, which needed script built
from a string. Since 2026.11.0 a parser draws them with none, and the panels
drew under this policy (docs/records.md, under PurpleCoral's look).

**What a naive change would break.** Inline script stays, as Authentik's pages
need it, so the policy bounds what injected script loads and sends, not whether
it runs. Answered by Authentik's own router, as a lost `authentik-admin` would
leave it, the admin page takes `authentik-csp` and Apple's script with it. A
route widened past `/if/admin/` gives its policy to the sign-in, where a sign-in
by Apple then cannot begin, and `make validate` walks both. An application's
icon linked from another host does not draw, so upload it. A release that needs
another source shows a refusal in the browser's console (docs/failure-modes.md).

### What was not taken from Authentik's hardening guide (2026-12-03)

Not taken: a CAPTCHA, GeoIP and session binding, WebAuthn alone or verified for
the second factor, device type restrictions, ending other sessions at sign-in,
turning off the remembered device, roles in place of superusers, alerts on model
changes, other retention, TLS to PostgreSQL and turning off the embedded
outpost.

**Why.** docs/03-security.md gives each its reason: a third party's script and
every visitor's address, no reach from outside and no databases for GeoIP or
binding, members without passkeys and keys without PINs, devices of many makes,
a phone signed out by the television, a cookie that signs no one in,
administrators who each run all of it, every apply writing models, defaults that
fit, a database that never leaves the Pi, and forward auth running on the
outpost.

**What a naive change would break.** Revisit them should the sign-in page ever
be reached from outside.

### Authentik wears PurpleCoral and the household's liquid glass (2026-12-03)

`look.yaml` gives the default brand PurpleCoral's name, a logo drawn in the
page's theme, the status page's icon and a reef behind every flow, files
Authentik serves itself from `config/static/authentik/brand`, with the user
interface's settings and `look.css`. Every rule is scoped to a flow's own
elements or the user interface's. The sign-in flow is headed "Sign in" and the
signing-out flow "Signing out", and each flow the household meets has a reef of
its own, as the library and the settings have. PatternFly's blue becomes the
palette's violet on a flow's pages, the loading spinner included, and the second
factor's forms for a code and a passkey wear the stage's glass. Each application
in the library wears a Font Awesome icon. `authentik-blueprints.sh` holds all of
it to the files, the styles by SHA-256.

**Why.** Authentik keeps a look in one place, the brand, which gives its styles
to every page it draws, the admin interface too, adopted last into every
component's shadow root. So each rule names the flow executor's shadow root or
the stage it draws as its challenge, or the user interface's root element or a
shadow root only it draws, and a flow card's title, which the user settings
share, is restyled only through properties a flow's stage sets. The flow
executor and the user interface take the violet through the colours PatternFly's
components inherit from their root, the only way to the spinner. The second
factor's stage draws the form for the device chosen as an element of its own,
which does not carry the stage's part, so each rule for the stage's fields,
buttons and links names those forms beside it.

The pages' content security policy takes images from Authentik and `data:`
alone, and a brand's file fields take no `data:` address, so the logo, icon and
reefs are Authentik's own files, mounted read-only at
`web/dist/assets/purplecoral` and named under `/static/dist/`. The logo's
`%(theme)s` becomes the page's theme, but a flow's page names its background as
it stands, so each reef is one file for both themes. A flow names its reef
itself, the sign-in too, since otherwise the page puts Authentik's photograph in
the reef's place when its theme changes while open. `look.css` draws the reef
from the page's root, so a flow added later keeps the brand's. A Font Awesome
icon is drawn from the set the pages already carry, where an image would be
fetched.

Upstream's blueprints put the old headings back whenever they are applied, on an
upgrade that changes them and with `require-mfa.yaml`, which applies upstream's
first. Hence the comparison, the apply of `look.yaml` after any of those and the
wait for every apply the worker began. Authentik names the flow card's logo
"authentik Logo" in text no brand setting reaches. `look.css` therefore draws it
again from its theme's file, under the brand's title, so a screen reader reads
PurpleCoral. The flow inspector's drawer keeps its panel in the page while
closed, where the keyboard stopped on it unseen, so `look.css` hides the panel
while the drawer is closed. Three fields the sign-in adds for password managers
stay as Authentik builds them, since hidden from the keyboard they would be
hidden from the managers too (docs/gaps.md, item 51). The admin interface draws
the same with the styles and without them. The latest run is in docs/records.md,
under PurpleCoral's look.

A glass button or tile brightens under the pointer through `--lg-lift`,
registered as `--lg-spin` is, so the copy in the page's head registers it for
every shadow root. The top of its fill is mixed by `color-mix()` from the
glass's colour towards the hover's as the lift rises, so the hover fades in.
The hover once swapped one gradient for another. That snapped, since a
gradient does not transition, and it outranked the opaque fill given to a
browser asking for less transparency.

`make validate` refuses a rule outside those scopes, an angle bracket or
ampersand anywhere in `look.css`, any address but the logo's two files as
`look.yaml` names them, and a backslash escape outside a string. It refuses a
brand file `look.yaml` does not name, a reef it names that the directory does
not hold, a library application without its icon and an SVG holding more than
shapes, gradients and blurs. It refuses a rule for the stage that leaves out the
form of a factor a blueprint offers, and the flow executor or the user interface
without the palette's primary colour, light or dark. `make smoke` fetches each
file as a browser would. A session opened by a recovery link is drawn without
the styles.

**What a naive change would break.** A rule without a flow's or the user
interface's scope, `.pf-c-login__main` say, or one naming a component the admin
interface shares, restyles the admin interface too. A logo linked from another
site, or given as `data:`, does not draw under the pages' policy. A file named
in `look.yaml` that the mount does not hold leaves every page a broken logo and
no reef while the brand's fields read as declared. A look set in the admin
interface lasts until the next `make reload`, and `make smoke` reports it. An
angle bracket, even in a comment, breaks the rule after it in every page's head,
and a script in an SVG there runs as Authentik when the file is opened at its
own address. A hover that sets a background of its own snaps, and turns the
opaque fill for less transparency translucent again.

Without the signing-out flow's entry its page takes upstream's "Signing out..."
again, and without the logo's rule a screen reader reads "authentik Logo" on
every flow's page. The drawer's rule without `:not([expanded])` hides the
inspector it opens. Without the executor's colours the spinner turns in
Authentik's blue, and a rule naming the stage alone leaves a code or a passkey
asked for in Authentik's own drawing. Hidden, the sign-in's helper fields are
passed over by the password managers that fill them.

## Forward auth and the chains

### One forward-auth provider per host (2026-10-03)

Each host has a provider in forward auth (single application) mode, and none is
for the domain.

**Why.** A domain provider sets its session cookie on `${DOMAIN}`, which every
name then receives, the DMZ's `www` and Jellyfin included, so a compromised DMZ
host could replay an administrator's session. Per host, each cookie stays on its
host, and a host with no provider answers 404 from the outpost, closed rather
than open.

**What a naive change would break.** A domain provider "to add a route without
editing access.yaml" shares every administrator's session with the least trusted
hosts.

### No provider has unauthenticated paths, a cookie domain or a flow of its own (2026-10-03)

Every provider states none of the three, and `--check` fails any it finds.

**Why.** The outpost answers 200 with no session for a path matching a
single-application provider's `skip_path_regex`, honours `cookie_domain` in
every mode and lets a provider's `authentication_flow` replace the brand's. The
importer updates partially, so a value set in the UI would survive every reload
unless something stated it. The anchor states them and an apply resets them.
`--check` fails a value whatever a blueprint says, and `make validate` fails a
blueprint that sets one.

**What a naive change would break.** A skip path declared "for one API client"
is the exemption that No path of the media APIs is exempted from forward auth
rejects, and `--check` keeps failing it.

### The outpost is never sent `Authorization` (2026-10-03)

The `authentik` middleware's `authRequestHeaders` names the session cookie and
`User-Agent` alone, and the outpost router leaves out
`/outpost.goauthentik.io/auth/`. `intercept_header_auth` stays off.

**Why.** The outpost signs in an `Authorization` header, Bearer or a Basic app
password through the `client_credentials` grant, which runs no flow and so no
second factor, whatever `intercept_header_auth` says, since the flag only picks
a 401 over the sign-in redirect. The application still receives the header from
the request, which the \*arrs' and Proxmox's own logins need. The flag stays
off, as upstream advises for them.

**What a naive change would break.** An empty `authRequestHeaders` sends every
header. Adding `Authorization` to it, or `/auth/` back to the outpost router,
reopens a sign-in without the second factor to anyone holding an app password,
which any user can make. `make validate` fails all three.

### Forward-auth sessions keep Authentik's default of an hour (2026-11-30)

**Why.** No provider in `access.yaml` sets `access_token_validity`, so the
outpost's cookie lives an hour. A longer one is a longer replay for a stolen
cookie. The hour costs a reload at most: a navigation signs back in silently
from Authentik's own session, and only a page left open across the hour,
Homarr's, Actual's or Ghostfolio's, fails its background requests until it is
reloaded.

**What a naive change would break.** Lengthening it widens the replay of a
stolen cookie for every app it is lengthened for.

### One route alone is carved out of forward auth for a client that is not a browser (2026-12-25)

A phone's, to Dawarich (A phone reaches Dawarich by its key, on a list of
paths). None for linkding's extension and phone apps, Wallos's iCal feed,
Actual's desktop app, Ghostfolio's API, Nametag's and openNutrition's phone apps
or SearXNG's OpenSearch description and suggestions. openNutrition's two routes
for openGym's web app are a browser's, and stand on their own (openNutrition's
routes for openGym's web app skip forward auth).

**Why.** A carve-out is a router on the same host for some paths on a chain
without forward auth, so each exempted prefix is trusted to the application and
drifts with its releases, as No path of the media APIs is exempted from forward
auth says. For all but Dawarich, what it buys is convenience on a phone or in an
address bar. A top-level navigation still works, linkding's bookmarklet among
them, SearXNG is added by hand as `https://search.${DOMAIN}/search?q=%s`, and
the household job reaches Actual on the VM. A tracker has no such way round: it
posts from a pocket, and sent to a sign-in it records nothing.

**What a naive change would break.** A carve-out hands its paths to whatever the
app answers there, to the whole LAN with no session, release after release. A
second app given one because Dawarich has it needs what Dawarich's rests on: no
use at all without it, a credential of its own on every request, a list of exact
paths that `make validate` holds and a refusal of everything else that carries
the credential.

### `chain-admin` uses `admin-only`, narrower than `chain-internal`'s (2026-10-03)

**Why.** With `lan-only`, every consumer device on the LAN, and every WireGuard
peer, would be inside the source range for the Proxmox, Dozzle and \*arr routes.
It is one middleware, one substituted line and one variable. It cannot lock
anyone out of SSH, and a wrong value is put right by editing `.env` and
rendering again. Its second range admits no peer outside `WG_ADMIN_SUBNET`
(Administration from away is `chain-admin`, from `WG_ADMIN_SUBNET` alone).

**What a naive change would break.** `lan-only` back, or `${ADMIN_SUBNET}`
widened to the LAN, restores a claim by position alone on the administrative
surfaces. `validate.sh` fails both, and fails `${WG_SUBNET}` inside
`${ADMIN_SUBNET}`. Applying it to `chain-internal` or `chain-recovery` instead
is the opposite error: it puts Jellyfin behind an admin range, or locks the LAN
out of the recovery tools.

### `chain-household` has no rate limit and no CrowdSec (2026-10-04)

`chain-household` is headers, `lan-only`, compress and Authentik's forward auth.

**Why.** Homarr and the apps VM's utilities need the household's range and a
session. `chain-personal` copies the composition for the couple's apps.
`chain-admin` refuses the household on the LAN outside `${ADMIN_SUBNET}`, and
`chain-internal` has no forward auth. `chain-authenticated`'s rate limit
(`average: 100`, `burst: 50`, at most 5 ms of delay) answered 4 to 8 of a
board's 64 or so first-load requests 429 in each of three runs, so the board's
own fetches never ran, and with the limiter removed none was refused. Raising
that chain's burst would change the DMZ API's decision for a route that is not
the DMZ API.

There is no CrowdSec, as on `chain-admin` and `chain-internal`, since `lan-only`
refuses every caller it would judge. `validate.sh` fails the chain without
`authentik`, without `lan-only`'s range alone or with `rate-limit`. Without
`authentik` it also fails Homarr's provider as one with no router.

**What a naive change would break.** Homarr on `chain-authenticated` loads a
broken board from a cold cache. On `chain-internal`, every LAN device reaches
whatever Homarr itself leaves open. On `chain-admin`, a television or phone
outside the admin range is refused.

### `chain-identity` carries no rate limit (2026-10-04)

`chain-identity` is CrowdSec, headers, `authentik-csp`, `lan-only` and compress.
`chain-identity-admin` is the same with `authentik-csp-admin`.

**Why.** Every sign-in starts on Authentik's flow page, a single-page
application whose first load is some 90 requests at once. Behind `rate-limit`, a
cold-cache load had 30 or 31 of its 89 requests answered 429 in each of three
runs, and the form never drew. Without it, none was refused and the form drew
each time. A hundred requests a second from one address was never a bound on
password guessing, which the second factor is. CrowdSec stays first, and
`lan-only` still refuses every caller outside the LAN and WireGuard.

**What a naive change would break.** With `rate-limit` back on `chain-identity`,
a first visit from any device shows a spinner and no sign-in form.

### The recovery tools are on `chain-recovery` (2026-10-06)

`chain-recovery` is headers, `home-only` and compress. `home-only` is
`${LAN_SUBNET}` alone.

**Why.** The recovery tools ask for no second factor, so that they work while
Authentik is down (§4), so network position is all they ask for, and a WireGuard
key is not to count as that. Traefik's dashboard has no login and maps every
router, middleware and backend. AdGuard's UI rewrites every name the house
resolves. wg-easy's login is root on this Pi (wg-easy's admin account has its
TOTP on). `validate.sh` fails `chain-recovery` without `home-only`, or with
`lan-only`, `admin-only` or `authentik`. It fails a `home-only` missing part of
the LAN or reaching into `${WG_SUBNET}` or past the LAN, and the `dashboard`,
`adguard` and `wireguard` routers on any other chain.

**What a naive change would break.** On `chain-internal` they hand a key on a
phone the service map and root's login page. Behind Authentik, an identity
outage becomes unrecoverable (§4). From away, the way back while Authentik is
down is the house.

### The VMs are refused the recovery tools (2026-10-06)

`recovery-refused` answers every request a VM that `.env` names in a `VM_*_HOST`
sends to `traefik.`, `dns.` or `vpn.${DOMAIN}` with Traefik's own 418, on
`noop@internal` at priority 500, above the tools' routers and below the
outpost's 1000.

**Why.** `home-only` admits the VMs, which are on the LAN, and they run what
answers the internet, the media VM's download clients above all. None needs a
recovery tool. `ClientIP` reads the connection's own address, as `home-only`
does, never a header, and netavark keeps the VM's address through the
published 443. A `home-only` narrowed to the LAN but the VMs would say the
same as a list of ranges computed from three values, which every reader and
check of it would have to recompute.

`validate.sh` requires, on each tool's hosts, a router on `noop@internal` that
takes every request any VM sends, whatever its path, method and headers, with
nothing at or above it but another refusal or Authentik's own routes, and every
other LAN address it probes reaching the tool's own router. It reads its VMs
from the one list invariant 15 ties to `.env.example`. Through Traefik, the VMs
got 418 on all three hosts whatever headers named another address, while the
addresses either side of them reached the tools.

**What a naive change would break.** Traefik drops the whole router over an
address it cannot parse, `ClientIP(\`media.lan\`)` say, which `make validate`
fails, and every VM reaches the tools again. A refusal wider than the VMs takes
the recovery tools from the house. One ranked below a tool's router, or a route
added above it, hands them back.

### Proxmox is on `chain-admin` (2026-10-03)

**Why.** Authentik runs on the Pi, so a Proxmox outage never blocks signing in,
and Proxmox is no recovery tool and does not qualify for §4's exemption. It
manages the whole virtualisation estate.

**What a naive change would break.** On `chain-internal`, the hypervisor is
reachable from any LAN device with no authentication.

### No path of the media APIs is exempted from forward auth (2026-10-03)

**Why.** Every exempted prefix is trusted to the application and drifts between
releases. A provider answers for a whole host, so every route to it shares one
application and its bindings: a path on a looser chain beside a `chain-admin`
route answers more of the LAN, and the household binding it seems to need opens
the admin route too.

`validate.sh` fails one, reading each rule as Traefik matches it. `Host` ignores
case and takes a `*.` as one label. `HostRegexp` is a search. `&&`, `||` and `!`
count as written. A rule that names no host, negates one or adds a path with
`||` therefore answers every name. One it cannot parse counts as answering every
name too. Authentik's outpost prefix on `chain-identity` is the one route
allowed on every host.

**What a naive change would break.** An exemption creates an unauthenticated
surface that grows silently. `pve.${DOMAIN}/novnc` on `chain-authenticated`, for
a client that cannot sign in, puts Proxmox one binding away from the household.

### The apps VM's utilities are on `chain-household` (2026-10-09)

Their applications are bound to no group.

**Why.** SearXNG, BentoPDF, IT-Tools, CyberChef, PrivateBin, ConvertX and
changedetection.io are the household's, so anyone who can sign in passes, as at
Homarr's edge. None has a sign-in of its own but changedetection.io's password,
so forward auth is what keeps them from every appliance on the LAN.
`chain-internal` would hand them to it. `validate.sh` fails ConvertX's route on
any chain but `chain-household` or `chain-admin`, since ConvertX converts for
whoever reaches it.
`chain-authenticated`'s rate limit answers part of a single-page app's first
load 429 (`chain-household` has no rate limit and no CrowdSec), and
`chain-admin` refuses the household outside `${ADMIN_SUBNET}`.

Each slug is its host's first label (`search`, `pdf`, `tools`, `chef`, `paste`,
`convert` and `watch`), and `make invite` lists them, since it names every route
bound to no group. ConvertX makes its first account at `/setup` whatever its
settings say, and changedetection.io asks for no password until one is set, so
the apps VM makes both from its `.env` as each comes up, before any member who
passes forward auth could claim either (its `docs/decisions.md`).

**What a naive change would break.** On `chain-internal`, every LAN device
reaches a search engine, a PDF toolkit, a converter and a paste service that ask
nobody. On `chain-authenticated`, a cold load is cut short by 429s. Bound to a
group, they leave out every member `make invite` adds.

### The couple's apps are on `chain-personal` (2026-10-09)

`chain-personal` is a chain of its own with `chain-household`'s composition,
rather than `chain-household` with bindings. Dawarich's pages are on
`chain-personal-map`, `chain-personal`'s with a policy behind it, held the same
way (Dawarich, and what its pages may ask of others).

**Why.** The two chains admit the same range in the same way, and only the
binding to `personal` sets the couple's apps apart (§4). A distinct name is what
lets `validate.sh` hold every route on it to that binding, and every route to
`${VM_PERSONAL_HOST}` to it or `chain-admin`, but the three on `chain-internal`
that invariant 14 names, as invariant 12 does for `chain-admin`. On
`chain-household`, a personal app that had lost its binding would read exactly
like Homarr's, unbound by design. `validate.sh` holds the two compositions
equal, so a fix to one cannot leave the other judged under a range or a limit it
was never meant to have. Each was planted, a rate limit added, forward auth
removed, an application unbound or bound to another group and a router moved,
and each failed it.

**What a naive change would break.** On `chain-household`, the couple's routes
stay safe only while every binding survives every edit, with nothing to fail the
one that does not. A narrower range on `chain-personal`, `admin-only` say,
refuses the couple from their own phones.

### `security-headers` empties `CF-Connecting-IP` and `Forwarded` (2026-12-25)

`security-headers`, and so `security-headers-sameorigin`, sets
`CF-Connecting-IP` and `Forwarded` to an empty value on every request, which
Traefik takes as removing them.

**Why.** Traefik replaces `X-Forwarded-For` and `X-Real-Ip` with the address it
was reached from, since no entry point trusts another's, but passes any other
header as sent. No Cloudflare stands in front of this gateway, and nothing here
sends `Forwarded`, RFC 7239's one header for what the `X-Forwarded-` ones say,
so no request carries either honestly.

- openNutrition, behind `TRUST_PROXY`, reads `CF-Connecting-IP` before either of
  Traefik's (`clientIp` in `src/server/http.ts` at 0.3.2), so a caller naming a
  new address each time passed its throttles on sign-in, sign-up and the pairing
  code. Through Traefik v3.8.1, with the header emptied, ten wrong pairing codes
  answered 401 and the eleventh 429, and without it twelve with new values each
  answered 401 (docs/records.md).
- Rack, under Dawarich, reads `Forwarded` before Traefik's (`forwarded_priority`
  in `lib/rack/request.rb` at 3.2.9), and takes the client's address, the host
  and the scheme from it. Dawarich counts its limits by that address.

Every chain carries one of the two middlewares, so no app here is told either
header. `make validate` fails a `security-headers` that keeps one, or a chain
without it.

**What a naive change would break.** Without `CF-Connecting-IP` emptied, anyone
on the LAN or the tunnel guesses openNutrition's pairing codes without limit,
and whoever passes forward auth its passwords. Without `Forwarded` emptied, a
caller names a new address at each try and passes Dawarich's limits on
sign-ins, codes and the phrases that guard what a partner shared.

### IT-Tools is framed by its own origin (2026-11-30)

Its router is on `chain-household-sameorigin`, `chain-household`'s middlewares
with `security-headers-sameorigin` in place of `security-headers`, which differs
in one header: `X-Frame-Options: SAMEORIGIN` for `DENY`.

**Why.** `security-headers` sends `X-Frame-Options: DENY` on every route,
replacing an app's own value. IT-Tools' visual subnet calculator loads a page of
its own in a frame, with no `frame-ancestors` to override the header, so it drew
nothing. `SAMEORIGIN` lets `tools.${DOMAIN}` frame itself and nothing else frame
it, a page on another of the household's hosts included. BentoPDF needs nothing,
since it sends `frame-ancestors 'self'`, which browsers honour over the header.
The variant is a chain of its own, not a header middleware beside the chain,
because a router's one middleware is its chain (invariant 2).

One other loss is accepted: SearXNG's OpenSearch add and suggestions, for which
no route is carved out of forward auth.
`make validate` fails the variant unless it is `security-headers` but for that
header, the chain unless it is `chain-household`'s with the variant in its
place, and any router on it but `it-tools`.

**What a naive change would break.** Another router moved onto the chain lets
that app be framed by its own pages, a defence against clickjacking given up for
a feature it may not need. Changing `security-headers` alone leaves the variant
behind, which `make validate` refuses.

## The household's routes

### Jellyfin stays off forward auth and signs in by OIDC (2026-10-03)

Jellyfin signs in through Authentik by OpenID, not by forward auth. Its router
is on `chain-internal`'s middlewares with one header changed (Jellyfin is framed
by its own origin).

**Why.** Forward auth breaks clients that are not browsers. The media VM's SSO
plugin takes the Authentik sign-in, second factor and all, in a browser, and a
television or phone app signs in by Quick Connect, approved from that session.

**What a naive change would break.** On `chain-authenticated` or `chain-admin`,
every television and mobile client breaks.

### Jellyfin is framed by its own origin (2026-12-05)

Its router is on `chain-internal-sameorigin`, `chain-internal`'s middlewares
with `security-headers-sameorigin` in place of `security-headers`, as IT-Tools'
is on `chain-household`'s (IT-Tools is framed by its own origin).

**Why.** After Authentik, the page the SSO plugin serves at
`/sso/OID/redirect/authentik` frames Jellyfin's own web client at
`media.${DOMAIN}` and waits for it to write the session before it finishes the
sign-in. Under `X-Frame-Options: DENY` the browser refuses that frame, and every
browser's sign-in stopped on the plugin's page, though Authentik had signed the
person in. In the sandbox on 2026-12-05 it stopped there on `chain-internal` and
passed on the variant (media/docs/records.md). A television or phone app signs
in by Quick Connect, which frames nothing. `SAMEORIGIN` lets `media.${DOMAIN}`
frame itself and no other origin frame it, `requests.${DOMAIN}` included.

**What a naive change would break.** Back on `chain-internal`, every browser's
sign-in stops on the plugin's page. `make validate` fails Jellyfin on any chain
but this one, the chain unless it is `chain-internal`'s with the variant in its
place, and any router on it but `jellyfin`. The media VM's `make smoke` fails a
gateway that refuses the frame.

### Jellyfin's first run is refused at the gateway (2026-12-25)

`jellyfin-refused`, on Traefik's `noop@internal` and `chain-internal` at
priority 500, answers 418 at `media.${DOMAIN}` to `/Startup` and everything
under it, in any case.

**Why.** Until its wizard is complete, Jellyfin's startup API gives the
administrator's name and password to whoever sets them first
(`StartupController.cs` at v12.4). The media VM's `jellyfin` step completes the
wizard on the VM's own port, seconds after the install starts Jellyfin. But a
Jellyfin whose configuration is lost later starts at its wizard again, and until
that step runs, the first phone or television to ask would choose the account
Seerr, Homarr and the plugins trust. No page here needs the wizard, as none
needs Aurral's onboarding or Audiobookshelf's `/init`.

**What a naive change would break.** Dropping `jellyfin-refused`: as above. A
rule without `(?i)` or `(/|$)`: a spelling in another case reaches Jellyfin, or
a path of its own that starts the same is refused. Setting Jellyfin up again
from a browser cannot work through the gateway: `make jellyfin` on the media VM
does it. `make validate` walks refused spellings and Jellyfin's own pages, API
and sign-in against the routers, and `make smoke` asks two spellings from the
Pi.

### Homarr is behind forward auth as well as its own sign-in (2026-10-04)

Homarr, the household's dashboard at `mediahub.${DOMAIN}`, is on
`chain-household`, behind forward auth as well as its own sign-in through
Authentik. Its forward-auth application, `mediahub`, is unbound and hidden.

**Why.** Homarr is used in a browser, and both layers are the same Authentik
identity, second factor and all, so neither reason that keeps Jellyfin and Seerr
off forward auth applies. With forward auth, no board answers anyone Authentik
has not signed in, whatever Homarr's settings or a release's defaults say.
Homarr's anonymous procedures answer no one who reaches it through Traefik
without signing in, and its MCP endpoints no one at all (Homarr's MCP endpoints
and API-key requests are refused). The containers beside it on the media VM's
`media_ingress` and `media_apps` reach them directly.

The application is unbound, as the DMZ API's is: anyone who can sign in passes
the edge, and Homarr's own sign-in decides who gets a board. Binding it would
admit no one fewer, since every invitation lands in `jellyfin-users`, and would
drop `mediahub.${DOMAIN}` from `make invite`'s list. `meta_hide` keeps it out of
the library. Like every media route it exists whatever the VM's profiles, and
answers 502 while Homarr is off. Its monitor waits for `homarr` in
`MEDIA_PROFILES`.

**What a naive change would break.** Without forward auth, every board is left
to Homarr's own settings, on the whole LAN. Binding the application to
`gateway-admins` alone, as a `chain-admin` one is, refuses the household.

### Homarr is at `mediahub.${DOMAIN}`, and `home.${DOMAIN}` is routed nowhere (2026-10-05)

**Why.** The media server's dashboard has an address of its own rather than
`home`, which reads as the household's home page and is left free. `mediahub`
sits beside `media` (Jellyfin) and `requests` (Seerr). The wildcard certificate
and AdGuard's `*.${DOMAIN}` rewrite cover it unchanged. The name is spelt in
both Homarr routers, the forward-auth provider's host, its application's slug,
the client's redirect URI, `validate.sh` and `client-check.sh`. It is also spelt
in the media VM's `AUTH_LOGOUT_REDIRECT_URL`. `make invite` lists it from the
provider.

An application holds its provider alone, so `access.yaml` deletes the old
application, slug `home`, with a `state: absent` entry before the new one claims
the provider. Where it never existed, the entry does nothing. Without it,
Authentik refuses the whole file ("Application with this provider already
exists") and keeps what it had.

**What a naive change would break.** A rename in one place only breaks sign-in:
a redirect URI other than the route's host fails every sign-in, and a sign-out
sent to another host ends no session. `make validate` fails the first and, with
media/ beside, the second. Dropping the `absent` entry before every install has
applied it is refused as above, and so is reverting the rename as it stands,
since a revert needs an `absent` entry for `mediahub`.

### Homarr signs in through its own OpenID client (2026-10-04)

The client, `homarr`, takes upstream's `openid` and `profile` scopes and no
e-mail, and is bound to `jellyfin-users` and `gateway-admins`, the groups Homarr
gives boards to.

**Why.** Homarr keeps an OpenID account apart from a local one of the same name,
finding it by provider, so upstream's profile scope needs no `sso-` prefix. At
each sign-in it puts the account in the Homarr groups the ID token's `groups`
claim names, which upstream's profile mapping emits by name and Authentik puts
in the ID token by default. There is no e-mail scope, since Homarr would list
every account's address to every signed-in user, and nothing here uses it. The
two bindings give a Homarr identity to the household and the administrators
alone, and the forward-auth application stays unbound.

The secret, `HOMARR_OIDC_CLIENT_SECRET`, goes everywhere Jellyfin's does. It is
derived from `MEDIA_SSO_SEED` (Each VM's client secrets are derived from one
seed), `make validate` requires it and holds it to `[A-Za-z0-9._~-]{32,}`, only
the worker is given it, and the media VM derives the same value as its
`HOMARR_SSO_CLIENT_SECRET`. `make validate` fails a redirect URI other than
`strict https://mediahub.${DOMAIN}/api/auth/callback/oidc`, no router on
`mediahub.${DOMAIN}`, and an application bound to no group or to anything but
groups. With media/ beside, it fails a client ID or secret that differs there, a
group its `config/static/homarr/dashboard.yaml` names that the client does not
admit or the reverse, an `AUTH_OIDC_ISSUER` that is not this application's, and
an `AUTH_LOGOUT_REDIRECT_URL` that is not the outpost's `sign_out` on the host
the redirect URI names. `make smoke` compares the live client as it does
Jellyfin's.

**What a naive change would break.** The e-mail scope lists every member's
address to every signed-in Homarr user. A group bound here and not declared in
Homarr signs people in to no board, and one declared there and not bound here is
empty for good, and `make validate` fails both. Unbinding the application gives
everyone who can sign in a Homarr account.

### Homarr's MCP endpoints and API-key requests are refused (2026-10-04)

At `mediahub.${DOMAIN}`, `homarr-refused`, on Traefik's `noop@internal` and
`chain-internal`, refuses Homarr's MCP endpoints, their discovery documents and
any request carrying an `ApiKey` or `Authorization` header.

**Why.** Homarr's MCP OAuth turns any session that reaches it, and clicks
through one consent page, into a lasting API key, with no switch to turn it off.
`/api/mcp/oauth/register` takes any client and any http(s) redirect without a
session. `GET authorize` sends a signed-in browser to Homarr's consent page,
whose approval redirects there with a code, and `token` then writes an ordinary
API key for that user. Homarr accepts the key on tRPC, REST and MCP, ahead of
the cookie, with the user's rights as Homarr last read their groups, which it
does only at an OpenID sign-in. So a `gateway-admins` member led to an authorize
URL, one click on, would hand `integration-interact-all` to whoever holds the
redirect, and any member could keep a key past the media VM's 12-hour session
and past their removal from `jellyfin-users`.

The consent page itself is not refused: it needs a pending request, which only
the refused `authorize` makes, and shows an error without one. A register
reaches Homarr without the router and gets 418 with it. So do `//` and `%6D`
spellings, an `ApiKey` or `Bearer` header in either case of its name and
`/.WELL-KNOWN/`, which Next.js rewrites whatever the case. Homarr's own pages
and tRPC still answer. The latest run is in docs/records.md, under The routes
the apps keep to themselves. No page Homarr serves asks for any of these, and
the media VM's `homarr.sh` asks the VM's own port.

The router is on `chain-internal`, because nothing reaches a backend. A LAN
client then sees the 418 with no session, which `scripts/client-check.sh` asks
for. `make smoke` asks it from the Pi too, whose own probe arrives as
`${PI_LAN_IP}`, which `lan-only` admits. It sends a registration, a request for
the discovery document and one with an `ApiKey` header. It fails any answer but
418, naming what that answer means. `make validate` reads each router's rule and
priority as Traefik does. It fails a register, authorize, consent, token or
discovery request, or one with either header, that reaches anything but
`noop@internal` ahead of Homarr's router. It also fails Homarr's own pages or
sign-in refused. The router is `unmonitored`, with nothing behind it.

**What a naive change would break.** Removing the router, or ranking it below
`homarr`, whose priority is its rule's length, gives every account that can sign
in a way to an API key that never expires. An MCP client for Homarr through
`mediahub.${DOMAIN}` is not offered.

### Homarr's sign-out leaves Authentik's session (2026-11-30)

**Why.** Authentik's session is the household's single sign-on, and ending it
from one app would sign the member out of every app and ask the second factor
again at each. The page Homarr's sign-out lands on offers "Log out of authentik"
for a shared device. A member removed from `jellyfin-users` keeps their board
until Homarr's 12-hour session ends, and a lapsed outpost session turns a
board's fetches into redirects until a reload, both accepted with it.

**What a naive change would break.** Sending Homarr's sign-out to Authentik's
own ends the member's every session at every Homarr sign-out.

### Ghostfolio's token sign-in and every route that makes a token are refused (2026-12-18)

At `wealth.${DOMAIN}`, `ghostfolio-refused`, on Traefik's `noop@internal` and
`chain-internal` at priority 500, refuses `/api/v1/auth/anonymous` by any
method, and `POST` to `/api/v1/user`, `/api/v1/user/access-token` and
`/api/v1/users/<id>/access-token`, each in any case, with or without a trailing
slash.

**Why.** Ghostfolio signs in whoever posts an account's security token to
`/api/v1/auth/anonymous` as that account, and `ENABLE_FEATURE_AUTH_TOKEN` hides
only the form. Behind forward auth that is any member of `personal`, so either
partner could sign in as the other, around the account's own sign-in through
Authentik, wherever a token was made. The other three routes make one. The
anonymous sign-up, `POST /api/v1/user`, makes an account and hands back its
token, and the two `access-token` routes issue an account a new one, its own
and, for an administrator, any account's (`user.controller.ts` and
`users.controller.ts` at 3.108.0). The administrator's route has been under
`/api/v1/users/` since 3.96.0, and 3.106.0 removed the one under
`/api/v1/user/` that the refusal named until 2026-12-18.
Sign-up stays on in Ghostfolio, since its OpenID sign-in makes a partner's
account only while it is (personal/docs/decisions.md), so with the anonymous
sign-up refused here, a first sign-in through Authentik is the one way an
account is made. Nothing the couple use asks for any of the four: they sign in
through the `ghostfolio` client, and the personal VM's `make smoke` fails an
account holding a token.

The rule is `PathRegexp` with `(?i)` because Express, under NestJS, matches a
route in any case and with a trailing slash, and none of the four has another
address. The user routes are refused for `POST` alone, so that reading the
account and changing its settings, `GET /api/v1/user` and
`PUT /api/v1/user/setting`, and an administrator's list and removal of
accounts under `/api/v1/users/`, still reach Ghostfolio. Through Traefik on the
rendered router, beside a `ghostfolio` router, every refused spelling answered
418, through `//`, `/./`, `%61` and a query too, which Traefik cleans or decodes
before it matches. `GET /api/v1/user`, `POST /api/v1/user/<id>`, the reads and
removal under `/api/v1/users/`, a path longer than a route, the health route
and the OpenID callback reached `ghostfolio` (docs/records.md, under The routes
the apps keep to themselves). The refusal is
logged with no token in the line, since a token travels in the body.
`make smoke` asks for six spellings from the Pi and fails any answer but 418,
and `make validate` fails a spelling of the four that reaches anything but
`noop@internal`, or a page, read or OpenID route of Ghostfolio's that does. The
router is `unmonitored`, with nothing behind it.

**What a naive change would break.** Removing the router, or ranking it below
`ghostfolio`, lets either partner sign in as the other with a token made in that
account's settings, or left there from before, and lets anyone with a `personal`
session make an account around Authentik and sign in to it by its token.
Refusing every method on the user routes refuses Ghostfolio's own settings page.

### Inbox Zero's webhooks, schedules and unused features are refused (2026-12-01)

At `inbox.${DOMAIN}`, `inbox-zero-refused`, on Traefik's `noop@internal` and
`chain-internal`, refuses by any method and in any case: `/api/google/webhook`,
`/api/watch/all`, `/api/ai/digest`, `/api/digest-preview`,
`/api/follow-up-reminders`, `/api/meeting-briefs` and the booking pages under
`/book`. It also refuses everything under `/api/cron/`, `/api/resend/`,
`/api/automation-jobs/`, `/api/outlook/`, `/api/slack/`, `/api/teams/`,
`/api/telegram/`, `/api/mcp/`, `/api/apple/`, `/api/stripe/`,
`/api/lemon-squeezy/`, `/api/v1/`, `/api/sso/`, `/api/mobile-review/` and
`/api/public/`, and its SSO plugin's registry of providers and SAML:
`/api/auth/sso/register`, `providers`, `get-provider`, `update-provider`,
`delete-provider`, `request-domain-verification`, `verify-domain` and everything
under `saml2/`.

**Why.** Only the personal VM's relay calls the webhook and scheduled routes, on
that stack's own network, with the webhook's token or the cron secret
(personal/docs/decisions.md). Through here they would be reached by whoever
holds a `personal` session, to guess at a token, and nothing here ever posts a
notification. The rest serve what the image is built without or the stack
switches off: Microsoft's mail, the chat and MCP integrations, the external API,
single sign-on, digests, follow-up reminders, meeting briefs, booking links and
billing (personal/docs/03-services.md). The plugin's registry is the personal
VM's to write, at Inbox Zero's every start, and today it answers a session
Forbidden or fails, as Inbox Zero's table of providers holds no owner: refused
here, a release that adds one does not open it. Its sign-in,
`/api/auth/sign-in/sso`, and its return, `/api/auth/sso/callback/authentik`,
stay open. Refused here, each answers 418 rather than an error page of a feature
that is not there, and a later image that turns one on stays unreachable until a
decision opens it. Next.js matches a path's case exactly, so the rule's `(?i)`
only widens the refusal.

`make validate` reads 45 spellings against the routers: every refused path, and
Inbox Zero's pages, the household's sign-in page, its health, its sign-in
through Authentik and its return, Google's sign-in callbacks, the calendar's
among them, the linking of a mailbox, `/api/watch`, `/api/user/me`,
`/api/user/meeting-briefs`, `/api/ai/models` and `/bookshelf` reaching its own
router. `make smoke` asks for four from the Pi and fails any answer but 418. The
router is `unmonitored`, with nothing behind it.

**What a naive change would break.** Removing it, or ranking it below
`inbox-zero`, opens the relay's routes to every signed-in session, each one
secret away from posting notifications or running the scheduled work, and the
routes of the features switched off to whatever a later image does with them.

### Nametag's scheduled, billing, app and password routes are refused (2026-12-02)

At `circle.${DOMAIN}`, `nametag-refused`, on Traefik's `noop@internal` and
`chain-internal` at priority 500, refuses by any method and in any case
everything under `/api/cron/`, `/api/dev/`, `/api/billing/` and
`/api/auth/native/`. It also refuses `register`, `forgot-password`,
`reset-password`, `verify-email`, `resend-verification` and `check-verification`
under `/api/auth/`, each alone or followed by `/`.

**Why.** The scheduled calls and `/api/dev/clear-rate-limits` take Nametag's
cron secret as a bearer token alone, and only the personal VM's timer makes
them, inside Nametag's own container, never through here
(personal/docs/decisions.md). Billing serves its hosted service alone. The
native apps' sign-in mints device sessions whose refresh tokens outlive the
Authentik session they began in. Password sign-in is off, so its sign-up, reset
and verification serve nothing.

Next.js matches a path's case exactly, so `(?i)` only widens the refusal. Each
name ends at `/` or the path's end, so `/api/auth/registered-devices` stays
Nametag's. At 500 the router ranks above Nametag's own, whose priority is its
rule's length, and below the outpost's 1000. `make validate` reads 28 spellings
against the routers, 13 refused and 15 of Nametag's own. `make smoke` asks for
five from the Pi and fails any answer but 418. The router is `unmonitored`, with
nothing behind it.

**What a naive change would break.** Removing it, or ranking it below `nametag`,
opens the scheduled calls to every signed-in session, one secret away from
sending the reminders or emptying the trash, and gives a phone a session
Authentik cannot end.

### openNutrition's AI settings and device sign-in are refused (2026-12-08)

At `nutrition.${DOMAIN}`, `opennutrition-refused`, on Traefik's `noop@internal`
and `chain-internal` at priority 500, refuses by any method and in any case
everything under `/api/v1/admin/ai` and `/api/v1/auth/device-code`, each alone
or followed by `/`.

**Why.** openNutrition's AI would send the couple's meal photos and words to a
model's provider. The VM sets `AI_PROVIDER=none`, but the admin's AI settings
are kept in its database and outrank it (`loadAiConfig` at 0.3.2), so one save
there would undo it. The sign-in by one-time code for another device serves the
phone apps, none of which passes forward auth, and would mint a session on a
code typed in a browser that had.

Next.js matches a path's case exactly, so `(?i)` only widens the refusal. At 500
the router ranks above openNutrition's own two and below the outpost's 1000.
`make validate` reads 27 spellings against the routers: 7 refused, 4 for
openGym's web app and 16 behind forward auth. `make smoke` asks for four from
the Pi and fails any answer but 418. The router is `unmonitored`, with nothing
behind it.

**What a naive change would break.** Removing it, or ranking it below
`opennutrition`, lets one save by the admin send the couple's meals out, and
gives a phone a session Authentik cannot end.

### openNutrition's routes for openGym's web app skip forward auth (2026-12-08)

At `nutrition.${DOMAIN}`, `opennutrition-integration`, on `chain-internal` at
priority 400, takes `GET` and `OPTIONS` of `/api/v1/integration/summary` and
`POST` and `OPTIONS` of `/api/v1/integration/pair/redeem`, each by its exact
path. Every other path and method there passes forward auth on
`chain-personal`, and its access log is kept.

**Why.** openGym's web app at `gym.${DOMAIN}` calls both from the partner's
browser, to link the two apps and to show the day's meals. Each is a call across
origins with no cookie, and its preflight carries none either, so forward auth
would answer it with a redirect to Authentik that no fetch follows. Each takes
openNutrition's own credential alone. The redeem takes a one-time code that
lasts ten minutes, wrong ones refused ten to an address each 15 minutes. The
summary takes a token with `summary:read` alone, which reads the day's totals,
protein meals, body weight and fasting timer and is refused on every other
route. openNutrition answers both for openGym's origin alone
(`INTEGRATION_ORIGINS` on the VM), and `chain-internal` keeps both to the LAN
and the tunnel. Unlike the carve-outs that One route alone is carved out of
forward auth for a client that is not a browser refuses, the caller is a
browser, and each path is a credential check of openNutrition's own that answers
nothing without one.

**What a naive change would break.** A prefix in its rule hands the rest of
`/api/v1/integration/`, the link to openGym among it, to whatever openNutrition
answers there with no session. Moved onto `chain-personal`, the router stops
every partner's openGym reading their meals, which `make smoke` reports.

### A phone reaches Dawarich by its key, on a list of paths (2026-12-25)

At `places.${DOMAIN}`, `dawarich-api`, on `chain-internal` at priority 600,
takes a request that carries 64 lower-case hexadecimal characters, the form of
Dawarich's keys, as `Authorization: Bearer` or in the address as `api_key`. It
takes `POST` of the uploads its rule names, `GET` and `HEAD` of the reads, and
`GET` and `HEAD` of `/api/v1/health` with no key. Every other request with a key
is `dawarich-refused`'s, and every request without one passes forward auth.
docs/04-services.md, The one API that passes the sign-in, says what this leaves
an app on a phone without.

**Why.** Dawarich is of no use unless a phone can tell it where it is, with
nobody there to sign in. Each such request carries a credential of the account's
own, 256 random bits that Dawarich made and its owner can replace, which
Dawarich judges before it reads or writes anything. `chain-internal` holds the
route to the LAN and the tunnel. Three other ways were weighed:

- An app password of Authentik's, sent as Basic credentials. It passes no second
  factor, so the outpost is never sent `Authorization` here (The outpost is
  never sent `Authorization`), and that header is where a phone puts Dawarich's
  key.
- A secret of the gateway's beside the key, in the path as the bills' calendar
  has it or in a header of its own. Each phone would hold two secrets for one
  account, and the second would say nothing that the first does not.
- The whole of `/api/v1/`, trusted to the key. With it a key deletes points, or
  the account and its history for good, adds an address that is then told of
  each place reached and left, or ends the app by a call that reads every
  position there is. Each release may add to that.

So the rule names exact paths, of which none deletes or changes what is there,
as the pages do that behind the sign-in. It leaves out
`countries/visited_cities`, three calls of which over ten years of positions
ended Dawarich, `maps/hexagons`, which answers for a shared month with no key at
all, and what no phone's app was found to ask. `/api/v1/health` passes with no
key because an app asks it before it holds one, and says that the server is up
and its version.

The router judges the form of the key and Dawarich the key itself, so a wrong
one of the right form is answered 401 by Dawarich. Nothing counts wrong keys,
which 256 bits do not need. The router has a service of its own in
`personal-polled.yaml.tmpl`, since the waker counts by service (A route devices
poll wakes nothing). `make validate` reads the rules as Traefik does, asks every
route Dawarich has under `/api/v1` by every method and with the key in each
place, and fails one that reaches the wrong router. `make smoke` asks for the
refusals from the Pi. Traefik at the pin was asked all of it too
(docs/records.md).

**What a naive change would break.** `PathPrefix` in the rule is the third way
above. A rule without the key's form lets a request pass for saying `Bearer`,
and forward auth then guards nothing the rule names. The router moved onto
`chain-personal` ends every upload at a redirect to a page, and nothing on the
phone says why its history stopped.

### Dawarich's first-run page, and a key anywhere else, are refused (2026-12-25)

At `places.${DOMAIN}`, `dawarich-refused`, on Traefik's `noop@internal` and
`chain-internal` at priority 500, refuses three things. One is `/setup`, by any
method, in any case and alone or followed by `/` or `.`. The second is every
method but `GET` and `HEAD` at `/api/v1/users/me` and under it. The third is any
request with `api_key` in its address or `Bearer` in its `Authorization` that
`dawarich-api`, above it at 600, did not take.

**Why.**

- `/setup` makes whoever opens it first Dawarich's administrator, who can open
  everyone's key. The VM shuts it before its server listens
  (personal/docs/decisions.md, Dawarich signs in through Authentik alone, its
  first-run page shut by its own command), and this holds if that ever fails.
  Rails takes a format on any route, so `/setup.json` is the same page.
- `DELETE /api/v1/users/me` with a key deletes the account and everything in it,
  and asks nothing first. Rails also takes a method from a `POST`'s body, and a
  key from it, so every method but a read is refused there, whatever comes with
  it.
- Forward auth answers a request without a session by a redirect to Authentik,
  whose address holds the address asked for. With a key in that, the log of
  Authentik's route and the archive would hold the key. Traefik's own refusal
  holds nothing.

The router writes no access log for the same reason, so a path an app asks for
in vain shows as a 418 in the app and nowhere else. Its priority is above
Dawarich's own routers', which is their rule's length, and below the outpost's
1000. It is `unmonitored`, with nothing behind it.

**What a naive change would break.** Without the third part, an app that asks
for a path not on the list writes its account's key to the archive. An access
log on this router does the same. Ranked above `dawarich-api`, it refuses every
upload.

### Dawarich, and what its pages may ask of others (2026-12-25)

Dawarich's pages are on `chain-personal-map`, `chain-personal`'s middlewares and
then `dawarich-csp`, a `Content-Security-Policy` that lets a page ask
`https://tyles.dwri.xyz` and `https://protomaps.github.io` and no other site.
The page that shows a key, `/settings/api_key`, is `dawarich-key`'s, on plain
`chain-personal`.

**Why.** The browser draws the map from tiles, and Dawarich ships with its
authors' own server for them and with Protomaps' pages for the lettering and the
signs. Elsewhere the estate serves such things itself (the estate's
docs/decisions.md, Patched upstream images are kept). Tiles take a copy of the
world's map, a server for it and a job that keeps it current, for two people,
and a proxy for the authors' server would ask it for the same tiles from the
same address of the house's. So those two learn that address and which parts of
the map are looked at, which says much about where the couple have been, and
nothing of the positions drawn over it (personal/docs/02-install.md, section
10).

Dawarich's own policy names whole schemes and only reports
(`content_security_policy.rb` at 1.26.1), and its pages would ask others too:
`cdn.jsdelivr.net` for the list of emoji a tag is given one from, and
`my.chibichange.com` for a script of the authors' that shows their news in the
page. This policy is enforced and names neither. The list of emoji stays empty,
a tag keeps the one Dawarich gave it, and no script of anyone else's runs beside
the couple's history. Script written into a page stays allowed, as Dawarich's
own buttons are written so. The policy therefore bounds where a page that was
tampered with could send what it reads, and not whether its script runs.
`form-action` names Authentik, where the button to sign in is sent on to.

A router may name one chain and `wake` (invariant 2), so the policy is in a
chain of its own rather than beside `chain-personal`. Traefik sets the header
over any the app sent. Dawarich answers the page that shows a key with a
stricter one that runs no script at all, so that page keeps its own by a router
without this. What a phone is answered draws no page and carries none.

A partner who names another source for the tiles, in the map's settings, sees no
map until `connect-src` in `middlewares.yaml.tmpl` names it too, and
`MAP_POLICY` in `scripts/validate.sh` with it. `make validate` fails any other
text, any other difference from `chain-personal` and any router on the chain but
`dawarich`.

**What a naive change would break.** `https:` in `connect-src`, to save naming a
source, lets a tampered page send everything it can read to any site. The policy
on `dawarich-key` as well replaces the stricter one where the key is shown. The
pages back on `chain-personal` let the authors' script run in them.

### The API pages at `qbit.${DOMAIN}` and `iptv.${DOMAIN}` are refused (2026-12-01)

At `qbit.${DOMAIN}`, `qbittorrent-refused` refuses qui's Swagger UI,
`/api/docs`. At `iptv.${DOMAIN}`, `dispatcharr-refused` refuses Dispatcharr's
Swagger UI at `/api/swagger/`, its ReDoc at `/api/redoc/` and the redirects to
them at `/swagger` and `/redoc`. Both routers are on Traefik's `noop@internal`
and `chain-admin`, and match in any case, with or without a trailing slash.

**Why.** Each page loads its script and styles from `cdn.jsdelivr.net`: qui's
(`internal/web/swagger/index.html`) and Dispatcharr's, from drf-spectacular's
`SWAGGER_UI_DIST` and `REDOC_DIST` defaults (`dispatcharr/urls.py`,
`apps/api/urls.py`). No browser here reaches jsDelivr, and no page of either
app's own needs them. The schemas, `/api/openapi.json` and `/api/schema/` or
`/api/swagger.json`, still answer. On `chain-admin`, a caller outside the admin
range sees the same 403, and one without a session the same sign-in, as anywhere
else on those hosts.

**What a naive change would break.** Dropping either router serves every
administrator who opens the page a script from jsDelivr. Widening one to `/api/`
refuses the apps themselves. `make validate` walks refused spellings of each
page against the routers, and the apps' own pages and schemas too,
`/api/docsearch` among them. It fails both changes.

### `qbit.${DOMAIN}` serves qui, and qBittorrent's page when qui is down (2026-12-01)

The router `qbittorrent` forwards to a Traefik failover service,
`qbit-frontend`. Its main service is qui, qBittorrent's frontend, health-checked
at `/health` every 10 seconds. Its fallback is qBittorrent's own page.
`qui.${DOMAIN}` is routed nowhere, and qui's monitor watches the router.

**Why.** One address serves qBittorrent, whichever page answers, so a bookmark,
a tile or a habit never lands on the wrong one. qui edits qBittorrent's own
preferences, RSS and speed limits, so qBittorrent's page is needed only while
qui is off or down, and the failover serves it then without anyone choosing it.
qui signs in through one return address, which a second host would break.
`make validate` reads a failover as both its servers, so the route's monitor,
its health check and the names its services give themselves are compared as for
any route.

**What a naive change would break.** Routing `qbit.${DOMAIN}` to qui alone
leaves qBittorrent with no page while the `qui` profile is off or qui is down.
Bringing `qui.${DOMAIN}` back gives qui two hosts and one return address, so a
sign-in begun on the other host fails at the callback.

### qui signs in through its own OpenID client (2026-12-01)

The client, `qui`, takes upstream's `openid` and `profile` scopes and no e-mail,
and returns to one strict address,
`https://qbit.${DOMAIN}/api/auth/oidc/callback`. Its application is hidden and
bound to `gateway-admins` alone. The forward-auth provider of qui's old route is
declared absent, which frees its name and its application for the client.

**Why.** qui keeps one account, so whoever this client admits signs in as that
account, and the binding admits the administrators whom the route's forward auth
admits already. One Authentik session, second factor and all, then opens qui
with no password of its own. qui asks for the e-mail scope as well, which
Authentik drops, since it grants only the scopes a client maps (`check_scope` in
`providers/oauth2/views/authorize.py`). The application is hidden because the
library's qBittorrent tile opens qui already.

**What a naive change would break.** Binding the client to a household group
signs every member in to qBittorrent as its administrator. Showing it in the
library gives two tiles that open the same page.

### Aurral is at `music.${DOMAIN}` on `chain-internal`, with its onboarding refused (2026-12-08)

`aurral`, Aurral's router at `music.${DOMAIN}`, is on `chain-internal` with no
forward auth and forwards to `${VM_MEDIA_HOST}:3001`. `aurral-refused`, on
Traefik's `noop@internal` and `chain-internal` at priority 500, answers 418 to
`/api/onboarding` and everything under it, in any case and with or without a
trailing slash. `aurral-subsonic` takes `/rest` and everything under it, in any
case, for the same service and chain, and writes no access log. Uptime Kuma's
`aurral` monitor asks Aurral's `/api/health/live` while `MEDIA_PROFILES` names
`aurral`, for both routers.

**Why.** Aurral faces the household, as Jellyfin does. It signs people in
itself, through Authentik or its one local account, and its apps and Subsonic
players reach `/rest` with Aurral's credentials, which forward auth would
refuse. Its onboarding makes an administrator of whoever completes it while
Aurral has none, and links Aurral to an aurral.org account
(`backend/routes/onboarding.ts` at v3.5.2). The media VM completes it on
Aurral's own port before Aurral serves, so no page here needs it, and a database
reset there never offers it through the gateway. A Subsonic player signs every
call with its password in the query, as `p=` in the clear or `enc:` and its hex,
or as `t=`, its MD5 with the salt in `s=`, so an access log would hold it once
for each song and cover, in the log, its archive and Vector's copies. A wrong
password answers 200 with the error in the body (`backend/routes/subsonic.ts` at
v3.5.2), so CrowdSec could not tell a guess from a song in those lines anyway.

**What a naive change would break.** Dropping `aurral-refused`: a reset Aurral
hands its administration, every source's key with it, to the first visitor. A
rule without `(?i)` or `(/|$)`: a spelling in another case reaches Aurral, or a
path of Aurral's own that starts the same is refused. Folding `aurral-subsonic`
into `aurral`, or giving it an access log: each player's password lands in every
copy of the log. `make validate` walks refused spellings and Aurral's own pages,
API, sign-in and Subsonic API against the routers, holds `/rest` in any case to
`aurral-subsonic` and `/restore` away from it, and fails it with an access log.
`make smoke` asks two spellings from the Pi.

### Aurral signs in through its own OpenID client (2026-12-08)

`access.yaml` declares the client `aurral`: confidential, the one redirect URI
`https://music.${DOMAIN}/sso/callback` matched strictly, the `openid` and
`profile` scopes and `AURRAL_OIDC_CLIENT_SECRET`, derived from `MEDIA_SSO_SEED`.
Its application, in the Media group, is bound to `jellyfin-users`,
`jellyfin-admins` and `gateway-admins`.

**Why.** Aurral asks for `openid` and `profile` with PKCE and a nonce, sends its
secret by HTTP Basic and reads the groups claim again at each sign-in
(`backend/services/oidcAuth.ts` at v3.5.2). It needs no address, so it gets no
e-mail scope. It admits the household's media groups, as its own
`OIDC_ALLOWED_GROUPS` does, and makes `gateway-admins` its administrators, who
read every source's key in its settings. It keys an account on the issuer and
the subject, so a member who shares a name with its local account gets one of
their own. Signing out of Aurral ends its own session, then opens the client's
end-session page, `/application/o/aurral/end-session/`. Authentik answers with
`default-provider-invalidation-flow`, which says the member has left Aurral and
offers to end the PurpleCoral session as well. `make validate` compares the
client with the media VM's Aurral: the ID and secret, the issuer's slug, the
return address, the sign-out page, the groups it admits, its administrators and
its default role. A member in each group, and one in none, signed in through
the gateway's routes on Authentik's pin (media/docs/records.md, Aurral's
sign-in through Authentik).

**What a naive change would break.** The application bound to fewer groups than
Aurral admits: Authentik turns those members away. Bound to more: Aurral turns
them away after Authentik's sign-in. A second redirect URI: a code could be
returned elsewhere. An administrator group beyond `gateway-admins`: its members
read every key Aurral holds. No sign-out page, or another client's: signing out
of Aurral leaves Authentik's session unmentioned, and the next sign-in passes
through it unasked.

### Audiobookshelf is at `audiobooks.${DOMAIN}` on `chain-internal`, with `/init` refused (2026-12-22)

`audiobookshelf`, Audiobookshelf's router at `audiobooks.${DOMAIN}`, is on
`chain-internal` with no forward auth and forwards to
`${VM_MEDIA_HOST}:13378`. `audiobookshelf-refused`, on Traefik's
`noop@internal` and `chain-internal` at priority 500, answers 418 to `/init`,
in any case and with or without a trailing slash. Uptime Kuma's
`audiobookshelf` monitor asks Audiobookshelf's `/healthcheck` while
`MEDIA_PROFILES` names `audiobooks`.

**Why.** Audiobookshelf faces the household, as Jellyfin does. It signs people
in itself, through Authentik or its one local account, and its phone apps reach
it with its own tokens, which forward auth would refuse. Its `/init` makes a
root account for whoever asks while it has none (`server/Server.js` at v3.0.1).
The media VM makes that account on a one-off before Audiobookshelf serves, so no
page here needs `/init`, and a database reset there never offers it through the
gateway. Priority 500 keeps the refusal ahead of every other router on the host,
`audiobookshelf-token` among them, whose rule is longer than its own.

**What a naive change would break.** Dropping `audiobookshelf-refused`: a reset
Audiobookshelf hands its root account to the first visitor. A rule without
`(?i)` or the anchors: a spelling in another case reaches Audiobookshelf, or a
path of its own that starts the same is refused. `make validate` walks refused
spellings and Audiobookshelf's own pages, API and sign-in against the routers,
and `make smoke` asks two spellings from the Pi.

### Audiobookshelf's tokens in a query write no access log (2026-12-22)

`audiobookshelf-token` takes every request at `audiobooks.${DOMAIN}` with
`token` or `accessToken` in its query, `QueryRegexp` on each key with any value,
for the same service and chains as `audiobookshelf`, and writes no access log.
Uptime Kuma's `audiobookshelf` monitor names both routers.

**Why.** Audiobookshelf's web client and phone apps put the session's token in
the query of each cover, file and stream they fetch, as `?token=`, which it
reads beside a bearer header, and a sign-in through Authentik sends the browser
back to `/login?accessToken=` (`server/Auth.js` at v3.0.1). A token signs in as
its account for an hour, or for an API key's whole life, so an access log would
hold one for each cover and stream, in the log, its archive and Vector's archive
on the Pi, where only the off-box copy blanks it. A bearer header is no risk
there, as the log keeps no header but `User-Agent`. Traefik reads the query as
Go does, the key decoded and in its own case, and so does Audiobookshelf, so a
key spelt otherwise is no token to either and is logged and refused 401 as any
other request.

**What a naive change would break.** Folding `audiobookshelf-token` into
`audiobookshelf`, or giving it an access log: every listener's token lands in
the log and its archives on the Pi. A rule on the key in another case: the
tokens are logged again. `make validate` sends requests with a token in their
query, an empty one and a sign-in's among them, to `audiobookshelf-token` alone
and every other request to `audiobookshelf`. It fails the router with an access
log.

### Audiobookshelf signs in through its own OpenID client (2026-12-22)

`access.yaml` declares the client `audiobookshelf`: confidential, the redirect
URIs `https://audiobooks.${DOMAIN}/auth/openid/callback` and
`https://audiobooks.${DOMAIN}/auth/openid/mobile-redirect` matched strictly, the
`openid`, `profile` and `audiobookshelf_role` scopes and
`AUDIOBOOKSHELF_OIDC_CLIENT_SECRET`, derived from `MEDIA_SSO_SEED`. Its profile
scope is Jellyfin's, so `preferred_username` is `sso-<username>`. The scope
`audiobookshelf_role` gives `gateway-admins` the role `admin` and the media
groups, `jellyfin-users` and `jellyfin-admins`, the role `user`. Anyone else
gets none. Its application, in the Media group, is bound to the same three
groups.

**Why.** Audiobookshelf makes an account at its first sign-in under
`preferred_username`, and finds it after that by its subject alone, as the media
VM sets it. Jellyfin's scope keeps every such name apart from the local account,
which may not begin `sso-`. It reads its role from the claim it is told at each
sign-in and takes the highest of `admin`, `user` and `guest`. It turns away an
account given none (`server/auth/OidcAuthStrategy.js` at v3.0.1), so the groups
decide who administers it. Its phone apps return through
`/auth/openid/mobile-redirect`, which hands the code on to the app, with PKCE.
It needs no address, so it gets no e-mail scope. `make validate` compares the
client with the media VM's Audiobookshelf: the ID and secret, the application
`scripts/audiobookshelf.sh` names, the claim it reads and the two return
addresses.

**What a naive change would break.** The role scope dropped: Audiobookshelf
turns everyone away. `admin` for the media groups: every listener
administers it. A third redirect URI: a code could be returned elsewhere. The
application renamed alone: the issuer Audiobookshelf asks for is no longer
Authentik's, and every sign-in fails.

### The personal apps sign in through OpenID clients of their own (2026-12-02)

The personal VM's Actual, Ghostfolio, Wallos, linkding, Nametag, openGym, Inbox
Zero and Dawarich sit behind forward auth and sign in through OpenID clients of
their own: `actual`, `ghostfolio`, `wallos`, `linkding`, `nametag`, `opengym`,
`inbox_zero` (Inbox Zero signs in through its own OpenID client) and `dawarich`.
openNutrition has no OpenID sign-in at 0.3.2, so its forward-auth application,
`openNutrition`, shown in the library, is the gateway's only part in its
sign-in, and behind it each partner keeps an account of openNutrition's own.

**Why.** Forward auth decides who reaches an app, not who they are inside it,
and each partner needs an account of their own in these apps. Forward auth stays
in front all the same, bound to `personal` like the client, because what each
app leaves open to a first visitor is reached only through it: Actual's password
bootstrap when its first start could not reach Authentik, Wallos's registration
until it holds an account, which the VM's setup makes at once, openGym's passkey
sign-in, which its OpenID-only setting keeps for an administrator, and what
Dawarich shares by a link, which asks for no account. Ghostfolio's anonymous
sign-up and token sign-in are refused outright (Ghostfolio's token sign-in and
every route that makes a token are refused), and so is Dawarich's first-run
page.

Each forward-auth application is named `<App> forward auth` and hidden from the
library, as Homarr's is, since provider names are unique and the clients take
the bare ones. openGym's forward-auth provider held the bare name until openGym
signed in by OpenID, so it is declared absent before the client takes the name,
as qui's was. Each client is confidential, and its ID is its application's slug,
which fixes its issuer at `https://auth.${DOMAIN}/application/o/<slug>/`,
trailing slash included, as Ghostfolio and openGym compare it. It offers
`authorization_code` alone, since each app exchanges one code per sign-in and
keeps its own session after. It returns to one exact address
(`/openid/callback`, `/api/auth/oidc/callback`, `/index.php`, `/oidc/callback/`,
`/api/auth/callback/oidc`, `/api/oidc/callback`,
`/users/auth/openid_connect/callback`), and carries the self-signed signing key,
since Actual and linkding check the ID token's signature.

The scopes are upstream's `openid` and `profile` and one e-mail mapping,
`Personal email`, in place of upstream's, which has sent `email_verified` false
for everyone since 2025.10. Neither Wallos nor Nametag will link or create an
account without true, and an invitee types any address at enrolment, so a
blanket true would vouch for whatever was typed. The mapping returns the
account's attribute `email_verified`, which an administrator sets by hand once a
partner's address is known to be theirs.

Wallos keeps one account for the couple. Its client alone maps the scope
`wallos`, whose claim `wallos_account` is `household` for members of `personal`
and absent for anyone else, read with `ak_is_group_member`, which counts
inherited groups as a binding does. The personal VM names that claim as its
`OIDC_USER_IDENTIFIER`. openGym's client alone maps the scope `opengym`, whose
claim `opengym_groups` is `["personal"]` for members of `personal`, read the
same way, and empty for anyone else. openGym makes a profile at a first sign-in
only for someone that claim places in one of its `OIDC_ALLOWED_GROUPS`, and
upstream's profile scope lists only the groups a user is in directly. Since
linkding finds an existing account by e-mail alone, the binding is what keeps
out a household account that typed a partner's address. Dawarich finds one by
the client and the subject, and makes a new account with whatever address it is
given, so there too the binding decides who has one. Its phones hold a key of
Dawarich's and not of this client's, which outlives the group (A phone reaches
Dawarich by its key, on a list of paths).

The secrets are derived from `PERSONAL_SSO_SEED` (Each VM's client secrets are
derived from one seed). `make validate` holds each to `[A-Za-z0-9._~-]{32,}` and
requires them all. Only the worker is given them, and the personal VM derives
the same values as its `<APP>_SSO_CLIENT_SECRET`. `make validate` fails a client
also bound to `jellyfin-users`, one unbound, one offering `refresh_token`, one
returning by `regex`, one returning to a host no router takes and one returning
to a `chain-household` route. `make smoke` compares the live clients with the
declaration, as it does Jellyfin's.

With personal/ beside, `make validate` also holds each client's return path to
the one its app names in a `*_REDIRECT_URI`, `*_REDIRECT_URL` or
`*_CALLBACK_URL`, as openGym's and Dawarich's do, or else to the one it builds.
Actual builds `new URL("/openid/callback", ACTUAL_OPENID_SERVER_HOSTNAME)`.
Ghostfolio builds `ROOT_URL` + `/api/auth/oidc/callback` unless
`OIDC_CALLBACK_URL` is set. linkding, through mozilla-django-oidc, builds its
host + `LD_CONTEXT_PATH` + `oidc/callback/`. Each was read in the app's code at
its pinned tag. An app the comparison does not know is noted, not passed. A
route whose front names no client is held to the one service it depends on that
does, as openGym's web container passes `/api` to `opengym-api`.

**What a naive change would break.** Dropping forward auth leaves each app's
first-visitor door open to the whole LAN. Upstream's e-mail scope stops Wallos
signing anyone in, and a blanket `email_verified` true vouches for whatever an
invitee typed. Upstream's groups claim leaves out a partner who is in `personal`
through another group, whom openGym then refuses. Binding a client to a
household group, adding `refresh_token` or returning by `regex` fails
`make validate`. Renaming a client's slug without the personal VM's discovery
and issuer URLs fails every sign-in, which `make validate` names with personal/
beside.

### Inbox Zero signs in through its own OpenID client (2026-12-15)

The client `inbox_zero`, application `inbox-zero` in the library, returns to
`https://inbox.${DOMAIN}/api/auth/sso/callback/authentik` alone, maps upstream's
`openid` and `profile` and a scope of its own, `inbox_zero`, and is bound to
`personal`. That scope's claim `inbox_zero_email` is the account's address in
lower case, given only where the attribute `email_verified` is `true`, and
nothing otherwise. The forward-auth provider that held the bare name
`Inbox Zero` until then is declared absent first, as openGym's was, and comes
back as `Inbox Zero forward auth`, hidden from the library. The application
opens at `https://inbox.${DOMAIN}`, where the personal VM's image sends a
visitor without a session to its own page that signs in at once.

**Why.** Inbox Zero signs in by Better Auth's SSO plugin, which reads the
address from the user's details and takes it as the account's subject too, and
reads no `email_verified` from a provider (personal/docs/decisions.md, Inbox
Zero signs in through Authentik). A claim given only for a vouched-for address
keeps an invitee's typed address from making an account there, since without it
the sign-in is refused, and keyed on the address, the accounts Google's sign-in
made before are linked by the personal VM rather than left behind. The ID is the
slug with an underscore for its hyphen, since a secret's name,
`INBOX_ZERO_OIDC_CLIENT_SECRET`, holds no hyphen, and its issuer stays the
slug's. The personal VM writes the client's endpoints into Inbox Zero itself, so
the plugin's registry is refused here (Inbox Zero's webhooks, schedules and
unused features are refused).

**What a naive change would break.** Upstream's `email` claim, or the
`Personal email` scope, in place of `inbox_zero` makes an account for whatever
address an invitee typed. The client added without the absent entry finds and
changes the forward-auth provider of the same name, and the route loses its
forward auth. The slug renamed without the personal VM's `ESTATE_SSO_ISSUER`
fails every sign-in, which `make validate` names with personal/ beside.

### Every OpenID client's secret is required (2026-12-07)

Nametag's, openGym's and Dawarich's secrets are required, as the other personal
clients' are, and their provider, application and binding in `access.yaml` carry
no conditions. An install's env step derives each secret from its VM's seed, and
`make reload` derives one that an update brought before it checks anything, so
no gateway runs without them. `make nametag` adds `circle` to
`PERSONAL_PROFILES` and reloads, and `make nametag OFF=1` takes it out again,
the client staying. `make places` does the same with `places`, and also reloads
where `places` is there already and the secret is not.

**What a naive change would break.** A condition on one entry, and not on
another that names it by `!KeyOf`, fails the whole of `access.yaml`, every
other client and route with it.

### SearXNG's router writes no access log (2026-10-09)

The router `searxng` sets `observability.accessLogs: false`.

**Why.** SearXNG searches by GET, so every query is in the URL. The access log
keeps query strings for CrowdSec (Vector, not Loki or a full log stack),
archives them for `LOG_RETENTION_DAYS` and ships them off-box when
`LOG_REMOTE_URL` is set. Nothing here needs a record of the household's
searches, and CrowdSec loses little: every caller the route admits is inside
`lan-only`, which its whitelist holds, and a DMZ host refused there is still
logged on every other route it tries.

A signed-out browser is sent to
`/outpost.goauthentik.io/start?rd=<the URL it asked for>` on
`authentik-outpost`, which logs as every router does, so a search typed with no
session is logged once there. The outpost carries that URL, query and all, in
`rd` (`redirect_to_start` in `src/outpost/proxy/application/handlers/mod.rs`),
and again in the OAuth state it sends to `auth.${DOMAIN}` (`auth_start`, in the
same file). The sign-in page then holds it in `next`. The off-box copy blanks
`rd` and `next` as it blanks `state`, and the local log keeps all three, as it
keeps every query, for CrowdSec. The outpost's router serves every host and
`auth.${DOMAIN}` takes every sign-in, so both keep their logs.

**What a naive change would break.** Removing the option puts every search in
the archive, and on another host when `LOG_REMOTE_URL` is set. Turning the
access log off globally blinds CrowdSec, and loses the record, for every route.

### Actual's, Ghostfolio's and Inbox Zero's routers write no access log (2026-12-01)

The routers `actual`, `ghostfolio` and `inbox-zero` set
`observability.accessLogs: false`, as `nametag` (2026-12-02), `opennutrition`
(2026-12-08), `aurral-subsonic` (2026-12-08) and Dawarich's four, `dawarich`,
`dawarich-key`, `dawarich-api` and `dawarich-refused` (2026-12-25), do.

**Why.** Each sign-in to Actual ends at `/openid-cb?token=<session token>`, a
token that by default never expires, and each to Ghostfolio before 3.104.0
ended at `/<language>/auth/<JWT>`, valid 180 days. Vector's `remote_redacted`
blanks both on the way off-box, but the local log and its archive would keep
them, and anyone who could read `gw_logs_archive` would hold a session for each
sign-in kept there. From 3.104.0 Ghostfolio's ends at `/en/auth` with a login
code valid five minutes in the fragment, which no browser sends, but a release
taken back would put the session in the path again, and its API's paths name
the portfolio's holdings (`/api/v1/portfolio/holding/<source>/<symbol>`).
Inbox Zero's paths name the couple's
senders and threads, and Google's sign-in returns its code through them, so its
log would be a record of their mail. Nametag's searches name the people the
couple knows, and openNutrition's paths carry the days of the diary and the
barcodes and searches of what they eat. Dawarich's carry the days and places
looked at. A phone may send its key in one, a page may be left with a key in its
address, and `/auth/ios/success` carries a token that holds one for five
minutes. CrowdSec loses what it loses at
`searxng` (SearXNG's router writes no access log): every caller the routes admit
is inside `lan-only`, which its whitelist holds.

The refusal in front of Ghostfolio's token sign-in is still logged (Ghostfolio's
token sign-in and every route that makes a token are refused). The outpost's
`rd` is kept as SearXNG's section describes.

**What a naive change would break.** Removing the option puts a lasting session
for the couple's budget, or a 180-day one for their portfolio, in the archive at
every sign-in. Removing it from Inbox Zero's, Nametag's or openNutrition's
router archives a record of their mail, their people or what they eat. From one
of Dawarich's it archives where they have looked, or a key that opens all of it.

### Traefik logs what it answers itself (2026-12-25)

`accessLog.addInternals` is true, and the entry points `ping` and `web` set
`observability.accessLogs: false`.

**Why.** Traefik writes no access-log line for a router whose service is one of
its own (`noop@internal`, `api@internal`, a redirect) unless `addInternals` is
set (`shouldAccessLog` in `pkg/server/middleware/observability.go`). Without it,
the 418s of `homarr-refused` and `recovery-refused` and every request to the
dashboard would reach neither CrowdSec nor the archive. `addInternals` alone
logs `ping@internal` as well, which Traefik's own health check asks every two
minutes, and Homepage's status and Uptime Kuma's monitor ask as well. An entry
point's `observability` is the default of every router on it, `ping@internal`
included (`applyModel` in `pkg/server/aggregator.go`), so the `ping` entry
point's setting silences the health checks and nothing else. The lines carry
every field the hub's `crowdsecurity/traefik-logs` parser reads except
`ServiceAddr`, which it treats as optional.

`addInternals` would log the redirect from port 80 too, the whole address in the
line, whatever the router of that host says on 443. A phone told `http://` for
`https://` would have its key for Dawarich written to the log at every upload,
and a search or the bills' calendar's address would go the same way. So `web`
logs nothing. The address is asked again on 443, where its own router says
whether it is logged. What goes unseen is a caller on the LAN, the tunnel or the
DMZ that asks port 80 and follows no redirect, and it is told nothing but the
address it asked for.

**What a naive change would break.** Dropping `addInternals` loses the probes a
review looks for: Homarr's MCP and discovery paths, a credential sent to Homarr
and a VM asking for `traefik.`, `dns.` or `vpn.${DOMAIN}`. Dropping the `ping`
entry point's setting puts every health check into what CrowdSec parses and
Vector archives, 30 lines an hour from Traefik's own check alone. Dropping
`web`'s puts back what every router that writes no log keeps out of it, and
`make validate` fails.

## Traefik and CrowdSec

### Traefik is pinned exactly, with alias headers deleted (2026-11-03)

Traefik is pinned to an exact release by tag and digest, and every entry point
sets `aliasHeadersStrategy: delete`. The forward-auth middleware sets
`maxResponseBodySize: 65536`, and `encodedCharacters` stays at Traefik's
defaults.

**Why.** A floating tag never upgrades a cached image: an `up` reuses whatever
patch was pulled first. The exact pin is what makes an upgrade happen, and what
lets `make check-tags` report the next patch. v3.7.13 is the floor, for fixes
that reach this configuration: a rootless request-target routed and logged as
`/` while forwarded verbatim, which hid such probes from CrowdSec's path
scenarios (CVE-2026-88009), h2c upgrade smuggling (CVE-2026-88008) and request
trailers forwarded to the backend (CVE-2026-88004). The last matters where a
middleware reads the body ahead of the proxy, here the CrowdSec plugin's AppSec
read. That runs only for a source outside `clientTrustedIPs`, which `lan-only`
refuses first, so the chains close it as well, but only while those two lists
agree and no entry point trusts `X-Forwarded-For`. The latest run is in
docs/records.md, under Traefik v3.8.0.

`aliasHeadersStrategy` closes a real hole. ForwardAuth overwrites only the
dashed form of each `X-authentik-*` header, while Go treats
`X_authentik_username` and `X.authentik.username` as distinct headers, which
WSGI, PHP and CGI backends all read as `HTTP_X_AUTHENTIK_USERNAME`. A client's
`X_authentik_username: admin` would otherwise reach the backend beside the real
header. `delete` is chosen over `reject` because no registered header name uses
any other character, and a stray one should cost that header, not the request.
`global.aliasHeadersStrategy` is left unset, since every entry point names
`delete`, which `make validate` requires.

Unset, `maxResponseBodySize` lets Traefik read the outpost's answer without a
cap, and warns for every router using the middleware at every configuration
load. The value is sized from the outpost's handlers
(`src/outpost/proxy/application/handlers/`): a redirect and a 200 carry no body,
and the largest answer is an error page of about 4 KiB. It is not generous,
because Traefik allocates the whole cap, plus one byte, on every forward-auth
request (`forward.go`), so at 1 MiB a page load through `chain-admin` would
allocate a mebibyte per asset. Over the cap, Traefik answers 401, so the failure
is closed.

`encodedCharacters` allows encoded characters by default. Its start-up warning
is advice for backends that are not RFC 3986-compliant. The one path-split route
here is the outpost's prefix, whose backend is Authentik itself. Rejecting
encoded characters would change behaviour for every backend at once, none of
them tested against it, so the warning stays, once per start.

Traefik answers some requests before routing, so they reach neither the access
log nor CrowdSec: a rootless request-target gets 400, a CONNECT 501 and a
request carrying more than 500 header values 431. The CrowdSec plugin's manifest
names no runtime, so Traefik runs it on Yaegi v1 (`defaultRuntimeVersion` in
`pkg/config/static/experimental.go`).

**What a naive change would break.** Removing `aliasHeadersStrategy` "because it
only silences a warning" restores header spoofing past forward auth, and
`make validate` fails any entry point without `delete` or `reject`. `reject`
answers 400 to a client that merely sends an odd header name. A floating tag
lets an older cached patch run. With this option present, v3.7.11 refuses the
whole static configuration, which is loud and the right way for it to fail.
Relaxing the pin to v3.7.12, where the option arrived, is quiet, gives up the
fixes above and leaves the trailer path closed only by the chains. Raising
`maxResponseBodySize` costs its whole size in memory on every forward-auth
request. Setting `encodedCharacters` to `false` for hardening changes behaviour
for every routed application and needs testing against each first.

### A request may take an hour to arrive (2026-12-25)

`websecure` sets `readTimeout: 1h`, where Traefik's default is a minute.

**Why.** `readTimeout` bounds a whole request, its body included, over every
version of HTTP. At a minute it cut off a video given to ConvertX, or an ISO
sent to Proxmox through `pve.${DOMAIN}`, from any device too slow to send it in
one, as a phone over WireGuard is. On a guest's route the 502 that followed
became the waking page, as if the host were asleep. The default is there for
clients that hold connections by sending slowly. No route here is public: the
LAN, WireGuard's peers and the DMZ hosts alone reach this entry point, and one
of them that meant harm could open another connection each minute as well.

**What a naive change would break.** Putting the default back cuts off every
upload of more than a minute. `0` sets no limit, so a client that stops halfway
holds its connection, and the service's, for as long as it likes.

### Every router's `tls` block names the wildcard (2026-10-03)

Every router's `tls` block names `${DOMAIN}` and `*.${DOMAIN}` explicitly.

**Why.** Traefik's `applyModel` copies `entryPoints.websecure.http.tls` onto a
router only when the router has no `tls` of its own, as a whole default rather
than a field-wise merge. A router setting only `certResolver` therefore inherits
no `domains`, and ACME falls back to `ParseDomains(rule)`, ordering one
certificate per `Host`. Each is published to Certificate Transparency, which
makes the internal service map publicly searchable.

The blocks are filled in rather than deleted, because a router with no `tls` at
all falls off the TLS mux and serves cleartext on :443 if the entry point's
model is ever renamed or misrendered. `make validate` fails any router that
names a certificate resolver and asks for anything but `${DOMAIN}` with
`*.${DOMAIN}`, or for no domains, since a router naming its own host orders a
certificate of its own just the same. It matches option names in any case, as
Traefik's decoder does (`parser/nodes_metadata.go` in paerser), because a
label's `tls.certResolver` orders a certificate exactly as `tls.certresolver`
does.

**What a naive change would break.** Deleting the `domains` to "let the entry
point handle it" restores per-host certificates silently: the routes keep
working, and the leak is in a public log rather than in the gateway. Deleting
the whole `tls` block risks the worse failure, no TLS at all.

### TLS agrees the post-quantum hybrid with any client that offers it (2026-12-01)

The gateway's TLS agrees X25519MLKEM768, the hybrid of X25519 and ML-KEM-768,
with any client that offers it. `tls.yaml.tmpl` sets no `curvePreferences`, so
Traefik takes Go's default, which since Go 1.24 leads with the hybrid.
`make validate` fails a list that does not lead with it or a cap below TLS 1.3,
and `make smoke` asks the live Traefik for the hybrid alone.

From v3.8.2 Traefik warns at each load of any TLS options or servers transport
that can still agree a classical exchange. Here those are the `default` options,
Traefik's own `default@internal` transport, the `insecure` one through which
Omada is reached and the `proxmox` one, rendered once the host's CA is stored.
The warnings are expected, and are the cost of this decision.

**Why.** A session recorded today, a WireGuard configuration with its preshared
key among what it carries, could be read once X25519 falls. An explicit list is
easily written without the hybrid first, or without SecP256r1MLKEM768. Go's
default is therefore kept and guarded. Browsers from late 2024 on offer the
hybrid. A client with TLS 1.2 alone, such as an old television, is kept. It
still gets the classical exchange, the only one TLS 1.2 has. The run is in
docs/records.md, under Post-quantum WireGuard and TLS.

**What a naive change would break.** A `curvePreferences` list added for another
reason, without the hybrid first, rests every session's keys on X25519 alone.
Silencing the warnings as Traefik advises, TLS 1.3 at least with the hybrids
alone, refuses every client that offers no hybrid, the old television among
them. On a servers transport it refuses any backend whose TLS has no hybrid.

### Traefik compresses with zstd first (2026-12-09)

The `compress` middleware lists its encodings, zstd and then gzip. A browser
that offers zstd gets zstd, and one that offers gzip and Brotli alone gets gzip.
Brotli is never chosen.

**Why.** Without a list, Traefik's own order puts gzip first, and it answered
gzip to a browser offering gzip, deflate, Brotli and zstd. Measured on Traefik
v3.8.1 at its pin, with two of the Omada controller's assets the gateway serves,
zstd took three fifths of gzip's CPU on a script of 1 MB for 7 per cent more
bytes. Brotli took three times gzip's for 11 per cent fewer. On a stylesheet of
380 kB, zstd took four fifths of gzip's CPU for 11 per cent more bytes, and
Brotli more than twice gzip's for 20 per cent fewer. Every client is on the LAN
or WireGuard, where bytes are cheap, and the Pi's four cores serve DNS,
Authentik and Traefik together. The run was on a test host, not the Pi, so its
ratios carry and its times do not (docs/records.md, under Compression).

**What a naive change would break.** Removing the list returns every browser to
gzip. Adding Brotli before gzip spends three times the CPU on each large answer
for a tenth fewer bytes.

### `security-headers` deletes `X-Prerender-Revalidate` (2026-10-22)

`security-headers` deletes `X-Prerender-Revalidate` from every request, on every
chain.

**Why.** Next.js skips its middleware for a request whose
`X-Prerender-Revalidate` holds the preview key the image was built with, which
every copy of a tag shares. Up to Homepage v2.5.0, that skipped Homepage's
`Host` check on every path (GHSA-qxcr-4rv3-v23r). Homarr and Seerr are Next.js
applications too, and no browser sends the header, so Traefik takes it off every
request, the advisory's own workaround. An empty value deletes it
(`pkg/middlewares/headers/header.go`), and every router's chain carries
`security-headers`. The underscore form never gets that far, since
`aliasHeadersStrategy: delete` drops it at the entry point (Traefik is pinned
exactly, with alias headers deleted).

**What a naive change would break.** Removing it leaves each Next.js
application's middleware to its own release's fixes. A chain without
`security-headers` would carry the header to its backend.

### No entry point trusts `X-Forwarded-For` (2026-10-03)

No entry point sets `forwardedHeaders`, and the CrowdSec plugin's
`forwardedHeadersTrustedIPs` is absent.

**Why.** With no `forwardedHeaders` on an entry point, Traefik deletes
`X-Forwarded-For` and its underscore variants from every caller before any
middleware runs (`forwarded_header.go`, which HTTP/3 shares). The CrowdSec
plugin then falls back to the TCP peer (`GetRemoteIP` in its `pkg/ip/ip.go`),
the address `lan-only` judges too. The plugin's option names the peers whose
header it reads, and absent, it reads every peer's (`trustsPeer`), which is safe
only because Traefik has already deleted the header.

**What a naive change would break.** Setting `forwardedHeaders.insecure`, or a
`trustedIPs` that covers a caller, on an entry point, for a proxy put in front
say, lets that caller name its address to the plugin. One naming a
`${WG_SUBNET}` address skips the bouncer and the WAF, and one naming an outside
address has AppSec file its alert, and the ban it raises, against that address.
The plugin's own `forwardedHeadersCustomName` does the same through a header
Traefik leaves alone: with no `forwardedHeadersTrustedIPs` it trusts every peer,
so `getIP` takes the header's rightmost value whoever sent it, which the plugin
warns of at start. `make validate` fails an entry point that sets
`forwardedHeaders`, and a plugin middleware that sets either option, in every
file Traefik reads. A proxy in front means re-deriving this section, not adding
`trustedIPs`.

### Traefik's routes come from files alone (2026-12-25)

Every route is a router in a file under `config/templates/traefik/dynamic`.
Traefik has no Docker provider and is not on `gw_socket`, and it dials the Pi's
own services by name, at the address its hosts lines give (`stacks/core.yaml`).
The eight that labels gave until then are in `gateway.yaml.tmpl` and
`adguard.yaml.tmpl`.

**Why.** An image carries labels of its own, and Podman merges them into its
container's. The Docker provider reads both alike, so any image here, Homepage's
or a socket proxy's, could have added a router for `auth.${DOMAIN}` above every
other, to a server anywhere, and been handed each password under the household's
own certificate. A container on no network at all did so when tried, its image
naming a server elsewhere, and `exposedByDefault: false` asked no more than one
label more (docs/records.md, under Traefik).

The provider also gave Traefik, which reads every client's request, the
engine's API: each container's environment and logs.

The provider left a container out of its route while it was starting or
unhealthy, and its name answered 404. It listed the containers again only when
one started, died or sent a health event, which Podman here never does (the
estate's docs/decisions.md, Health checks write nothing to the journal), so a
service that turned healthy last had no route until some container next started.
The file passes what the service itself answers, or a 502 while nothing does, so
AdGuard's page can be opened while AdGuard is unhealthy.

**What a naive change would break.** A `providers.docker` put back takes routes
that no check here reads, so `make validate` fails any provider but the files,
any service but Vector on `gw_socket` and any `traefik.` label, which would do
nothing.

### Traefik waits for CrowdSec to start, not to be healthy (2026-10-03)

Traefik depends on CrowdSec with `service_started`, not `service_healthy`.

**Why.** The bouncer runs in stream mode (The CrowdSec bouncer runs in `stream`
mode), so Traefik needs no answer from CrowdSec to serve a request, and has no
reason to wait for its health check.

**What a naive change would break.** `service_healthy` brings back a boot stall
of 30 to 60 seconds, and makes CrowdSec a single point of failure for every
route.

### The CrowdSec plugin is `maxlerebourg`'s (2026-10-03)

Traefik's CrowdSec plugin is
`github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin`, pinned at v1.8.5.

**Why.** It is upstream's own module. A similar path once pinned here,
`maxlanternier/...`, does not exist: it is 404 on the Go module proxy and absent
from the Traefik catalogue, and a module the catalogue does not serve fails the
build of Traefik's image (The CrowdSec plugin is built into Traefik's image).
v1.8.1 is the floor, for three stream-mode faults that applied here, latent
behind `lan-only`. A decision replaced within one poll by one of another type, a
captcha raised to a ban say, was dropped, leaving the address unbanned for the
new decision's whole term (#406). A decision of an unknown type let the address
through (#403). Under Yaegi, the stream poll could wait up to twenty minutes
behind the metrics ticker (#399). v1.8.3 fixes two more, latent here too: a
client's own
`X-Crowdsec-Appsec-*` headers reached AppSec beside the plugin's (#456), and an
`allow` decision refused its address. v1.8.4 sends AppSec the request target in
origin form. v1.8.3 sent an absolute-form request's whole URL, which CrowdSec
v1.8.3 refuses as `malformed_uri` and files as a WAF alert against the caller.
v1.8.4 also marks its ban and captcha pages `no-store, private`. v1.8.5 hands on
the whole body AppSec read. Before it, a backend that answered while it read the
body could be given one cut short, under the 64 KiB AppSec reads or just past it
(#466). It also matches a decision to an address however the address is
written, and passes over one for a range of addresses (#454). The latest run is
in docs/records.md, under The CrowdSec plugin v1.8.5.

**What a naive change would break.** "Correcting" the spelling back fails the
build of Traefik's image, and in `traefik.yaml` alone stops Traefik at start
(§8, `failed to create plugin builder`). Pinning a fork that exists loads
someone else's code into every chain that names `crowdsec`.

### The CrowdSec plugin is built into Traefik's image (2026-12-09)

Traefik runs as `gw-traefik:<release>`, built from `images/traefik` over
upstream's image with the CrowdSec plugin's source at
`/plugins-local/src/<module>`, and the static configuration declares it under
`experimental.localPlugins`. No start fetches it.

**Why.** Declared under `experimental.plugins`, the plugin was fetched at every
start. Traefik's `Download` always asks the registry, sending the cached
archive's hash and expecting 304 (`pkg/plugins/downloader.go`), and any failure
calls `ResetAll`, which empties the cache (`pkg/plugins/plugins.go`). Every
start needed the WAN, working DNS and `plugins.traefik.io`, and the likeliest
start, after a power cut, is the one when the router may not have the WAN up
yet. Pinning `hash:` did not remove the call. A local plugin is read from
`./plugins-local/src/<module>` under Traefik's working directory, `/` in
upstream's image (`localGoPath` in `pkg/plugins/plugins.go` at v3.8.1), and
Yaegi builds it from source as it does a fetched one, so nothing is asked of
the network (docs/records.md, under The CrowdSec plugin built into Traefik's
image).

The source is the archive the catalogue serves Traefik for the release, the one
a fetch would have unpacked, which holds the tag's files with the dependencies
vendored. `images/traefik/Dockerfile` fetches it once per build against a
sha256, and fails unless its module, its manifest's import and the release its
`version.go` reports are the ones pinned. The fetch moves from every start to
the build. CI publishes the image, and a Pi without it builds it before the
stack starts, when a failed fetch leaves the running Traefik as it was.
`PLUGIN_VERSION` is the one place the release is written: `check-tags.sh` and
Renovate read it there, and a move takes the new archive's sha256 with it.

**What a naive change would break.** Declaring the plugin under
`experimental.plugins` again brings back the fetch at every start, and with it a
Traefik that will not start until the registry answers. Running upstream's image
with this configuration stops Traefik at start (`failed to open the plugin
manifest`). Moving `PLUGIN_VERSION` without the checksum fails the build.
`make validate` holds the configuration to `localPlugins` alone, by a module the
Dockerfile fetches, and the image to the checks every image built here has.

### Traefik refuses to start without its CrowdSec plugin (2026-10-03)

`abortOnPluginFailure` is true.

**Why.** At the default, `false`, a plugin that fails to set up or build logs
"Plugins are disabled", and every router whose chain names `crowdsec` fails to
build and answers 404 (`pkg/server/middleware/middlewares.go`). Such a router is
broken, not unprotected, and stays so for the life of the process, since the
plugin builder is made once per process (`cmd/traefik/traefik.go`). With `true`,
Traefik exits and says why, and a running Traefik implies a loaded plugin. With
the plugin in the image (The CrowdSec plugin is built into Traefik's image), the
failures left are the image's or the configuration's: an image without the
plugin, or a module the image does not hold, which `make validate` refuses
before a start. The price is every route while it is so, `chain-internal`'s
recovery tools included. That is a limit on §4's recovery property rather than a
breach of it, since DNS, WireGuard and SSH do not pass through Traefik.

**What a naive change would break.** Setting `false` "so the recovery tools
survive" leaves every public route answering 404 while Traefik runs, with
nothing but a log line to say so.

### The plugin keeps serving through failed LAPI polls (2026-10-03)

The CrowdSec plugin sets `updateMaxFailure: "-1"`.

**Why.** The plugin's default, 0, marks the stream unhealthy on the first failed
LAPI poll and answers 403 to every request on a chain carrying the middleware,
since `updateFailure >= updateMaxFailure` is true at once. That is the outcome
stream mode was chosen to avoid (The CrowdSec bouncer runs in `stream` mode),
and it would fire at every boot before CrowdSec is ready.

**What a naive change would break.** Removing the line restores the default, and
the reason for choosing stream mode stops being true of the configuration.

### AppSec's body limit is deliberately small (2026-10-03)

The CrowdSec plugin sets `crowdsecAppsecBodyLimit: "65536"`.

**Why.** Every caller the plugin inspects is outside `clientTrustedIPs`, which
are `lan-only`'s ranges. `lan-only` refuses it two middlewares later (§4), so
AppSec decides bans here, not what reaches a backend. The plugin reads a body up
to the limit before it asks AppSec and passes the rest on uninspected
(`bouncer.go`). It holds what it read twice, in a `bytes.Buffer` and in
`io.ReadAll`'s slice. At the default, 10 MiB, fifty parallel 10 MiB uploads from
one outside address took Traefik to 2.2 GB and CrowdSec to 1.1 GB before
`lan-only` refused them. At 65536 the same load grew Traefik by 12 MB, and
AppSec still inspected all fifty. The default never let the engine drop an
oversized body either: the engine drops only a body longer than its own 10 MiB
(`readRequestBody` in `pkg/appsec/request.go`), and the plugin sends it at most
that.

**What a naive change would break.** Restoring the default, or raising the limit
to inspect big uploads, lets one DMZ host exhaust the Pi's memory with a few
dozen parallel uploads, and inspects nothing more that reaches a backend. `0` is
not unlimited: it sends AppSec the headers alone. A chain that carried
`crowdsec` without `lan-only` after it would pass a body's tail uninspected at
any limit, and there a buffering middleware with `maxRequestBodyBytes` ahead of
it is the bound.

### Both halves of the CrowdSec middleware fail open (2026-10-03)

The plugin's IP bouncer and its AppSec check both fail open on an outage.

**Why.** The LAPI and AppSec are the same container, so one outage takes out
both. Were the bouncer to fail closed while the WAF failed open, the same event
would produce opposite behaviours.

Unreachability (a refused connection, DNS, TLS, a timeout, 502, 503 or 504) is
governed by `crowdsecAppsecUnreachableBlock`, and fails open. Any other answer
but 200 and 403 from an engine that is up is governed by
`crowdsecAppsecFailureBlock`, and fails closed, deliberately, since an engine
answering with an error has inspected nothing. That is a second posture, not the
same one.

A third is not an outage and fails closed. AppSec checks the plugin's key
against the LAPI with `HEAD /v1/decisions/stream` and caches a good key for a
minute. It waits `auth_timeout` for the answer, 200 ms by default. With nothing
cached, from every agent start until the first check succeeds, a LAPI that does
not answer within 200 ms makes AppSec answer 401, which the plugin turns into a
403 (`config.go` in CrowdSec, `bouncer.go` in the plugin). A write the size of
the community blocklist does exactly that: the Central API's insert is one
transaction (`alerts.go`), run at start whenever the last pull is more than 90
minutes old. A 50,000-decision write held the key check for 2.6 s. It costs
nothing while nothing is published, since `lan-only` refuses every source the
plugin inspects. Were a route published, `auth_timeout: 0s` in `acquis.yaml`
would close it, at the price of a request waiting up to the plugin's 10 s during
a LAPI stall.

**What a naive change would break.** Changing one half without the other brings
back opposite behaviours for the same outage.

### The bouncer key is read from a file (2026-10-03)

Traefik's CrowdSec plugin reads the bouncer key from a file, through
`crowdsecLapiKeyFile`, not from an inline option.

**Why.** `api@internal` serves plugin option values, and the dashboard is on
`chain-recovery`, so an inlined key would be readable by every LAN client. The
plugin reads `<option>File` before the inline field (`GetVariable`, with
`crowdsecLapiKeyFile` declared in `configuration.go`), though its README does
not document the option.

The plugin also checks the key when it builds the middleware
(`validateParamsAPIKey` in `configuration.go`), against a header-token pattern
CrowdSec does not enforce. A key the LAPI accepts, such as `abc:def`, leaves
`authentik`, `authentik-outpost` and `dmz-api` unbuilt, answering 404. The
pattern refuses `:`, `;`, `<`, `>`, `?`, `@`, `[`, `\`, `]`, `{`, `}` and `"`,
among others. `make validate` holds `CROWDSEC_BOUNCER_KEY` to the narrower set
`openssl rand` writes, letters, digits and `. _ ~ + / = -`, since the stacks
rewrite `$` and quotes and `load_env` does not.

**What a naive change would break.** Inlining the key again, to keep the
configuration in one file, republishes it to every LAN client through the
dashboard. `make validate` fails a rendered `traefik/dynamic` that carries the
key, and a key under 32 characters, which could occur there by chance. Moving
the dashboard to `chain-admin` instead makes a DNS or identity outage
unrecoverable through the web, which is what §4's recovery property exists to
prevent.

### Bouncer keys are converged, not only registered (2026-10-03)

`bouncer-setup.sh` asks the LAPI about each bouncer key with
`HEAD /v1/decisions/stream`, and registers a refused key again.

**Why.** CrowdSec's entrypoint registers `BOUNCER_KEY_*` only under a name it
does not already hold (`register_bouncer` in `docker_start.sh`). A database kept
from an earlier install, or a key changed in `.env` since, leaves the old key
registered and the one in `.env` refused. The host bouncer then exits at start
on `access forbidden`, since `retry_initial_connect` is unset and its first
failed pull is fatal (`stream_bouncer.go` in go-cs-bouncer). Traefik's plugin is
refused on every poll, which `updateMaxFailure: "-1"` keeps quiet. AppSec
answers it 401, which the plugin turns into a 403 for every public request from
outside the trusted ranges. That cannot be seen from home as an answer, and
Traefik's log carries it at INFO, as
`appsecQuery:unexpectedStatus statusCode:401`.

`HEAD /v1/decisions/stream` checks the key and returns before it records an
address, a pull or a stream cursor (`api_key.go` and `decisions.go`). A refused
key is registered again with `cscli bouncers delete --ignore-missing`, which
deletes the name@address copies with the name, and then `add`. `make smoke`
fails either bouncer if it has not pulled in two minutes.

The key reaches the container through `podman exec`'s environment, but cscli
takes it only as `--key` (`clibouncer/add.go`), as the entrypoint's own
`register_bouncer` passes it. While cscli runs, the key is in an argv every
local account can read in the host's `/proc`. That window is under a second and
opens only when a key is registered again. It yields a key that reads decisions
and cannot change them. `hidepid` on `/proc` would close it but is declined:
that window and that key do not justify a host-wide change. On this systemd host
it needs a `gid=` exemption for systemd-logind, which reads other users'
processes. polkitd needs one too where it is installed, since it reads a
caller's `/proc/<pid>/stat` as its own user. `make validate` exports
`CROWDSEC_BOUNCER_KEY` and `LOG_REMOTE_TOKEN` in a subshell rather than passing
them to `env(1)` as arguments.

**What a naive change would break.** Probing with `GET` records a pull, binds
the probe's address to the bouncer or creates a name@address copy, and a
`startup=true` stream request resets the cursor, so Traefik's next delta would
miss what arrived in between. Deleting a copy by name is refused ("auto-created
and cannot be deleted"). Dropping the step leaves a reinstall whose public
surface answers 403 to the internet while every check from the LAN passes.

### The CrowdSec bouncer runs in `stream` mode (2026-10-03)

Traefik's CrowdSec plugin runs its bouncer in `stream` mode.

**Why.** It caches decisions locally, so a LAPI outage degrades to stale data,
not blanket 403s.

**What a naive change would break.** Switching to `live` makes CrowdSec a hard
availability dependency for every route.

### The LAPI is published on `127.0.0.1:808` alone (2026-10-03)

The LAPI is published on `127.0.0.1:808` alone, a port below 1024.

**Why.** The host bouncer is not a container and cannot use `gw_security`.
Loopback keeps the API off every real interface. netavark DNATs the publish for
a packet to a local address from any interface, though, since its `PREROUTING`
matches `fib daddr type local`. A packet sent to `127.0.0.1:808` with this Pi as
next hop would reach the LAPI, and `forward`'s drop of what was addressed to
`127.0.0.0/8` stops it (Into the container bridges, `forward` admits only what
was DNAT'd).

The port is privileged because the bouncer runs as root, speaks plain HTTP with
nothing to authenticate the server, sends its key on every pull and enforces
whatever decision stream comes back. Above `ip_unprivileged_port_start`, at 8080
say, any local account could take the port whenever `gw-crowdsec` did not hold
it, at boot before Podman publishes, at each restart of its unit or during a
restore. It could then answer as the LAPI and receive the firewall key from
`bouncer-setup.sh`. A ban forged that way is deleted by no later delta and
appears in no `cscli decisions list`. Below 1024, only root can take the port,
or wg-easy, a host-network container with the engine's default capabilities,
whose administrator is root on the host network already. The estate's Podman
settings set `ip_unprivileged_port_start` to 0 inside each container's own
network namespace alone. A container on the host's network is given none, and
the host keeps 1024.

While the container runs, Podman's conmon holds the port itself, bound and
listening, and netavark's DNAT carries each connection to the container.
`bouncer-setup.sh` therefore sends no key unless `ss` names `conmon`. It and
`make smoke` refuse an `ip_unprivileged_port_start` at or below the port.
`make validate` fails a publish that is not the bouncer's `api_url`, sits above
1023 or leaves loopback.

**What a naive change would break.** Binding it to the LAN address hands anyone
on the LAN the ability to add and delete decisions. Moving it back above 1023
"to match the container's port", or lowering `ip_unprivileged_port_start` for a
rootless tool, lets any local account pose as the LAPI to a root process during
every restart. Changing the port in `stacks/security.yaml` or the bouncer's
template alone leaves the bouncer pulling from a port nothing publishes.

### The host bouncer is installed at its pin, never by a piped script (2026-11-07)

`bouncer-setup.sh` installs the bouncer at its pin, from the
distribution-neutral source the packages step writes under a key committed here,
and never runs `curl … | bash`.

**Why.** Piping a remote script into a root shell is a real supply-chain step.
On trixie, the source upstream's installer writes also names an index
packagecloud leaves empty, which then fails every `apt-get update` on the host
(§8). `../tools/host-packages.sh` writes the source,
`crowdsec_crowdsec.sources`, moving any other for the same repository aside,
with the key in `../tools/apt-keys/crowdsec.asc`, whose fingerprint
`tools/estate.py` holds, so no step fetches what it trusts. The release is
`../tools/host-packages.txt`'s pin, held, which moves only once its source is
read against the template, as an image's does.

The configuration is written before the package is installed or moved, because
its postinst starts the bouncer on any configuration that holds a key. On a key
the LAPI no longer takes, that start fails and leaves the package unconfigured,
and only `dpkg --configure` finishes it, which apt's reinstall cannot do.

The key stays armoured, as `.asc` in `/etc/apt/keyrings`, where
`sources.list(5)` puts a keyring the operator manages. trixie's apt verifies
with sqv whenever `/usr/bin/sqv` exists and `APT::Key::GPGVCommand` is unset
(`pkgAcqMetaBase::QueueForSignatureVerify` in `acquire-item.cc`), and sqv reads
an armoured key, while apt's gpgv path dearmours a file ending `.asc` itself
(`gpgv.cc`). So the steps need no `gpg`, which apt only suggests. They set the
key's mode to 0644, because apt reads it as `_apt`, and a key written under a
root umask of 077 fails `apt-get update` with `Permission denied`.

**What a naive change would break.** Running upstream's installer runs a
network-fetched root script, and on trixie writes an index that breaks every
`apt-get update`. Fetching the key at install time trusts whatever that day's
download serves. Installing the package before writing the configuration fails a
move on a changed key in its postinst. Piping the key through `gpg --dearmor`
again fails on a host without gnupg. Naming the armoured key `.gpg` passes sqv
but not apt's gpgv path.

### CrowdSec's pin (2026-10-30)

CrowdSec is pinned at v1.8.3, by tag and digest.

**Why.** Every option this stack sets is unchanged in name, default and
mechanism at the tag: the image's configuration, the `_busy_timeout=100000` DSN,
`BOUNCER_KEY_*` handling and the acquisition and AppSec keys. Three behaviours
change beneath this configuration. The file source hands on whole lines only
(`CompleteLines`), never part of a line Traefik is still writing. AppSec runs an
out-of-band runner beside each in-band one (`buildRunners`), so `routines: 1`
loads the rules twice. The Central API's credentials file is read with `${VAR}`
expanded, as the Local API's already was. Since cscli writes both from letters
and digits alone, nothing in them changes.

First start migrates the SQLite schema in place. The decisions index gains
`simulated`, so a simulated decision no longer hides a real ban on the same
address, and delta pulls on `/v1/decisions/stream` are keyed on a per-bouncer
cursor. The new settings stay at their defaults, which keep the earlier
behaviour or bound what had no bound: a decision-stream page of 30000, no limit
on concurrent streams and a queue of 256 alerts before the postoverflows, past
which an alert is dropped and counted instead of stalling the pipeline. v1.8.3
moved Go's profiler off the metrics port, `0.0.0.0:6060`, which Traefik reaches
on `gw_security`, to loopback alone (`servePprof`, `cmd/crowdsec/pprof.go`), and
carries `x/net` 0.63.0, past a denial of service in its HTML parser. The latest
run is in docs/records.md, under CrowdSec v1.8.3.

**What a naive change would break.** Take `make backup` before `make up` for a
bump that migrates the schema, so a snapshot from before the migration exists
for `make drill`. A dump from a newer CrowdSec restored into an older one is the
schema running ahead of the code.

### CrowdSec's remediation is the image's own `profiles.yaml` (2026-10-03)

CrowdSec's remediation policy is the image's own `profiles.yaml`, frozen in
`gw_crowdsec_config` at first start.

**Why.** No file here declares how long a ban lasts. The image's
`config/profiles.yaml` bans an Ip- or Range-scoped alert that carries
`remediation: true` for a flat 4 h, with no escalation for repeat offenders
(`duration_expr` is commented out). `simulation.yaml` has simulation off. Like
`config.yaml` (CrowdSec's SQLite is taken with the online backup API) and
`console.yaml`, both are copied into `gw_crowdsec_config` on the first start
alone, with `rsync --ignore-existing` (`docker_start.sh`). An image bump that
changes them never reaches an existing install, and an edit inside the volume,
or `cscli simulation enable`, stands with nothing here to see it.
`profiles.yaml` and `simulation.yaml` are byte-identical from v1.6.4 to v1.8.3,
so no install has missed a change. Community-blocklist decisions carry the
Central API's durations, and `make ban` defaults to 24 h.

**What a naive change would break.** Bumping CrowdSec without diffing the new
image's `/staging/etc/crowdsec/profiles.yaml` and `simulation.yaml` against the
volume's copies keeps the old policy silently. Editing the profile in the volume
changes every ban with no record here: write it down in this section if it is
ever done.

### CrowdSec's hub content floats (2026-12-02)

CrowdSec's hub content floats, and only the image is pinned.
`gateway-crowdsec-hub.timer` moves the content each morning, with a reload
rather than a restart.

**Why.** cscli follows hub `master` while the pinned release is the newest, and
its release's frozen branch after that
(`cmd/crowdsec-cli/core/require/branch.go`). The entrypoint downloads the index
again once it is more than 24 hours old (`docker_start.sh`), and both
`cscli hub upgrade` and the `COLLECTIONS` install (`pkg/hubops/download.go`)
then move every installed item to it but a tainted one. The tainted items here
are `crowdsecurity/linux` and `whitelist-good-actors`
(`crowdsecurity/seo-bots-whitelist` is disabled). Data files refresh on a shelf
life of seven days. Between two hub commits a month apart, 90 of 283 installed
items moved, with the image tag and every file here unchanged.

That is deliberate: new virtual patches arrive without a bump, and AppSec here
only screens callers `lan-only` refuses anyway. Left to the entrypoint, they
arrived only at a start, so a Pi that ran for months ran months-old patches.
`scripts/crowdsec-setup.sh --hub` runs the entrypoint's own two commands daily:
`cscli hub update --with-content` and `cscli hub upgrade`. It reloads when an
item or a data file moved. A reload rebuilds the LAPI and the agent in place
(`reloadHandler` in `cmd/crowdsec/serve.go`). The LAPI's own `crowdsec.db`,
which lives among the data files, is not counted, or every run would reload. A
failed run alerts on the second morning. `cscli hub list -o json` is the record
of what runs, and the unit's journal the record of what moved.

**What a naive change would break.** `NO_HUB_UPGRADE=true` pins nothing, since
the `COLLECTIONS` install moves the same items. A real pin is `cscli.hub_branch`
set to a hub commit and the internal `__hub_url_template__` pointed at
`raw.githubusercontent.com/crowdsecurity/hub/%s/%s`, which stops new virtual
patches until moved by hand. In a `config.yaml.local` of its own it costs the
start without the internet, since `start.sh` leaves alone a file it did not
write (CrowdSec starts without the internet). Detection and in-band AppSec
blocking can change with no commit here to explain it, so read
`cscli hub list -o json` before blaming a change.

### CrowdSec starts without the internet (2026-12-06)

CrowdSec starts through `config/static/crowdsec/start.sh`, which then runs the
image's entrypoint. Where the hub's version host or the Central API's login
fails at a start, it writes `config.yaml.local`: the hub branch cscli last
chose, and the Central API's credentials read from `/dev/null`. Every five
minutes it tries both again, takes out each part that succeeds and reloads
CrowdSec once the login does.

**Why.** CrowdSec did not start without the internet, so a Pi that rebooted in a
WAN outage enforced no ban, in Traefik or in the kernel, until the WAN returned.
Each `cscli` install the entrypoint runs asks `version.crowdsec.net` which hub
branch to use and fails without an answer, which ends the entrypoint under its
`set -e` (`cmd/crowdsec-cli/core/require/branch.go`). The LAPI logs in to the
Central API unless the token it saved is still valid, and does not start when
that login fails (`NewAPIC` in `pkg/apiserver/apic.go`). CrowdSec and cscli read
`config.yaml.local` over `config.yaml`. A branch named there asks nothing, and
credentials read from `/dev/null` are an engine never registered, which
CrowdSec starts without the Central API, keeping every decision it holds. Both
ran in the image at the pin, with CrowdSec's hosts pointed at loopback
(docs/records.md). The branch is the one cscli chose when the host last
answered, since cscli follows `master` while the pinned release is the newest,
and the hub has no branch for it (CrowdSec's hub content floats). Each try runs
on a copy of `config.yaml` with no `config.yaml.local` beside it, so its answer
is the host's. The script stops each after 30 seconds itself: BusyBox's
`timeout` leaves its timer to PID 1, and CrowdSec, as PID 1, never collects it,
so a long outage would have filled the container's process limit with them.

**What a naive change would break.** Starting the image's entrypoint directly
brings back a CrowdSec that a reboot in an outage keeps down, with the host
bouncer finding nothing on `127.0.0.1:808` and Traefik passing every request
past an AppSec it cannot reach. `start.sh` leaves alone a `config.yaml.local` it
did not write, so one mounted or written by hand costs the start without the
internet, and `make smoke` fails on it. `timeout` in place of the script's own
timer leaves a zombie at each try.

### CrowdSec's own state is converged (2026-12-02)

`scripts/crowdsec-setup.sh` converges CrowdSec's own state at the install's
`crowdsec` step, at every `make reload` and each morning. CrowdSec is registered
with the Central API, sends out neither alert context nor bans made by hand, and
holds the LAPI allowlist `gateway` as `.env` says. Where `.env` gives a key, it
is enrolled in the household's console. `make smoke` runs the script's
`--check`.

**Why.** Each was a hand step or nothing. A registration that a first start
without egress left empty stayed empty, context sharing stayed on, and the
allowlist asked for before enrolling was never made (CrowdSec enrols by a key
from `.env`, never on a command line). With the Central API answering 503, a
setup step goes on with a warning and the daily run fails, which alerts. A value
in `.env` that will not do is refused before anything changes.

**What a naive change would break.** Leaving it to hand steps again leaves the
registration empty with nothing saying so, and the next enrolment sends every
alert's query strings and every hand ban out.

### The LAPI allowlist holds the whitelist's ranges and nothing else (2026-12-02)

The LAPI allowlist `gateway` holds the engine whitelist's ranges and
`CROWDSEC_ALLOWLIST`'s, and nothing else, so a value added to it by hand is
removed. `make validate` refuses a value broader than a /8 or an IPv6 /32, an
IPv4 address written as IPv6 and one in `DMZ_SUBNET`.

**Why.** The parser whitelist filters only what the agent reads, so a ban by
hand, the console's and the community blocklist's would still reach the
household's own ranges. The host bouncer drops the community blocklist on every
port, a roaming peer's WireGuard included. The allowlist stops all three
(`CreateAlert`, `papi_cmd.go` and `ApplyApicWhitelists`). It costs nothing:
every allowlisted range but the containers' is already in `clientTrustedIPs`,
which AppSec never sees, and `lan-only` refuses the containers' requests either
way. The DMZ stays out, as it does from the whitelist (CrowdSec's one whitelist
is rendered from `.env` and leaves the DMZ out).

**What a naive change would break.** Widening it past the household's own ranges
spares those addresses from every ban there is. Putting `DMZ_SUBNET` in it
spares a DMZ host that probes Traefik.

### CrowdSec's one whitelist is rendered from `.env` and leaves the DMZ out (2026-10-03)

CrowdSec's whitelist is rendered from `.env` and is the only one. It leaves the
DMZ out.

**Why.** A static file would list the subnets a second time, and a changed
`LAN_SUBNET` would leave the LAN unwhitelisted, for CrowdSec to ban the
household's own devices. The image also installs `crowdsecurity/whitelists`,
which spares 10/8, 172.16/12, 192.168/16 and 127/8, the DMZ among them.
`DISABLE_PARSERS` removes that list at every start (`prepare_hub` in
`docker_start.sh`), from a fresh `gw_crowdsec_config` and from one an earlier
start populated alike, and the rendered file keeps loopback in its place.

`${DMZ_SUBNET}` is out on purpose. The DMZ is the segment trusted least, and
`gateway.nft` lets it reach Traefik, so a DMZ host that probes the routes earns
a decision, and the host bouncer drops everything it sends through the Pi, its
replies to `dmz-web` and `dmz-api` included.

It is a parser whitelist, so it spares sources in the logs CrowdSec reads, and
no decision that arrives another way. The Central API's community blocklist
(`ApplyApicWhitelists` in `pkg/apiserver/apic.go`, which consults only
`capi_whitelists_path` and allowlists), `cscli decisions add` and the console's
orders all reach the bouncers for any address, and the LAPI allowlist covers
those (The LAPI allowlist holds the whitelist's ranges and nothing else).

`make validate` reads the rendered file as YAML, as CrowdSec does, and fails a
whitelist entry that covers `${DMZ_SUBNET}`, however it is quoted, commented or
listed. It also fails any `expression`, which can spare the DMZ where no address
shows it, a file in which it finds no whitelist at all and a `crowdsec` service
that keeps the image's list.

**What a naive change would break.** Going back to a static file recreates a
drift that shows up only as a self-inflicted ban. Re-adding `${DMZ_SUBNET}`, or
dropping `DISABLE_PARSERS`, makes a hostile DMZ host unbannable while this file
still reads as if it were not.

### The whitelist is rendered and bind-mounted as one file (2026-10-03)

The whitelist is rendered to `config/rendered/` and bind-mounted as one file.

**Why.** CrowdSec owns `/etc/crowdsec`, and a volume mounted over
`parsers/s02-enrich/` would hide every hub parser installed there.

**What a naive change would break.** Mounting the directory instead disables
`whitelist-good-actors` and the enrichment parsers without any error.

### `crowdsecurity/seo-bots-whitelist` is disabled (2026-10-03)

`DISABLE_POSTOVERFLOWS` names `crowdsecurity/seo-bots-whitelist`, and
`make validate` fails a `crowdsec` service that does not.

**Why.** `whitelist-good-actors`, which `crowdsecurity/linux` also pulls in,
spares any overflow whose `reverse_dns` ends in a search-engine crawler's domain
(`postoverflows/s01-whitelist/crowdsecurity/seo-bots-whitelist.yaml` in the
hub). CrowdSec fills `reverse_dns` from a bare PTR lookup with no forward
confirmation (`pkg/parser/enrich_dns.go`), so a caller who controls its own
reverse zone, as most VPS providers allow, sets `crawl-1.googlebot.com.` and is
never banned. Nothing is published, so no crawler reaches Traefik. The whitelist
could spare only a spoofer.

Removing the item taints `crowdsecurity/linux` and `whitelist-good-actors`
(`pkg/cwhub/sync.go`, passed to ancestors in `item.go`). Neither the
entrypoint's `COLLECTIONS` install nor its `cscli hub upgrade`, which runs
without `--force`, downloads a tainted item (`pkg/hubops/download.go`), so those
two collections stay at the version first installed. Their members are installed
items of their own and still move with the hub, but one added to either
collection upstream is never installed.

**What a naive change would break.** Dropping the setting lets any caller with a
PTR of its choosing escape every scenario-based ban, the day anything is
reachable from the internet. A DMZ host cannot do it today only because public
resolvers answer RFC 1918 reverse zones themselves. `cdn-whitelist` matches
Cloudflare's ranges, not names, and stays, since nothing it spares can reach
Traefik.

### No third-party CrowdSec parser for Authentik (2026-10-03)

No third-party CrowdSec parser reads Authentik's log, so brute force against the
identity provider or SSH produces no decision, which is accepted.

**Why.** The hub's Authentik support is a third-party author's
(`firix/authentik`, whose parser reads `client_ip` from the server's log), and
here it could ban no one, because no source outside the whitelist reaches
Authentik or sshd. Authentik publishes no port. Its sign-in is served on
`chain-identity` alone, whose `lan-only` admits `${LAN_SUBNET}` and
`${WG_SUBNET}`. Every forward-auth request comes after its own chain's
allowlist, and its other callers are `gw_edge` containers, in
`${DOCKER_SUBNET}`.

The address Authentik logs is the one Traefik saw (No entry point trusts
`X-Forwarded-For`), except where an outpost names the client. A request carrying
an outpost's service-account token may set `X-authentik-remote-ip`
(`_get_outpost_override_ip` in `authentik/root/middleware.py`), and only the
LDAP and RADIUS outposts do (`DelegateClientIP`). Neither runs here, since this
Pi has the embedded proxy outpost alone.

sshd is admitted from `lo`, `wg0` and `@trusted_admin` alone. The DMZ reaches
neither: `gateway.nft` lets it reach Traefik's 80 and 443, where `lan-only`
refuses it before Authentik is asked, and `input` drops it before sshd. That
refusal is judged already, since the `crowdsec` middleware sits ahead of
`lan-only`, and the access log's 403s feed `crowdsecurity/http-probing`.

**What a naive change would break.** Adopting the parser reads as
identity-provider protection and bans no one, at the cost of a third-party
author's parser and scenarios in the agent. It has the shape of the Authentik
acquisition and the `auth.log` mount that were removed (No host log is mounted
into CrowdSec). It would start to ban only once a source outside the whitelist
reaches Authentik, through a chain that admits the DMZ or a forward put back on
the router, which is when this is revisited. Inside the trusted ranges, the
controls stay Authentik's second factor and sshd's own settings.

### No host log is mounted into CrowdSec (2026-10-03)

No host log is mounted into CrowdSec, and SSH brute force is not a detection
source.

**Why.** In `gateway.nft`, only `@trusted_admin` and `${WG_SUBNET}` reach sshd.
`@trusted_admin` is `${LAN_SUBNET}`, or `${ADMIN_SUBNET}` with
`TRUSTED_ADMIN_NARROW=1`. Both are whitelisted, so reading `auth.log` could
raise no decision. It would read as SSH protection, ban no one and hand an
internet-facing parser every host log. Taking the trusted ranges out of the
whitelist for sshd alone is rejected. A decision drops every packet from its
source, so a mistyped password would cut the operator's own device, or phone
over WireGuard, off DNS, SSH and every recovery tool, which is why §4 keeps
CrowdSec off `chain-internal`.

`crowdsecurity/linux` stays in `COLLECTIONS` mainly for `syslog-logs`, whose
`crowdsecurity/non-syslog` node is the only s00-raw parser that passes the
Traefik and AppSec streams on. It sets `evt.Parsed.program` from the
acquisition's `type` label, which `traefik-logs` and `appsec-logs` filter on
(`parsers/s00-raw/crowdsecurity/syslog-logs.yaml` in the hub), and
`crowdsecurity/traefik` does not pull it in. It also brings the date and GeoIP
enrichers and `whitelist-good-actors`.

**What a naive change would break.** Re-adding the mount and the acquisition
brings back a detection that cannot fire. Making the trusted ranges bannable for
SSH lets one mistyped login lock the operator out of the recovery path.
Disabling `crowdsecurity/linux`, through `DISABLE_COLLECTIONS` or
`cscli collections remove`, leaves every Traefik and AppSec line unparsed at
s00-raw with no log line, and takes the enrichers and `whitelist-good-actors`
with it even when `PARSERS` lists them. Dropping it from `COLLECTIONS` alone
changes nothing, since the image installs it at build.

### CrowdSec reads the access log from its end at every start (2026-10-03)

CrowdSec reads the access log from its end at every start, and nothing replays
what it missed.

**Why.** In tail mode the file source seeks to the end, both for a file found at
start and for one created later (`pkg/acquisition/modules/file/run.go`), and it
keeps no offset. No option changes it, and cat mode is one-shot. Requests
Traefik logs while `gw-crowdsec` is stopped, recreated (`make reload`,
`make render`, `make restart`, an image bump), running its entrypoint's hub
steps or crash-looping (§8) are therefore never analysed, and nothing says so.
AppSec is unaffected. `access.log` and Vector's archive still hold the lines.
This replays a cut, repeating the alerts and bans of any line already analysed:

```sh
sudo podman exec gw-crowdsec crowdsec -c /etc/crowdsec/config.yaml \
  -dsn file:///var/log/traefik/<cut> -type traefik -no-api
```

**What a naive change would break.** Making Traefik wait for CrowdSec with
`service_healthy` would close only the first bring-up's window, and keep every
route down for as long as the agent's DNS crash loop lasts (§8). Treat a quiet
`cscli alerts list` after a restart as a gap, not as quiet.

### `make ban` refuses a whitelisted address (2026-10-03)

`make ban` refuses a whitelisted address, and restarts the host bouncer when the
address is already in its sets.

**Why.** The engine's whitelist filters detections, never a decision added by
`cscli`. The host bouncer has no trusted-IP list, so a ban on a LAN device would
cut it off DNS, SSH and WireGuard for 24 hours. The LAPI allowlist refuses such
a ban too (The LAPI allowlist holds the whitelist's ranges and nothing else),
and the guard refuses it before it is sent. The guard reads
`config/rendered/crowdsec/whitelists.yaml`, not a copy of it, and refuses every
address while that file names no network, as an empty or truncated render would.
It judges an IPv4-mapped address (`::ffff:192.168.0.50`, the form in which a
dual-stack socket reports an IPv4 client) as the IPv4 address the bouncer bans
it as (`nftables.go`), and refuses that spelling, which `make unban` and the
restart would not find.

The bouncer never lengthens a kernel ban: `commitAddedDecisions` skips an
address already in any of its sets (`nftables.go`), and the LAPI sends the
longer decision once and never again. A restart's first pull sends every active
decision at its longest. The Traefik plugin takes the longer one regardless
(`cache.Set` in `handleStreamCache`).

**What a naive change would break.** Dropping the guard leaves the LAPI
allowlist alone between one mistyped `make ban` and a household device, or the
operator's own phone, cut off DNS and the VPN. Dropping the restart leaves a
`make ban DURATION=24h` over a scenario's 4 h ban enforced in Traefik for 24 h
and in the kernel for 4 h, with DNS, WireGuard, SSH and Squid open to the
address for twenty. The restart lifts every kernel ban for the second it takes,
so it runs only when the address is already in a set. A Central API refresh that
lengthens an entry meets the same skip, and nothing restarts the bouncer for it.

### CrowdSec enrols by a key from `.env`, never on a command line (2026-12-06)

Console enrolment takes `CROWDSEC_ENROL_KEY` from `.env`. The crowdsec step
sends it itself, once, with context sharing and bans by hand off, after the
allowlist is in place. Without a key, `make crowdsec-enrol` enrols by a link.
Nothing passes `ENROLL_KEY`.

**Why.** A key on cscli's command line would be readable by every local account
in `/proc` while it ran. So `crowdsec-setup.sh` makes the Central API's own two
calls, as `cscli console enroll` makes them: a login with the credentials
CrowdSec registered, then the enrolment (`cliconsole/console.go` and
`pkg/apiclient/auth_service.go`). The key goes from `.env`, which root alone
reads, to the request's body through the environment of the step's own process.
Unlike cscli, the calls leave CrowdSec's console options as they are. The
console holds an engine enrolled by key until it is accepted on its Security
Engines page, unless the account's Auto-enroll is on, so the step waits a
minute, then says so and goes on. The acceptance shows as `organization_id` in
the Central API's token. The LAPI takes it up, and starts the console's channel,
PAPI, only at a start or a reload (`NewServer` in `pkg/apiserver/apiserver.go`),
so the first run to see it reloads CrowdSec, whenever the console accepted. A
run tells by the LAPI's own line at its last start or reload, and a line the
Pi's capped journal no longer holds counts as taken up, or a CrowdSec that has
run for weeks would reload every morning. Without a key,
`cscli console enroll --quick` asks the console for a link that its owner opens
while signed in.

An enrolment turns on `manual`, which sends every decision added by hand to the
Central API as the household's report (`shouldShareAlert` in `apic.go`), the
smoke test's daily one included. It also turns on `context` by default, whose
`target_uri` is each request's path with its query string
(`contexts/crowdsecurity/http_base.yaml` in the hub), so a Jellyfin `api_key`
would reach the console in an alert's signal. Both stay off, and the daily run
turns either off again.

The entrypoint runs `cscli console enroll` at every start while `ENROLL_KEY` is
set, under `set -e` and with no record that it enrolled before
(`docker_start.sh`), and cscli exits non-zero on any refusal or error from the
console, so the LAPI and AppSec would never start. Enrolment rides on the
Central API credentials in `gw_crowdsec_config`, and outlives restarts without
the key.

On a paid plan, enrolment also gives the console write access: PAPI orders add
decisions, which only the LAPI allowlist filters, and delete any decision
(`papi_cmd.go`). The console account is then inside the trust boundary of a root
process. Give it a second factor, and put the trusted ranges in the LAPI
allowlist before enrolling (The LAPI allowlist holds the whitelist's ranges and
nothing else).

**What a naive change would break.** Handing the key to `cscli console enroll`
puts it in an argv and turns context sharing on. Passing `ENROLL_KEY` again
brings back a CrowdSec that a console refusal or outage keeps down at every
start, with context on. `make smoke` fails while context sharing is on.
Enrolling on a paid plan without the allowlist lets a console user, or a
compromised console, drop the LAN, WireGuard or container range in the Pi's
kernel.

### A ban the agent makes is told to `ALERT_URL` (2026-12-02)

The two-minute summary job tells `ALERT_URL` of each ban the agent makes itself:
the kind of source, the scenario and how long, never the address.

**Why.** Nothing outside the house reaches Traefik, so such a ban is a DMZ host,
or a container whose address left the whitelist, cut off from everything through
the Pi for four hours, with nothing but the dashboard's count to say so.
`alert.sh` sends no address to a notification service, and neither does this.
Each alert is told once, as "A DMZ host, banned for 4h by http-probing.", a send
that fails is tried at the next run, and the record keeps the last day's alerts
alone.

**What a naive change would break.** Adding the address puts the household's
addressing in a third party's store. Sending bans pulled from the Central API or
added by hand floods the channel with what nobody needs to act on.

## Squid

### Squid caches plain HTTP alone (2026-10-03)

Squid caches plain HTTP alone, with no TLS interception.

**Why.** Repositories that installers still configure over plain HTTP are the
traffic worth caching, and their packages are signed. They include Debian's
container images and, by its documentation, its netinst, Ubuntu and Proxmox's
No-Subscription repository. Debian's cloud images default to HTTPS, and are
cached only once switched to `http://` (docs/02-networking.md). Caching HTTPS
needs SSL-bump: a private CA on every device, broken pinning and a gateway that
can read every session.

**What a naive change would break.** Enabling `ssl_bump` to "improve the hit
rate" turns the proxy into an interception device, and silently widens exposure
further than any other change in this repository.

### Rejected: a transparent or LAN-wide cache (2026-10-03)

**Why.** LAN traffic does not traverse the Pi. Redirecting it there to enable
caching would make the Pi the router for the whole network, to accelerate the
small fraction of traffic that is still cacheable.

**What a naive change would break.** A WCCP or DNAT redirect makes the Pi a
single point of failure for all internet access, on hardware sized for ingress
rather than routing.

### Squid denies private destinations (2026-10-03)

Squid's `internal_dst` deny, ahead of every allow, names `${DOCKER_SUBNET}`,
every private range (`10.0.0.0/8`, `100.64.0.0/10`, `172.16.0.0/12` and
`192.168.0.0/16`) and the declared LAN, WireGuard, DMZ and IoT ranges.

**Why.** Squid sits on `gw_edge`, so it can reach every routed container by
address, though it cannot resolve their names: `dns_nameservers 172.28.0.12`
replaces the container's own resolvers (`src/dns_internal.cc`), and AdGuard and
Unbound hold no container names. With source-only ACLs, any LAN client could
proxy to `gw-dozzle`'s or `authentik-server`'s address and arrive behind the
Traefik chain meant to authenticate it. Every private range is named because the
declared ranges alone would leave the IoT network, and any other segment at
home, open as a destination to every client Squid admits.

`make validate` fails a `DOCKER_SUBNET` that does not hold every network
`host-prep.sh` makes, or that overlaps the LAN, WireGuard or DMZ range. It fails
an `internal_dst` that leaves out any part of the four private ranges or of the
LAN, WireGuard, DMZ, container or IoT range, and a deny that is not ahead of
every allow. `make smoke` asks Squid for AdGuard's `gw_edge` address, a LAN host
and, when there is one, an `${IOT_SUBNET}` address. It expects 403 from each.
Squid logs `Ignoring earlier... because it is covered by...` for each declared
range inside a private one at every start. The declared lines stay, so a range
declared outside the private ones is still refused.

**What a naive change would break.** Removing the deny restores an
unauthenticated path to every admin UI, reachable with one `curl -x`. So does a
`DOCKER_SUBNET` that misses a network, since the containers on it are then
reached by address, past every chain.

### Squid resolves at AdGuard's address on `gw_edge` (2026-12-13)

Squid's `dns_nameservers` is `172.28.0.12`, AdGuard's fixed address on
`gw_edge`, the bridge both containers are on. `make validate` fails any other
value, and an AdGuard at any other address on `gw_edge`.

**Why.** It named `${PI_LAN_IP}` before. A lookup there left the bridge for the
Pi's own address and came back through the DNAT on AdGuard's published port,
masqueraded on the way: a path through netavark's rules and the conntrack entry
of Squid's one UDP socket, whose source port stays the same for as long as
Squid runs. On the Pi, `make setup` ended with Squid giving no answer for
`deb.debian.org` in ten seconds. In a sandbox the same path answered every time:
with the gateway's ruleset loaded, after AdGuard's stand-in restarted and with
eth0's address removed and put back. So the cause on the Pi is not proven
(docs/records.md). On the bridge a lookup passes between two containers with
no NAT, and the forward chain already accepts same-bridge traffic, so whatever
the cause was, the path has fewer parts to fail.

**What a naive change would break.** `${PI_LAN_IP}` puts the NAT back in every
lookup. A public resolver takes AdGuard's blocklists away from everything the
VMs fetch through Squid. AdGuard's name resolves nowhere here, as no network has
a name service. Moving AdGuard on `gw_edge` without this line leaves Squid
asking an empty address, or another container.

### Squid's `cache_dir` is aufs, not ufs (2026-10-03)

Squid's `cache_dir` is `aufs`, not `ufs`.

**Why.** `ufs` does cache I/O on the main thread, so one slow SD-card read
stalls every client. The on-disk format is identical, so the choice costs
nothing.

**What a naive change would break.** Going back to `ufs` brings back
head-of-line blocking, which presents as "the proxy is slow" under concurrent VM
updates.

### apt's indexes are pinned to `0 0% 0 refresh-ims` (2026-10-03)

Squid's `refresh_pattern` for apt's indexes is `0 0% 0 refresh-ims`.

**Why.** A stale `Packages` file checked against a fresh signed `Release` is
what produces apt's `Hash Sum mismatch`, and the catch-all `refresh_pattern .`
would otherwise allow it.

**What a naive change would break.** Removing these patterns breaks apt
intermittently on every VM, in a way that looks like a mirror problem rather
than a proxy one.

### Squid logs to stderr, and keeps a copy for the cache report (2026-12-02)

Squid writes `cache.log` and its access log to stderr, and keeps a copy of the
access log for `cache-report.sh` in `/var/log/squid/access-report.log`.

**Why.** The image's entrypoint, Pebble, tails `access.log`, `error.log`,
`store.log` and `cache.log`, and `tail` begins with the last ten lines of each,
so every restart Pebble made of a failed Squid would put ten of each in Dozzle
and the archive again. Pebble's stop ends the tails with Squid, before the lines
Squid writes as it stops, which under Podman, where the stop removes the
container, would never be seen. Squid writes `cache.log` to `/dev/stderr`, and
its access log there through its log daemon, so Pebble passes each line on as it
is written, Squid's stop lines and resource summary included, and nothing writes
the tailed files.

The copy is named apart from `access.log`, which a tail would pass on a second
time. `cache-report.sh` reads a file because Pebble puts a timestamp and
`[squid]` before every line of the container's log, enough to shift every field
the report's filter reads. Squid in the 26.04 rock starts as `_daemon_` and
never changes identity (`tools.cc`), so it can open stderr, Pebble's pipe.

**What a naive change would break.** At the package's default paths, each
restart Pebble makes repeats the last ten lines of each file, and the lines
Squid writes as it stops are lost. A copy at `access.log` puts every access line
in the log twice. Without the copy, `cache-report.sh` has nothing to read.

### Squid runs on Ubuntu's 26.04 rock (2026-10-03)

Squid runs on the 26.04 LTS rock, `ubuntu/squid:7.2-26.04_edge`, whose build
carries Squid 7.7 (docs/records.md, under Squid).

**Why.** The 26.04 track is built by oci-factory from a commit-pinned recipe and
re-released every few days, which is how resolute-security reaches it. It is
supported until 2031-05. The 24.04 track comes from Canonical's legacy pipeline
and is re-pushed by hand, so it lagged noble-security and lacked the fix for an
out-of-bounds read in the FTP gateway that any allowed client reaches with an
`ftp://` URL (CVE-2026-47729, SQUID-2026:4). `_edge` is the only risk the 26.04
track publishes and the cost of choosing it.

Every directive in `gateway.conf.tmpl` is checked against `cf.data.pre`, `aufs`
is in the binary's configure string, and the image's `squid.conf`, `debian.conf`
and `rock.conf` leave the directory-level `conf.d` mount load-bearing. The rock
is chiselled: it has `sh`, `tail`, `grep` and `awk`, and no `bash`, `du`, `sed`
or `find`. Its entrypoint is Pebble, it runs as `_daemon_` (584792) and its
binary is `squid-gnutls`.
`pinger_enable off` is set because the unprivileged pinger logs
`FATAL: Unable to open any ICMP sockets` at every start, for a netdb that only
ranks `cache_peer` candidates, of which there are none.
`shutdown_lifetime 3 seconds` is set because Pebble kills Squid five seconds
after SIGTERM, so at the 30-second default Squid would be killed mid-wait and
the next start would rebuild the cache index from a dirty log, while at 3
seconds it logs "Exiting normally".

**What a naive change would break.** Pinning by digest alone freezes the
rebuilds that are the reason for choosing it, and `check-tags.sh` cannot parse a
bare digest reference. Removing `PEBBLE_VERBOSE` takes Squid out of the
container's log, Dozzle and the Vector archive with no error. Reusing a
`gw_squid_cache` first written by the 24.04 image fails with `Permission denied`
on every swap directory, because it belongs to `proxy` (13), and the engine
copies an image's ownership only into an empty volume. Pebble then restarts
Squid inside a container Podman reports as running, its unit's `NRestarts` 0, so
only `make smoke`'s check of :3128 sees it. `/var/log/squid` is not a volume, so
the copy of the access log that `cache-report.sh` reads lives in the container's
writable layer, and goes with every recreate.

## Logs, monitors and alerts

### Vector, not Loki or a full log stack (2026-10-03)

Vector archives the Pi's logs, not Loki or a full log stack.

**Why.** Dozzle keeps nothing. Vector adds one small process, writes compressed
NDJSON partitioned by day and can ship off-box, while a query stack costs
several hundred MB the Pi is already spending on Authentik (No Grafana and no
Loki). Each record is filed under the `${TZ}` day of its own time, not the day
Vector read it. That is the access log's `time`, and for every other record the
API's stamp or the journal's. Squid's records are among those, since Squid logs
to stderr and keeps a copy for the cache report. A record filed on a stamp other
than its own, as a Traefik line with no readable `time` is, carries
`gw_time_from: read` and is reported at warn.

The off-box sink takes its events through `remote_redacted`, which blanks
credentials on the way out only. In query strings it blanks `api_key`, `code`,
`state`, `password`, `secret` and any name holding `token`, `itoken` and
`id_token_hint` among them. It also blanks the outpost's `rd`, the URL a visitor
with no session asked for, and the sign-in page's `next`, which carries it on.
Authentik's flow pages pass their whole query to `/api/v3/flows/executor/` as
one value, `query`, percent-encoded, so an invitation's `itoken` and a recovery
link's `flow_token` are names no pattern sees there, in Traefik's log and in
Authentik's own. `query` is blanked on those lines alone, since elsewhere it is
a search's name. The access log and the archive keep them, because CrowdSec's
scenarios read query arguments.

Traefik keeps every query parameter in `RequestPath` by default
(`queryParameters` in `pkg/observability/types/logs.go`, copied in
`pkg/middlewares/accesslog/logger.go`). Jellyfin's web client opens its
websocket with `?api_key=` and its access token. Traefik's JSON writes `&` as
`\u0026`, because logrus escapes HTML by default, so that is a separator too.
Actual's sign-in ends at `/openid-cb?token=`, which the `token` names cover.
Ghostfolio's ended at `/<language>/auth/<JWT>` before 3.104.0, a token it
honours for 180 days, in the path, so `remote_redacted` also blanks
`/auth/eyJ…`, a JWT opening with the encoding of `{"`, and leaves
`/api/v1/auth/anonymous` and `/en/authors/eyJunk` whole. From 3.104.0 a login
code in the fragment, which no browser sends, takes its place, and the blanking
stays for a release taken back. Both routers write no access log at all
(Actual's, Ghostfolio's and Inbox Zero's routers write no access log), nor does
`aurral-subsonic` (Aurral is at `music.${DOMAIN}` on `chain-internal`, with its
onboarding refused). Wallos signs out with `?id_token_hint=` and its ID token, a
JWT carrying the user's name, address and groups, which is why any name holding
`token` is blanked, while `q=tokenomics` stays whole.

Aurral's Subsonic clients sign every call to `/rest/` in the query string, with
`p=`, the password in the clear or as `enc:` and its hex, or with `t=`, the MD5
of the password and the salt in `s=`, against which a guess can be tested
offline. The names are too short to blank everywhere, where `p=2` is a page and
`t=week` a period, so `p` and `t` are blanked only on lines holding `/rest/`.
OpenSubsonic's `apiKey=` is blanked everywhere already. `aurral-subsonic` writes
no access log, so this is the second line, for the day a router logs them. The
gateway's `validate.sh` runs the program in Vector's image on a line for each of
these and on their look-alikes, whenever that image is pulled.

**What a naive change would break.** Adding Loki and an agent for a household's
log volume trades real memory for a search box. The durability claim is per
source: the Traefik access log is a `file` source and is checkpointed, but
`docker_logs` stamps `now_timestamp` at start and writes no checkpoint, so
container logs produced while Vector is down are lost, and no option changes
that. Pointing the remote sink back at `traefik_stream` hands every Jellyfin
session's token, the administrator's included, to the log host. Dropping the
time parse from `traefik_stream` files a backlog read after a restart across
midnight under the day it was read.

### No Grafana and no Loki (2026-10-17)

There is no Grafana and no Loki, on the Pi or on a VM. Dozzle is the live view
of the Pi's containers and the VMs'. Vector keeps the Pi's archive. Uptime Kuma,
the heartbeat and `make smoke` do the alerting, and Proxmox's own graphs show
each guest's load.

**Why.** Neither is essential. What they would add is a query over weeks of
every host's logs at once, dashboards over metrics nothing here collects and
alerts on what a log line says. What the household needs of its logs is why
something failed, now. Dozzle shows that across the Pi and the VMs, and the
archive keeps the Pi's history, where the parsers that face the internet run.

Loki, Grafana and Alloy together held about 355 MiB on a test host before any
retention built up, and their images take 3.1 GB. No host has that to give. The
Proxmox host's 16 GB is promised past its total already, with ballooning and KSM
making up the difference (docs/08-proxmox.md §10), and the media VM's memory is
pinned by its card. The Pi keeps the 2 GB Authentik states as its minimum beside
CrowdSec and AdGuard's lists (README.md, Sizing and alternatives). Both would
also be a web UI with logins of its own to put behind Authentik, and a pipeline
that moves: Promtail reached its end of life on 2 March 2026, and its users must
move to Alloy. Grafana Cloud's free tier, fed by Vector's off-box sink, is not
taken either, since every log line would leave the house to be kept by a third
party.

**What a naive change would break.** Run on today's host, they take memory from
guests that have none spare, or on the Pi from Authentik. What would change this
is 32 GB in the host, the cheaper fix docs/08-proxmox.md §10 already names, with
a need to search past days of the VMs' logs or to alert on a log line. Then Loki
and Grafana go on a VM of their own, about 1.5 GiB, with Grafana on
`chain-admin` and signing in through Authentik's OpenID. The Pi feeds Loki
through Vector's own `loki` sink, so nothing new runs on it. Each VM feeds it
through an Alloy of its own. Dozzle stays the live view.

### Dozzle is kept apart (2026-10-17)

Dozzle is on `gw_logs`, an internal network it shares with Traefik and Uptime
Kuma alone, and on `gw_dozzle`, alone, which `gateway.nft` narrows to the VMs on
7007 and 2375. It reads Podman's API through `dozzle-socket-proxy`, which has no
network, on a policy of reads alone.

**Why.** Dozzle asks no one to sign in (`none`), so Traefik's `chain-admin` is
its whole authentication. On `gw_edge` or `gw_socket`, every container beside it
(Squid, AdGuard, Authentik's server, Vector, Homepage, security.txt and the
shared proxy) would reach its port directly, and with it every container's logs
here and on the VMs, the notification rules its agents run and Dozzle Cloud
linking. On `gw_logs`, Traefik's route reaches it, and so does Kuma's monitor.

`gw_logs` is internal, so it is nobody's way out or default route, since
netavark gives an internal network no gateway for a container to route by.
`gw_dozzle` is not internal, since Dozzle dials its agents, and it holds Dozzle
alone. `gateway.nft` lets it reach every VM `.env` names on 7007 and 2375 and
drops the rest: no internet, so no Cloud and no notification out, no other LAN
host and no DNS, since every address it dials is written out. Its output chain
drops this host's own traffic to Dozzle's port on either bridge. Otherwise
wg-easy and any local account, which share the host's namespace, would open it
at Dozzle's address, past the drops between bridges, which cover forwarded
traffic alone.

`dozzle-socket-proxy` follows the dashboard proxy's pattern:
docker-socket-proxy's image running this repository's whole policy,
`config/static/socket-proxy/dozzle.cfg`, whose rules are the media VM's agent
policy. It answers on `gw_dozzle_socket`, which Dozzle mounts read-only. It
allows the container list, events, ping, version, info and a container's `json`,
`logs` and `stats`. Every write and every other read gets 403. The shared proxy
then serves Vector alone, which calls `events`, the list and a container's
`json` and `logs`, so `INFO` is 0 and its block keeps no `stats`. Homepage's
Dozzle tile shows no status, since Homepage is on `gw_edge` alone. Its tile in
Containers shows Dozzle's health.

`make validate` fails any other service on either network, Dozzle on any other
network, `gw_logs` not internal and `gw_dozzle` internal. It fails a change to
Dozzle's `DOCKER_HOST` or socket mount, any departure from the proxy's shape and
policy and an agent or remote host anywhere but a VM's address on 7007 or 2375.
It fails a `gateway.nft` that lets `gw-dozzle` reach anything but those or keeps
it from them. It fails one that lets this host reach Dozzle's port too. It also
fails an Uptime Kuma monitor or Homepage status that asks a container on no
network it shares, and `INFO` or `stats` back on the shared proxy. `make smoke`
has throwaway containers on `gw_edge` and `gw_socket` ask for Dozzle by name and
at its address, which must fail. It also asks the proxy's socket for each read
and each refusal, never through a link (Root opens the containers' volumes
without following a link).

**What a naive change would break.** Putting Dozzle on `gw_edge` or `gw_socket`
hands every container there every log, and so does adding any other container to
`gw_logs`. `gw_logs` made without `internal` would be a way out its members are
not narrowed on: `gateway.nft` accepts what `gw-logs` sends as it does
`gw-edge`'s, and only the order the routes' metrics give, by name, would keep
Dozzle's own traffic on `gw-dozzle`. Widening `gw-dozzle` past the VMs' 7007 and
2375 gives whoever reaches Dozzle the internet, and Dozzle Cloud with it. An
agent on the standby or on Proxmox needs a rule here first, which
`make validate` says. A VM's remote-host proxy copied from the Pi's template
must put `stats` back in its block for Dozzle.

### Dozzle reads the media VM through Dozzle's agent (2026-10-17)

Dozzle reads the media VM through Dozzle's agent there, named in
`DOZZLE_REMOTE_AGENTS`, on this deployment's own pair. `scripts/dozzle-pair.sh`
makes the pair into `.env` as `DOZZLE_AGENT_CERT` and `DOZZLE_AGENT_KEY`, and
the operator copies it into the VM's `.env`. Dozzle reads it from root's files,
never from its environment. They are bound from
`/etc/selfhost-gateway/dozzle-pair/`, which `host-prep.sh` writes.

**Why.** Hub and agent authenticate each other with one pair, each presenting it
and trusting its certificate alone (`internal/agentcerts/certs.go`, and
`server.go` and `client.go` in `container/agent/`), so the pair is the
credential. Unset, Dozzle presents the pair built into every copy of its image
(`cli/certs.go`), which anyone holds. `DOZZLE_REMOTE_HOST`, a remote engine API,
offers no credential and every call the engine serves, so it stays for a host
that cannot run an agent. The pair lives in `.env` because the backup carries it
encrypted.

In Dozzle's environment the key would be read by Vector through container
inspect, so `host-prep.sh` writes it out, root's, the key 0600, by a rename and
only when it differs, and removes the files when `.env` has no pair. The
directory is bound with `create_host_path: false`, so on a Pi where
`host-prep.sh` never ran, `up` fails, since Podman refuses a bind whose source
is missing. Dozzle never starts on an empty directory, where it would present
its image's pair, which no agent here accepts. A new pair changes Dozzle's
`selfhost.dozzle-pair` label, its certificate, so the next `up` recreates it to
read the new files.

The agent does whatever a hub holding the pair asks, writes included, and checks
nothing (`container/agent/server.go`), though it logs each call that changes a
container as an `agent audit` line. The VM therefore puts it behind a socket
proxy that refuses every write (media/docs/decisions.md, The agent reaches
Podman's API through `dozzle-socket-proxy` alone).

`make validate` holds the pair to what Dozzle asks of it. The certificate and
its key must authenticate each other both ways, as hub and as agent. The
certificate must be valid by the host's clock, which it tests first, with a note
within 60 days of its end. It holds Dozzle's mount, paths and label. It holds
Dozzle's shell and actions at `"false"`. It refuses `DOZZLE_CERT_PEM` and
`DOZZLE_KEY_PEM`, and holds each entry of `DOZZLE_REMOTE_AGENTS` to characters
that Go's CSV reading, Python's and `smoke.sh` take alike. With the media
directory beside, it fails an agent running there that `DOZZLE_REMOTE_AGENTS`
does not name, one named that does not run, its port without a port monitor
keyed by its service and, while it runs, a pair that differs and a release other
than this Dozzle's. `make smoke` holds the pair's files to `.env` and Dozzle's
label to both, and runs `agent-test` from inside `gw-dozzle`, at Info, for each
agent named.

**What a naive change would break.** Leaving the pair unset leaves every agent
to anyone holding Dozzle's image. The pair in Dozzle's environment is Traefik's
and Vector's too. An agent named here and not running is dialled and warned of
every few seconds, and one running and not named is a host nobody sees. A
release apart from the hub's shows only as outdated, while an RPC either adds is
one the other lacks. One pair serves every agent, so whoever holds one agent
VM's `.env`, or is root there, reads every other agent's containers.

### Dozzle's agent carries the media VM's environment to the Pi, accepted (2026-11-30)

**Why.** The agent sends each container's environment as inspect returns it,
values included, and refusing inspect at the proxy breaks its view of every
container. Dozzle shows the names alone while `DOZZLE_ENABLE_SHELL` is false,
which `make validate` holds, so the values are readable by code running as
Dozzle, on a network only Traefik and Uptime Kuma share, or by root on the Pi,
which holds the gateway's own `.env`. The VPN's private key, the one secret that
is an account elsewhere, reaches gluetun as a file and does not travel. The rest
stay variables, since they open this house's own databases and apps.

**What a naive change would break.** Refusing inspect blinds Dozzle to the media
VM. Moving every secret to a file needs a wrapper for each image that reads none
from a file.

### Dozzle's pin, with its checks off and its wizard shut (2026-11-20)

Dozzle is pinned by tag and digest, with the image check off and the release
check manual. Its setup wizard never opens: a read-only `dozzle.yml` holding
comments alone is mounted in `/data`, and the six settings the wizard writes
that a variable can hold are locked by environment as well.

**Why.** v11.1 is the floor, for a stored XSS in the log viewer that its notes
did not call a security fix (GHSA-v879-vjhp-gmhc). Any process that writes a
container log could forge the U+E002 and U+E003 URL markers around a
`javascript:` URL, which the viewer rendered as a live link.

The same release added a setup wizard with a write window that needs no sign-in.
For 15 minutes after a start whose `/data` is empty, anyone who reaches Dozzle
may write `/data/dozzle.yml` and `users.yml` through `/api/setup`, and ask
Dozzle to restart itself. Upstream's guard, that a reboot cannot open it,
assumes `/data` is a volume. Here it is a tmpfs, so every start would be a fresh
install. From v11.3, the window also dials whatever host and port it is given
and keeps it in `remoteAgents` (`POST /api/setup/agents`), which makes it a port
scanner from inside the gateway's networks, and sends an attached host the
notification and Cloud settings, Cloud key included. It also writes and returns
an agent certificate with its private key (`POST /api/setup/agent-cert`). No
variable locks either step, and `DOZZLE_DISABLE_SETUP_WIZARD` only hides the
page.

So `/data` is never empty. `config/static/dozzle/dozzle.yml` is mounted
read-only at `/data/dozzle.yml`, and Dozzle takes a `/data` holding any file but
a dotfile for an earlier install's (`FreshDataDir` in
`internal/config/file.go`), for which no window opens (`web/setup.go`). Every
write to `dozzle.yml` is a setup route's, so read-only costs nothing. The six
locks stay for a start without the file: `DOZZLE_AUTH_PROVIDER`,
`DOZZLE_ENABLE_SHELL`, `DOZZLE_AUTO_UPDATE`, `DOZZLE_ENABLE_ACTIONS`,
`DOZZLE_UPDATE_CONTAINERS` and `DOZZLE_AUTO_CLEANUP`, each of which the wizard
answers 409 while it is set. `DOZZLE_UPDATE_CONTAINERS: "off"` changes nothing
while actions are off. The default is `labelled`. A value outside `off`,
`labelled` and `all`, or a clean-up mode outside `off`, `daily` and `weekly`,
stops Dozzle at start.

Nothing Dozzle fetches is turned on: analytics are off and the Cloud client has
no key, while the update and clean-up schedulers need actions. Two calls the
proxy denies need nothing done. `GET /images/{id}/json` behind `GET /api/setup`
is discarded without a log. `GET /system/df` for volume sizes comes at most
every 20 minutes while a page is open and is logged at Debug. Routes that need
actions, updates or MCP answer 404, and the inspect drawer's network and volume
reads get the proxy's 403. A webhook's URL and headers may name `${VAR}`s of
Dozzle's own environment, but none under `DOZZLE_`, `DOCKER_` or a cloud's
prefix (`notification/dispatcher/env.go`), which leaves `TZ` with the `PATH`,
`HOSTNAME` and `HOME` the image and the engine set. The media VM's agent refuses
a hub's container actions and shell, since its own `DOZZLE_ENABLE_ACTIONS` and
`DOZZLE_ENABLE_SHELL` are false. Dozzle Cloud linking stays open to anyone past
`chain-admin`, which the `none` provider allows, though Dozzle's own bridge
reaches no internet to link through. The latest run is in docs/records.md, under
Dozzle v11.6.1.

**What a naive change would break.** Removing the mount, or making it writable,
opens the window at every restart, and no lock covers agents or the certificate.
`make validate` fails both, and `make smoke` asks the running Dozzle. Anything
but comments in the file is applied: Dozzle merges its settings into every key
the environment leaves unlocked and dials every agent it lists. Deleting a lock
"because it only restates the default" leaves that key to the wizard should the
file go, and `make validate` asserts all six. Allowing images, services or
`/system/df` in `dozzle.cfg`, Dozzle's own proxy's policy, is the wrong repair.
A named volume at `/data` would close the window after the first start but not
during it, and would add a volume that `host-prep.sh` must create and the backup
must carry, for a log viewer's preferences.

### Vector's file fingerprinting is left at its default (2026-10-22)

Vector's file fingerprinting is left at its default, a checksum of the first
line.

**Why.** `device_and_inode`, once set explicitly here, resumes at the stale
checkpoint offset whenever logrotate's rename-and-create gives the new file a
recycled inode, dropping everything written until the next restart. The default
is `impl Default for FingerprintConfig` in `src/sources/file.rs`. Each move of
Vector's pin runs the new release and the old taking over each other's
checkpoints while the log grows (docs/records.md, under Vector).

**What a naive change would break.** Re-adding `strategy: device_and_inode` for
"stability" brings back silent, intermittent loss of the access log, the one
stream the archive exists to keep (Vector, not Loki or a full log stack).

### Vector looks for a new access log once a minute (2026-12-25)

Vector's `glob_minimum_cooldown_ms` is 60000, so once a minute it looks for a
new access log and writes its place in the one it reads. The archive keeps the
default `idle_timeout_secs`, 30.

**Why.** At the default, a second, it wrote its place for each second a line
came: a new file, synced to the card and renamed over the last
(`checkpoint_writer` in `lib/file-source/src/file_server.rs`, and
`checkpointer.rs`, at v0.64.0). A line a second for a minute cost 58 of them and
692,224 bytes, and costs one and 57,344 now (docs/records.md, under Vector). A
stop writes the place as well, so only a crash or a power cut has lines archived
twice, at most a minute of them.

A look also ends the file logrotate renamed: Vector lets go of it at its end,
while Traefik goes on writing there until the `USR1`. At a look a second a
rotation often had one between the two, and what Traefik wrote after it reached
no archive.

**What a naive change would break.** A longer `idle_timeout_secs` would spare a
sync for each quiet stream. It would also keep open any stream that writes more
often than that. An open stream's last lines are in memory alone, and a power
cut loses them: of 41 written in 40 seconds, ten bytes were on the disk.

### Vector drops a container's line it has already passed (2026-10-22)

Vector's `container_once`, a `dedupe` on the container, stream, stamp and text
that holds the last 5000 lines' keys, drops a container's line it has already
passed.

**Why.** `docker_logs` follows a container from a whole second before its last
line, and takes a line stamped as the last one, in the same generation, as new
(`log_since` and `new_event` in `src/sources/docker_logs/mod.rs`). When a
container it follows exits, it asks the API again and again, and that
container's last line would reach the archive, and the off-box copy, 69 to 128
times (docs/records.md, under Vector). Each line is stamped as it is
written, so two lines share all four keys only when a container wrote the same
text twice within one tick of the host's clock, and then the archive keeps one.
A container that stays quiet while more than 5000 lines of others pass can have
one repeat through, since the cache evicts by count.

**What a naive change would break.** Removing it brings back the repeats at
every exit of a followed container. Matching on fewer fields drops real lines:
on `message` alone, every line a container repeats. A cache bounded by age
instead of count would need a bound on how long a container stays quiet before
it exits, which nothing gives.

### The access log is rotated by signal, not `copytruncate` (2026-10-03)

logrotate renames Traefik's access log and signals Traefik, rather than using
`copytruncate`.

**Why.** Traefik reopens the log on `USR1` (`listenSignals` in
`pkg/server/server_signals.go`, and the access log's `Rotate`). `copytruncate`
is for a program that cannot be told to reopen, and loses what is written
between the copy and the truncation (logrotate(8)).

**What a naive change would break.** Switching to `copytruncate` to drop the
host dependency copies the day's log on the Pi's storage at every rotation, and
loses what is written in its window. Dropping the postrotate leaves CrowdSec
reading an empty file. CrowdSec misses what Traefik writes between the rename
and the `USR1`, since its tail reopens by path at the rename and never drains
the old file, so keep the postrotate short.

### Failures are reported by `OnFailure=` on the units (2026-10-03)

Failures are reported by `OnFailure=` on the units, not by anything inside the
stack.

**Why.** An alert that depends on the thing it reports on is no alert. Vector's
off-box sink, CrowdSec's notification plugins and Authentik's mailer are all
containers, so they are down in exactly the failure classes worth hearing about,
the same argument `schedule.sh` makes for the backup not depending on the stack.
The handler is a template, `gateway-alert@%n.service`, because systemd drops
every `MONITOR_*` variable when several units name one shared handler, and a
single handler could not say which unit it was reporting.

**What a naive change would break.** Consolidating the instances into one
`gateway-alert.service` looks tidier, and silently produces alerts that do not
name the unit. Putting `OnFailure=` on the `.timer` instead of the `.service` is
worse: a failing service sends the timer back to waiting, so the timer never
fails and the alert never fires.

### An off-box heartbeat on healthchecks.io (2026-10-03)

`gateway-heartbeat.timer` pings `HEARTBEAT_URL`, a check on healthchecks.io,
every five minutes, and the standby's `standby-heartbeat.timer` pings a separate
check of its own. Both are hosted, outside the house's power and WAN.

**Why.** `OnFailure=` cannot report a Pi that is off, a power cut or a WAN
outage, and Kuma cannot report itself: that needs something elsewhere that
expects a check-in and complains at its absence. A hosted service is the one
place a power cut or WAN outage at the house cannot reach, which a cron on
another machine at home is not, and healthchecks is open source, so an instance
hosted elsewhere takes the same URL.

The ping means healthy, not powered. `heartbeat.sh` sends it only while AdGuard
answers keepalived's rewrite probe and Unbound its TTL-0 record on
`${PI_LAN_IP}:53`, NTP has set the clock since the boot, Traefik answers HTTPS
on `:443`, both bouncers pulled within two minutes and Kuma stored a check
within five, and, while `ALERT_URL` is the Pi's own ntfy, ntfy answers its
health check at its address on `gw_edge` (Alerts go to the Pi's own ntfy). Kuma
publishes no port, so its check is read from its SQLite database, whose newest
`heartbeat` row every check writes (`server/model/monitor.js`), through no link
Kuma could put in its volume (Root opens the containers' volumes without
following a link).
Otherwise the reasons go to `/fail`, which alerts at once.

The first failed run goes to `/log`, which changes no state
(`hc/api/models.py`), so a `make restart` pages nobody. The unit fails only when
the check could not be told, and `alert.sh` reports the second miss. The ping is
a POST, which a check limited to POST still counts (`hc/api/views.py`), with the
URL on curl's stdin and each attempt bounded at 10 s. It leaves from the host
through the router: `gateway.nft`'s `output` chain accepts it, and the host's
last resolver is public, so a Pi whose AdGuard is down still reports it. The
body is the reasons, naming variables, never values. Healthchecks keeps the WAN
address and curl's version with each ping. The check has a period of 5 minutes
and a grace of 10, made by setup's heartbeat step or by hand
(docs/01-install.md, and The heartbeat's check is made from a key used once).

**What a naive change would break.** One check pinged by both hosts stays up
while either lives, and hides the other's silence. A ping sent before the
probes, or from an `ExecStartPost=` that runs whatever they found, turns the
check into a power light. A grace shorter than a period and a run pages for
every held failure, and dropping the hold pages at every restart. Failing the
unit on a failed probe as well pages twice, through `ALERT_URL` and the check.
An instance on the Pi, or behind it, goes down with what it watches:
`make validate` fails a `HEARTBEAT_URL` whose host is under `DOMAIN` or is an
address on `LAN_SUBNET`, `DMZ_SUBNET` or `DOCKER_SUBNET`, but cannot place a
name in another zone that resolves into the house.

### The heartbeat's check is made from a key used once (2026-12-07)

With `HEALTHCHECKS_API_KEY` set and `HEARTBEAT_URL` empty, each host's heartbeat
step, which the Pi's `make reload` runs too, makes the check through
healthchecks.io's API (`tools/healthchecks.py`), named `gateway heartbeat` or
`standby heartbeat`. It stores the check's ping URL as `HEARTBEAT_URL` and
empties the key in one write, before the schedule step installs the timer that
pings it.

**Why.** The check made by hand was the step of the heartbeat that could go
wrong silently: a grace under ten minutes pages for every late ping, a filter on
the body turns the empty success ping into nothing or a failure, and a check
without integrations pages nobody. The API sets each of them as the decision
above needs. The key can pause or delete every check in its project, so it is no
standing credential: read once, emptied as the URL is stored and revoked in the
project afterwards. `.env` goes into the backup, and a key left there would go
with it.

- The check is made or found by its name (`unique: ["name"]`, `hc/api/views.py`
  at v5.0.3), so a run that stopped after the check was made, or a host rebuilt
  without its `.env`, finds the same check and UUID again. A check found is
  given the schedule, methods, filters and integrations a new one gets.
- `channels: "*"` assigns every integration in the project. A project with none
  is a warning, not a refusal: an integration added later in healthchecks'
  interface assigns itself to every check (`assign_all_checks()`).
- The key travels in the `X-Api-Key` header alone, never in an argument, the
  body or the output. Redirects are not followed, so the header reaches no other
  host. A read-only key (`hcr_`) cannot make a check and is refused before
  anything is sent. `make validate` refuses such a key too, and one that is not
  32 characters long.
- A refusal fails the step with `.env` as it was: a wrong key, the plan's check
  limit, a reply without a ping URL `heartbeat.sh` can use or a schedule not
  kept. healthchecks.io out of reach, or answering 429 or 5xx, warns and lets
  the run go on. On the Pi the next `make reload` asks again, and on the standby
  `./scripts/setup.sh --from heartbeat` does.
- The ping URL is checked as `validate.sh` checks `HEARTBEAT_URL` before it is
  written: https, a path `heartbeat.sh` can extend and no endpoint's suffix.

**What a naive change would break.** A key kept in `.env` for later runs is a
credential that can pause the check watching the Pi, in every backup. A check
made without `unique` is a second check at every rerun, and the first, pinged by
nobody once `HEARTBEAT_URL` names the second, goes down and pages. Following a
redirect sends the key wherever it points. The step run after the schedule step
installs no timer until the next run.

### Every scheduled oneshot sets `TimeoutStartSec=` (2026-10-03)

**Why.** `Type=oneshot` disables the start timeout by default, so a wedged
`podman`, a hung `pg_dump` or an SD card that stopped answering leaves the unit
in `activating` forever. It never reaches `failed`, so no `OnFailure=` can fire.
`systemctl list-timers` shows the timer as running. That is the most likely real
failure of a headless Pi, and without a timeout the alerting could not see it.

**What a naive change would break.** Removing the timeouts brings back a class
of failure that alerts about nothing, and looks, from every command in the
documentation, like work in progress.

### Alerts and the heartbeat are the operator's to switch on (2026-11-30)

`ALERT_URL` and `HEARTBEAT_URL` may stay empty, and `make validate` notes each.

**Why.** Each needs an account the operator chooses, a topic for alerts and a
check for the heartbeat, and nothing here can make one for them. Empty, every
unit still runs and fails as it would, its failure in the journal and in
`make smoke`'s output, so nothing is hidden, only unannounced. Were either
required, a fresh install would stop on a third party's account before anything
worked.

**What a naive change would break.** Making either required blocks an install on
an account elsewhere. Dropping the note lets a Pi run unannounced without anyone
choosing it.

### The LAN inventory reports, and never alerts (2026-11-30)

`make inventory` is run by hand against its baseline, and is not wired to
`ALERT_URL`.

**Why.** It sees only what a device volunteers to the Pi, and the router's DHCP
makes a renewed lease read as an arrival and a departure, so wired to
`ALERT_URL` it would page on leases and teach the household to ignore pages. The
router's address reservations (docs/05-router.md §1) are what make its NEW and
GONE worth reading. What no device volunteers, only the router sees.

**What a naive change would break.** Wiring it to `ALERT_URL` pages on every
renewed lease.

### Uptime Kuma's `-slim-rootless` image (2026-12-02)

Uptime Kuma runs on upstream's `-slim-rootless` image, rebuilt here (Uptime Kuma
is rebuilt here without jsDelivr).

**Why.** The slim build leaves out Chromium and the embedded MariaDB, neither of
which anything here uses: about 860 MB against 2.49 GB for the full rootless
image, and no browser in a container that fetches addresses every minute.
Rootless runs as uid 1000, so the root filesystem is read-only with every
capability dropped. `/app/data` belongs to that user in the image, and the
engine copies the ownership into the empty volume on its first mount.
`UPTIME_KUMA_DB_TYPE=sqlite` skips the first-start page that asks for a
database. The monitors step turns the update check off, as Dozzle's release
check is. Kuma still fetches IANA's RDAP bootstrap list weekly, which no setting
stops (`server/model/domain_expiry.js`).

2.5.12 is the floor: from it, jsonata, which the JSON-query monitors evaluate,
runs in a `node:vm` context of its own under JSONata's guardrails
(`server/jsonata-sandbox.js`), since jsonata 2.2.2 and older can reach the
host's `Function` from an expression (jsonata#859). The image's `sudoers` lets
`node` run `service nscd start` and `stop` as root and nothing else, and
`no-new-privileges` ignores sudo's setuid bit all the same, so Kuma logs that it
failed to start nscd. The latest run is in docs/records.md, under Uptime Kuma
2.5.13.

**What a naive change would break.** The full image adds 1.6 GB and a browser. A
root image puts root in the one container that probes every address it is given.

### Uptime Kuma is rebuilt here without jsDelivr (2026-12-02)

Uptime Kuma is rebuilt here as `gw-uptime-kuma:<version>-slim-rootless`, from
`images/uptime-kuma` over upstream's `-slim-rootless` image, with its page's
flag font served by Kuma. It and Traefik's are the gateway's images built on the
Pi.

**Why.** Kuma's page adds a font of country flags from `cdn.jsdelivr.net`
wherever the system draws none, and the policy on `chain-status` refuses it
(§4). The image is upstream's with that address made
`/assets/TwemojiCountryFlags.woff2`, the copy upstream's image already carries
in `node_modules`, and each pre-compressed copy of the changed script, which
Kuma serves first, made again by its own Node. Nothing is fetched to build it,
so it builds on the Pi from the pull's base alone. `setup.sh`'s stack step and
`make update` build it, and `check-tags.sh` reads its upstream from the
Dockerfile, arm64 required as for every pin here. Each rebuild is checked to
name jsDelivr nowhere, in none of the three encodings Kuma serves the script in
(docs/records.md, under Uptime Kuma 2.5.13). A Podman build writes OCI's
format, which holds no health check, so the image loses the `extra/healthcheck`
upstream's declares, and `stacks/observability.yaml` declares it again at
upstream's timings.

**What a naive change would break.** Pulling upstream's image again leaves
Windows browsers' flags as two letters, since the policy refuses the font from
jsDelivr. Dropping the stack's health check leaves Kuma running unwatched,
since `make smoke` and the stack's wait read only a check the container has.
`make validate` holds the tag to the Dockerfile's, `pull_policy` to never, the
context to `images/uptime-kuma`, the Dockerfile to no `ADD` a sha256 does not
pin, the service to a health check of its own and every service but Traefik's to
no build.

### Uptime Kuma is declared (2026-10-03)

Uptime Kuma's monitors are declared in `config/templates/uptime-kuma`, and
converged by `scripts/uptime-kuma.sh` over Kuma's own socket.io API on every
install and reload.

**Why.** Kuma keeps its monitors in SQLite, with no configuration file and
deliberately no API for writing them, so monitors clicked together would be
state no file records, lost with the volume and checked against nothing. The
converge signs in as the admin account it makes on an empty database. It adds,
changes and removes only monitors tagged `declared`. One made by hand is left
alone, and one paused in the UI stays paused. AutoKuma's files provider could
hold these monitors, but it is a second long-running container keeping Kuma's
admin password in its environment. Container inspect, served by the socket
proxy, shows that environment to Dozzle and Vector. AutoKuma's Docker provider
would widen that proxy further. A script run at install, reload and smoke keeps
the password in `.env`, and its `--check` puts drift in `make smoke`.

**What a naive change would break.** Managing monitors in the UI loses them on a
rebuild, and every check that ties them to the routes. AutoKuma puts the admin
password where every socket-proxy reader sees it.

### Uptime Kuma asks a service every two minutes (2026-12-25)

A monitor's `interval` is 120 seconds, its group's too, and its `retryInterval`
60 with two retries. AdGuard and the two checks of the DNS it answers keep an
interval of 60.

**Why.** Each check stores a row in Kuma's database, with its indexes and
running totals: some 47 kB written to the SD card. The 45 monitors of the
shipped profiles that Kuma asks itself, and their 8 groups, were measured at 3.6
GB a day asked every minute and 2.0 GB as declared. A monitor reports a service
down at its third failure, each a minute after the last, so one that stops is
reported within four minutes, where it was three. DNS is what the whole house
notices first, so its checks stay as they were.

**What a naive change would break.** The interval back at a minute writes the
card nearly twice as much for a minute's notice. A shorter `retryInterval`
reports a container that restarts. The DNS checks past five minutes make the
heartbeat say Kuma has stopped, as it reads the newest row's age. A group's
interval changed in the UI is set back at the next `make reload`.

### A route's monitor asks its backend (2026-10-03)

A route's monitor asks its backend, where Traefik forwards, and the certificate
monitor alone goes through Traefik.

**Why.** From the Pi every route answers 403, because its connections arrive
from a bridge address `lan-only` refuses, so a check through Traefik proves only
that Traefik answers. The certificate monitor accepts that 403, which comes
after the handshake. The gateway's containers resolve publicly, so
`auth.${DOMAIN}` is pinned to `${PI_LAN_IP}` in Kuma's `extra_hosts`. Domain
expiry is turned on only where Kuma can look the TLD up over RDAP, since an
unsupported one logs a warning at every check.

**What a naive change would break.** Monitors on `https://<name>.${DOMAIN}` are
red for 403, or with 403 accepted, green while the backend is down. Dropping the
pin makes the certificate monitor fail to resolve.

### Each scheduled job reports success to a push monitor (2026-10-03)

Each scheduled job reports success to a push monitor from `ExecStartPost`, with
a token derived from `UPTIME_KUMA_PASSWORD` and the unit's name.

**Why.** `OnFailure=` cannot report a job that never ran, and silence past the
monitor's interval can. A derived token is the same at the unit and the monitor
with no file of tokens to keep. It reaches Kuma through `podman exec` on stdin,
since an argument is readable by every local user, and Kuma publishes no port.

**What a naive change would break.** A unit without `${KUMAPUSH}` leaves its
monitor down for good, and `make validate` fails one that has `${ONFAILURE}`
without it. The heartbeat is the exception it allows: its ping is its report of
success, which its check misses off the Pi, and a push every five minutes would
spend a `podman exec` on reporting to the Kuma the heartbeat judges. A stored
token would be one more credential to rotate.

### Uptime Kuma keeps one declared status page (2026-11-30)

Uptime Kuma keeps one declared status page, `gateway`, in
`config/templates/uptime-kuma`: every declared monitor by group, with no URL,
tag or certificate shown. It wears the admin dashboard's liquid glass, with the
theme `auto` and `status-page.css` beside the monitors, and the household's mark
as its logo, `config/static/uptime-kuma/purplecoral-icon.png`. `uptime-kuma.sh`
converges and checks its title, monitors and look as it does the monitors.

**Why.** The dashboard's Uptime Kuma widget reads `/api/status-page/{slug}` and
its heartbeats, which Kuma serves without a login, the one way to Kuma's tally
that needs no credential. Kuma publishes each monitor's name and type and
whether it is up. It hides every URL unless `sendUrl` is set, and every
heartbeat's message (`toPublicJSON` in `model/monitor.js` and
`model/heartbeat.js`), so the page shows nothing the repository does not.

The look takes the palette and material of the admin dashboard's `custom.css`
(The admin dashboard in liquid glass). Each pane is glass over a field of
PurpleCoral's colours, and each uptime is a pill tinted in its state's colour.
The heartbeats take the same colours, which Kuma's canvas reads from the root's
custom properties, and the overall state is lit in its own. Kuma puts a page's
custom CSS in a style element after its own stylesheet, so every rule starts at
`#app`, whose id outweighs Kuma's rules. The tooltip Kuma moves out of `#app`
takes the same weight from `:not(#lg)`. `auto` follows each visitor's system,
light or dark. `uptime-kuma.sh` refuses a stylesheet that names an address, by
`url(`, `src(`, `image(`, `image-set(` or `@import`, or that holds a backslash
outside its comments. It refuses a theme other than `auto`, `light` or `dark`
too, so the page asks the browser for nothing more. `make smoke` reports a look
changed in the UI.

The logo is the mark cut from `purplecoral-header.jpg`, the banner Homepage and
Homarr show, set on the banner's own navy, #191d28, as an icon 256 pixels square
with rounded corners, since the banner draws the branches' crossings in that
navy and no cut-out of them reads on a light page. Kuma takes a page's logo as a
PNG alone, sent as a data address, which it writes to `/upload/logo<id>.png` and
serves itself, so the page asks no other address for it, and its tab shows it
too. `uptime-kuma.sh` sends the file and compares the file Kuma serves with it
by SHA-256. It refuses a logo that is not a PNG in `config/static/uptime-kuma`,
or that is larger than 262,144 bytes, which keeps it, in base64, within the
million bytes Kuma's socket.io takes in one message.

**What a naive change would break.** A page at a new slug leaves the old one
behind, to delete in the UI. A monitor shown with its URL publishes an address
to whatever reaches Kuma. A look or logo set in Kuma's UI lasts until the next
`make monitors`, and `make smoke` reports it until then. A rule in the
stylesheet that does not start at `#app` loses to Kuma's own.

### Kuma's volume is not backed up, and its own two-factor stays off (2026-10-03)

**Why.** Its monitors are declared and its history is expendable: on an empty
volume, the monitors step makes the account and every monitor again. The
monitors step signs in as `admin` and cannot answer a TOTP, and Authentik has
already asked for a second factor before Kuma is reached.

**What a naive change would break.** Turning Kuma's own two-factor on fails
every monitors step and every smoke test at the login.

### Alerts go to the Pi's own ntfy (2026-12-22)

The Pi runs ntfy, at `ntfy.${DOMAIN}` on `chain-internal`, and setup's ntfy
step, which `make reload` repeats, points an empty `ALERT_URL` and
`HOUSEHOLD_ALERT_URL` at it, `https://estate:<NTFY_PASSWORD>@ntfy.<domain>/`
then `alerts` or `household`. Two accounts, `estate` to publish and `reader` to
read, are provisioned at each start from bcrypt hashes ntfy makes of the
passwords it is handed as files (`config/static/ntfy/start.sh`), and every other
account and topic is refused. Uptime Kuma posts to it on `gw_edge` with a Basic
header, and so do `alert.sh` and `crowdsec-summary.sh` on the Pi, whose
`alert_url_direct` (`scripts/alert-url.sh`) puts ntfy's address there in the
URL's place. Proxmox keeps the user part as a secret and sends the same header.
iPhones are woken through `NTFY_UPSTREAM`, which is told a message's ID and a
hash of its topic's URL alone. The router `ntfy-token` takes each request with
`auth` or `authorization` in its query, for the same service and chain as
`ntfy`, and writes no access log.

**Why.** Every alert went to ntfy.sh, a third party, and the household's rent
notices left their amounts out for that reason. A failure's text names units,
hosts and the age of backups, and a notice names what is owed. On the Pi, each
stays in the house, and the rent book can say what it knows
(personal/docs/decisions.md). ntfy is one small Go binary the phones' apps
already speak, and it needs no database server. Its own accounts work with apps
that cannot pass Authentik's forward auth. By the URL's name the Pi's own alerts
went through AdGuard's rewrite, Traefik and the wildcard certificate, so with
any of them down `alert.sh` gave up after four tries and nothing sent the alert
again. Straight to ntfy, it is stored for 72 hours, and a phone reads it once
the way back is mended. The password rides in the URL's user part because every
sender already takes a URL: curl and Proxmox turn it into a header, and only
Kuma needs it moved into one. ntfy's web app signs in for a token, good for 72
hours from its last use, and puts it in the query of the WebSocket it opens for
each topic, which a browser gives no header (`web/src/app/Connection.js` at
v2.39.0). In the log, its archive and the off-box copy it would read every
alert.

**What a naive change would break.** Folding `ntfy-token` into `ntfy`, or giving
it an access log: the web app's token lands in the log, which keeps a query
whole and which Vector ships. `make validate` sends both routers requests with
and without a credential. A route on `chain-admin` locks the phones out, as
their apps cannot pass Authentik. An alert of the Pi's sent by the URL's name is
lost with whichever part of the way it reports. Hashes written into `.env` or
the rendered `server.yml` make a password change a two-step edit that drifts,
and put a credential in a file the config renderer and its readers share. Kuma
posting to `ntfy.<domain>` fails: its containers resolve no name under `DOMAIN`,
and through Traefik it would arrive from `gw_edge`, which `lan-only` refuses.
The standby's `ALERT_URL` on the Pi is an alert that the Pi has stopped sent to
the Pi, and the Pi refuses the standby on every route under `DOMAIN` besides, so
the standby's `make validate` fails one under `DOMAIN`. Without the heartbeat's
probe a stopped ntfy is silent, since every alert of it would go through it.
Without `NTFY_UPSTREAM` an iPhone shows nothing until its app is opened.

## The admin dashboard

### Homepage is the admin dashboard, on `chain-admin` (2026-12-02)

Homepage is the admin dashboard at `admin.${DOMAIN}`, on `chain-admin`. It shows
a link and a status per tool, Dozzle's in its container tile, Uptime Kuma's
tally, a Security group summarising CrowdSec, a Hardware group with the Pi's
temperature over the last day and its firmware's throttling, an Updates group
naming the pins with a release three days old, every container's state and the
Pi's own figures, with no credential. It runs as nobody on a read-only root,
and its `Host` check admits `admin.${DOMAIN}` and `homepage:3000` alone.

**Why.** Every widget that shows a tool's own figures needs that tool's
administrator: AdGuard's signs in with its admin password, CrowdSec's machine
credentials can add and delete decisions, wg-easy's password administers every
peer, Authentik's wants an API token and Traefik's API answers only through
`dashboard`, on `chain-recovery`, which refuses a container's address. Holding
them would put the keys to every tool behind one forward-auth route, in a
configuration Homepage hands to the browser, its settings in the page and its
tiles from its API. On `docker-socket-proxy`, Homepage would be one more reader
of every container's environment. So a tile is a link and a status Homepage
measures itself, asking what Kuma's monitor of that route asks, or, for Kuma,
which cannot watch itself, Kuma's backend. The resources widget needs no
credential, and inside the container `/proc`, `/` and `/sys/class/thermal` are
the host's.

It runs as nobody from the start, since the image otherwise runs as root, or
with `PUID` starts as root to `chown` its directories and drops with `su-exec`.
A tmpfs holds Next's image cache, without which the first image request ends the
process. `HOSTNAME=0.0.0.0` is set because the image's default, `::`, takes both
families while `gw_edge` carries IPv4 alone. `LOG_TARGETS=stdout` is set because
the default also writes `logs/` into the read-only configuration. The page is
rendered per request (`getServerSideProps`) from the configuration a start reads
into memory (`utils/config/dashboard.js`), so a start's first view is the
configured one and nothing is written. The health check asks `/api/healthcheck`
alone.

A `Host` it does not name gets 400 on the page and every API route, which stops
a name rebound to the Pi reaching it from a browser at home. Up to v2.5.0 that
check lived in middleware alone, which Next.js skips for a request carrying the
preview key every copy of the image ships, so v2.6.0 is the floor
(GHSA-qxcr-4rv3-v23r). Its MCP endpoint answers 404, off by default. Its update
check is off, since it would have page loads ask `api.github.com`
(`pages/api/releases.js`). No tile, bookmark or widget names an icon, because
Homepage turns an icon's name, `mdi-`, `si-`, `sh-` or a dashboard-icons file,
into a `cdn.jsdelivr.net` address the browser fetches, and no browser here
reaches jsDelivr. `make validate` fails an `icon` key anywhere in its
configuration.

The Servers group holds one tile per VM, each the service that VM runs under no
profile, Jellyfin, SearXNG and Actual Budget, so its status means the VM is up
rather than that an option is off. Actual Budget's link answers the group
`personal` alone, which an administrator is not in unless added by hand, so from
this dashboard it opens Authentik's refusal while its status is measured all the
same. The latest run is in docs/records.md, under Homepage v2.11.0.

**What a naive change would break.** A tool's widget or a Proxmox token puts a
credential where every administrator's browser reads it, and `make validate`
fails each. `HOMEPAGE_ALLOWED_HOSTS=*`, which upstream's own error suggests,
lets any site rebind a name to the Pi and read the dashboard from a browser on
the LAN. A pin at v2.5.0 or older reopens GHSA-qxcr-4rv3-v23r, and shows the
defaults at the first view after each start. A status asking another address
than the route's monitor is green while the tool is down.

### The admin dashboard in liquid glass (2026-12-14)

`custom.css` draws every pane of the admin dashboard as glass over a slow field
of PurpleCoral's colours, after Apple's liquid glass. The banner is a pane of
its own, and the Pi's figures and the clock sit below it as separate tiles
under the title "Pi". `settings.yaml` gives sections of equal height and a
quick launch that searches descriptions.

**Why.** The household's Homarr wears the same palette and material
(media/docs/decisions.md), and so does Uptime Kuma's status page (Uptime Kuma
keeps one declared status page). Each pane is blurred and saturated over what
lies behind it. Its fill is lighter at the top, with a hairline edge, a lensing
glow just inside it and a lifting shadow. A 1px rim catches the light at its
upper left and, fainter, at its lower right, and a sheen pools at the upper
left. Under the pointer a card rises and its glass, rim and sheen brighten
together, and it gives a little when pressed. Group titles carry a gradient
bead, and statuses glow in their state's colour. Gauges fill with the
household's gradient, and figures and sections sit in wells. Quick launch,
opened by typing anywhere, is a glass sheet over a veiled page. Homepage's
styles sit in cascade layers, which an unlayered rule outranks, but it paints
`html`, `body` and `#__next` unlayered after this file, so the field is the
root's.

The hover is one registered custom property, `--lg-lift`, from 0 to 1, which
the fill, the rim's gradient and the sheen's position all read. A registered
property animates where a gradient does not, so all three brighten together
and no layer moves. The sheen once moved as a box under the pointer, and its
rounded edge showed inside the card as a smaller second rim. Homepage clips
each group's panes to its panel for its collapse, so the panel takes room
around its edges for their shadows and gives it back to the layout.

The resources widget and the clock step aside with `display: contents`, so the
Pi's figures and the clock share one row of tiles, which wraps. Below 80rem
Homepage keeps its content 952px wide, so there they sit three to a line, and
on a phone two.

Light follows Homepage's own switch. A browser asking for less transparency gets
opaque panes. One asking for more contrast gets firmer edges and text, and one
asking for less motion a still field and still panes. The stylesheet names no
address but the banner and holds no backslash, as `make validate` requires, so
nothing is fetched elsewhere. No search provider is set, so quick launch sends
nothing typed anywhere, and `hideVisitURL` offers no address typed as one to
visit.

**What a naive change would break.** Removing the root's field leaves the panes
over Homepage's flat colour, glass with nothing to bend. Moving the sheen or
the rim as a box under the pointer shows its edge inside the card again, and a
hover carried by a gradient alone snaps, since a gradient does not transition.
Dropping the panel's padding cuts each group's shadows in a hard line. Turning
off `useEqualHeights` breaks the grid into steps. A search provider sends each
typed name off-box. Homepage's markup moving in a release, the widget's label
or `#information-widgets-right` among it, breaks the row of tiles, which only a
look at the page after a bump shows.

### Homepage shows the household's banner (2026-10-11)

Homepage shows the household's banner,
`config/static/homepage/purplecoral-header.jpg`, mounted as one file, read-only,
in `/app/public/images`, which Homepage serves at `/images/`. `custom.css` draws
it as a pane of its own, a full line of `#information-widgets`' section above
the Pi's tiles, and names no other address.

**Why.** The file is the household's banner, 2064 by 512 and 55,311 bytes, with
its metadata dropped losslessly: an EXIF block carrying a unique image ID, and
13.8 KB of APP11, likely a content-credentials manifest, neither of which a
dashboard needs. Homepage has no header setting of its own, and serves what it
is given, so the browser asks `admin.${DOMAIN}` alone. A CDN would learn every
administrator's visits and leave the page bare without the internet, and a data
URI would put 74 KB into a stylesheet every page loads. One file is mounted, not
the directory, since `/app/public/images` holds the image's own files, which a
directory mount would hide. The `::before` box takes the section's margins, so
its edges meet the widgets' and the tiles'.

The brand fills x 483 to 1586 and y 143 to 368 of the image, and the edges are
glow, so `background-size: cover` keeps it whole from 3 to 1 on a phone to 7.2
to 1 at 1720 px, Homepage's widest column without `fullWidth`. From 40rem the
box is 5 to 1, up to 15rem tall, so the banner never dwarfs the tiles below.
The file is in `STATIC_READS`, so `make reload` recreates Homepage for a
changed image.

**What a naive change would break.** A directory mounted at `/app/public/images`
hides the image's own files. A stylesheet naming another host makes every
administrator's browser ask it at each visit. `make validate` fails both, and an
image mounted writable, from outside `config/static/homepage`, under another
name or not at all. Homepage's markup moving in a release draws the box
elsewhere or nowhere, which only a look at the page after a bump shows.

### The dashboard reads containers through a socket proxy of its own (2026-10-08)

The admin dashboard's container list reads the engine through
`dashboard-socket-proxy`, docker-socket-proxy's image running this repository's
whole HAProxy configuration (`config/static/socket-proxy/dashboard.cfg`). It
allows `GET /containers/json` and `GET /containers/{id}/stats` with `stream`
false or 0, and refuses everything else. It has no network, and answers on a
Unix socket in `gw_dashboard_socket`, which Homepage alone mounts beside it,
read-only.

**Why.** `docker-socket-proxy` serves `GET /containers/{id}/json`, whose
`Config.Env` is every container's environment, secrets included, so Homepage on
`gw_socket` would read every secret here. Homepage needs less:
`utils/docker/status.js` takes each state from the list endpoint and health from
its `health` filter, and `utils/docker/stats.js` asks `stats` with
`stream: false`. Neither inspects. The policy matches on the raw path, so an
escaped one matches nothing. Streamed stats are refused, since they hold a
connection open.

A Unix socket on a volume, rather than a network, has no bridge, so it needs no
firewall rule and no other container can reach it, where `gw_edge` would have
handed the list to every container there. Its mode is 0666 because Homepage is
nobody, and handing the socket to nobody would need `CHOWN`, which the container
does not keep. It runs as root with every capability dropped, since Podman's
socket is root's (`uid 0` says so, silencing HAProxy's warning). The DDNS
updater's tile comes from its own labels, since its container exists only with
its profile. Every other tile is declared.

`make validate` holds the policy line for line and the list to the stacks. It
reads the policy as HAProxy does, split at `\n` alone. It fails any byte but
printable ASCII, a tab and a newline, since a `#` and a `\r` before
`http-request deny` would make the one refusal a comment to HAProxy, which would
then serve every path. The entrypoint renders the policy into `/tmp/haproxy.cfg`
at each start, so `make reload` recreates it for a changed file
(`STATIC_READS`). `make smoke` compares that render with this checkout's file,
since a policy changed since the last start passes every probe while it sits
unread.

**What a naive change would break.** Homepage on `docker-socket-proxy`, or this
proxy on upstream's template, serves every container's environment to the
dashboard, and `make smoke` names it. The socket on `gw_edge` hands the list to
every container there. A declared tile for a profiled service reads "not found"
whenever its profile is off.

### docker-socket-proxy's pin, IPv4 alone, confined by a template (2026-10-03)

docker-socket-proxy is pinned at `v0.5.0`, spelt with the `v`, listens on IPv4
alone, and has `CONTAINERS=1` confined by a template to the list and each
container's `json` and `logs`.

**Why.** Upstream's tags carry a `v` after `0.3.0`, and there is no `0.4` or
`0.5`. v0.5.0 is HAProxy 3.4.2 on Alpine 3.24. Upstream's allow is
`^(/v[\d\.]+)?/containers` with no end (`haproxy.cfg` at the tag), so it passes
every GET the engine serves there: `archive`, which tars any path in a container
with its volumes and bind mounts mounted, `export`, `changes`, `top` and
`attach/ws`, a websocket onto the container's stdin. Code running in Vector
could then read `wg-easy.db`, with the server key and every peer's, Authentik's
Postgres files, CrowdSec's LAPI credentials and the host's `/var/log`.

`config/static/socket-proxy/haproxy.cfg.template` is mounted over the image's:
upstream's own file, byte for byte, with one marked `http-request deny` ahead of
every allow, refusing anything under `/containers` but the list and a
container's `json` and `logs`. That is all its one reader calls: Vector's
`docker_logs` asks for `events`, `list_containers`, `inspect_container` and
`logs` (`src/sources/docker_logs/mod.rs` at v0.64.0). `INFO` and `NETWORKS` are
therefore 0. `PING` and `VERSION` stay on, since neither tells anything of a
container and `make smoke` tells a proxy that takes a `POST` by its ping. What
`CONTAINERS=1` still exposes is every container's logs and inspect, which
carries every container's environment, and each secret that has no file
(docs/secrets.md).

The entrypoint renders the template into `/tmp/haproxy.cfg` at every start, and
a restart mounts the file afresh, so a change reaches the proxy at its next
restart and not before. `make up` does not restart it, since a bind mount's
contents are not part of the stacks' model. `make reload` restarts it when the
file differs from what it started with, as it does any service for a file
`STATIC_READS` gives it.

`make validate` fails a missing mount. It fails a block anywhere but between
`frontend dockerfrontend`'s `deny unless METH_GET` and its first allow, or one
holding anything but its rule and comments. It fails a regex that holds a
character beyond printable ASCII, a POSIX class or an escape that HAProxy's
`parse_line`, PCRE2 or the entrypoint's `sed` would read otherwise than the
check does (`src/tools.c`, `src/regex.c`). It fails a regex that lets any of
those paths through too. It fails a file that holds any byte but printable
ASCII, a tab and a newline, or that differs from upstream's outside the block,
byte for byte. It fails a pin the file was not taken from and an image whose own
template differs. It fails any variable in the proxy's environment that HAProxy
reads as true but `EVENTS`, `PING`, `VERSION` and `CONTAINERS`, `POST` among
them: with `POST=1`, a container on `gw_socket` could create a network and join
a container to it. `make smoke` asks the live proxy from a throwaway container
on `gw_socket`, `POST` included. It compares the `/tmp/haproxy.cfg` it is
running with this checkout's file, because a block tightened since the last
start passes every probe while it sits unread.

`DISABLE_IPV6: 1` is set because the image binds `[::]:2375 v4v6` by default and
exits at once on a kernel without IPv6, while `gw_socket` is IPv4 alone, so the
IPv6 listener would buy a dependency and nothing else. HAProxy logs each
request, refusals included, only at `info`, so at `LOG_LEVEL: warning` the proxy
records no denied request.

**What a naive change would break.** Writing the pin as `0.5` or `0.5.0` names a
tag that does not exist. Adding `read_only: true` without a tmpfs at `/tmp`
stops it starting, because it renders its configuration to `/tmp/haproxy.cfg` on
every start. `BIND_CONFIG` in its environment overrides the listener. HAProxy 3
prints three warnings at every start, into the archive, for missing timeouts on
the `docker-events` backend and for running as root with neither `chroot` nor
`user`. They are upstream's configuration, the second pair because the socket is
only reachable as root, and noise, not a fault.

Dropping the mount or the block hands every file in every container to Traefik
and Vector, with nothing failing. So does moving the block into
`backend docker-events`, where it judges only `/events`, a `.if` that is never
true around the rule and an allow inside the block with its keyword quoted. So
does a regex ending `|\x2e\x2a` or `|'.*'`, which HAProxy reads as `|.*`, and a
scope spelt `containerſ` or `contaıners`, which Python's case folding matches to
`/containers` and PCRE2's never does. So does a line in the block holding
`# off`, then a form feed or a `\r`, then the rule, since HAProxy splits its
configuration at `\n` alone and ends a line at a `\r` as at a `#`.
`make validate` and `make smoke` catch each.

Expecting `make up` to apply an edit to the block leaves the old block running
until something restarts the proxy. Editing upstream's lines in the copy leaves
a bump nothing to compare with: the block is the only difference allowed, and a
bump copies the new tag's `haproxy.cfg`, puts the block back and records the tag
and hash in `validate.sh`. Adding a path to the block's list for a new reader is
a decision, not a repair: `top` and `changes` describe a container, `archive`
and `export` hand it out and `attach/ws` writes to it.

### The Security group reads a summary the host writes (2026-10-13)

The admin dashboard's Security group reads a summary of CrowdSec that the host
writes, never CrowdSec itself. `gateway-crowdsec-summary.timer` runs
`scripts/crowdsec-summary.sh` every two minutes, which asks `cscli` inside
`gw-crowdsec` for the last 24 hours' alerts and the active decisions' counts by
origin, and writes `crowdsec.json` into `gw_dashboard_security`. Homepage mounts
that volume read-only at `/app/public/security`, and its four `customapi`
widgets read it at `http://homepage:3000/security/crowdsec.json`, holding
nothing.

**Why.** Homepage's own CrowdSec widget signs in to the LAPI as a machine, and a
machine can add and delete decisions, a key the dashboard keeps off it (Homepage
is the admin dashboard, on `chain-admin`). The CrowdSec Web UI was weighed and
left. It needs a machine of its own and has no token Homepage could read it
with, and it sends `frame-ancestors 'none'`, so it cannot sit inside the
dashboard. `cscli` runs on the credentials CrowdSec already holds, and what
leaves it is counts, scenarios, times and sources with their country and
network, none of them a key. For `customapi`, Homepage hands the browser the
mappings and the refresh alone, never the address.

Detections are the alerts CrowdSec raised itself, from its scenarios or AppSec's
rules (kind `waf`), never one of kind `cscli`, `console`, `capi`, `papi` or
`lists`. Simulated ones are counted apart, as no bouncer acts on them. The
decisions come from `cscli metrics show decisions`, the LAPI's own counts by
origin, which spares listing the community blocklist's tens of thousands every
two minutes.

The summary is on a volume, not a file, since each summary replaces the last by
a rename, which a mount of the file alone never sees. `host-prep.sh` seeds it
before the stack starts, since Homepage serves only the files its public
directory held at its start, and answers 404 for one written later until it
restarts. It has no `OnFailure=` and no push monitor, since it is a view. A run
that cannot read CrowdSec leaves the last summary and exits 1, and the *Updated*
section shows its age. CrowdSec's own outage is the smoke test's and the
heartbeat's to raise. A scenario in simulation is marked *(sim.)*. The Latest
tile names each alert by its scenario alone, cut, with that mark, to 23
characters, since at 1280 px, four tiles to a row, a row has some 160 px beside
its age, and scenario and source together wrapped onto two lines. The Sources
tile names the sources.

**What a naive change would break.** Homepage's CrowdSec widget puts a key that
can lift every ban in the dashboard's configuration, and `make validate` fails
it. It also fails a `customapi` widget asking anything but Homepage's own
summary, or carrying a header, a method or a credential, a mapping with a
`target`, which Homepage makes each row a link to that address with the row's
fields in it, and a status (`siteMonitor`, `ping`) on a tile that links nowhere.
Mounting the file alone shows the first summary for ever. A summary written
after Homepage's start answers 404, which `make smoke` names. Listing every
decision with `-a` costs the Pi the whole community blocklist every two minutes.

### The Hardware group reads the Pi's sensors from a summary (2026-12-21)

The admin dashboard's Hardware group shows the Pi's temperature over the last
day and its firmware's account of throttling, from a summary the host writes.
`gateway-hardware-summary.timer` runs `scripts/hardware-summary.sh` every two
minutes, ten seconds into each odd minute. Each run samples the hottest thermal
zone, keeps the last 24 hours of samples in `/run/gateway-hardware/samples`,
asks `vcgencmd get_throttled` and writes `hardware.json` into
`gw_dashboard_hardware`. Homepage mounts that volume read-only at
`/app/public/hardware`, and its two `customapi` widgets read it at
`http://homepage:3000/hardware/hardware.json`. Temperature gives the highest and
the lowest sample with the time of each, beside `HEALTH_TEMP_C`. Throttling
gives each of the firmware's four states as *No*, *Since boot* or *Now*. The Pi
tile above the groups keeps the temperature now, which the resources widget
reads.

**Why.** The resources widget reads one thermal zone as it is and keeps
nothing, and Homepage can neither run `vcgencmd` nor hold a key for a tool that
could (Homepage is the admin dashboard, on `chain-admin`). Glances was weighed
and left: a container and an API more, for figures one script reads. The
summary is the Security group's pattern, so the dashboard holds nothing and no
new widget type is allowed. The hottest zone is the one
`../tools/host-health.sh` alerts on, so the tile and the alert read the same
sensor, on a Pi 4 its only one. A day of samples says whether the Pi runs hot
now. The flags say whether it reached a limit at any moment since boot, which
samples two minutes apart can miss. Two minutes is the Security group's cadence,
on the minutes it leaves free. Each figure is rounded half up to a tenth, as
Homepage rounds the Pi tile's, so both show one figure for one reading. The
samples live in `/run`, so the card takes the summary alone, and a reboot
starts them afresh, as it does the flags. The times are in `.env`'s `TZ`, which
the timers name too.

**What a naive change would break.** Python's own rounding takes half to even,
so a reading of 71.25°C would show 71.2 here and 71.3 in the Pi tile. A fixed
zone such as `thermal_zone0` in place of the hottest would part from the alert
on a board with more than one. A summary without the seed answers 404 until
Homepage restarts, and mounting the file alone shows the first summary for
ever, as for the Security group. Run every minute it doubles the journal's
lines for a view, and on the even minutes it starts with the Security group's.

### The Updates group names the pins with a newer release (2026-10-24)

The admin dashboard's Updates group names the pins with a newer release at least
three days old, as each directory's own `check-tags.sh` reports them.
`gateway-updates-summary.timer` runs `scripts/updates-summary.sh` every six
hours, which runs `scripts/check-tags.sh --json --min-age 3` in this checkout
and in the VMs' directories beside it, each as the user who owns that checkout,
and writes `updates.json` into `gw_dashboard_updates`. Homepage mounts that
volume read-only at `/app/public/updates`, and its five `customapi` widgets read
it at `http://homepage:3000/updates/updates.json`, holding nothing.

**Why.** Three days are counted by the registry's date: Docker Hub's
`tag_last_pushed`, else `last_updated`, which a tag pushed again moves on, so a
rebuilt official image waits three days from its rebuild. On GHCR it is the
image's `org.opencontainers.image.created` annotation, else its configuration's
`created`, and for the Traefik plugin the Go module proxy's time. Walking back
from the newest release, ten dates at most a pin, the first at least that old is
the update, and a release whose date cannot be read makes the pin not checked,
never an update. A release younger than three days is left off the dashboard
altogether, not even counted, so whatever it lists has had three days in which
to be withdrawn or replaced. `make check-tags` still shows everything at once,
with the young marked as waiting under `--min-age`.

Each repository decides for itself, with its own holds and registries and the
one document `--json` prints, so the dashboard keeps no copy of the VMs' pins.
The standby runs AdGuard Home and Unbound alone, which `make validate` holds to
this repository's pins, so the Pi's tile covers it. A check parses what public
registries answer, so `setpriv` runs each as its checkout's owner and group,
whose code it is, with no supplementary group, `no_new_privs` and nothing of the
unit's environment, and root writes only what each printed. A checkout owned by
root is checked as root. The checks make `make check-tags`'s requests, with no
credential and none of them a pull Docker Hub counts, four times a day at times
spread over twenty minutes, and once at boot after a missed run.

A checkout that is missing, a check that fails or runs past ten minutes and a
`check-tags.sh` without `--json` or `--min-age` show on that host's tile as *Not
checked*, with why. The rest are written all the same. A VM's checkout elsewhere
is read where `MEDIA_REPO`, `APPS_REPO` or `PERSONAL_REPO` in `.env` puts it, as
`make validate` reads it, carried into the unit by `schedule.sh`. The summary is
seeded by `host-prep.sh`, replaced by a rename and kept on a volume, not a file,
with no `OnFailure=` and no push monitor, for the Security group's reasons (The
Security group reads a summary the host writes). `make smoke` fails a summary
thirteen hours old, two runs missed. Each tile holds six rows, the last then
counting the rest for `make check-tags`. A name is cut to fit beside its release
with its *(major)* kept, so that each row keeps to one line at 390, 1280 and
1920 px.

**What a naive change would break.** Listing a release the day it is tagged puts
what may yet be withdrawn on the dashboard, and so does a count of them. A check
run as root parses registry answers with root's rights for nothing. A copy of
the VMs' pins here drifts from theirs. A check inside a container needs every
checkout mounted into it, and egress Homepage's network does not have. A summary
written after Homepage's start answers 404, which `make smoke` names.

### Renovate on the dashboard (2026-11-20)

With `VM_RENOVATE_HOST` set, the Updates group's two Renovate tiles show its
last run, its next, its open pull requests and the major moves awaiting
approval. `scripts/updates-summary.sh` reads them from the Renovate VM's
`scripts/status.sh` over SSH, as `renovate-status`, with a key of this Pi's own,
`RENOVATE_STATUS_KEY`, trusting no host key but `RENOVATE_HOST_KEY`. Uptime Kuma
asks whether that VM's SSH answers (docs/04-services.md, "Renovate on the
dashboard").

**Why.** What the tiles show is the VM's. The run's state is in its systemd. The
pull requests and approvals are what only its `RENOVATE_TOKEN` can read, which
it asks GitHub for every six hours and keeps in a file holding no secret. So the
token stays there, and the Pi holds a key the VM binds with `restrict` to that
one script. Homepage holds nothing, serving the summary to itself as it serves
the others. The VM's answer is read as untrusted, taken field by field, typed
and cut to a tile. An answer that never comes is shown as such, with why, and
fails `make smoke`. The key is kept as the Dozzle pair is, base64 in `.env`, so
the encrypted backup carries it. The port monitor is what notices, from outside
the VM, that it is off.

**What a naive change would break.** A read-only GitHub token on the Pi would be
a second credential to the repository, on the boundary, for what the Renovate VM
already reads. A status page the VM serves over HTTP would be a listening
service beside the token, with no proof of who answered. Pushes from the VM to
Uptime Kuma would need the route without authentication, and a token on each VM.
`StrictHostKeyChecking` off or `accept-new` believes whoever answers first at
the address.

## The install and the host

### Configuration is templated from one `.env` (2026-10-03)

Configuration is templated from one `.env`.

**Why.** Traefik's static configuration and Squid cannot interpolate environment
variables.

**What a naive change would break.** Hardcoding values scatters the domain and
the addresses across a dozen files.

### `.env` is plain `KEY=value` (2026-10-03)

`.env` is plain `KEY=value`, and `make validate` enforces it.

**Why.** `load_env` reads `.env` literally and never sources it, because
sourcing would execute it and expand `$$` into a process ID. The stacks read
more. `tools/quadlet.py`, like Compose, strips quotes and drops a ` #` comment
or a carriage return. It also accepts `export` and an indented line, and trims
whitespace around the value and the `=`.

Each of those seven spellings would give every container one value and every
script another, or none: the password wg-easy was seeded with and the one
`wg-easy-config.sh` sends, or the key the LAPI registered and the one the host
bouncer presents. `$` has its own checks, for the variables where it bites.

**What a naive change would break.** Teaching `load_env` to strip quotes looks
kinder, but it reimplements that parser a piece at a time: escapes inside double
quotes, interpolation and multi-line values would still differ, silently. It is
also every host's, in `tools/host-lib.sh`. Relaxing the check to a note lets the
mismatch reach a first start, which for wg-easy is permanent.

### Required variables carry `:?` in the stack files (2026-11-27)

Required variables carry `:?` in the stack files.

**Why.** An unset variable interpolates to an empty string, so a render without
the guards produces blank subnets and empty ACLs that look like working
configuration. `tools/quadlet.py` fails on each, naming it.

**What a naive change would break.** Removing the guards brings back a gateway
that starts and quietly protects nothing.

### `setup.sh` owns the install order (2026-10-03)

`setup.sh` owns the install order.

**Why.** The bouncer cannot register before the LAPI is published, and the
schedule needs the volumes to exist. An order kept in prose drifts from the
scripts it describes.

**What a naive change would break.** Documenting the order again somewhere else
creates a second source of truth, and the one people follow will be the stale
one.

### The stacks are root's, and each command asks sudo for root (2026-11-27)

The stacks are root's, and each command on them asks sudo for root through
`tools/stack.sh`, one command at a time.

**Why.** Root's Podman holds the Pi's containers, and its API socket,
`/run/podman/podman.sock`, is root's with no group to open it. So
`../tools/stack.sh` runs as root and asks sudo when the caller is not root, as
each root step does. The checkout and `.env` stay the operator's: a fresh
install run under sudo would create `.env` at mode 600 owned by root, which no
later command as the operator could read.

**What a naive change would break.** A group that opens root's Podman, or a
wider socket, hands root to every member, or to every local account, without
sudo ever asking. Running the install under sudo leaves a root-owned `.env`.

### Root opens the containers' volumes without following a link (2026-12-19)

Each script that opens a file in a named volume as root does so through
`../tools/nofollow.py` (the estate's docs/decisions.md, Root opens a container's
files without following a link):

- `heartbeat.sh` reads Uptime Kuma's `kuma.db`.
- `backup.sh` snapshots CrowdSec's `crowdsec.db` and wg-easy's `wg-easy.db`.
- `wg-easy-config.sh` reads `wg-easy.db` for `--check` and empties its hooks,
  and `wg-easy-totp.sh` reads admin's TOTP from it.
- `smoke.sh` sends each read and each refusal it tries to Dozzle's socket proxy
  through `docker.sock` in `gw_dozzle_socket`.

A link, a FIFO or anything else where the file or the socket should be fails the
script or the check, naming the path, with nothing read through it.
`host-prep.sh` makes the waker's request file through its folder's descriptor,
under a name that must not exist, and sets its owner and mode through its own.

**Why.** Each container writes its volume, and root, opening a path there,
followed whatever it put at the name (docs/records.md, root's reads of the
containers' volumes):

- A link at `crowdsec.db` to another app's database put that database in the
  archive under CrowdSec's name, for a restore to hand to CrowdSec. wg-easy's
  holds the server's private key.
- A link at the proxy's socket to Podman's own sent `smoke.sh`'s requests to
  Podman's API, which carries out those the proxy refuses: stopping and
  restarting Dozzle, pruning stopped containers and pulling an image. The proxy
  holds Podman's socket itself, so this guards the probe, not Podman.
- `empty_hooks` wrote through a link into the database it named. A FIFO at
  `wg-easy.db` held `wg-easy-totp.sh` until it was killed, and one at `kuma.db`
  held the heartbeat until its `timeout`.
- `install` set the request file's mode by its path once the file was made, so
  the waker, swapping a link in as each was made, had a host file set to 0600.

For reads of their own databases, Kuma and wg-easy gain nothing through a link
that they could not write in place. There the rule is kept so that no read of a
volume rests on an argument of its own.

**Checked and left as they are.** logrotate 3.22.0 rotates Traefik's access log
in `gw_traefik_logs`, and refuses a link at the log or at a rotated name and a
FIFO at a rotated name. `log-prune.sh` removes a link in `gw_logs_archive` as a
link, never what it names. The dashboard's summaries are written to volumes
only root writes, which Homepage mounts read-only, as `gw-adguard-theme` mounts
its folder. The other changes of owner and mode act on a volume's mountpoint,
which no container can replace, and the restores and Postgres's upgrade work
inside helper containers.

**What a naive change would break.** Opening a volume's file by its path again,
or testing it with `-f` or `-S` first, follows a link the container put there:
the backup archives another app's database, and the smoke test has Podman carry
out what it asks to see refused. `install`, `chmod` or `chown` by path in the
waker's folder lets the waker choose the file they change.

### `make reload` is `setup.sh --reload` (2026-10-03)

`make reload` is `setup.sh --reload`, not a second script, and its stack step
restarts whatever read a changed render, or a changed file it mounts from
`config/static`.

**Why.** Applying a changed `.env` is the install order without the install-only
steps, and that order lives in one place (`setup.sh` owns the install order).
`../tools/stack.sh up` restarts only the units whose own unit or environment
changed, while config-render, run again at each `up`, rewrites every file. An
unchanged dependent would keep running on the old render: Squid, Vector and
CrowdSec on what they read at their last start, and Traefik on its static file
and its LAPI key.

Traefik's key shows the cost. The plugin reads `crowdsecLapiKeyFile` in every
`New`, so the next route rebuild hands AppSec the new key, but its stream and
metrics tickers start once per process, from the first instance, since Traefik
runs one Yaegi interpreter per process. A key changed by `make up` would turn
AppSec's answer into a 401, and so a 403 for every request from outside the
trusted ranges, at the next rebuild while CrowdSec still holds the old key. Once
`bouncer-setup.sh` registers the new one, the stream would be refused on every
poll and, under `updateMaxFailure: "-1"`, serve its last decisions without
marking itself unhealthy until Traefik restarts.

So the stack step recreates each reader whose files now differ from what it
started with, wherever the change came from. What each reader read is recorded
in `config/rendered/.readers` at the end of every stack step, against the
container's id and start time. A reader started since by anything else, a reboot
or `make restart`, read what its files held just before this `up` if none of
them was written after it started, judged to the nanosecond. Otherwise what it
read is not known, and it is restarted.

`host-prep.sh` renders CrowdSec's whitelist aside and installs it only where its
content or mode differs. Rewritten each time, the same file would carry an mtime
later than the start of a CrowdSec that a reboot or `make restart` began, and
the first reload after each would recreate CrowdSec for nothing.

Once a `keep` has installed the gateway's ruleset, the firewall step runs only
where `dmz-setup.sh --check` finds a difference: in a reload and in an install
taken again to finish what an earlier one left. It compares the files the step
installs and what `nftables.service` does, then each rule of the gateway's two
tables as loaded, against the same rules loaded in a network namespace of their
own. The files and the chains' policies alone would pass a table with an accept
put ahead of its rules, which lets everything in. The step prints each
difference before asking for `keep`, and `make smoke` asks the same every day.

`bouncer-setup.sh` restarts the bouncer only for a changed configuration, a key
registered again or a bouncer not running, because a restart empties its table.

A file a service mounts from `config/static` is read at the service's start, and
a bind mount's contents are no part of its unit, so a `git pull` that changes
one reaches the running container only at its next restart. `setup.sh`'s
`STATIC_READS` gives each such file to its service: CrowdSec's `acquis.yaml`,
the three socket proxies' configurations, Dozzle's `dozzle.yml`, Homepage's
header image and Unbound's `unbound.conf`. Each counts in its service's tree,
which makes the service a reader the stack step follows, and `make validate`
fails a file mounted from `config/static` that the list leaves out. Authentik's
blueprint directory is the exception: a mounted directory shows each file as it
now is, so the worker applies a changed blueprint itself.

**What a naive change would break.** A separate reload script restates the order
and drifts from it. Comparing only this run's render before and after misses
every change an earlier `up` or `host-prep.sh` had already written, and treating
a reader that cannot be accounted for as current brings that back. Writing the
whitelist unconditionally in `host-prep.sh` again restarts the LAPI at the first
reload after every reboot, and during a WAN outage the restarted agent can fail
its start and stop the reload at the bouncer step.

Restarting every reader on each reload restarts Traefik, dropping every
connection it holds and every route for the seconds it takes to start, for a
render that did not change. Running the firewall step unconditionally asks for
`keep` on every reload, which teaches the operator to type it without reading.

### `setup.sh` makes no secrets over an earlier install's volumes (2026-10-03)

`setup.sh` refuses to generate secrets over an earlier install's volumes, and
refuses while it cannot ask Podman whether any survive.

**Why.** The env step generates eight secrets, each VM's seed with the client
secrets derived from it, and Dozzle's certificate pair. The seeds, the client
secrets and the pair bind no volume's state. Four volumes hold state bound to
the secrets:

- `gw_wg_easy`: the account wg-easy seeds once from `WG_ADMIN_PASSWORD`.
- `gw_authentik_db`: the role whose password initdb takes once from `PG_PASS`,
  and the `akadmin` Authentik makes once from `AUTHENTIK_BOOTSTRAP_PASSWORD`.
- `gw_crowdsec_data`: the bouncers registered under the two keys.
- `gw_uptime_kuma`: the admin account `uptime-kuma.sh` makes once from
  `UPTIME_KUMA_PASSWORD`.

Deleting the checkout keeps all four, and so does stopping the stacks, which
never removes a volume. Podman's `volume prune` and `system prune --volumes`
would remove them with the stacks stopped, and nothing here runs either (the
estate's docs/podman.md). A reinstall that generated a new `.env` over them
would fail at the vpn step, then the bouncer step and then Authentik, each for a
reason the step cannot see. A surviving `gw_uptime_kuma` stops the install
earlier, at the monitors step, and its contents are expendable (Kuma's volume is
not backed up, and its own two-factor stays off).

The env step looks for exactly those four and names both ways out: the old
`.env`, or removing them (docs/01-install.md, Reinstalling). When Podman does
not answer, it refuses and names the packages step, since generating anyway
would be the same failure with the check that catches it switched off.

**What a naive change would break.** Checking every `gw_*` volume instead makes
a clean reinstall throw away `gw_traefik_acme` and ask Let's Encrypt for the
certificate again, which it issues for the same names only five times a week.
Generating anyway, with a warning, brings back the four failures in order, and
so does generating when Podman cannot be asked.

### The Makefile's backup targets use sudo (2026-10-03)

The Makefile's backup targets use sudo.

**Why.** `backup.sh` creates the tree root-owned at 0700, so an unprivileged
drill cannot read the backups the nightly timer writes. Under `pipefail` the
denied `find` would end the script before it could say so.

**What a naive change would break.** Dropping the sudo makes `make drill` fail
with no output at all, which reads as a broken backup rather than a permissions
problem.

### A complete stop disables what it stops (2026-10-24)

A complete stop disables what it stops, and a reinstall drills a backup before
it removes anything (`scripts/gateway-ctl.sh`: `make stop`, `make start`,
`make purge` and `make reinstall`).

**Why.** Stopping the containers alone leaves every timer running and failing
into `ALERT_URL`. The host bouncer polls a LAPI that is gone, keepalived keeps
this Pi in VRRP with nothing behind it and Uptime Kuma, stopped too, says none
of it.

`stop` hands `DNS_VIP` over by the track file first, as `make handover` does,
and refuses before stopping anything when the standby does not take it
(`FORCE=1` goes on). Only then is keepalived stopped. It disables as well as
stops each part, so a reboot starts none of them, and ends by checking that
nothing runs. An SSH session from inside `WG_SUBNET` is refused, since it ends
when wg-easy stops and the run ends with it, part way through.

`start` is `setup.sh --reload`: each step enables and starts what it installed,
so no second list of what to start can drift from `schedule.sh`. Containers are
removed with `podman rm -f -v`, which takes the anonymous volumes an image
declares and never a named one.

`reinstall` backs up and drills the backup before it stops anything. With
`RESTORE=1` it restores into fresh volumes, then reloads. From the stop until
the install finishes it is recorded in `/var/lib/gateway-reinstall/unfinished`,
and a second run refuses unless told `FROM=` the backup the first took.

The purge keeps `.env`, whose OpenID secrets and Dozzle pair the VMs hold too,
and `gw_traefik_acme` unless told `ACME=1`, since Let's Encrypt issues five
certificates a week for the same names. It also leaves the firewall, which keeps
SSH reachable, and the standby sync's record, which still describes the standby.
The LAN baseline and the geoblock list stay as well.

**What a naive change would break.** Stopping keepalived before the handover is
the `systemctl stop keepalived` handover already ruled out (Planned maintenance
is a track-file handover). A list of units to enable kept in `gateway-ctl.sh`
drifts from `schedule.sh`'s. A reinstall that backs up after the purge, or
never, removes what nothing brings back, and one whose second run backs up again
restores the wreck in place of the gateway. Purging `gw_traefik_acme` spends a
week's certificates on a few reinstalls. Purging the sync's record lets the next
push overwrite changes made on the standby.

### `host-prep.sh` writes the estate's Podman settings as their own file (2026-11-27)

`host-prep.sh` writes the estate's Podman settings whole, as a file of their
own, and only when it differs. The file is
`/etc/containers/containers.conf.d/50-selfhost.conf`.

**Why.** Podman reads every file in `containers.conf.d` in order, so the
estate's keys need no file of the operator's. The operator's settings sit in
files nothing here writes: a registry mirror in `registries.conf.d`, say, or
`graphroot` in `storage.conf` for a store moved to an SSD. The estate's keys are
the design's:

- the containers' resolvers and their options (The containers resolve through
  `1.1.1.1`, then `9.9.9.9`)
- `ping_group_range` and `ip_unprivileged_port_start` inside each container's
  own namespace (The LAPI is published on `127.0.0.1:808` alone)
- the journal for logs, and no event in it for each health check run (the
  estate's docs/decisions.md, Health checks write nothing to the journal)
- netavark's nftables driver (The Pi runs netavark's nftables driver).

Written only when it differs, the file restarts nothing on a run that changes
nothing, and `make up` restarts each container that started before it changed. A
file of the operator's read after it could undo a key, so the host step refuses
each key a later drop-in sets otherwise, naming its file
(`stack_conf_refuse_undone`, `tools/podman.sh`). A rootless account's own
drop-ins are held the same way.

**What a naive change would break.** Writing the estate's keys into a file the
operator edits loses one side's settings at the next run. A `firewall_driver`
other than nftables moves netavark's rules out of `table inet netavark`, beside
which nothing here was proven.

### The Pi runs netavark's nftables driver (2026-11-27)

The Pi runs netavark's nftables driver, set in the estate's Podman settings.

**Why.** `gateway.nft`, `dmz-setup.sh`'s revert and `nftables.service`'s stop
are written and run beside netavark's one table, `inet netavark`, behind this
host's `forward` chain at `filter - 10` (§3, invariant 9). docs/02-networking.md
(Interaction with netavark) describes the two, and `nft list ruleset` shows
both.

**What a naive change would break.** netavark's iptables driver moves its rules
out of `inet netavark` into iptables-nft's tables, and changes what the firewall
step was proven beside.

### Wi-Fi and Bluetooth off on the Pi (2026-12-12)

The host step writes `dtoverlay=disable-wifi` and `disable-bt` into
`/boot/firmware/config.txt`, under an explicit `[all]`, and says to reboot.
`make smoke` fails while `wlan0` is up. The standby does the same
(standby/docs/decisions.md, Wi-Fi and Bluetooth off).

**Why.** The Pi serves the LAN by its cable, `LAN_IF`, alone. The Imager offers
to set up Wi-Fi, and a second interface in `LAN_SUBNET` would answer ARP for the
Pi's addresses, `DNS_VIP` among them, where `gateway.nft`, which grants by
interface, admits nothing. Bluetooth has no job here. Both radios draw power
while idle, all day.

**What a naive change would break.** Wi-Fi turned back on "as a spare link" puts
the Pi's addresses on an interface no rule describes, and clients whose ARP
lands there lose DNS.

### The Pi reboots once a week, after the router (2026-12-22)

`gateway-reboot.timer` runs `scripts/weekly-reboot.sh` at `WEEKLY_REBOOT`,
Sunday at 04:45 as `.env.example` ships it. The router reboots itself at
`ROUTER_REBOOT`, Sunday at 04:00 (docs/05-router.md §10). The script:

- leaves a Pi up for less than a day alone, since it has had its reboot
- waits up to 30 minutes while someone is logged in or connected over SSH, a
  package manager runs, another `gateway-*` job runs or holds its lock, a
  restore has not finished, an inhibitor would refuse the reboot or
  Cloudflare's trace does not answer
- leaves the reboot to the next week if still held
- otherwise hands `DNS_VIP` to the standby, as `make handover` does, and
  reboots.

Each outcome goes in `/var/lib/gateway-reboot/last`. `make smoke` passes a Pi
up for under 8 days, notes one up for under 15 and fails one that has missed
two reboots, quoting that record. `make validate` refuses a `WEEKLY_REBOOT`
from 45 minutes before the router's to 30 after it. Uptime Kuma holds the
gateway's monitors in maintenance for an hour from `WEEKLY_REBOOT`, and every
group's for 15 minutes from `ROUTER_REBOOT`
(`config/templates/uptime-kuma/reboot.yaml.tmpl`).

**Why.** unattended-upgrades installs kernels and firmware that only a reboot
loads, and with `HOST_REBOOT_TIME` empty nothing else reboots the Pi. A weekly
reboot at a quiet hour keeps every boot recent, so an unplanned one, a power
cut or a failed card, meets a boot path proven within the week.

The router's own reboot takes the WAN down for a few minutes, and the LAN's
switching with it, since the Pi and the Proxmox host hang off its ports. A Pi
that boots then starts CrowdSec without the internet, which no Pi has been seen
to survive (docs/gaps.md, 54). So the Pi's reboot comes 45 minutes after the
router's, and waits while the internet does not answer. 04:45 also clears the
backup at 03:00, the push at 03:45, the drill's start by 04:30 and the summer
time change, which skips 02:00 to 02:59 one Sunday a year. The latest a held
reboot can start is 05:15.

A reboot under a terminal cuts an operator's work. One under apt or dpkg can
leave packages half configured, and one under a backup, drill or push leaves
a torn archive. Without a terminal, systemctl looks for inhibitors only when
asked (systemctl-logind.c at systemd v257), so the script asks with
`systemctl reboot --check-inhibitors=yes --dry-run`. Weak inhibitors, which
root's reboot passes, hold nothing.

Handing `DNS_VIP` over first keeps the LAN's lookups answered throughout,
rather than from when the Pi's advertisements stop. keepalived resets the
handover flag at every start, so the Pi takes the address back once its probes
pass. With failover off the LAN's lookups wait a minute or two.

The unit runs no container, so it carries the estate's sandbox, which holds no
`CAP_SYS_BOOT`. logind lets root reboot by its user ID alone (bus-polkit.c at
systemd v257), and the unit adds `/etc/keepalived` to write for the handover's
flag (../../docs/decisions.md, The scheduled units that run no container are
sandboxed). A week held fails nothing, since `make smoke` reports the missed
reboot. A reboot logind refuses, for an inhibitor taken since the check, fails
the unit after the Pi takes `DNS_VIP` back, and `OnFailure=` reports it. The
shutdown the script starts may stop it before it exits, and systemd counts a
oneshot ended by SIGTERM as failed, hence `SuccessExitStatus=SIGTERM`. With
`Persistent=false` a reboot missed while the Pi was off is not owed, and no
catch-up reboots a Pi that has just booted. All of it ran under systemd 257
(docs/records.md, The weekly reboot).

**Limits.** With failover on, the standby's watch fails each run that finds it
holding `DNS_VIP`, and pages on the second. A reboot whose stack takes long
enough to span two of the watch's runs, five minutes apart, pages from the
standby, as any outage that long does. The heartbeat's check on
healthchecks.io allows 15 minutes without a ping, and the heartbeat sends the
first unhealthy run after a boot as a log line, not a failure.

**What a naive change would break.** A `WEEKLY_REBOOT` inside the router's
window boots the Pi without the internet, which `make validate` refuses. A
reboot that skips the holds cuts a backup, an upgrade or a session, and one
without the internet check boots into an outage. `Persistent=true` reboots the
Pi minutes after it boots from a missed week. Without
`SuccessExitStatus=SIGTERM` a clean reboot is a failure whenever the shutdown
stops the script first. Taking the unit out of the sandbox gains nothing, since
logind asks for no capability.

### Health checks start fast, then run every two minutes (2026-12-09)

Every service's health check runs every 120 seconds, with a `start_interval` of
5 seconds. `tools/quadlet.py` writes `start_interval` as Podman's startup check:
the same command, run every 5 seconds from the start until it first passes,
which marks the container healthy and hands over to the regular check.
Every other host follows the same pace, and `tools/estate.py check` holds each
to it (../../docs/decisions.md, Every host's health checks run every two
minutes).

**Why.** Each run is a `podman healthcheck run`, a process of Podman's and an
exec into the container, and it took about 100 ms of CPU on a test host
however small the command, CrowdSec's `cscli` 330 to 370. At the old intervals,
20 to 60 seconds, the eleven checks came to about 40 ms of CPU a second all
day, and at 120 seconds to about 12. Podman 5.4.2 also runs a plain check first
a whole interval after the start, so a service read as starting for 20 to 60
seconds after it was ready. Authentik's server and worker, which wait for their
Postgres to be healthy, started 23 seconds in. With the startup check they
started at 2.6 seconds, and Dozzle, Vector, Homepage and Uptime Kuma read
healthy in 7 to 9 seconds rather than 32 to 61. The run is in docs/records.md,
under Health checks at two minutes.

A service that fails later is labelled unhealthy up to two minutes later than
before, plus its retries. Nothing restarts a container on that label. The
dashboard shows it and the daily smoke run reads it, while keepalived, the
heartbeat and Uptime Kuma make checks of their own.

A check that never passes holds its container at starting rather than
unhealthy, since Podman's startup check ends only at a pass, and it goes on
every 5 seconds. `make smoke` therefore counts a container still starting 15
minutes after its start as unhealthy, past every service's start period and
retries.

**What a naive change would break.** Dropping `start_interval` holds a service
at starting for two minutes after each start, and Authentik with it. Shortening
the interval instead buys that back at the CPU above, all day.

### Images are pinned to current releases (2026-10-03)

Images are pinned to current releases, with nothing held back.

**Why.** A year-old identity provider is a worse risk than an untested minor
release. Every pin is its project's newest stable release, checked against each
registry and each upstream's own tags rather than taken from `check-tags.sh`
alone, which can report a stale pin as current.

`HELD` in `check-tags.sh` names two future holds, not pins behind today. A
Postgres major moves only with its data carried to a new cluster, a step of its
own (Postgres 19, carried between majors by `pg-upgrade.sh`). Squid tracks the
26.04 LTS rock, since a 26.10 or 27.04 track is an interim base (Squid runs on
Ubuntu's 26.04 rock).

**What a naive change would break.** Holding a pin needs a reason written in
three places (the stack file, `HELD` and this page), or `make check-tags`
reports it. A reason that stops being true should be removed rather than left to
excuse the next release.

### Optional parts of one file are `render.sh` blocks (2026-11-20)

Optional parts of one file are `render.sh` blocks. A block runs from a line
`# block requires: VAR…`, or `requires-any:`, to a line `# end block`, each mark
alone on its line. It is kept while every variable it names is set, or with
`requires-any` one of them. `# block profile: VAR NAME` keeps its block while
the list in `VAR`, a copy of a VM's `COMPOSE_PROFILES`, holds `NAME`. The marks
are never rendered.

**Why.** Homepage reads one `services.yaml`, and Uptime Kuma's groups and
monitors are one declaration however many files hold them. So a tile, a group or
a monitor that exists only with its guest cannot be a template of its own, the
way `standby.nft` is. Optional features are guarded, not commented out (§6). A
block that nests, is left open or names nothing fails the render, since a guard
read otherwise would keep what it meant to leave out. Alpine's busybox awk in
`config-render` and the hosts' mawk read the marks alike.

A whole file still takes `# requires:` on its first line, and does so where it
can: the access check finds a waiting guest's hosts by its routes file's guard.

**What a naive change would break.** Rendering a malformed block anyway lets a
typo in a mark keep everything after it, or drop it. Nothing reads nesting, so
the render refuses an inner block rather than guess which mark closes which.

### Each VM's profiles gate its own optional monitors (2026-10-09)

`MEDIA_PROFILES`, `APPS_PROFILES` and `PERSONAL_PROFILES` copy each VM's
`COMPOSE_PROFILES`, and each gates the optional monitors of its own VM's group
alone (`media`, `apps` and `personal`). Since 2026-12-25 the last two also gate
Traefik's health check of each route to an optional service, in a block of its
template (Optional parts of one file are `render.sh` blocks).

**Why.** This repository cannot see which optional services a VM runs. A monitor
on one switched off is red for good, which teaches everyone to ignore red. A
profile is only ever one VM's: read against one list for every group, the apps
VM's `paste` would be off for good while `MEDIA_PROFILES` lacked it. So
`uptime-kuma.sh` reads each group's monitors against its VM's variable. It
refuses a monitor that waits for a profile in a group no VM's variable is read
for, which could never be told on or off.

Traefik logs a warning for each health check that fails, not for the change
alone. With the profiles as shipped, six routes' services are off, which made
17,280 lines a day in the journal, Vector's archive and Dozzle. A route needs no
check to answer 502 for a service that is off, so a check waits for its profile
as a monitor does. qui's does not, as the failover to qBittorrent reads it.

`.env.example` ships each variable as that VM's `.env.example` ships
`COMPOSE_PROFILES`. `validate.sh` notes each variable absent from `.env`. With
the VM's directory beside it, it also compares each copy with that VM's `.env`,
every name in it with a profile some service there runs under and each monitor's
and each health check's profile with its service's. Both paths are compared with
that service's healthcheck.

**What a naive change would break.** Watching every optional service makes a
permanent red. Watching none leaves them unwatched. One variable for every VM
makes a profile name one VM uses decide another's monitors. A health check
outside its block writes a line every 30 seconds for as long as its service is
off. One dropped from a service that runs leaves the waking page to Traefik's
dial of a sleeping host, which takes seconds to fail.

## Backups

### The nightly backup is scheduled (2026-10-03)

The nightly backup is scheduled, not manual.

**Why.** The weekly drill verifies the newest backup. With no timer producing
one, the drill exits "No backup found" every Sunday and the whole arrangement
proves nothing.

**What a naive change would break.** Removing the timer leaves a drill that
passes vacuously or fails permanently, and either gets ignored.

### Backups, restores, drills and the push each hold a lock (2026-10-03)

A backup and a real restore share one lock, drills hold another and the push a
third, all under `/run/gateway`.

**Why.** A dump taken while a restore replays its own would be a generation that
passes the drill without the restored data, and is pushed off-box. Two drills
would share one throwaway container and volume, each removing the other's at its
start, and both would fail a sound backup at high priority. So a backup and a
restore refuse each other, and a drill waits up to 20 minutes for another. Only
a lock holder writes a staging directory or names a throwaway, so one found at
the start was left by a run killed outright, and is removed.

A restore's throwaway has a name of its own, so a drill beside it is not
disturbed. A child still running holds its parent's lock until it exits, so a
run killed alone can leave the next one refused for those seconds, while systemd
stops the whole unit. The locks live in `/run`, because the world-writable
`/run/lock` lets any account create the file first and hold it.

**What a naive change would break.** One lock for all of them lets an hour-long
upload fail the Sunday drill. A lock in `/run/lock` hands every local account a
way to stop the backups.

### The restore drill restores into a throwaway Postgres (2026-10-03)

The restore drill restores into a throwaway Postgres, by the path a real restore
takes.

**Why.** The drill proves the dump replays and Authentik's tables come back
populated, without stopping the gateway, so it can run unattended every week. It
proves the restore only because the two share one path in `restore.sh`: an empty
volume the image initialises, readiness asked over TCP, the dump replayed with
`psql -1` and the same assertions afterwards.

A real restore also runs the drill's replay first, into a throwaway of its own,
before it stops anything, so a dump that fails there leaves the gateway running.
The drill also fails when the archive lacks CrowdSec's or wg-easy's database,
AdGuard's settings or the certificates, while a real restore warns and goes on
(2026-12-25). A backup without them passed before, and only the restore that
needed one would have shown it.

Readiness is asked over TCP because on an empty volume the entrypoint's
temporary init server listens on the socket alone. `pg_isready` on the socket
says ready before the database exists, and a query straight after it can fail.

**What a naive change would break.** A drill that touches the live database will
not be run, and an untested backup is a belief. Giving the restore a path of its
own makes every Sunday's pass a statement about a path nobody restores by.
Dropping the restore's own throwaway replay takes the gateway down for a backup
the drill would have failed. Probing the socket again fails a sound backup at
random, at high priority.

### Postgres's volume is never restored from the archive (2026-10-03)

The Postgres data volume is never restored from the archive, and never replayed
over. A real restore copies it to `gw_authentik_db_prerestore`, empties it and
replays the dump, in one transaction, into the cluster the image initialises.

**Why.** A tar of a live data directory is torn, and the dump is authoritative.
Replaying it over the live cluster fails the other way: `--clean` drops only
what the dump names, so a table a later Authentik added stays behind. With a
foreign key into a dumped table, the replay stops at that table's primary key
with every drop before it committed and the stack down. Without one, the next
migration meets a relation that already exists.

Initialised afresh, the role takes `.env`'s `PG_PASS`. The copy is the way back,
and is never overwritten. One already there refuses the next restore until it is
removed, unless `/var/lib/gateway-restore/unfinished` says a restore stopped
part way: the copy is then that restore's own, and is kept. While that file
exists, `backup.sh` refuses to dump.

`-1` takes a lock per relation for the whole replay. Authentik has over a
thousand relations in `public`, and at the image's defaults one transaction
holds about 5,400 before it runs out of shared memory at about 9,600.

**What a naive change would break.** Re-adding `gw_authentik_db` to the archive
restores a torn cluster. Replaying over the live cluster again brings back a
rollback that fails half way with the gateway down. Dropping `-1` commits
everything before a failure. Overwriting the copy on a re-run loses the only
database from before the first attempt.

### CrowdSec's SQLite is taken with the online backup API (2026-10-03)

CrowdSec's SQLite is taken with the online backup API, not tarred.

**Why.** The agent image's own configuration file sets `use_wal: false`, which
puts the database in rollback-journal mode. The entrypoint copies that file into
`gw_crowdsec_config` on first start and never overwrites it
(`rsync --ignore-existing`). It is the image's choice rather than the
software's, whose default when the key is absent is WAL on a local filesystem.

In rollback-journal mode the writer edits the main file in place, and a reader
passing through it once collects pages from two different transactions. That is
the argument against tarring the Postgres data directory, and it is easier to
miss because a single file looks copyable. `crowdsec.db*` is excluded from the
volume archive.

`pages=-1` copies the database under one read lock, and the agent's DSN carries
`_busy_timeout=100000`, so a writer arriving mid-copy waits rather than
erroring.

**What a naive change would break.** Putting the file back in the tar produces a
backup that is the wrong kind of broken: it restores. The drill asserts both
halves, so reverting one without the other fails loudly. `sqlite3.connect(path)`
in place of `mode=rw` creates a missing file, so a wrong path yields an empty
database that passes every check. Opening the database by its path at all
follows a link CrowdSec put at its name, and archives whatever it names (Root
opens the containers' volumes without following a link).

### wg-easy's SQLite is taken with the online backup API (2026-10-03)

wg-easy's SQLite database is taken with the online backup API, not tarred.

**Why.** It holds the server's private key and every peer's. It runs in
rollback-journal mode (`journal_mode` reads `delete`), despite a
`PRAGMA journal_mode=WAL` in its first migration, which runs inside a
transaction and does nothing. So the argument for CrowdSec's database applies
unchanged (CrowdSec's SQLite is taken with the online backup API): the writer
edits the file in place, and a tar passing through it collects pages from two
transactions. `wg-easy.db*` is excluded from the volume archive and snapshotted
beside it through the same `sqlite_snapshot` function.

The `MANIFEST` records the snapshot and the wg-easy tag. The drill asserts
integrity, the six tables, a closed setup and a server key. It also asserts that
the archive carries no copy. A real restore refuses a database from a newer tag,
because the schema migrates forward only.

**What a naive change would break.** Putting the file back in the tar produces a
backup that restores the server key and every peer key from whatever instant
each page was read at. A snapshot whose setup never finished would restore an
open setup wizard, so the drill fails it rather than calling it a backup.

### The off-box copy is a unit of its own, and refuses to run unencrypted (2026-10-03)

The off-box copy is a separate unit, and refuses to run unencrypted.

**Why.** A push inside `backup.sh` would fail `gateway-backup.service`, and
`alert.sh` would then report "gateway-backup.service failed / newest backup: 0h
old", a contradiction to untangle before acting. It would also sit inside that
script's `ERR` trap, which deletes the staging directory, so a network blip
would discard a good backup. It would run before the retention prune as well, or
skip it.

The push uses `copyto`, never `sync`: a sync makes the far side mirror this
host, so a wrong Pi would erase the copy meant to outlive it. That stops this
script deleting, and no more, since root on a compromised Pi reads the same
`rclone.conf`.

It sends every backup made since the newest one already sent, oldest first, and
waits up to an hour for one still running (2026-12-25). It used to send the
newest alone, so a backup whose upload failed, or one made after that night's
push, was never copied. The first push sends the newest alone.

What keeps the copies is a credential that cannot delete, with versioning on and
retention set by another credential. docs/01-install.md gives B2's capabilities
and an S3 policy. The policy's `AbortMultipartUpload`, granted on the bucket's
objects, lets rclone abandon the parts of an upload that fails or is stopped,
and a lifecycle rule clears the uploads whose abort never arrives.

The push asks the remote rather than assuming. Every run, a generation already
pushed included, it writes a probe beside the backups under a new name and tries
to delete it for good, with `--b2-hard-delete`, since B2's default hide keeps
the version and any key that writes may hide. The unit fails if the probe is
gone. The name is new each run because rclone's hard delete removes the newest
version alone: under one fixed name, the probe a scoped key left on its first
night would become current again whenever a later key deleted its own, and a key
that could delete would pass from then on.

Both writes pass `--s3-no-check-bucket` and
`--s3-acl bucket-owner-full-control`. Without the first, rclone asks S3 to
create the bucket before its first write, which a key scoped this way is
refused. rclone also sends every upload with a canned ACL, `private` when none
is set, which a bucket with ACLs disabled, AWS's default, refuses and which AWS
allows only with `s3:PutObjectAcl`. So the key holds `s3:PutObjectAcl` for
`bucket-owner-full-control` alone. It also holds `s3:GetObjectVersion`, since
rclone reads each upload's head back by the version ID it returned, and without
it each upload lands and is reported failed.

The probe asks for `b2_delete_file_version` on B2 and `DeleteObject` on S3 and
nothing more, so B2's `writeBuckets`, which could set a lifecycle that deletes,
and S3's `DeleteObjectVersion` are confirmed once by hand.

A provider that cannot issue a key able to write and not delete (OneDrive,
Google Drive, Dropbox or plain SFTP) is therefore not supported: the copy is
made and the unit fails every night. The remote is a named one in root's
`rclone.conf`. An inline connection string would carry its credential into
rclone's argv, the journal and syslog, so `validate.sh` and the push refuse one.

**What a naive change would break.** Folding the push back into `backup.sh`
brings back all three problems. Dropping the probe returns the off-box copy to a
claim nothing establishes. Probing under a fixed name again lets the first
night's probe answer for every key after it. Dropping `--s3-no-check-bucket`
stops every push to a scoped S3 key at its first write. Accepting a connection
string again puts the storage key in a process list every local account can
read, and in the journal.

Dropping the `BACKUP_AGE_RECIPIENT` requirement sends the wildcard's private
key, every WireGuard peer key, the LAPI credentials and AdGuard's admin hash to
third-party storage in the clear. Invariant 7 (§3) refuses `.env` in a local
backup directory for a weaker reason. Setting `BACKUP_DEST` to a mounted remote
instead means a dropped link leaves no local copy and the drill nothing to
verify.

### The router's configuration is exported by hand (2026-11-30)

The router's configuration is exported by hand after each change. `make smoke`
notes an export never made or more than 90 days old, and fails one kept in the
clear. The EAP723's and the Omada switch's settings are in the Omada
controller's own backups (An Omada controller for the access point and the
switch), and the IoT network's access point is exported by no one.

**Why.** Only the router's own UI exports its configuration, so no script can.
The smoke reads `backup.sh`'s own directory, `${BACKUP_DEST}/router`, every day.
A note is the right weight for a reminder that may be months early, and a
failure the right one for a plaintext export, since it holds the admin
credentials and the WAN login.

Ninety days, a quarter, keeps the note a reminder rather than daily noise. A
firmware update, which re-pushes the router's settings, is the change most
likely to want a fresh export (docs/05-router.md §10). The access points and the
switch hold what the docs write down and nothing a restore needs first. Their
VLANs, ports and bridging are in docs/05-router.md §4 and §8 and in
docs/09-iot.md, and their passphrases are in the password manager, so each is
re-made from those. `backup.sh` carries the router's export alone.

**What a naive change would break.** Dropping the note leaves a router export a
year stale, unnoticed until the restore that needs it. Carrying the access
points' exports as well means more files in every backup, and a restore that
must tell them apart, for settings the docs hold.

## The VMs and the Proxmox host

### The media VM is on the LAN, reached over WireGuard as everything is (2026-10-03)

The media VM is on the LAN, reached over WireGuard as everything is.

**Why.** DMZ policy drops traffic from the DMZ to the LAN, so a media VM in the
DMZ could not mount LAN storage.

**What a naive change would break.** Allowing SMB or NFS through the DMZ
boundary to "fix" this removes most of the DMZ's value.

### The media VM is a directory of its own (2026-11-06)

The media VM is a directory of its own, `media/`, in the estate's one
repository.

**Why.** It has an install order, validator, backups and pins of its own and
keeps them in its directory. One repository holds the estate, so a change that
spans the Pi and a VM is one commit and one pull request. `validate.sh` always
finds the directory it compares with. Each host checks out what it runs: the
Zero its directory alone, and each VM its own and `tools/`.

**What a naive change would break.** Folding it into `gateway/` splits one stack
across two places again. Splitting it back out brings back a pull request per
repository for one change, and checks that pass when the sibling is missing.

### The apps and personal VMs are directories of their own (2026-10-09)

The apps VM and the personal VM are directories of their own, `apps/` and
`personal/`, and parity with each is checked from here.

**Why.** Each has an install order, validator, firewall, backups and pins of its
own, kept in its directory for the media VM's reason (The media VM is a
directory of its own). A contract split across two trees drifts silently, so
`validate.sh` runs one `sibling_parity` for each VM (§3, invariant 16). What
Jellyfin and Audiobookshelf sign in with stays a block of its own, since a
plugin and a script hold it, not an environment, where the generic comparison
reads.

What the parity reads is what the two sides keep: ports published in short
syntax on the VM's own variable, monitor keys that are the VM's service names
and each service's health path, with Traefik's health check and Kuma's monitor
asking what its healthcheck asks. It also reads the shared values and profiles,
and the personal VM's client IDs, secrets, issuers, return addresses and scopes.

Wallos's health path is `/health.php`, the image's own.

The placeholder `apps.${DOMAIN}` is retired. Its router, service, monitor and
tile are gone, and `access.yaml` deletes its application with `state: absent`.
Its provider, `Apps VM`, is deleted by hand, because `authentik-blueprints.sh`
counts every provider entry as declared whatever its state and would look for
its router.

**What a naive change would break.** Copying either VM back into this tree
splits each stack across two again. A port published in long syntax, or with
`:-`, is one the route check cannot read, and it fails. Renaming a service there
without its router and monitor here leaves a monitor watching nothing, which the
parity fails. Taking `apps` back needs its `absent` entry removed first.
Declaring the old provider `absent` instead of deleting it by hand is read by
`authentik-blueprints.sh` as a provider still declared, with no host, whose
router `make validate` then looks for.

### The sibling parity compares what the VMs' files name (2026-11-30)

The sibling parity compares what the VMs' files name, and notes what they do
not.

**Why.** Scopes are read where a variable names them, and return paths where a
variable names them or the app builds them as known. Health paths are read where
a healthcheck names a local URL, and the rest is noted, never passed. Reading
each app's built-in defaults would be code per app, kept in step with its
releases, for values its own sign-in exercises at the first run.

**What a naive change would break.** Counting a noted value as compared reads a
gap as a pass.

### The media VM is held by a Proxmox firewall of its own (2026-10-06)

The media VM is held by a Proxmox firewall of its own, which `media/` prints and
the host enforces. The Pi keeps answering every LAN host on 80, and Squid keeps
refusing every destination at home.

**Why.** Root on the media VM could otherwise rewrite the VM's only firewall and
reach the LAN. Proxmox's firewall sits out of its reach
(media/docs/decisions.md, Proxmox's firewall around the VM), and holds the VM to
`DNS_SERVERS`, the internet and this Pi's 443 and 3128. The media VM's
`smoke.sh` proves the host enforces it by this Pi's 80 timing out for that VM
alone, which `validate.sh` here holds open to the LAN. It grants the VM Squid
because `internal_dst` refuses every destination at home.

**What a naive change would break.** Closing 80 to the LAN, or narrowing it per
host, lets the media VM's proof pass whether or not Proxmox enforces anything.
Letting Squid reach a private destination hands it to a root VM through 3128.

### The Proxmox host and each of its guests are optional (2026-11-20)

The Proxmox host and each of its guests are optional. `PROXMOX_HOST`, each
`VM_*_HOST`, `DMZ_WEB_HOST` and `DMZ_API_HOST` may each be empty, as
`.env.example` ships them. An empty one leaves out every route, monitor, tile,
firewall entry and parity check that names it, while Authentik's providers and
clients stay declared (docs/08-proxmox.md §13).

**Why.** A Pi installed first must not need addresses for guests that do not
exist yet. With each address required, Traefik would answer their routes 502,
Uptime Kuma would page for every guest's monitors and the dashboard would show
them down. The choice is per address rather than one switch, so the guests can
come one at a time.

With no VM, the firewall's `vm_hosts` set is empty and Traefik's
`recovery-refused` router is absent, since `render.sh` derives both from the VMs
that are set. Authentik keeps the providers and OpenID clients, with the secrets
the env step generated, so a guest added later needs nothing changed there: its
routes find their providers waiting. `validate.sh`'s access check holds what
Authentik declares either way, and sets aside only what Traefik must do on a
host whose routes wait. The updates summary checks and counts only the VMs set.

`tests/validate.sh gateway-pi` runs the gateway with all of them empty, in CI as
well, beside the full run.

**What a naive change would break.** Requiring an address again, in `required`,
in `config-render`'s environment with `:?` or by naming it outside a guard,
means a Pi with no Proxmox host cannot be installed, and CI's `gateway-pi` run
fails. Leaving a guest's providers out until it is set means adding it changes
Authentik as well, which only the authentik step converges. Its routes answer
404 until that has run.

### The Proxmox host is `pve.home.arpa` (2026-10-03)

The Proxmox host is `pve.home.arpa`, not a name in `${DOMAIN}`.

**Why.** `pve.${DOMAIN}` is Traefik's route, which every LAN client resolves to
`${PI_LAN_IP}`. As the host's own name it would mean the Pi everywhere but on
the host. RFC 8375 reserves `home.arpa` for home networks, and no route here
uses it (docs/08-proxmox.md §3).

**What a naive change would break.** Naming the host into `${DOMAIN}` gives one
name two machines: `ssh pve.${DOMAIN}` reaches the Pi.

### The Proxmox host resolves through the Pi, then `1.1.1.1` (2026-10-03)

The Proxmox host resolves through `${PI_LAN_IP}`, then `1.1.1.1`, with
`${DNS_VIP}` first once failover is on.

**Why.** The single resolver of docs/05-router.md §2 is for DHCP clients, which
choose among resolvers freely. Debian's resolver asks in order and moves on only
when the first fails, so AdGuard answers while it is up and the hypervisor can
still update while it is down. The host needs one name in `${DOMAIN}`, for the
quiet hours alone, and stays up while it does not resolve (docs/08-proxmox.md
§5).

**What a naive change would break.** Without the fallback, the hypervisor cannot
update or download while the Pi is down. With the public resolver first, every
lookup bypasses AdGuard.

### Proxmox's firewall admits its UI and SSH from the admins and the Pi (2026-10-03)

Proxmox's firewall admits its UI and SSH from `${ADMIN_SUBNET}` and
`${PI_LAN_IP}` alone, with `local_network` pinned to `${PROXMOX_HOST}/32`.

**Why.** The Pi cannot see a LAN device's direct connection to
`${PROXMOX_HOST}:8006`, so only the host can refuse it. Proxmox adds
`local_network` to its `management` set and computes it as the whole LAN, so the
alias is what makes the set a restriction. The Pi's address carries Traefik and
Uptime Kuma, and with them every request through `pve.${DOMAIN}`. A WireGuard
peer is dropped on the Pi before it reaches the host (A WireGuard peer reaches
AdGuard, Traefik and the internet alone). docs/08-proxmox.md §8 sets the
firewall up.

**What a naive change would break.** Dropping the alias silently readmits the
whole LAN, the TV and the vacuum included, to the login page. Dropping
`${PI_LAN_IP}` takes away the monitor and the route, which is the one way in
from away.

### The host is set up over SSH, its firewall by its script (2026-12-12)

Every step after the installer is a command over SSH, from the Pi or a
machine in `${ADMIN_SUBNET}`, and `scripts/proxmox-host.sh --firewall` writes
the firewall above. The Pi runs the host's script by `make proxmox-host`, and
the gateway's setup offers that run as its last step once `PROXMOX_HOST` is
set. The web UI keeps the first login and the second factor, which need a
browser and a code to scan (docs/08-proxmox.md).

**Why.**

- **The Pi holds what the run needs** (2026-12-24). Its `.env` names the host
  and holds `ALERT_URL`, which a silent prompt for a paste left empty without
  a word. Setup asks for the address before anything renders, so the host's
  route, monitors and tile come with the install. It offers the host its
  setup last, so a host out of reach holds up nothing of the Pi's.
- **A command can be read, repeated and checked.** A step in the web UI leaves
  no record of what was clicked, and a reinstall repeats it from memory. A
  command is the same each time, and `--check` reads back what the script
  wrote.
- **The firewall is the step where a mistake costs most.** A wrong set or
  alias locks the admin out, and once the media VM holds the card the host's
  screen is dark. Before it writes anything, the script refuses an entry that
  holds the host's own address, which makes the set the LAN, and a session
  from an address the set would not admit.
- **`--check` fails the alias gone or widened**, the change that silently
  readmits the whole LAN.
- **`.env` holds the resolvers and the firewall too** (2026-12-24).
  `make proxmox-host` passes both from it unless `ARGS` names its own, so a
  host the Pi set up does not wait on a hand step with its web UI open to the
  LAN, or its apt on the resolver DHCP gave it. The resolvers come first,
  through Proxmox's own API, as apt and the test notification look names up.

**What a naive change would break.** Turning the firewall on from `.env`
without a question locks out an operator who reached the Pi from a LAN address
outside `${ADMIN_SUBNET}`: the next login to the web UI or SSH from that machine
is refused. So `make proxmox-host` asks first on a terminal, and without one
leaves the firewall as it is. Writing `cluster.fw` whole drops the
operator's own rules, groups and aliases: the script rewrites the option, the
alias and the set alone. Comparing the file byte for byte rewrites it after
every save from the web UI, which sorts it: the script compares what the three
say. Without the session check, a run from outside the set ends the admin's
access at the next login.

### The Pi's account takes the Proxmox host's post-quantum host key alone (2026-12-24)

Once `make proxmox-host` passes, the account that ran it takes the host's
ML-DSA-44 with Ed25519 host key and no other. The key the run printed goes
into `known_hosts`. Then `~/.ssh/config.d/selfhost-proxmox.conf`, which the
first line of `~/.ssh/config` includes, names it alone for the host. A fresh
login on it must pass, or the file is put back (docs/08-proxmox.md §6).

**Why.**

- **OpenSSH 10.6 asks for the post-quantum key last.** Its default list puts
  `ssh-mldsa44-ed25519` after every other kind, and a client prefers the kinds
  `known_hosts` already holds. A client that met the host by Ed25519 so stays
  on Ed25519.
- **A `^` only reorders.** `HostKeyAlgorithms ^ssh-mldsa44-ed25519` puts the
  key first and keeps the rest, so a host that offers Ed25519 alone is still
  taken. Naming the key alone refuses that host (records.md).
- **The include comes first.** ssh keeps the first value it reads for each
  setting, so a line appended after a `Host *` block would lose to it.

**What a naive change would break.** Holding the account before the key is in
`known_hosts` makes ssh report the host's key as changed, and refuse it.
Taking the key from `ssh-keyscan` trusts whoever answers at the address: the
key comes from the run, over a session the key already known vouched for. A
hold that no login proves could lock the account out unseen. A reinstalled
host offers no post-quantum key until its script runs again, so the held
account is refused, as an impostor is (docs/failure-modes.md).

### Traefik holds the Proxmox host to its own CA (2026-12-25)

Traefik takes a certificate as the Proxmox host's only where the host's own CA
signed it for `${PROXMOX_HOST}`. `make proxmox-host` copies that CA, the public
half, into `.env` as `PROXMOX_CA` after its run on the host. `proxmox.yaml.tmpl`
then gives `pve` a transport that trusts it alone. While none is stored, any
certificate is taken, and `make smoke` says so.

**Why.**

- **Root's password crosses this hop.** With `insecureSkipVerify`, Traefik hands
  it, or the ticket of an open session, to whatever answers at the address. A
  device on the LAN can answer for another's by ARP, and the browser shows the
  gateway's own certificate throughout.
- **The host has a CA already.** Proxmox makes one as it is installed, and signs
  the web UI's certificate, which names the host's address, with it. It renews
  that certificate within two years, and a CA it renews keeps its key, so the
  copy here vouches for both.
- **The copy comes over SSH.** The account already takes the host by that
  session's key. The CA is stored only when the web UI shows a certificate it
  signed, so one of the operator's own is never refused by surprise.

**What a naive change would break.** Reading the CA or the certificate from port
8006 itself trusts whoever answers there that day. Pinning the certificate in
place of the CA ends the route at its next renewal. Omada's controller has no CA
to hold it to, so it stays on `insecure`, and `make validate` fails any other
service there, `pve` included once a CA is stored.

### The Pi restarts the Proxmox host on a new boot ID, and asks first (2026-12-24)

A run of the host's script that needs a restart, as `--gpu` does, prints
`Restart due:` when the Pi sends it. `make proxmox-host` then asks on a
terminal, naming the guests running, and restarts the host where the operator
agrees. It reads `/proc/sys/kernel/random/boot_id` before the restart, waits
until the host answers with another, then runs the check
(docs/08-proxmox.md §6).

**Why.**

- **A restart stops every guest.** So it is asked, never assumed: off a
  terminal, only `PROXMOX_RESTART=yes` restarts the host.
- **`ssh root@ reboot` returns at once.** A check run straight after it is cut
  off as the host shuts down, with the card's line unread (records.md).
- **The boot ID proves the boot.** A host still shutting down answers ping and
  even SSH for a moment. Another boot ID can only come from a new boot.

**What a naive change would break.** Waiting for ping or an SSH answer alone
can take the old boot for the new one, and check a host on its way down.
Restarting off a terminal by default would stop the guests of a run meant only
to change a setting.

### The Pi makes and installs the LAN VMs, and writes their host firewall (2026-12-24)

`make proxmox-vm`, which the gateway's setup offers as its `vms` step, makes
each LAN VM with `proxmox-vm.sh` and installs it from the Pi: the checkout,
`.env`, `make setup`, Proxmox's firewall around it and `make smoke`. It asks
for everything first, then runs unattended, answering each VM's questions over
SSH (docs/08-proxmox.md §10).

**Why.**

- **The Pi holds nearly every value.** `make vm-env` carries the shared ones,
  and the operator's own, Mullvad's number, SearXNG's contact, the Omada
  devices and Renovate's token, are asked once before anything changes. A
  build of an hour then needs nobody watching. So is the operator's password on
  each VM made before, and on a media VM only reloaded at the end, whose sudo
  would otherwise wait at a prompt an hour after the go-ahead. A VM made before
  keeps the key or token it holds unless the operator says it has changed, so a
  run taken again asks for neither secret.
- **A value a VM would refuse is settled first.** The personal VM requires
  `BACKUP_AGE_RECIPIENT`, so it is made only once the Pi or that VM has one,
  and one the backups refuse stops the run before anything is made
  (the estate's
  [docs/decisions.md](../../docs/decisions.md#the-pis-setup-settles-the-backups-key-pair-2026-12-25)).
  A Pi set up before its packages step built `age-keygen` cannot make a pair, so
  the run takes that step first, which one resumed at the VMs passes over.
- **An answer is given only when it is true.** sudo is answered on a prompt
  the run makes up for the purpose, with a new nonce for each command, so no
  other question gets the password. Text that quotes the prompt gets none
  either, unless the VM's output ends there. The raw prompt reads as a fault, so
  the terminal shows a line in its place. `keep` and the question after a fresh
  login are answered only once a fresh login from the Pi passes, the check the
  operator would make.
- **The host's firewall is rendered on the Pi.** It is the one control a VM's
  root cannot reach. Asked for the file, a compromised VM could widen its own
  limits through the Pi on any run after the first. So the Pi runs the VM
  directory's own printer from its full clone, with the values it sends the
  VM and placeholders for the secrets only the VM holds, which no rule reads.
- **Secrets stay off command lines and disks.** Mullvad's number and the token
  travel on ssh's input or a terminal, and the run never prints them.

**What a naive change would break.** Answering sudo on its default prompt can
type the password into whatever asks for one. Writing the VM's own
`make proxmox-firewall` output to the host lets the VM set its own limits.
Answering `keep` without a fresh login keeps a firewall that may have locked
the operator out. Taking a VM's host key from `ssh-keyscan` trusts whoever
answers at the address: it comes from the build's output, or the guest agent,
over the host's session the Pi already holds.

### A VM is installed once its setup and its firewall are done (2026-12-25)

`make proxmox-vm` counts a VM as installed once its setup has run to its end and
Proxmox's firewall is around it. What fails after that, or what its setup went
on without, is named under the VM's line as the run ends, with what tries it
again, and the run exits 3 (docs/08-proxmox.md §10).

**Why.**

- **A smoke test reports, and undoes nothing.** A VM that serves with one
  feature missing was once said to have stopped at `make smoke`. The run left
  out **Start at boot** and the Pi's own smoke test, failed the setup's `vms`
  step, and the next run did not offer the VM again, since its timer and its
  firewall were in place. So nothing more was done for it, and nothing said so.
- **What is left is read last.** A step that failed early in an hour's output is
  far above the prompt, so each is said again under its VM's line.
- **What is left is offered again.** Nothing on the host or the VM tells a VM
  whose smoke test failed, or whose run was cut short, from one with all of it
  in place. So the run marks each VM it takes, in `.vm-left-<vm>` on the Pi with
  a line for each thing left, and takes the mark away once nothing is. A run
  with no VM named, the setup's `vms` step among them, offers each VM marked.
  The VM's own `.setup-left` is no such mark: each setup or reload there writes
  it afresh, and neither a smoke test nor a run cut short does.
- **The VM's own script gives the status.** `make` turns any failure of its
  recipe into 2, so the run calls the `scripts/setup.sh` that `make setup` and
  `make reload` call. The media VM's writes each late step it went on without
  to `.setup-left`, with what tries it again. The run prints the text of those
  lines and drops any control character, as they are the VM's words on the
  Pi's terminal.
- **`make transcode` runs again after a setup that went on without it.** **Start
  at boot** waits for it, since a VM that hangs the host as it takes the card
  would hang it at every boot. Nothing after the run sets **Start at boot**, and
  a second try costs little. Where it fails again, **Start at boot** stays as it
  was, and the end gives the command that sets it.
- **A media VM with no card starts at boot at once.** The card is all there is
  to prove.
- **A VM that is off is started before anything is asked of it.** Until its card
  is proved, the media VM stays off whenever its host restarts, which is when
  its run is most often taken again. The run once asked every question first,
  then stopped it at its host key, with the command that had just failed as what
  goes on. It also read a VM it could not ask as one with no Mullvad key, and
  asked for the account again. Now it waits for each VM's guest agent, and
  leaves out alone a VM that does not start or never answers.
- **A media VM made without an NVIDIA card has no `ollama` profile.** Ollama
  serves on that card alone, so its step would be left at the end of every run.
  The run takes it out of `MEDIA_PROFILES`, which the VM is given, and says so
  before the go-ahead. A VM made before keeps its own profiles, as its card may
  yet be attached, and its `ollama` step says what it lacks.

**What a naive change would break.** Running the smoke test before **Start at
boot**, and stopping at it, leaves a media VM that serves off after the host's
next restart. Reading `make setup`'s own status takes a setup that went on for
one that stopped. Ending with 0 hides what is left from the setup's `vms` step.
Asking the host and the VM alone whether a VM is installed makes the command a
failed run ended with do nothing and read as complete.

### Ctrl-C ends the whole run over the LAN VMs, and so does a lost session (2026-12-25)

`make proxmox-vm` stops at what it is at once Ctrl-C is typed or its session
drops. It puts back a firewall no fresh login has passed through, then ends as
any other run does, with a line for each VM and the passwords each build showed
(docs/08-proxmox.md §10).

**Why.**

- **Ctrl-C ended one step, and the run went on.** Bash goes on from a command
  that takes the signal and then exits of itself, as ssh does. So the operator
  who stopped a run of hours stopped one step of one VM, and saw the next VM's
  begin. A trap for each signal that ends a run now ends this one.
- **A command on another terminal says so by its status.** While a VM's command
  runs, the Pi's terminal is raw and Ctrl-C reaches the VM alone, so
  `scripts/vm-drive.py` exits 130 once it was typed, whatever the command there
  makes of it. sudo gives its command a terminal of its own too, and returns
  130. This Pi's setup passes that on, so a reload stopped by it ends the run
  too.
- **A command there may go on past it.** A script goes on where its own child
  took the signal and ended by itself, and its next sudo asked again. So after
  Ctrl-C no prompt is answered, and a command still at work 15 seconds later has
  its session closed.
- **Nothing half done is left behind.** A firewall on trial may shut the Pi out
  of its VM, and the next run would have found the file in place. The clone and
  the checkout after it run on a terminal in the VM, whose end git takes as a
  signal and removes what it has made. Without one it went on there, under the
  next run.
- **What must be kept is written before a word is said.** A session that drops
  takes its terminal first, so a line printed then fails, and its signal comes
  more than once. The VMs' marks and the firewall come first, and the end runs
  once, with the signals no longer heard.

**What a naive change would break.** Leaving the end to a trap on `EXIT` alone
lets a second signal cut it short. Taking the VM's own status for a step stopped
by Ctrl-C reads a command that ends well after it as done, and the run goes on.

### One run over the LAN VMs at a time (2026-12-25)

A second `make proxmox-vm`, or a setup that reaches its `vms` step, does nothing
while one is under way on the Pi, and names its process.

**Why.** An operator whose session drops types the command again. The first run
may still be at work, for minutes where nothing told it that its session went.
Two at once drive the same VM's setup, offer to remove the build the other is
at, and take a firewall the other has on trial for one in place.

The first run's process is in `.vm-install.run` beside `.env`, and `/proc` says
whether it is still that script. So a run cut off by a power cut, which leaves
the file, holds up nobody.

**What a naive change would break.** A lock on an open descriptor is inherited
by whatever the run starts, and an ssh left behind by a killed run would hold
it. A file read without asking `/proc` refuses each run after a power cut until
someone removes it.

### A VM not installed yet is told apart from one that is down (2026-12-25)

The monitors step gives a VM not installed yet one line in place of its
monitors, and `make proxmox-vm` ends by having Uptime Kuma ask the VMs' monitors
again (docs/08-proxmox.md §10).

**Why.**

- **On a first install every VM's monitors are down.** The monitors step comes
  before the VMs', and a timeout named for each service reads as a fault.
- **The Proxmox host knows which VMs are installed.** A VM's setup enables its
  daily smoke timer once its services run, which its guest agent sees. The
  account that runs the setup asks, as its key opens root there. Root on the Pi
  holds no such key, so `make monitors` and `make smoke` still name each
  monitor.
- **The run ends with the real state.** Kuma asks each monitor every two
  minutes, so its last answer may be from before a VM came up. The look has Kuma
  ask each that is not up at once, as **Resume** in its UI does, and waits.

**What a naive change would break.** Moving the monitors step after the VMs'
leaves the Pi without monitors when that step is skipped or stops. Counting a
silent guest agent as a VM not installed hides one that is off, or one that
hangs, as `qm` prints the process alone for a command that does not end in its
time. Giving root on the Pi a key to the host opens it to every script that runs
as root here.

### Only a VM whose build did not finish is removed (2026-12-24)

`proxmox-vm.sh` removes a VM that does not start at its first `qm start`, with
its snippets. `--remove <vmid>` removes one whose build did not finish, and
`make proxmox-vm` offers it for each such VM, then makes the VM afresh
(docs/08-proxmox.md §10). Both refuse any other VM.

**Why.**

- **The mark is the build's own.** Such a VM's `cicustom` names the script's
  snippets, `estate-<vm>-user.yaml` and `estate-<vm>-network.yaml`, which the
  build clears once the first boot has passed and its passwords are shown. A VM
  made by hand, or one made whole, never carries it.
- **A build is whole once its passwords were shown.** They are nowhere else. The
  host goes on with a build whose session has gone, up to the next line it
  prints, so the passwords come straight after the first boot's checks and
  before anything more is done to the VM. Shown last, a session lost in the
  first boot left a VM made whole with two passwords nobody had seen, and the
  next run took it for one made before.
- **Nothing is on it yet.** Its data disk, library disk and card are attached
  only after the first boot, so `qm destroy` frees the OS, EFI and cloud-init
  disks of a VM nobody used.
- **A volume on storage `hdd` is refused.** `qm destroy` frees every volume a
  VM's configuration names, and a data disk kept from an earlier VM of the same
  ID (docs/08-proxmox.md §12) would go with it.
- **No VM is made where none can start.** The survey and the build each
  refuse a host without `/dev/kvm`, as every first start there fails. The run
  that met it left a VM per build for the operator to remove by hand.

**What a naive change would break.** Removing a VM by its name takes one the
operator made by hand with that name. Removing every VM that will not start
takes one whose card failed after its build, with Debian set up on it.
`--destroy-unreferenced-disks 1` frees a kept data disk that the VM's
configuration no longer names.

### The host's script makes `vmbr0` VLAN-aware (2026-12-24)

`proxmox-host.sh` makes `vmbr0` VLAN-aware, and its `--check` fails a bridge
that is not. `proxmox-vm.sh` refuses to make a VM there, and `make proxmox-vm`
runs the host's script for it before any build (docs/08-proxmox.md §5).

**Why.**

- **The tag needs it.** Each LAN VM takes VLAN tag 1 (the decision below). On
  a bridge that is not VLAN-aware, that tag cuts the VM off from the LAN.
- **The step was by hand, and easy to miss.** A host left with the
  installer's bridge made VMs that powered off on their first boot, as none
  reached Debian's mirror, with nothing to say why.
- **The change is the web UI's own.** It writes the same two lines the
  **VLAN aware** tick writes, and applies them as **Apply Configuration**
  does. The host keeps its address throughout.
- **A failed change is undone.** A reload that fails, or leaves the bridge as
  it was, puts the file back and reloads again. Changes the web UI holds
  unapplied stop the run first, as the reload would apply them too.

**What a naive change would break.** Untagged guests would reach the LAN on
the installer's bridge, but each would become a trunk for the DMZ's VLAN once
the bridge is made aware. Writing the file without `ifreload -a` changes
nothing until the next boot.

### A disk that holds anything is wiped only once `wipe` is typed (2026-12-24)

`make proxmox-vm` shows what each free disk holds. A disk the chosen use
would refuse is offered for wiping, and `proxmox-vm.sh --wipe` erases it only
once the operator types `wipe`. Enter chooses again.

**Why.**

- **The run stopped at the disk.** `proxmox-host.sh --hdd` refuses a disk
  with a filesystem on it, rightly, after every question had been answered.
  Asked first, the operator decides with the disk's contents in view.
- **A word, not a key.** `y` or Enter could erase a disk by habit. Typing
  `wipe` cannot be done by accident, and the question names what is erased.
- **It wipes what the host does not hold.** The host's own disks, a disk a VM
  names and one the device mapper or a RAID holds are refused, whatever is
  typed.

**What a naive change would break.** Formatting whatever disk is chosen would
erase one the operator only meant to look at. Refusing every disk that is not
blank, as before, leaves the operator to wipe it by hand and run again.

### Every guest on `vmbr0` but the DMZ's takes VLAN tag 1 (2026-10-07)

Every guest on `vmbr0` but the DMZ's takes VLAN tag 1, never no tag.

**Why.** With no tag and no trunks, pve-common's `bridge_add_interface` takes
VLANs 1 to 4094 off the guest's port, then adds 2 to 4094 and 1 as PVID,
untagged (`src/PVE/Network.pm`). The port is then a trunk for every VLAN `nic0`
brings in, and `bridge-vids 2-4094` brings VLAN 20 among them. With the firewall
ticked, its `fwpr` port goes through the same function. Given tag 1, the same
sub-interface reaches nothing and the untagged traffic is unchanged.

Proxmox's code shows its firewall does not close the trunk. Its ebtables chain
for the port drops a foreign source MAC and ARP from an unlisted address, then
accepts (`generate_tap_layer2filter`, `src/PVE/Firewall.pm`). Its iptables rules
never see a tagged frame, since it sets `bridge-nf-call-iptables` and leaves
`bridge-nf-filter-vlan-tagged` at the kernel's 0. qemu-server takes a tag from 1
up (`src/PVE/QemuServer/Network.pm`).

**What a naive change would break.** Leaving a LAN guest untagged lets root in
it stand on VLAN 20 at layer 2, beside the DMZ's hosts and past the Pi, which
never sees what it sends them, and answer ARP for `${DMZ_PI_IP}` there. Nothing
on the Pi, in the guest or in `make validate` shows it. `bridge -c vlan show` on
the host does (docs/08-proxmox.md §11).

Tag 1 on a bridge that is not VLAN-aware is wrong the other way: Proxmox builds
`vmbr0v1` on `nic0.1` for it (`tap_plug` and `activate_bridge_vlan`), and the
guest's traffic leaves tagged. So the host's script makes `vmbr0` VLAN-aware
(the decision above).

### The Proxmox host is a desktop with a Ryzen 5 2600 (2026-10-11)

The Proxmox host is a desktop with a Ryzen 5 2600, a GTX 1070 Ti and 16 GB, and
docs/08-proxmox.md §10 sizes every guest for it. The media VM's 6 GiB is pinned
by its passed-through card, and the other LAN VMs balloon down to stated floors.
The host's disk is `ext4`, not ZFS.

**Why.** The guests' own docs ask more than the host has once Proxmox's 2 GiB
and the DMZ's VMs come on top. A passed-through card pins its VM's memory, so
the media VM cannot balloon, and is held to what its core and default profiles
need, the card doing Jellyfin's transcoding. The others balloon above floors
their measured idle leaves room in.

Ballooning starts taking memory back at 80% host use, and KSM merges pages under
the same pressure, which is what lets the maxima run past 16 GB. ZFS's cache, a
tenth of the memory by the installer's default, is the margin the DMZ lives in.
The Ryzen 5 2600 has no integrated graphics, so the host boots on the card it
hands over. The media VM's `initcall_blacklist=sysfb_init` path is this host's,
and the host's screen goes dark at the kernel's start. The media VM starts at
boot only once passthrough is proven.

Moving to 32 GB, the cheapest change in the whole system, is the alternative the
guide states.

**What a naive change would break.** Larger sizes on this host make the media VM
fail to start or Proxmox swap, since its 6 GiB is taken whole. A floor below the
stated ones lets the balloon push a guest's databases into swap. ZFS on 16 GB
takes the DMZ's margin. The media VM set to start at boot before its card is
proven turns one hang at the handover into one at every boot.

### The Proxmox host's cores run `schedutil` (2026-12-14)

`scripts/proxmox-host.sh` puts every core on the `schedutil` governor at each
boot, in place of the `performance` that Proxmox's kernel starts them on
(docs/08-proxmox.md §14).

**Why.** Proxmox's kernel build makes `performance` the default
(`debian/rules.d/config-common.opts`), which holds every core of the Ryzen 5
2600 at its highest frequency all day, for guests that are idle most of it.
`schedutil` takes the scheduler's own measure of each core's load, so it raises
a busy core within milliseconds and lets an idle one fall. A tmpfiles.d line
sets it at each boot, with no package or daemon to keep. The card keeps its own
clocks, so transcoding is untouched.

**What a naive change would break.** `powersave`, under acpi-cpufreq, this
CPU's driver, holds every core at its lowest frequency, and every guest slows
with it. A governor set by hand in sysfs is lost at the next boot, and
`--check` would not notice.

### The Proxmox host sleeps through the quiet hours by its own decision (2026-12-15)

With `PROXMOX_QUIET_HOURS` set on the Pi and `--quiet-hours` run on the host,
the host powers off within the hours once its guests are idle. It boots at
their end by the clock's alarm, or sooner by the magic packet the Pi sends when
a guest's route is asked for (docs/08-proxmox.md §14).

**Why.**

- **The host decides, from what the Pi tells it.** The Pi alone sees every
  request, and the host alone sees its guests' traffic, its logins and its
  backups. So the host asks the Pi and adds what it knows. Neither holds a key
  to the other: the question is a route Traefik serves to the host's address
  alone, and the answer carries the hours and one time, never a path or a name.
- **Traefik's counts, not its access log.** Several guests' routes keep no
  access log, for the paths they would record (SearXNG's router writes no access
  log, and Actual's, Ghostfolio's and Inbox Zero's routers write no access log).
  Traefik counts every service's requests with no path and no client, theirs
  included, so the waker sums the guests' counts and reads no log at all. A sum
  that moved since the host last asked is a request then, five minutes late at
  most.
- **Every doubt keeps the host up.** No answer from the Pi, a log too short to
  rule a request out, no measure of the traffic yet and a locked guest each
  hold it up, and the next run asks again five minutes later. A host left up
  costs a few watts. A host asleep while in use costs the household its
  services.
- **What reaches the host past Traefik holds it up as well.** A client other
  than the Pi connected to the host's SSH, web UI or SPICE proxy is a session
  at its own address, which `who` misses without a terminal and Traefik never
  counts. Proxmox names each task's worker `task UPID:...` (`fork_worker` in
  `RESTEnvironment.pm`), so a backup by its schedule runs with no process
  named `vzdump`, and every task holds the host up by that name. apt, dpkg and
  unattended-upgrades hold it up too, as Debian's timer runs the upgrade
  between 06:00 and 07:00, within most quiet hours.
- **systemd's inhibitors are asked for, and a refusal is undone.** Without a
  terminal, systemctl looks for an inhibitor only when `--check-inhibitors=yes`
  asks (`systemctl-logind.c` at v257), so the run asks, by `--dry-run` while
  it decides and again as it sleeps. logind refuses an inhibited sleep even
  unasked (`logind-dbus.c` at v257), so a refusal clears the alarm and starts
  again the guests the run stopped.
- **The wake has no start limit.** systemd stops a path unit once the unit it
  starts reaches its limit (`path.c` at v257), and no page wakes the host
  until the next boot or `make reload`. `gateway-wake.service` has none, and
  the waker writes its request at most once in 10 seconds, so a client
  retrying a guest that is down starts `scripts/wake.sh` no more often.
- **The waking page is the innermost middleware, on the guests' routes
  alone.** It turns only the 502, 503 and 504 of the guest's own service into
  the page, after the route's chain has let the request in, so a request the
  chain refuses wakes nothing. `make validate` holds every guest's route to it,
  last, and every other route to its absence.
- **Uptime Kuma pauses, by a declared window.** A maintenance window over the
  host's group and its guests', converged by `make reload` like the monitors,
  keeps a sleeping host from alerting. The Pi's own monitors stay on.
- **Poweroff by default.** A passed-through card does not live through the
  host's suspend, so the media VM stops for it either way. Poweroff draws the
  least, and costs a few minutes' boot. Suspend stays an option for a board
  that proves it.

**What a naive change would break.** A sleep the Pi orders, by SSH or an API
token, gives the one host facing the internet a credential that powers the
hypervisor off. Reading the access log for requests misses the seven routes
that keep none, and the host would power off under someone using Actual at
night. The waking middleware ahead of the chain answers the chain's
own failures, such as Authentik's 502 while it restarts, with the waking page,
and wakes the host for nothing. Counting Uptime Kuma's checks or the host's own
question as requests keeps the host up all night. Without the window, every
guest's monitor alerts on every night the host sleeps, and the alerts that
matter drown. Matching `vzdump` by its process name misses every backup its
schedule starts, and the host powers off under it. Matching unattended-upgrades
by its process name also matches `unattended-upgrade-shutdown`, which waits all
day, and the host never sleeps. Counting the Pi's own connections as sessions
holds the host up whenever Homepage's probe of its web UI, or Traefik's pooled
connection to it, happens to be open. systemd's default start limit on
`gateway-wake.service` lets one client retrying a guest that is down stop every
wake until the next boot. A refusal left unread keeps the alarm set and, under
suspend, the media VM shut down until the host next boots.

### A route devices poll wakes nothing (2026-12-25)

`config/templates/traefik/dynamic/personal-polled.yaml.tmpl` holds the personal
VM's routes that the household's devices ask in the background: the bills'
calendar, `bills` at `bills.${DOMAIN}`, and what a phone sends Dawarich,
`dawarich-api` at `places.${DOMAIN}`. It is not one of the guests' files, so
`make validate` holds its routes to carrying no `wake`, and each to a service of
its own, as the waker counts by service. So it counts none of their requests.
While the host sleeps, such a route answers 503 once its health check has
failed, or 502 while its service's profile is off, which leaves it no check.
Both are on `chain-internal` and write no access log (personal/docs/decisions.md,
The bills, and here, A phone reaches Dawarich by its key, on a list of paths).

**Why.**

- A phone refreshes a subscribed calendar every few hours, and overnight on
  its charger above all. Counted, those refreshes would keep the host up
  through the quiet hours. With `wake`, each would boot a sleeping host for
  a file that changes once a morning.
- A phone posts where it is all night, from beside a bed. Counted, its uploads
  would keep the host up too, for positions that say nobody moved.
- Nobody waits on a background refresh. A calendar that cannot refresh keeps
  the events it has, and the next refresh after the hours brings the
  morning's. Dawarich's own app and the trackers keep what they could not send
  as each one does, which was not tested here (docs/04-services.md, The one API
  that passes the sign-in).
- A file of its own makes that structural: the waker's list of files and
  the check's guests stay one list, with no exception kept in two places.
  The comparison with personal/ reads every template named for the VM, so
  its ports are still checked.

**What a naive change would break.** The route in `personal.yaml.tmpl`, or one
here sent to a service there, keeps the host up all night, or wakes it at each
refresh. A route someone waits on, a page or an app's own sync, in this file
never wakes the host for them. A phone's app opened by hand during the quiet
hours is one such: it shows what it holds until a page wakes the host.

### Wi-Fi and Bluetooth off on the Proxmox host (2026-12-14)

`scripts/proxmox-host.sh` writes `/etc/modprobe.d/selfhost-radios.conf`, which
holds `install cfg80211 /bin/false` and `install bluetooth /bin/false`, and
blocks each Wi-Fi and Bluetooth radio by rfkill at once. `--radios on` leaves
them on, and later runs keep that choice (docs/08-proxmox.md §6). The Pi turns
its radios off in its firmware (Wi-Fi and Bluetooth off on the Pi).

**Why.**

- **Nothing here uses them.** The host reaches the LAN by its cable, through
  `vmbr0`, which holds the address plan's one address for it. Bluetooth has no
  job.
- **A loaded driver listens to everyone in range.** A Wi-Fi driver reads the
  frames of every network nearby while it scans, and the kernel's Bluetooth
  stack answers whoever is near. Both have had flaws open that way to an
  attacker with no password and no pairing: CVE-2022-41674, an overflow in
  mac80211 that injected frames reach, and BleedingTooth's CVE-2020-12351, in
  Bluetooth's L2CAP. On the host that holds every guest, the radios' range
  should be no way in. With no driver, nothing reads a frame.
- **The cores, not each driver.** Proxmox's kernel, 7.0.14-33-pve, builds
  `cfg80211` and `bluetooth` as modules, beside 195 Wi-Fi and 26 Bluetooth
  modules. Every one of them that drives a radio depends on one of the two,
  and modprobe runs an install command for a dependency too, ending the load
  when it fails. So two lines cover every card, one bought later included,
  where a `blacklist` line stops one driver's load by its device alone.
- **rfkill for now, the file from the next boot.** A hypervisor can run for
  months between boots. rfkill stops each radio at once, without unloading a
  driver from under the running system, and systemd-rfkill keeps the block
  across boots.
- **Refused while Wi-Fi is up**, as the Pi leaves its radios on when `LAN_IF`
  is Wi-Fi. A host on Wi-Fi would lose its network.
- **The firmware's switch is better still**, where the board has one, as the
  radio then draws nothing and no kernel sees it (docs/08-proxmox.md §2). The
  script cannot read that switch, so it holds the kernel's side.

**What a naive change would break.** A `blacklist` line per driver misses a
driver loaded by name or as another's dependency, and every card it does not
name. `/bin/true` in place of `/bin/false` lets modprobe go on to the driver,
which then fails on the symbols `cfg80211` never gave it, at every boot. The
file deleted by hand brings the drivers back at the next boot but not the
radios, which systemd-rfkill restores blocked. `--radios on` clears its saved
blocks as well.

### The Proxmox host's disks warn through root's mail (2026-12-22)

`scripts/proxmox-host.sh` starts smartd on a file of its own,
`/etc/smartmontools/selfhost.conf`, by a drop-in for `smartmontools.service`,
with a short self-test of every disk daily and a long one monthly. It installs
`bsd-mailx` where `/usr/bin/mail` is missing, and adds `selfhost-disks`, an
hourly check of the thin pools and filesystems that mails root
(docs/08-proxmox.md §15).

**Why.**

- **One way out.** Proxmox hands root's mail to its notifications, which the
  script already sends to `ALERT_URL` (docs/08-proxmox.md §9). smartd mails
  root already, so the disks' warnings take the way every other notification
  of the host takes, and a test of one is a test of all.
- **smartd's mail went nowhere.** Proxmox's smartd sends its warning by
  `/usr/bin/mail`, from `/etc/smartmontools/run.d/10mail`, and nothing in
  Proxmox VE 9 installs it: pve-manager 9.3.1 depends on postfix and on no mail
  client. Without it smartd logs that it cannot, and nobody is told.
- **A file of its own.** `/etc/smartd.conf` is a conffile of Proxmox's
  smartmontools, 7.5-pve2. An edit would stop each upgrade that changes it to
  ask, and keeping the edit would keep Proxmox's next change out. The drop-in
  keeps `$smartd_opts`, which `/etc/default/smartmontools` sets.
- **Self-tests.** smartd's checks read what a disk says of itself, and a bad
  sector that nothing reads stays unknown until a guest needs it. A long test
  reads every sector once a month, and a short one each day tests the rest.
  13:00 keeps them clear of the quiet hours most homes would choose, and smartd
  runs a test that the host or the disk slept through once it wakes.
- **The quiet hours wait for a self-test.** A power-off or a suspend ends one
  unfinished, and a long test of a large HDD takes most of a day, so a test
  that always met the night would never finish.
- **Pools and filesystems, hourly.** Proxmox warns of neither, and LVM's own
  monitor writes a filling pool's warning to the journal alone. A full thin
  pool fails every write of every guest disk on it, so an hour's notice
  matters, and a daily reminder keeps it in view without one each hour.
- **A test at the first run.** One mail shows the whole way works, from `mail`
  through postfix and root's forward to the notification target.

**What a naive change would break.** `-n standby` dropped wakes a sleeping disk
at each check, every 30 minutes, and without its `,48` a disk that sleeps all
day goes unasked for days. `/etc/smartd.conf` edited in place makes each
upgrade that changes it ask. The self-test hold taken out of selfhost-quiet
leaves a long test that meets the night never finishing. A check that compares
each run's percentages, not which limits are passed, mails hourly while a pool
fills.

## The house's network

### The wired TV stays on the LAN, unsegmented (2026-10-03)

The wired TV stays on the LAN, unsegmented, and the exception is written down
here.

**Why.** Nothing is forwarded to it, and it resolves through AdGuard with its
real source address preserved. Its Jellyfin path works only because it is a LAN
client. A VLAN buys containment of lateral movement and nothing else: telemetry
and ACR are egress, and leave the house the same way on any VLAN. §1 requires
every exception to be written down, and a consumer appliance inside the
source-address trust class that gates `chain-internal` and `trusted_admin` is
one.

**What a naive change would break.** Moving it to a new subnet returns 403 on
`media.${DOMAIN}`, because `lan-only` is exactly `${LAN_SUBNET}` and
`${WG_SUBNET}`. "Fixing" that by adding the subnet to `lan-only` hands it
Jellyfin's route and every `chain-internal` one at once. `chain-admin` is not
among them (`chain-admin` uses `admin-only`, narrower than `chain-internal`'s).

### Rejected: commercial-VPN egress for the TV (2026-10-03)

Rejected: commercial-VPN egress for the TV, on every mechanism.

**Why.** wg0 has no upstream, so a peer's full-tunnel traffic exits by the same
address the TV already uses. gluetun's guarantee is namespace sharing, which
physical hardware cannot join, and this tree contains no `ip rule`, no fwmark
and no secondary routing table. The router's own VPN is already rejected
(docs/05-router.md §7). docs/04-services.md settles the same question one layer
down: Jellyfin egresses direct because playback through a commercial VPN would
be "pointless and slow".

**What a naive change would break.** A VPN client on the TV breaks its primary
function, since the major streaming services block commercial exit addresses. It
also collides with the AdGuard half of the same question. Resolving at home
while egressing through a provider is the leak the media stack's tunnel exists
to prevent (The media stack resolves through the commercial tunnel), and
resolving through the tunnel loses the `*.${DOMAIN}` rewrite that is the TV's
only route to Jellyfin.

### A segmented TV's VLAN would be the router's, never VLAN 20 (2026-10-03)

If the TV is ever segmented, the ER7206 routes that VLAN and never VLAN 20.

**Why.** VLAN 20 is one flat layer-2 segment: traffic within the subnet is
switched and never enters the `forward` chain. Nothing in `gateway.nft` could
keep a TV there away from `${DMZ_WEB_HOST}` and `${DMZ_API_HOST}`, and it would
reach them in plain text, past Traefik, CrowdSec, AppSec and Authentik. A leg
the Pi routes is defensible, but costs DHCP (nothing here serves it), throughput
and availability. One the router routes costs auditability.

**What a naive change would break.** A segment the router routes still needs Pi
rules. Its traffic arrives on `${LAN_IF}` and matches no `iifname "${DMZ_IF}"`
rule, and the container-bridge `oifname` accept takes what no drop above it
does. Traefik's 80 and 443 and Squid's 3128 have one for every source outside
`lan_nets`, so it reaches AdGuard's 53 today, and any port published later. It
does not reach the DMZ, since `iifname "${LAN_IF}" oifname "${DMZ_IF}"` accepts
`@lan_nets` alone. Adding its subnet to `lan_nets` to let it in widens the
anti-publish drop's notion of the LAN as well, so give it an accept of its own,
and keep the router-side deny for `${DMZ_SUBNET}` regardless.

### No mDNS or SSDP reflector at any routed boundary (2026-10-03)

No mDNS or SSDP reflector, no Avahi and no IGMP proxy, at any routed boundary.

**Why.** Casting, AirPlay, AirPrint, DLNA, Wake-on-LAN and Jellyfin's UDP 7359
discovery therefore stop at every routed boundary, and that is part of what any
segmentation costs (docs/06-segments.md §2.4). A reflector is not a repair for
that cost but a policy about what crosses. Avahi's `enable-reflector` repeats
mDNS to every interface it runs on unless its filters narrow it
(`avahi-daemon.conf(5)`), so each side then browses the other's services, a
television's casting receiver and vendor API among them.

A reflector is reconsidered only together with a specific segmentation plan that
says which services may cross, and in which direction.

**What a naive change would break.** A reflector added on its own, to bring
casting back across a new boundary, hands each side the other's services. That
is the lateral reach the segment was built to remove, and nothing here would
show it. On the Pi it would also be a host service listening to every segment's
multicast, the DMZ's included, which `input`'s `iifname "${DMZ_IF}" drop`
refuses every host service today.

### A downstream Wi-Fi router runs as an access point (2026-10-03)

A downstream Wi-Fi router runs as an access point in bridge mode, with DHCP, DNS
relay, UPnP and any VPN feature off.

**Why.** In router or NAT mode every device behind it collapses to one source
address in AdGuard, Traefik and Vector. That address is inside `${LAN_SUBNET}`,
so `lan-only` passes and CrowdSec whitelists it. Nothing fails, and attribution
simply disappears. Bridging costs nothing and changes no template.

**What a naive change would break.** Leaving its DNS relay running in bridge
mode reproduces the same collapse with no clue in its UI. Leaving its DHCP
server on puts two DHCP servers on `${LAN_SUBNET}`, answering first-response.
Bridging also enlarges the trusted set: every wireless device is then
individually inside every rendered `${LAN_SUBNET}` enumeration
(docs/02-networking.md, What LAN membership grants).

### An Omada controller for the access point and the switch (2026-12-09)

An Omada controller manages the household's Omada EAP723 and Omada switch. It
runs on the apps VM behind its `omada` profile (apps/docs/decisions.md). The
main Wi-Fi router stays standalone, and the controller holds no network for
VLAN 20. The IoT network keeps its own access point, an old TP-Link router in
bridge mode, which no controller adopts.

**Why.** The access point and the switch are set in one place, and the
controller's own nightly backups hold the settings of both, archived by the
apps VM's `backup.sh`, where before each was exported by no one. An adopted
device keeps its settings and keeps forwarding with the controller down, so the
VM's restarts and the WAN's outages do not reach the Wi-Fi or the switch. A
controller that adopts the router tags VLAN 20 onto every LAN port of it
(docs/05-router.md §4), so the router stays out. The old router's firmware,
which may no longer be maintained, is confined to the segment trusted least,
where its compromise reaches what the appliances already reach.

On the LAN, the old router would hold every grant of docs/06-segments.md §1. The
EAP723 holds no address in a client VLAN. The controller's interface, which
holds every Wi-Fi passphrase and every switch port's VLANs, is on the gateway's
`chain-admin-sameorigin`, its application bound to `gateway-admins` (The Omada
controller is framed by its own origin). The devices reach the controller at its
own ports alone, admitted by address (the apps VM's `OMADA_DEVICES`).

**What a naive change would break.** Adopting the router puts VLAN 20 on the
main Wi-Fi router's port and the Omada switch's uplink until a switch beside the
router carries them (docs/05-router.md §4, step 1). A VLAN 20 network in the
controller does the same through the switch's port profiles. A port left on the
default profile, All, takes untagged frames into the LAN, so the IoT access
point or a work dock on one puts its devices on the LAN. Cloud access hands
TP-Link's cloud the house's configuration and a second way in. A route on a
chain without `admin-only` hands every member the passphrases and the VLANs.
Giving the old router a household SSID, or the EAP723 an IoT one, puts the
weaker firmware or the segment trusted least beside the household's.

### The Omada controller is framed by its own origin (2026-12-09)

Its router is on `chain-admin-sameorigin`, `chain-admin`'s middlewares with
`security-headers-sameorigin` in place of `security-headers`, as IT-Tools' is on
`chain-household`'s (IT-Tools is framed by its own origin).

**Why.** The controller exports a report by loading its own page at
`#/reportPdf` in a hidden frame and printing it from there (`report-BGWzuZEh.js`
at 6.4.0.53). It sends `X-Frame-Options: SAMEORIGIN` itself, with a policy of
its own whose `frame-src` is `'self'` and which names no `frame-ancestors`
(apps/docs/records.md). `security-headers` replaces that header with `DENY`,
under which the browser refuses the frame. `SAMEORIGIN` lets `omada.${DOMAIN}`
frame itself and no other origin frame it. The controller's own policy passes
through, since `security-headers` sets none.

**What a naive change would break.** Back on `chain-admin`, no report can be
exported. `make validate` fails the controller on any chain but this one, the
chain unless it is `chain-admin`'s with the variant in its place, and any other
router on it.

### No guest access (2026-10-03)

No guest access. The Wi-Fi passphrase is the household's alone, and is rotated
if it is ever shared.

**Why.** Whoever holds the passphrase joins `${LAN_SUBNET}`, and with it
everything LAN membership grants (docs/02-networking.md, What LAN membership
grants):

- `trusted_admin`'s sshd and wg-easy UI, unless `TRUSTED_ADMIN_NARROW=1` keys
  that set on `${ADMIN_SUBNET}`
- the `lan_nets` accept into the DMZ
- Jellyfin's route and every `chain-internal` one
- the CrowdSec whitelist and `clientTrustedIPs`
- Squid's `allow lan`.

Nothing here can tell a visitor's phone from a household one, and nothing
records who joined, so changing the passphrase is the only way to take that
back.

A guest SSID was the alternative, and whether one isolates anything on a bridged
access point cannot be shown from here (Rejected: a guest SSID or a downstream
NAT as the IoT boundary, and docs/06-segments.md §3.4). docs/06-segments.md §3.2
carries the rule beside the access point's other settings.

**What a naive change would break.** Reading the passphrase out to a visitor
hands them the household's position until it is rotated, and every check here
passes throughout: `make validate` cannot see the LAN, and `make inventory` sees
only a device that volunteers something. A guest SSID offered instead reads as
isolation without being shown to be one, the failure §6 warns of.

### Rejected: a guest SSID or a downstream NAT as the IoT boundary (2026-10-03)

Rejected: a guest SSID, or a downstream NAT, as the IoT boundary.

**Why.** Where a guest bridge does isolate, it blocks private-to-private
traffic, which includes `${PI_LAN_IP}:53`, so the device trusted least loses
AdGuard, the only control that touches its dominant risk. A downstream NAT
isolates in the wrong direction: it filters what comes in from its WAN side and
passes what goes out, and its WAN address sits inside `${LAN_SUBNET}`.

**What a naive change would break.** Recording "the vacuum is isolated" on the
strength of a checkbox label is the failure §6 warns of: an option the software
silently ignores is indistinguishable from one that works. It also breaks §1's
rule that no change widens exposure silently.

### Appliances live on an IoT network the router routes (2026-10-07)

Appliances live on an IoT network the ER7206 routes, VLAN 30 in docs/09-iot.md,
behind three stateful router rules: permit 53 to `${DNS_VIP}` and
`${PI_LAN_IP}`, deny `${LAN_SUBNET}` and deny `${DMZ_SUBNET}`. A second router
bridges it as an access point on an untagged access port.

**Why.** The segment exists for the Roborock Qrevo and its like, and holds to
the sections around it. The ER7206 routes it, since nothing here serves DHCP and
an appliance cannot be addressed by hand from its app, and it is never VLAN 20
(A segmented TV's VLAN would be the router's, never VLAN 20). It takes a bridged
radio, not a downstream NAT or a guest SSID (Rejected: a guest SSID or a
downstream NAT as the IoT boundary). One radio on an untagged port, rather than
per-SSID tagging, reaches the same place (docs/06-segments.md §3.7). Each
appliance keeps its own address in AdGuard because the router routes and
translates nothing.

DNS needs no change on the Pi: a query from the segment arrives on `${LAN_IF}`
and meets the container-bridge accept for published ports. `IOT_SUBNET` confines
the rest there (`IOT_SUBNET` names the IoT network and confines it on the Pi).
The reflector's condition is met by its answer: nothing crosses, because every
device that is discovered stays on the LAN (No mDNS or SSDP reflector at any
routed boundary, and docs/09-iot.md §9). The TV stays on the LAN (The wired TV
stays on the LAN, unsegmented).

**What a naive change would break.** Adding the segment to `lan_nets` or
`lan-only` to make something work hands it the DMZ, Jellyfin and every
`chain-internal` route. An access point left with its DHCP server or DNS relay
on puts a second DHCP server in the segment, or hides every appliance behind one
address. A household passphrase left unrotated after the move lets a hostile
appliance rejoin the LAN at will. The rules themselves live on the router: a
firmware update or a re-adoption can drop them silently, `make validate` cannot
see them and docs/09-iot.md §10 is the only proof.

### `IOT_SUBNET` names the IoT network and confines it on the Pi (2026-10-07)

`IOT_SUBNET` names the IoT network, on the Pi and on the standby, and confines
it on the Pi in a chain of its own, `iot_forward`: DNS to AdGuard, and nothing
else forwarded. It is optional: empty, the chain stays empty and is still jumped
to.

**Why.** Unnamed, the segment's queries meet the container-bridge accept for
published ports, so every port published on the Pi, now or later, answers it at
the TCP handshake. Squid's is among them, and refuses only at layer 7. The
standby admits DNS from `${LAN_SUBNET}` alone, so a takeover would cut the
segment's DNS.

Set, `iot.nft` (`# requires: IOT_SUBNET`) fills `iot_forward`, jumped to
straight after `standby_forward` and so ahead of that accept, with two rules.
DNS DNAT'd to `@docker_nets` from `${LAN_IF}` is accepted, and everything else
the Pi would forward from the range is dropped. `input` needs nothing, since
`trusted_admin` holds `${LAN_SUBNET}` at most. On the standby,
`scripts/dns-clients.sh` derives `DNS_CLIENTS`, the LAN and the segment, from
the same variable in its own `.env`, for the `dns_clients` set its DNS grant
names.

`make validate` refuses a range that is not plain dotted quads with its host
bits clear, is not private, is longer than /30 or overlaps another segment. It
holds `iot_forward` to accepts and drops, jumped to ahead of the bridge accept,
and walks it. DNS to AdGuard must pass, and every other published port, the DMZ,
the peers, anything beyond, sshd and wg-easy's API must stop. `dmz-setup.sh`,
which runs no validate, refuses a malformed range and one overlapping the LAN,
which nft would load as another range or as a drop of the LAN's own traffic.

The standby's `make validate` holds its DNS grant to exactly the LAN and the
segment. With failover on, the parity check here fails a standby checkout that
cannot take the range.

**What a naive change would break.** Adding the range to `lan_nets`, `lan-only`
or any allowlist instead hands the segment the DMZ, Jellyfin and every
`chain-internal` route. Setting it on the Pi alone leaves the segment without
DNS while the standby holds `${DNS_VIP}`: neither host reads the other's `.env`,
so the Pi's validate reminds rather than proves. A range that is not the
router's segment confines the wrong hosts, and nothing here sees the router.

### The robot vacuum resolves Roborock's names and the time servers' alone (2026-11-20)

The robot vacuum resolves Roborock's names and the time servers' alone. While
`IOT_VACUUM_HOST` names its reserved address, a block of Custom filtering rules,
between `! BEGIN selfhost-gateway vacuum` and `! END selfhost-gateway vacuum`,
refuses that address every name with `*$client=<address>,important`. It lets
each name of `config/static/adguard/vacuum.txt` through with
`@@||<name>^$client=<address>,important`.

`adguard-filters.sh` writes the block at the filters step of setup and of every
reload, and proves it with `check_host`. `make smoke` holds AdGuard to it daily,
and `make vacuum-report` reads the query log for that address against the list.

**Why.** The robot's control path is Roborock's cloud, which reports place under
`roborock.com`: the region's API (`euiot` and `usiot`) and the MQTT brokers on
8883 (`mqtt-eu-3` and the like). Nothing publishes the rest of what it asks, so
a blocklist of its telemetry would be guessed names. The other way round, every
name refused but its cloud's and its clock's, needs none. The report shows what
it asked and was refused, before the rules or after, so a name it turns out to
need is one line and a reload.

The rules are per address, so the phones that run the app are untouched, and sit
in the rules AdGuard already mirrors, so the standby refuses the same names
while it holds the address. They are exceptions, not `$denyallow`: AdGuard
checks every CNAME in an answer against the rules unless an exception allowed
the question (`internal/dnsforward/process.go` and `filter.go`). The brokers are
CNAMEs for AWS load balancers, so with `$denyallow` the robot's question would
pass and its answer be refused at the CNAME.

Both carry `important`: urlfilter ranks an important rule over one without, and
an important exception over an important block (`rules/network.go`). So the
household's own exceptions do not reach the robot, and its names still pass. The
block sits between marks and is replaced whole, so the operator's own rules
around it are never touched. An edit inside it is undone at the next reload and
failed by smoke until then. Empty, as `.env.example` ships it, `IOT_VACUUM_HOST`
writes nothing, and emptying it removes the block. The latest run is in
docs/records.md, under The robot vacuum's rules.

**What a naive change would break.** Writing the block with `$denyallow` refuses
the brokers' CNAMEs, and the app loses the robot. Dropping `important` lets a
household exception such as `@@||google.com^` resolve that name for the robot
too. Naming the robot by its persistent client's name rather than its address
makes the rule match only while AdGuard holds a client of that name, so a rename
or a deletion in its UI leaves it matching nothing, silently. The address names
the robot whatever AdGuard holds.

The CNAMEs need no entry of their own. Adding `amazonaws.com` to the list for
them would let the robot resolve every name on AWS.

### The television's refusals are its own (2026-12-09)

While `TV_HOST` names the television's reserved address, a block of Custom
filtering rules, between `! BEGIN selfhost-gateway tv` and
`! END selfhost-gateway tv`, refuses that address each name of
`config/static/adguard/tv.txt` and those under it, with
`||<name>^$client=<address>,important`. They are Samsung's automatic content
recognition, which reports what the screen shows, its advertising and its device
logs. `adguard-filters.sh` writes the block at the filters step of setup and of
every reload and proves each name with `check_host`. `make smoke` holds AdGuard
to it daily.

**Why.** HaGeZi's Samsung Tracker in the default set already refuses most of
these names to everyone. The block holds them to the television whatever the
lists or the household's exceptions come to say: `important` ranks over an
exception without it (`rules/network.go`), so an exception added for a phone,
such as `@@||samsungads.com^`, never reaches the television. The Smart-TV
blocklist was the other way, and refuses Samsung's sign-in and update hosts to
every device. `tv.txt` names only what the television sends about its viewer,
never its sign-in, app store, firmware or streaming, so its apps and updates
keep working. Per address, as the vacuum's and the work network's are, the rules
touch no other device, and the sync carries them to the standby. Empty, as
`.env.example` ships it, `TV_HOST` writes nothing, and emptying it removes the
block. The latest run is in docs/records.md, under The household's blocked
topics.

**What a naive change would break.** A firmware or account host in `tv.txt`
stops the updates that carry the television's security fixes. Dropping
`important` lets a household exception through to it. Naming it by a persistent
client's name rather than its address leaves the rules matching nothing after a
rename in AdGuard's UI.

### The Quest is refused Meta's shared CDN (2026-12-23)

While `QUEST_HOST` names the Meta Quest's reserved address, a block of Custom
filtering rules, between `! BEGIN selfhost-gateway quest` and
`! END selfhost-gateway quest`, refuses that address `fbcdn.net` and every name
under it, with `||fbcdn.net^$client=<address>,important`. It keeps
`oculus.xx.fbcdn.net` and `oculus.fallback.xx.fbcdn.net` for the headset by
important exceptions, `@@||<name>^$client=<address>,important`. The names are
`config/static/adguard/quest.txt`'s, where a kept name begins `@@`.
`adguard-filters.sh` writes the block at the filters step of setup and of every
reload and proves each name with `check_host`. `make smoke` holds AdGuard to it
daily.

**Why.** The block is there to stop the headset's system updates, and no name
serves them alone. The Quest asks `graph.oculus.com` whether one is due, the
host that also signs it in and runs its store, so the question cannot be
refused. The one download address found for an update, from 2021, is on
Facebook's shared CDN: `scontent.fams1-1.fna.fbcdn.net`, in the output of
Migushthe2nd's QuestFirmwareGrabber. That CDN also serves Facebook's pictures,
video and pages, so refusing it to the household would break Facebook for
everyone, and only the headset's own address is refused it. The store's
downloads and pictures come from `securecdn.oculus.com` and
`scontent.oculuscdn.com`, which are CNAMEs for `oculus.xx.fbcdn.net`. AdGuard
checks a CNAME's target against the rules, and an important exception outranks
an important block (`adguard-filters.sh` cites both in AdGuard's source), so
the kept names leave sign-in, the store and game downloads working. A kept name
must sit under a refused one, since an important exception anywhere else would
only lift the household's lists for the headset, and `adguard-filters.sh`
refuses one that does not. Empty, as `.env.example` ships it, `QUEST_HOST`
writes nothing, and emptying it removes the block. The latest run is in
docs/records.md, under The Quest's rules.

**What it costs.** Facebook's pictures, video and pages fail on the headset, in
its browser and its apps, and so does anything else Meta serves it from
`fbcdn.net` outside Oculus's part. Meta may come to require the latest system
software for the store or for multiplayer, and Steam Link requires v74 or newer
(docs/11-vr-streaming.md §5). Emptying `QUEST_HOST` and reloading then lets the
update through. Horizon OS 2.13, rolling out from January to March 2027, is the
Quest 2's last release, with security fixes to the end of 2027 (Meta, as
UploadVR reported on 2026-11-02). A headset held back misses them.

**What is unproven.** The download address is from 2021. Meta may now serve
updates through Oculus's part of the CDN, which the block keeps, and the block
would then stop nothing. After the headset next looks for an update, AdGuard's
Query Log, searched for its address, shows whether a name under `fbcdn.net` was
refused it then (docs/failure-modes.md).

**Not done.** Turning off the headset's updater over ADB no longer serves:
Oculess's README says that from v42 the home menu does not load while the
updater is disabled. ibrah3m's Pi-hole list of the Quest's firmware hosts
refuses `graph.oculus.com`, `facebook.com` and `www.meta.com` to every device
that takes it.

**What a naive change would break.** Refusing `oculus.com` or `oculuscdn.com`
stops sign-in, the store and game downloads. Dropping `important` lets a
household exception such as `@@||fbcdn.net^` through to the headset. A rule for
`fbcdn.net` without `$client` breaks Facebook for the whole household. Naming
the headset by a persistent client's name rather than its address leaves the
rules matching nothing after a rename in AdGuard's UI.

### Steam Link streams within the LAN (2026-12-24)

The Meta Quest 2 streams SteamVR from PC 1, PC 2 and the Steam Machine with
Steam Link, over the household's Wi-Fi on VLAN 1. The computers are wired. The
headset joins the household SSID on 5 GHz. The access point holds that radio on
one fixed channel that needs no DFS, 80 MHz wide, with client isolation off.
docs/11-vr-streaming.md holds the settings. Nothing on the Pi carries the
stream. AdGuard proves `steampowered.com` resolves for the household, as it
does a name each of Facebook's, Reddit's and X's (The household's blocked topics
follow `.env`).

**Why.** Valve supports Steam Link between a headset and a computer on one
network alone, with client isolation off and no guest network (its FAQs "Steam
Link For Meta, HTC and PICO Headsets" and "Remote Play Streaming Suggested
Network Settings"). No reflector crosses a routed boundary here (No mDNS or
SSDP reflector at any routed boundary), and the router refuses the IoT network
the LAN, so the headset stays on the LAN. Valve asks for a wired computer,
since one on Wi-Fi spends the channel's airtime twice. It asks for 5 GHz, at
80 or 160 MHz, on an uncongested channel. It supports neither mesh networks
nor several access points with one SSID or channel.

The channel needs no DFS because a radio using DFS must leave its channel when
it detects radar, which drops the stream mid-game, and must listen for radar
before it starts on another channel that needs DFS. Australia's LIPD Class
Licence 2025 requires DFS on every channel
from 52 to 144 that it allows (Schedule 1, items 11 and 12, clauses 46 and 47).
It requires none on 36 to 48, 5150 to 5250 MHz (items 8 and 10), or on 149 to
165, 5725 to 5850 MHz (item 9). Every 160 MHz channel it allows takes in a DFS
one, so 80 MHz is the widest steady width.

Steam is one of the services the household keeps because the Steam Machine and
every stream run on it. A list that came to refuse one of its names would
break both with no sign but the failure. On 2026-12-24 no list and no topic
refused the household any of 38 of Steam's, Valve's and Meta's names
(docs/records.md, Steam's and Meta's names under the lists).

**What it costs.** A fixed channel stays put when a neighbour moves onto it,
so the operator re-checks it (docs/11-vr-streaming.md §8). Band Steering moves
the household's dual-band devices onto 5 GHz, whose range is shorter. With
isolation off, wireless devices on the household SSID reach one another, as
wired ones on the LAN already do. On the EAP723 the work SSID shares the 5 GHz
channel, so a call and a stream share its airtime.

**What is unproven.** No stream has run here (docs/gaps.md, 60). Whether the
EAP723 offers 149 to 161 in Australia is unknown until its channel list in the
controller shows it. The Steam Machine streams under Valve's experimental Linux
support.

**Not done.**

- A reflector, or a rule that lets the IoT network reach the computers. The
  headset stays on the LAN instead.
- 160 MHz, and DFS channels at any width.
- 6 GHz, which neither the Quest 2 nor the EAP723 has.
- A second access point or a mesh node for the play space, which Valve does
  not support.
- Bandwidth Control or QoS on the router, which act on what it routes. The
  stream is switched.

**What a naive change would break.**

- Isolation on the household SSID, or the headset on a guest or IoT network:
  Steam Link lists no computer. `make validate` notes a `QUEST_HOST` on the IoT
  network.
- An automatic channel, or WLAN Optimization left on: the radio can move to a
  DFS channel or a narrower width, and a radar's detection then drops the
  stream mid-game.
- A mesh node or a second access point under the household SSID: unsupported,
  and the headset may roam mid-stream.
- Port Isolation on a computer's switch port, or the gaming switch's, once the
  EAP723's port is isolated: the headset no longer reaches that computer.
- `steam` or `gaming` in `ADGUARD_BLOCK`: Steam goes dark for the household,
  the Steam Machine included, and AdGuard then proves it refused.

### The media VM resolves the names its own scripts call (2026-12-23)

While `VM_MEDIA_HOST` names the media VM, a block of Custom filtering rules,
between `! BEGIN selfhost-gateway media` and `! END selfhost-gateway media`,
answers that address each name of `config/static/adguard/media.txt`, and every
name under it, whatever the household's lists say, with
`@@||<name>^$client=<address>,important`. The file names `api.mullvad.net`.
`adguard-filters.sh` writes the block at the filters step of setup and of every
reload and proves each name with `check_host`. `make smoke` holds AdGuard to it
daily.

**Why.** HaGeZi's DoH/VPN/TOR/Proxy Bypass list, in the default set, refuses
`mullvad.net` and every name under it, so that a household device cannot slip
past AdGuard through a VPN's app. The media VM's `scripts/mullvad.sh` asks
`api.mullvad.net` to register the VM's WireGuard key and to check
`SERVER_COUNTRIES`, `SERVER_CITIES` and `WIREGUARD_ENDPOINT_PORT`, so the list
stopped a fresh install's vpn step: AdGuard answered the name with `0.0.0.0`,
and the script said only that Mullvad's API did not answer. Asked of AdGuard's
own `check_host` against the twenty default lists, 114 of 116 names the
estate's hosts ask were answered. The two refused were Mullvad's, both by that
list's `||mullvad.net^`, and a script here asks only `api.mullvad.net`
(docs/records.md, The media VM's rules). An exception for that address alone
keeps the list whole for the household. It is important, so it outranks every
list and any rule the household adds, and it names the VM by the address the
gateway already holds for its routes, monitors and firewall. gluetun's own
lookups leave through its tunnel and never reach AdGuard. Empty, `VM_MEDIA_HOST`
writes nothing, and emptying it removes the block. While the list still
refuses the VM, `mullvad.sh` names AdGuard's answer, `VM_MEDIA_HOST` and
`make reload` as the way out.

**What it costs.** The media VM resolves Mullvad's API and the names under it,
which nothing there asks but the script.

**What a naive change would break.** An exception without `$client` lets every
household device reach Mullvad's API, and Mullvad's app with it. Dropping
`important` lets a household rule that refuses the name win again. Taking the
list out of the default set loses its guard for the whole house.

### The work network resolves through AdGuard, unlogged, and may not reach SVLive (2026-12-09)

The work network resolves through AdGuard while `WORK_SUBNET` names it. A
persistent client, *Work network*, keyed by the range, keeps it out of the query
log and the statistics, with safe browsing, parental control, safe search and
blocked services off. A block of Custom filtering rules, between
`! BEGIN selfhost-gateway work` and `! END selfhost-gateway work`, excepts the
range from every list with `@@*$client=<range>`, and refuses it each name of
`config/static/adguard/work.txt` with `||<name>^$client=<range>,important`.

`adguard-filters.sh` writes the block and the client at the filters step of
setup and of every reload. It proves the block with `check_host`, asking as an
address in the range, and the client by reading it back. `make smoke` holds
AdGuard to both daily. The standby takes the range into its DNS grant from its
own `.env`, and adguardhome-sync carries the rules and the client to it.

**Why.** SVLive Presence Service, Serraview's occupancy agent on Windows work
laptops, reports the name, BSSID and signal strength of every Wi-Fi access point
in range, with the user and the device's addresses, to one endpoint per
customer under `svlive.serraview.com` (Eptura Knowledge Center, *Data Collected
by SVLive* and *SVLive Network Access and Ports*). Its server accepts only the
employer's own addresses, so a report from home places no one and still carries
the household's access points and the neighbours' out of the house. Public
resolvers, the earlier plan, cannot refuse a name to one network. AdGuard can,
and its client keeps the other promise that plan made: no household record of
an employer's lookups. The exception keeps every household list off the work
devices, so the one refusal is all the household decides for them.

The refusal is `important`, which urlfilter ranks over an exception without it
(`rules/network.go`), so the exception never lets a listed name through. The
block is keyed by the range, as the vacuum's is by its address, so it holds
whatever AdGuard's clients are called. urlfilter loads `@@*` only with a
`$client` restriction, which the block always carries. AdGuard lets no two
persistent clients share an identifier, so the script refuses to take the range
from a client an operator made, and names it instead. Empty, as `.env.example`
ships it, `WORK_SUBNET` writes nothing, and emptying it removes the block and
the client. The latest run is in docs/records.md, under The work network's
rules.

**What a naive change would break.** Dropping `important` lets the exception
resolve every listed name. Writing the refusal without `$client` makes the
household's own devices subject to a list kept for an employer's. Leaving the
client out puts every work lookup in the query log. Turning the client's
filtering off takes the refusal away with the lists: AdGuard then matches that
client against no rule, its user rules included. Naming the standby's
`WORK_SUBNET` differently from the Pi's leaves the segment without DNS whenever
the standby holds `${DNS_VIP}`.
