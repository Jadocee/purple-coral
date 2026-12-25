# 5. Decisions already made: do not silently revert

Each section is a decision in force on the standby: what it is, why it stands
and what a naive change would break. The estate's own decisions are in
[../../docs/decisions.md](../../docs/decisions.md), and the gateway's in
[its docs/decisions.md](../../gateway/docs/decisions.md).

A change to behaviour a section describes updates that section in the same
commit. A decision that is reversed is replaced, with the reason, so the page
holds only what is in force. Section numbers are AGENTS.md's: §5 is this
page, §7 docs/gaps.md and §8 docs/failure-modes.md. The evidence cited as
records is in docs/records.md.

## The install

### Firewall before the stack, the reverse of the gateway's order (2026-09-26)

`table inet standby` is loaded before AdGuard first listens, and the `adguard`
step completes AdGuard's setup wizard straight after the stack starts. Every
command that starts the stack checks the table first. `setup.sh`'s `stack` step
checks it through `sudo`, and the Makefile's `FIREWALL_GUARD` checks it on `up`,
`restart` and `update`. `FORCE=1` overrides the Makefile's guard. A boot asks
nothing: `nftables.service` loads the table before the network is up, systemd
then starts the units whether it did or not, and `make smoke` fails where the
table is missing.

**Why.** AdGuard registers its install handlers only on its first run, and
`/control/install/configure` carries no authentication (`internal/home/web.go`
and `controlinstall.go`). Whoever posts first creates the administrator and
chooses the upstream. The gateway never publishes AdGuard's admin API, but this
host must, for the sync. The table forwards nothing to port 3000, and 3443 from
`PI_LAN_IP` alone.

**Do not** restore the gateway's order "for consistency". It publishes an
unauthenticated wizard on `STANDBY_LAN_IP:3000` to the whole LAN until the
next step, since netavark's own chain accepts published ports. Dropping the
guard reopens that window whenever `make up` meets a fresh volume.

### The setup wizard is automated, from the host (2026-09-26)

`adguard-setup.sh` posts the wizard's one request from this host to
`STANDBY_LAN_IP:3000`, with the account from `.env`. It then proves the
wizard closed: `get_addresses` no longer answers 200. `smoke.sh` asks the
same daily, without credentials.

**Why.** The wizard is one POST that exists only until the first account is
made. Traffic from the host takes netavark's `OUTPUT` DNAT and
never meets `forward`. The account comes from `.env` because the gateway's
`.env` needs the same pair, as `STANDBY_ADGUARD_*`, before the account
exists. The gateway now automates its own wizard the same way.

**Do not:**

- Complete it by hand through `ssh -L`. That works, but leaves the window
  open until someone does.
- Make the account in the UI with any password but `.env`'s. Every sync then
  fails until both sides agree.
- Open port 3000 to `ADMIN_SUBNET` "so the wizard can be done in a browser".
  See "AdGuard's API from `PI_LAN_IP` alone, over HTTPS" below.

### What stops AdGuard refuses while this host holds `DNS_VIP` (2026-12-25)

These are `make down`, `restart`, `update`, `purge` and `reinstall`.

**Why.** This host is then the LAN's only resolver, so stopping or recreating
AdGuard is an outage for every DHCP client, at the one time the standby matters.
The Makefile reads `DNS_VIP` from `.env` as written and never sources it. It
refuses when it cannot tell, on a value that is not a dotted quad or that `ip`
cannot look up. `FORCE=1` overrides. `restart` and `update` check the firewall
first.

**Do not** remove the guard. Routine work on the standby would take out the
LAN's DNS while the Pi is down.

### Nothing here is backed up (2026-09-26)

A dead standby is rebuilt with `setup.sh`, then the gateway's
`make standby-sync`.

**Why.**

- Everything here is mirrored, disposable or in this directory.
  `adguard-setup.sh` recreates the account, the blocklists and the query-log
  and statistics settings. The query log and statistics are short-lived and
  not worth keeping. The mirrored settings return with the first sync.
- The sync recognises a rebuilt standby: one holding exactly what
  `adguard-setup.sh` seeds, where the last push left more. It says so, and
  pushes. A standby that lost only part of its mirrored content is still
  refused, so a deletion made here is still caught.
- The first push needs `make standby-sync FORCE=1` on the Pi in two cases.
  The rebuilt standby's blocklists differ from the old one's, because
  `filters.tsv` changed in between. Or the Pi holds nothing beyond the seeds
  and has moved a mirrored setting, such as the cache size, from a fresh
  install's value.
- The AdGuard account is in the gateway's `.env` as `STANDBY_ADGUARD_*`,
  which the gateway's backup carries. A rebuild makes a new certificate, so
  `tls/adguard.crt` goes to the Pi again first. Only `ALERT_URL` and
  `HEARTBEAT_URL` need writing down elsewhere. A rebuild without
  `HEARTBEAT_URL` leaves its check paging, until a new `HEALTHCHECKS_API_KEY`
  finds the check again by its name.

**Do not:**

- Add a backup here. It is a second backup system, schedule and drill for
  state the gateway holds or that expires within hours.
- Treat every standby that differs from the last push as rebuilt. The push
  would revert a deletion made here without a word.

### `make purge` and `make reinstall`, as the gateway's (2026-12-01)

`../tools/reinstall.sh` removes what the install made and installs it again.

**Why.** Everything the install made comes back from `.env` and the checkout.
That covers the stack's units and environment, the schedule, the networks, the
volumes and AdGuard's own settings, which the Pi's sync pushes again. So all of
it goes. What the checkout cannot make again, or makes again only at a cost,
stays. That is `.env`, the keys beside the stack's environment, the images and
the packages. It also keeps the certificate in `tls/`, which the Pi's sync
trusts, with its key, the firewall, which keeps SSH reachable, and keepalived,
which bids at its floor until its probes answer again. A run stopped part way is
recorded, and the next goes on from there.

**Do not** remove the images or the firewall. Pulling the images again is slow,
and SSH could go with the firewall. Nor keep the stack's units or the schedule:
a reinstall would install onto what it meant to replace.

### The setup goes on past what the outside does not give (2026-12-25)

`setup.sh` goes on past a blocklist AdGuard could not fetch, for which
`adguard-setup.sh` exits 3, and past a healthchecks.io that does not answer. It
takes every other step, exits 3 and ends with what tries each again. Any other
fault stops it, and it exits 1. `make smoke` fails until AdGuard holds each list
`filters.tsv` names.

**Why.** `failover` and `schedule` rest on the rewrite and the upstream, never
on a list. The run stopped at the `adguard` step for one list, so a timeout at
raw.githubusercontent.com left the LAN with no standby, no alert when the Pi
died and no heartbeat. A resolver that blocks a little less is worth far more
than none.

**Do not** let it go on past a 1 from `adguard-setup.sh`. The wizard may be
open, or the rewrite wrong, and keepalived would bid for `DNS_VIP` with that.

## AdGuard

### The healthcheck fetches `/login.html` (2026-09-26)

**Why.** Once `adguard-setup.sh` has made the account, `/control/status` answers
an unauthenticated request with 401. A healthcheck on it passes only before
setup. The login page needs no login and answers 200 both before setup (through
the redirect to the wizard) and after. The gateway's healthcheck fetches the
same page.

**Do not** return to `/control/status`, or another authenticated path,
"because it proves more". The container is unhealthy from the first setup
on, and every smoke test fails.

### The work volume is 0700 and mounted `nocopy` (2026-10-16)

`host-prep.sh` makes `sb_adguard_work` 0700, and `compose.yaml` mounts it
`nocopy`, as on the gateway.

**Why.** AdGuard checks its work directory at every start and warns unless it is
0700 (`internal/permcheck/security_unix.go`). It tightens the mode only while
migrating a configuration file whose mode is not 0600 (`migrate_unix.go`), and
it writes its own at 0600, so it warned at every start. The engine copies the
image's 0755 directory over an empty volume at its first mount unless `nocopy`
is set. AdGuard runs as root, so the root-owned directory stays writable
(docs/records.md).

**Do not** drop `nocopy`, which brings the warning back on every fresh
volume, or the `chmod`, which brings it back on every volume. `make validate`
fails either. Recreate a volume through `host-prep.sh`, never a bare
`podman volume create`.

### Lean blocklists owned here, with a budget of 380,000 rules (2026-10-16)

HaGeZi Pro mini, TIF mini and the DoH/VPN/Tor/Proxy Bypass list, with AdGuard's
default `filter_1` disabled: 318,975 rules in the builds of 2026-10-16.
`smoke.sh` fails above 380,000 rules (allowlists included), and `validate.sh`
above five lists.

**Why.**

- AdGuard builds a new filter engine beside the old one at every list
  refresh and every filtering write, and frees the old one only after the
  swap (`internal/filtering/filtering.go`).
- AdGuardHome PR #8498 measured a 2.10 M-rule list at 273 MiB of steady heap
  and 854 MiB at a rebuild. Issue #8491 records such an update OOM-killing
  AdGuard on a 1 GB router. The Pi's full TIF, 2.29 M rules, needs "at least
  2 GB RAM" by HaGeZi's own README.
- The Zero's budget, inferred: 420 to 450 MiB after the firmware's share,
  less the OS, Unbound, keepalived, a conmon of a few MiB per container and a
  50 MiB `MemAvailable` floor. That leaves AdGuard 160 to 250 MiB at its
  peak. Podman holds no daemon, so it leaves more than Docker did.
- Scaled from PR #8498's multipliers by rule count, the 2026-10-16 set comes
  to about 80 MiB steady, 133 MiB at a rebuild with `GOGC=20` and 178 MiB at
  a concurrent one. 380,000 rules give 158 and 212 MiB: inside AdGuard's
  share and the 300 MB limit, and 17 per cent above the highest build seen.
- The lists move daily, and not only upwards: from 271,419 to 323,684 rules
  between 2026-09-25 and 2026-10-16. The first budget, 320,000, would have
  paged on list growth alone.
- No smaller set fits better. TIF has no tier below mini, Pro mini with TIF
  mini is HaGeZi's own low-memory recipe, and the bypass list is 16,300
  rules.

These are estimates, not measurements on a Zero (§7, item 4).

**Do not:**

- Mirror the Pi's lists. That sends millions of rules to a 512 MB board, and
  the first rebuild kills the resolver while it serves the LAN. It does so
  whether through `FEATURES_FILTERS_BLACKLIST` on the gateway or through
  adguardhome-sync's README variable names
  (`…_FEATURES_FILTERS_FEATURES_…`), which the program never reads and whose
  `REPLICA1_FEATURES_` prefix switches every replica feature on.
- Raise the budget again. That spends the low end of AdGuard's share on an
  ordinary rebuild. Lowering it toward the lists' own size pages on their
  ordinary swings.
- Enable `filter_1` again. It spends the headroom a concurrent rebuild needs.

### `GOGC=20`, a hard memory limit and keepalived kept from the OOM killer (2026-09-26)

`sb-adguardhome` has `GOGC=20` and `mem_limit` = `memswap_limit` = 300m.
`host-prep.sh` turns the memory cgroup on in `cmdline.txt`, and keepalived
has `OOMScoreAdjust=-900`.

**Why.**

- PR #8498 measured the rebuild peak at `GOGC=20` at about 0.68 of the
  default's, for some CPU during the rebuild.
- The limit turns a runaway into an OOM kill of `sb-adguardhome`, which
  systemd restarts, rather than the kernel choosing keepalived or sshd. The
  unit runs on through an OOM kill, since Quadlet delegates its cgroup
  (`OOMPolicy=continue`).
- Swap equal to memory means none. An AdGuard pushed into zram slows until
  its probe times out, which costs the node its priority later and less
  clearly than a restart.
- Raspberry Pi OS is reported to boot with the memory controller off, and the
  limits are then not enforced. `smoke.sh` fails until it is active.

**Do not:**

- Remove `GOGC`. The peak returns to about one and a half times this one.
- Raise or drop `memswap_limit`. AdGuard would swap into zram.
- Drop the `cmdline.txt` edit, or never reboot after it. `compose.yaml`
  would then state a limit nothing enforces.
- Raise `mem_limit` to fit more lists. It spends memory the rest of the host
  needs.

### AdGuard answers `dns_clients`: the LAN, and the gateway's routed segments (2026-10-07)

AdGuard answers `LAN_SUBNET`, with the gateway's IoT network when
`IOT_SUBNET` names one and its work network when `WORK_SUBNET` does (the
gateway's docs/09-iot.md and docs/10-work-devices.md). The work network
joined the set on 2026-12-09.

**Why.** The router routes each segment's queries to `DNS_VIP` with their
sources intact. While this host holds the address they arrive from outside
`LAN_SUBNET`, so a grant naming the LAN alone cut every appliance's DNS
during a takeover, and would cut every work device's.

- `scripts/dns-clients.sh` derives `DNS_CLIENTS` from the three, for
  `firewall-setup.sh` and `validate.sh`. It is kept out of `lib.sh`, which is
  the gateway's byte for byte.
- `make validate` refuses a range that is not private or is longer than /30.
  It also refuses one that overlaps `LAN_SUBNET`, `ADMIN_SUBNET`, the other
  segment or `sb_dns`. It holds every DNS grant to exactly the LAN and the
  segments.
- The router's rules keep each segment from `STANDBY_LAN_IP`, so it reaches
  this AdGuard at `DNS_VIP` alone.
- adguardhome-sync brings the gateway's rules and clients for the work
  network, so its lookups stay out of this host's query log too and SVLive's
  names stay refused.

**Do not** leave `IOT_SUBNET` or `WORK_SUBNET` empty here while the gateway
sets it: that network would have no DNS in a takeover. Neither host reads the
other's `.env`, so `make smoke` goes by the gateway's rules that the sync
brings, and fails while one names an address the firewall here does not
answer. The work network's always do. The IoT network's do once the gateway
names its vacuum or television, and until then nothing tells. Nor admit a
segment anywhere but the DNS grant, `admin_nets` above all, which would hand
an appliance or a work device SSH here.

### AdGuard's API from `PI_LAN_IP` alone, over HTTPS (2026-10-03)

The gateway's sync pushes to `https://STANDBY_LAN_IP:3443` with Basic
authentication, trusting this host's certificate and nothing else. Port
3000, the same API in plain HTTP, is published on `STANDBY_LAN_IP` for this
host alone, and nothing in `forward` admits it. People reach the UI with
`ssh -L` from `ADMIN_SUBNET`. This is the one exception to the gateway never
publishing an admin port.

**Why.**

- The gateway forwards 3443 only from its `gw-dns` bridge. So `PI_LAN_IP`
  here is the gateway host or a container on `gw_dns`: the sync,
  `gw-adguardhome` and `gw-unbound`. Never a VPN peer, Traefik or
  Authentik.
- AdGuard counts failed logins per source address before checking credentials,
  and blocks the address for 15 minutes after five (`internal/home/authhttp.go`
  and `config.go`). Every peer is masqueraded to `PI_LAN_IP`, so any one of them
  guessing would lock the sync out.
- No credential crosses the LAN in clear. The password is this host's own,
  never the gateway's.

What is left is recorded, not closed: a compromised `gw-unbound`, which
parses answers from arbitrary authoritative servers, or `gw-adguardhome`
could lock the sync out the same way. While this host is being rebuilt, it
could also reach the wizard before `adguard-setup.sh` does.

**Do not:**

- Open 3443 or 3000 to `ADMIN_SUBNET` or the LAN "to use the UI". It publishes
  the login and its lockout to every device there, and invites edits the next
  sync erases (invariant 8).
- Admit 3000 from `PI_LAN_IP` again. A sync pointed at plain HTTP would send
  the password in clear. The gateway refuses an `http://` sync URL and drops
  what it would forward to 3000, but this rule is the one that still holds
  when both are wrong.
- Relax the gateway's `iifname != "gw-dns"` drop, which does the same from
  the other side.

### A self-signed certificate made here, pinned on the gateway (2026-10-03)

HTTPS on 3443, with an ECDSA P-256 key and a two-year certificate whose only
subject alternative name is `IP:STANDBY_LAN_IP`, `CA:FALSE` and `serverAuth`. No
forced redirect and no `server_name`, and no DNS-over-TLS, QUIC or DNSCrypt. The
key exists only in AdGuard's configuration, in `sb_adguard_conf` at 0600. Only
the certificate is written out, to `tls/adguard.crt`, for the Pi to pin. A purge
removes that volume, so it first copies the key to `tls/adguard.key`, at 0600
and the checkout owner's, as `.env` is. The next `adguard` step hands the new
AdGuard the same pair and removes the copy, and the Pi's sync goes on.

**Why.**

- AdGuard takes the pair through `/control/tls/configure`, keeps a
  self-signed certificate with a warning, and refuses `port_https` equal to
  its web port, so HTTPS has a port of its own (`internal/home/web.go`).
- A 200 from that call is not acceptance: it answers 200 and keeps the old
  configuration when the pair does not load. So `adguard-setup.sh` checks
  `valid_cert`, `valid_key` and `valid_pair`, then makes a handshake that
  trusts the served certificate alone.
- Turning HTTPS on, or moving its port, is sent twice, disabled first. A single
  call bound the old port, 443, on 2 of 26 fresh installs while reporting 3443,
  since AdGuard writes the new port only after its restart has begun (`web.go`
  and `config.go`). The staged pair bound 3443 on 26 of 26.
- A run makes a new pair when there is none, here or in `tls/`, or the
  certificate names anything else. It also makes one in the certificate's last
  30 days, and with `RENEW=1`. Otherwise it puts drifted settings back with the
  same certificate.
- Pinned, it is accepted by Python 3.11, by Python 3.13 with
  `VERIFY_X509_STRICT` and by Go 1.27. Another certificate for the same address
  is refused by all three.
- `force_https` stays off. AdGuard's authentication wraps the redirect, so a
  request with Basic authentication over HTTP is checked, and a failure
  counted, before it is redirected, after the password has crossed.
- `serve_plain_dns` is always `true`: port 53 is what this host is for.
- With HTTPS on, AdGuard answers a DDR query with DNS-over-HTTPS on 3443, and
  `handle_ddr` is not in its API. A client that tries it during a takeover
  meets this host's `forward` drop, and the certificate never names
  `DNS_VIP`. How each client then falls back to port 53 is not observed.

**Do not:**

- Copy the gateway's wildcard certificate and key here. That puts the Pi's
  key for every `*.${DOMAIN}` name on a lesser box.
- Use a public CA's certificate, or a CA pinned on the Pi. Either admits
  anything that CA signs for this address.
- Switch `force_https` on "to be safe". The password crosses in clear, then
  is redirected.
- Renew without copying `tls/adguard.crt` to the Pi. Every sync stops until
  it is copied, which is loud by design and never falls back to HTTP.
- Use an Ed25519 key. AdGuard refuses it.

## Unbound

### The gateway's file, included, then resized (2026-09-26)

`gateway.conf` is the gateway's `unbound.conf` byte for byte, and the gateway's
`validate.sh` compares the two. `unbound.conf` includes it, then sets
`num-threads 1`, the four slab counts to 1, `msg-cache-size 8m`,
`rrset-cache-size 16m` and `so-rcvbuf 0`.

**Why.** The gateway's two threads, four slabs and 32m and 64m caches are
sized for a Pi 4. `include:` reads the file as if its text stood in place,
and each option overridden takes a single value that the parser overwrites at
every assignment (`util/configparser.y`), so the later one wins.
`unbound-checkconf -o` shows the overrides in effect, with every other value
the gateway's (docs/records.md). 1.26.2 is the floor while `gateway.conf`
sets `unwanted-reply-threshold`: a non-zero threshold opens the
cache-poisoning side channel 1.26.2 fixes (CVE-2026-109125).

**Do not:**

- Edit `gateway.conf` here. It fails the gateway's parity check, which
  exists to catch a standby that validates or answers differently.
- Add a list option to the override block (`access-control`,
  `private-address`, `local-data`). It appends to the gateway's rather than
  replacing it.
- Copy the file to resize it inline, which forks it.

### Unbound by address, `172.28.1.53`, in the gateway's subnet (2026-09-26)

`sb_dns` is 172.28.1.0/24 (the gateway's `gw_dns` subnet), and `sb-unbound` has
the gateway's fixed address.

**Why.** AdGuard resolves an upstream hostname through its bootstrap
servers, never through a network's name service, which none has. The sync
pushes the Pi's upstream here whole. So `172.28.1.53:53` has to be Unbound
on both hosts. keepalived's `unbound` probe asks that address directly.

**Do not** use an upstream of `unbound:53`, or another subnet. The mirrored
upstream would point at nothing, or at a public resolver through the
bootstrap. `validate.sh` checks the address and that `host-prep.sh`'s subnet
contains it.

### An `up` restarts Unbound after its files change (2026-12-23)

`stack.sh up` restarts each running unit that binds, read-only, a file under
this directory's `config/static` newer than the container's start
(`STACK_STATIC`, which `scripts/lib.sh` sets for this host alone, and
`stack_stale`, tools/podman.sh). That unit is `sb-unbound`, which reads
`gateway.conf` and `unbound.conf`. So `make up`, `make update` and the `stack`
step each restart it once a pull has changed either file. AdGuard stays up:
its unit wants Unbound's, and a restart does not pass along a want.

**Why.** Unbound reads both files as it starts, and neither shows in its unit,
so no change to one restarted it. After a pull that changed the gateway's
file, this host answered with the old settings until a reboot or a
`make restart`, while the parity check, which compares the files, passed. That
is the divergence the check exists to catch. `git pull` writes a file only
when its content changes, so the file's time is that of its last change, and
an `up` that changes nothing restarts nothing. An `up` already restarted a
unit whose own file changed, even while this host holds `DNS_VIP`, so this
adds no new kind of interruption.

**Do not:**

- Restart Unbound at every `up`. Each restart empties its cache and leaves
  AdGuard without an upstream for a moment, which the LAN notices while this
  host holds `DNS_VIP`.
- Set `STACK_STATIC` for the gateway as well. Its `stack` step restarts each
  reader of a file whose content changed (its docs/decisions.md, `make reload`
  is `setup.sh --reload`), and a rule by time on top would restart Traefik
  and the rest after a file was rewritten unchanged.

## The containers and the host

### Both services drop `NET_RAW` (2026-11-16)

`validate.sh` fails either service that keeps `NET_RAW` or lacks
`no-new-privileges`. It also fails one that is privileged or adds a capability
that reaches the network or the host.

**Why.** `NET_RAW` crafts packets on every network a container shares, and
AdGuard publishes on the LAN. Neither service opens a raw socket: AdGuard
serves no DHCP here and no health check pings. Both passed their health
checks without it (docs/records.md).

**Do not** add it back to quiet an error. Nothing here needs it, and DHCP is
never this host's.

### A PID limit of 2048 for both services (2026-11-16)

As every service on the Pi. `validate.sh` fails either without one from 1 to
2048, and `standby-health.timer` names either past `HEALTH_PIDS_PCT`, 75 per
cent, of its limit.

**Why.** Podman's default of 2048 is a setting a host may change
(`pids_limit`, containers.conf(5)). Without the stacks' own, a fork bomb or a
thread leak in either could take every process the Zero can start, sshd's
and keepalived's included. AdGuard runs 8 tasks at rest and Unbound 2.

**Do not** remove a limit, which hands one container the Zero's whole process
table, or lower one under its peak, which fails its forks.

### Podman from Debian's packages, installed by the packages step (2026-11-27)

Podman, netavark and conmon are Debian's, at the floors
`../tools/host-packages.txt` names, installed by `../tools/host-packages.sh`.
netavark uses its nftables driver.

**Why.** They move with Debian's updates as the host's other packages do. No
daemon holds the containers, so an upgrade restarts no AdGuard. `standby.nft`
is written against netavark's one table, `inet netavark`, with this host's
`forward` chain at `filter - 10`, ahead of netavark's. The packages step
refuses a Docker engine beside it, and `host-prep.sh` a `podman` no package
owns.

**Do not:**

- Install a static binary. Nothing would update the engine.
- Switch netavark to its iptables driver. Its rules would move out of
  `inet netavark`, from under the forward chain.
- Run Docker beside Podman. Every container would be filtered twice, by rules
  nothing here reads.

### Podman's settings in a file of their own (2026-11-27)

`host-prep.sh` writes `/etc/containers/containers.conf.d/50-selfhost.conf` whole
at the gateway's values, and only when it differs.

**Why.** Podman reads every file in `containers.conf.d` in order, so the
estate's keys need no file of the operator's, and the operator's own settings
sit in files nothing here writes. The keys are the gateway's: the containers'
resolvers, `ping_group_range` and the unprivileged port floor inside each
container, the journal for logs with no event in it for each health check run
(the estate's docs/decisions.md) and netavark's nftables driver. Written only
when it differs, it restarts nothing on a run that changes nothing, which would
take this host's DNS down. A file of the operator's read after it could undo a
key, and nothing refuses one (the gateway's docs/gaps.md).

**Do not** write the estate's keys into a file the operator edits, which loses
one side's settings at the next run. Nor rewrite the file on every run, which
restarts AdGuard and the standby's DNS with it at every `up`.

### No `check-tags.sh` here (2026-09-26)

**Why.** The pins are the gateway's (invariant 7). The gateway's `check-tags.sh`
already reports registry drift for both images (arm64 included), and its
`validate.sh` compares both pins with this directory. Pins move here first, then
on the Pi, while the Pi holds `DNS_VIP`.

**Do not** add one. It invites moving the standby on its own. The gateway's
parity check then fails, and its sync fails on `Versions do not match` every
15 minutes until the Pi follows.

### `make smoke` holds what runs here to the checkout (2026-12-25)

`make smoke`, and so the daily run, compares what is installed with what `.env`
and the checkout give: the firewall, rule by rule (The firewall step asks only
where something differs), what keepalived runs (`failover-setup.sh --check`)
and each container's unit, environment and image (`tools/stack.sh . check`). A
difference fails, with its lines and the target that applies it.

**Why.** Nothing asks this host for anything until the Pi is gone. A `git pull`,
or a value changed in `.env`, reaches it only through the step that installs it,
and `make up` installs neither a rule nor a probe. With a work network named in
`.env` and `make firewall` not run, every check here passed, and the first
takeover would have left each work device without DNS. The gateway's parity
check compares the two checkouts, never what runs here.

**Do not** have the smoke test apply what differs. The daily run would then
restart AdGuard, or change who answers `DNS_VIP`, with nobody there.

## Failover

### Weights, never FAULT: `adguard` costs 90 here (2026-12-25)

Every probe has a weight. The `adguard` probe costs this node 90, where it
costs the Pi 120, and runs every 5 s, where the Pi's runs every 2. The template
has no `preempt_delay` or `nopreempt`.

**Why.** An unweighted script puts a node in FAULT, which releases `DNS_VIP`
even when the other node cannot take it, so a probe that misfires on both
would leave the LAN with no resolver. With weights a lone node always keeps
the address. 100 less 120 would only be clamped at keepalived's floor of 1.
At 10, a standby whose AdGuard has failed still sits below a Pi with any
single fault (30 at worst) without relying on the clamp. With no
`preempt_delay`, this node outbids a degraded Pi at once. The Pi's own
`preempt_delay 30` decides when it takes the address back.

The Pi's 2 s is how soon it yields once its AdGuard dies. This node's answer
only sets what it would bid, and it waits for months. Its probes are the largest
part of what it does then: every 2 s would be 43,200 runs of `sh` and `dig` a
day, some 13 minutes of processor time on an x86 host at 2.1 GHz, and every 5 s
is 17,280 and 5 minutes. While it serves, it gives `DNS_VIP` up 15 s after its
own AdGuard dies, not 6.

**Do not:**

- Copy the Pi's 120 "for symmetry". The order would depend on a clamp.
- Make a probe unweighted. That brings back an outage of the whole LAN's DNS
  that this host caused itself.
- Add `nopreempt` or a `preempt_delay` here. A degraded Pi would keep
  serving.

`validate.sh` fails the `adguard` weight, `nopreempt` and `preempt_delay`.
The gateway's parity check fails another `adguard` interval, and an `unbound` or
`clock` probe that differs from the Pi's.

### keepalived is started again when it ends (2026-12-25)

`60-standby.conf`, its drop-in, has `Restart=on-failure` and `RestartSec=10`,
which Debian's unit lacks.

**Why.** keepalived ends as a configuration error where its interface does not
exist (`vrrp_if.c` and `vrrp_daemon.c`). A boot whose USB adapter came up after
`network-online.target` had given up on it left the LAN without a standby until
somebody ran `make failover`. So did a crash.

**Do not:**

- Shorten `RestartSec`. systemd gives up after five starts in ten seconds, and
  the adapter may take longer.
- Set `dynamic_interfaces` in its place. It covers a late adapter and no crash.

### A static address under systemd-networkd that keeps `DNS_VIP` (2026-09-26)

`12-lan.network` sets `KeepConfiguration=static`. NetworkManager is told to
leave `LAN_IF` alone, and cloud-init's network configuration is off.

**Why.** `DNS_VIP` is an address keepalived adds, foreign to every network
manager. systemd-networkd 257 deletes foreign addresses whenever it configures a
link, unless `KeepConfiguration=` keeps them. Its `static` value keeps permanent
ones, which the VIP is (`src/network/networkd-address.c`,
`link_drop_unmanaged_addresses`). NetworkManager deletes external addresses on a
reapply and on `nmcli con up` and `con down`. cloud-init writes a NetworkManager
profile at every boot. keepalived re-adds a stripped VIP, but through a flap
with a DNS gap of about half a second. `firewall-setup.sh` makes all of it
inside its 120-second auto-revert.

**Do not** leave NetworkManager on `LAN_IF`, or drop `KeepConfiguration`.
Every package upgrade that restarts networkd, and every `nmcli` touch on the
interface, becomes a flap while this host serves. Two managers on one
interface also fight over the static address.

### `firewall-setup.sh` refuses a taken `STANDBY_LAN_IP` and a terminal the switch would freeze (2026-12-11)

Before it changes anything, it refuses a `STANDBY_LAN_IP` that another host
answers ARP for. It also refuses a run whose SSH login reached this host at
another address on `LAN_IF`, unless the run is inside tmux or screen.

**Why.** The gateway's firewall step reverted twice on the Pi for these
reasons, and refuses both now (the gateway's docs/decisions.md, `dmz-setup.sh`
refuses a taken `PI_LAN_IP` and a terminal the switch would freeze). The
switch here is the same: it leaves `LAN_IF` holding `STANDBY_LAN_IP` and
keepalived's `DNS_VIP` alone. A second holder of the address answers the fresh
login in this host's place. A terminal on any other address freezes with the
prompt in it, and the step reverts unanswered. Under a multiplexer the run
outlives that terminal, and the step says before `Proceed?` how to reach it
again. sudo drops `SSH_CONNECTION`, `TMUX` and `STY`, so the step reads them
from its own ancestry, as root may.

**Do not** probe without flushing the neighbour entry first, which counts a
host that has since left, or read `SSH_CONNECTION` from the step's own
environment, which finds nothing under sudo. A warning in place of either
refusal leaves a run nobody can answer.

### The firewall step asks only where something differs (2026-12-25)

Once a `keep` has installed `table inet standby`, `setup.sh`'s firewall step
asks `firewall-setup.sh --check` first, and ends there where it finds no
difference: in the files the step installs, what `nftables.service` does,
`LAN_IF`'s static address or any rule of the table as loaded. The rules are
held against the same file loaded in a network namespace of its own. `make
smoke` asks the same every day, and `make firewall` applies it regardless.

**Why.** Applying it asks for `y`, and then for `keep` within 120 seconds. A
`make setup` after a pull, or a `make reinstall YES=1` that had already removed
the stack, stopped there with nobody to answer. The files say too little on
their own: an accept put ahead of the rules leaves each file and both chains'
policies as they were, and lets everything in.

**Do not** have the step answer its own questions, which removes the way back
from a ruleset that locks the operator out, or compare `/etc/nftables.conf`
alone.

### Wi-Fi and Bluetooth off (2026-09-26)

`config.txt` gets `dtoverlay=disable-wifi` and `disable-bt`, under an
explicit `[all]`.

**Why.** The Imager configures Wi-Fi readily. A second interface in
`LAN_SUBNET` answers ARP for this host's addresses, `DNS_VIP` included,
where every firewall grant, scoped `iifname LAN_IF`, admits nothing. Clients
whose ARP resolves there lose DNS during a takeover. `smoke.sh` fails unless
`LAN_IF` is the only interface in `LAN_SUBNET` and `wlan0` is absent or down.

**Do not** turn Wi-Fi on "as a spare link". It brings back a takeover that
serves only some clients, and a second path into the host the firewall does
not describe.

### `/etc/resolv.conf` never names the Pi (2026-09-26)

It names `STANDBY_LAN_IP`, then `1.1.1.1` with `timeout:1 attempts:1`.
NetworkManager has `dns=none`.

**Why.** The standby must not depend on what it stands in for: a Pi that is
down, or answering badly, must not take this host's own lookups with it. The
public line is needed: before the stack exists the host cannot pull its
images, and after a long power cut a stale clock fails Unbound's DNSSEC until
NTP catches up. The short timeout keeps it out of normal use. `smoke.sh`
fails on `PI_LAN_IP` or `DNS_VIP` in the file, or any first server but
`STANDBY_LAN_IP`.

**Do not** point it at `DNS_VIP` "like every other LAN host". That hands this
host the Pi's faults whenever the Pi holds the address. Nor drop the public
line, which leaves nothing that resolves between power-on and the first NTP
sync.

### NTP by address (2026-09-26)

timesyncd's `FallbackNTP=` is
`162.159.200.1 162.159.200.123 216.239.35.0 216.239.35.4`, time.cloudflare.com
and time.google.com as resolved on 2026-09-26.

**Why.** The Zero has no real-time clock, and trixie no longer ships
fake-hwclock. After a long power-off the clock is behind, Unbound's DNSSEC
fails and names stop resolving, and NTP by name would wait on the DNS it is
needed to repair. The clock is also keepalived's third probe. Addresses let
it recover with no DNS at all.

**Do not** return to server names. That loop would come back after every
long outage, the case the standby exists for. The addresses can move: check
them when the clock probe fails after a cold start.

### SSH from `ADMIN_SUBNET`, or jumped through the Pi (2026-09-26)

sshd is the one host service offered. It admits `ADMIN_SUBNET`, and
`PI_LAN_IP` at `STANDBY_LAN_IP` alone.

**Why.** `PI_LAN_IP` as a source is shared: the Pi itself, every WireGuard
peer and every container on the Pi's non-internal bridges are masqueraded to
it. The gateway's `forward` chain drops whatever it would forward to port 22
at `STANDBY_LAN_IP` or `DNS_VIP`. So a connection from `PI_LAN_IP` here
starts on the Pi host itself: `ssh -J` through the Pi's sshd, which has
already authenticated the user. That jump names `STANDBY_LAN_IP`, and so does
this host's grant, so SSH from `PI_LAN_IP` to `DNS_VIP` is refused here too.
`validate.sh` fails an input accept that admits `PI_LAN_IP` to port 22 at any
other destination, reading the port as nft does.

**Do not:**

- Widen SSH to `LAN_SUBNET`, which admits every consumer device.
- Remove the gateway's drop at `STANDBY_LAN_IP`. The `PI_LAN_IP` grant would
  silently mean every VPN peer and every Pi container.
- Drop the grant's destination. That does the same at `DNS_VIP` during every
  takeover.

## Alerts

### `standby-watch.timer`, not keepalived's notify scripts (2026-09-26)

`standby-watch.sh` runs as root every five minutes and fails while this host
holds `DNS_VIP`, could not take it or cannot watch it. `alert.sh` holds the
first failure and reports the second in a row, so a takeover is reported 5 to 10
minutes after it starts, then hourly while it lasts.

**Why.**

- keepalived 2.3.3 forks a notify script, never waits for it, gives it no
  timeout and has the kernel signal it when keepalived exits (`lib/notify.c`).
  It runs as `keepalived_script`, which cannot read the mode 600 `.env` holding
  `ALERT_URL`. A notification from inside keepalived is lost exactly when
  keepalived stops.
- Holding `DNS_VIP`, the watch says why. With the Pi's AdGuard silent, the Pi
  is down, unhealthy or handed over. It names "split-brain CONFIRMED" only
  when `arping -D` sees another host answer for `DNS_VIP`. It names the Pi's
  Unbound failing when `alive.gw-health` through the Pi's AdGuard does not
  answer, which is a correct takeover. Otherwise it names "split-brain not
  confirmed".
- A Pi `make restart` or `make update` hands `DNS_VIP` here for a minute or
  two, is seen by at most one run, and pages nobody.

**Do not:**

- Move the alert into `notify_master`. It pages on every Pi maintenance, loses
  the alert whenever keepalived stops and cannot read `ALERT_URL`.
- Alert on the first failure, which pages on every Pi restart. A longer timer
  lengthens a real outage's silence.
- Call every hold while the Pi answers a split-brain. That sends the operator
  after one that does not exist whenever the Pi yields for its Unbound.

### Split-brain is confirmed by iputils' `arping` alone (2026-11-30)

The packages step installs it. Only a second ARP reply for `DNS_VIP` proves
two holders. Without it, the watch says split-brain is not confirmed.
`make failover-status` on the Pi or `ip addr` on both then tells them apart.

**Do not** read another `arping`'s output as iputils'. It misreads the
replies.

### An off-site heartbeat, `HEARTBEAT_URL` (2026-12-25)

A healthchecks.io check of this host's own, pinged every five minutes by
`standby-heartbeat.timer`, with a grace of ten. The gateway's off-box
heartbeat decision, made for both hosts.

**Why.** The watch and `alert.sh` need this host up and online to say
anything, so this host off, a power cut and a WAN outage were silence. A
check outside the house turns that silence into a page.

- `heartbeat.sh` pings only while this host could take DNS over: AdGuard answers
  keepalived's rewrite probe, Unbound answers `alive.gw-health` behind it, NTP
  has set the clock since the boot and keepalived is active. Otherwise the
  reasons go to `/fail`, after one run held at `/log`, so a sync that rebuilds
  the filters pages nobody.
- The unit fails only when the check could not be told, and `alert.sh`
  reports the second miss.
- It runs at a minute past every fifth, clear of the watch and of the
  gateway's sync at :07, :22, :37 and :52.
- Setup's `heartbeat` step makes the check from `HEALTHCHECKS_API_KEY`, named
  `standby heartbeat`, or finds it by that name, and stores its URL. The
  gateway's decision, The heartbeat's check is made from a key used once,
  covers both hosts.

**Do not:**

- Ping the gateway's check from here. It would stay up while either host
  lives, and hide the other's silence.
- Ping success without waiting for the probes, which says only that the Zero
  has power. Failing the unit on a failed probe too pages twice.
- Use a check in the house, which goes down with what it watches. Behind the
  gateway's Traefik it never hears from here (invariant 4). `validate.sh`
  fails a host under `DOMAIN` or on `LAN_SUBNET`.
