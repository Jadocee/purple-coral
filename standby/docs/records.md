# Records: what was run, and what it showed

The latest run of each part of the standby that no automated check repeats:
when it ran, what ran, what it showed and what it did not run. A new run
replaces its part's entry. Earlier runs are in this page's history, up to
commit 6e0eafe. `make validate` and `../tests/validate.sh` repeat the rest on
every change. The failover's acceptance drills are the gateway's
docs/07-standby.md, §11, and none has run on hardware yet.

### The install under Podman, in a test host (2026-11-28)

The whole install ran in a Debian 13 test host given the standby's address,
with no gateway on its LAN: packages, preflight, validate, host, firewall,
stack, adguard, failover and schedule, then `make smoke`, with 37 checks
passing.

- AdGuard came up healthy on its own address and on `DNS_VIP`.
- The `adguard` step closed the wizard and matched the gateway's settings.
- keepalived, hearing no gateway, took `DNS_VIP`, and a LAN client then
  resolved through it.
- Podman refused to bind an address the host lacks without
  `ip_nonlocal_bind`, and bound it with. `podman network reload --all`
  wrote netavark's table again after a flush.

Not run: on the Zero, arm64 or Raspberry Pi OS. What §7, item 7, lists.

### AdGuard Home at its pin, v1.0.3 (2026-12-22)

In a box set up from nothing under Podman 5.4.2, its host step making both of
AdGuard's volumes root's (AdGuard's work volume, below), `adguard-setup.sh`
closed the wizard with the account and set the upstream, rate limit, cache,
rewrite, query log and statistics as on the gateway. It made the certificate,
and AdGuard v1.0.3 served it on 3443. Only the three blocklists failed, for want
of the internet. A second run logged in and changed nothing, the two DNSCrypt
settings v1.0.3 no longer takes through its API among what it sent back.
`make smoke` then passed every AdGuard check but the blocklists', with Unbound
answering behind it. Each line `adguard-setup.sh` cites holds at v1.0.3, and
the schema stays 35. The gateway's docs/records.md holds the release's reading.

On 2026-12-07, at v1.0.2, the same run gave the same results, and `make smoke`
failed on what a box lacks: the internet, NTP, the memory controller and
keepalived, whose step was not run.

At v1.0.1 (2026-12-02), the standby moved first. The gateway's sync failed on
the version difference alone until the Pi moved, then matched. A standby rebuilt
at v1.0.1 matched without `FORCE`.

Not run: on the Zero, or on arm64. A sync between two v1.0.3s.

### AdGuard's rate limit (2026-12-25)

`adguard-setup.sh` from the wizard on AdGuard v1.0.3 under Podman 4.9.3 seeded
`ratelimit` 1000 and `ratelimit_subnet_len_ipv4` 32. Only its three blocklists
failed, for want of the internet. `make smoke`'s AdGuard checks, run over that
AdGuard's answers, passed at 1000 and failed at 20. The gateway's
docs/records.md holds what each limit answered. Not run: on the Zero.

### openssl 3.5.10 (2026-12-04)

In the gateway's box, on Debian 13's openssl 3.5.9-1~deb13u1 and then
3.5.10-1~deb13u1, the standby's own uses gave the same results.
`adguard-setup.sh` made its certificate with the standby's address as its one
name, then read it back and checked its expiry as it does. `setup.sh` made its
password. The gateway's docs/records.md, under Debian's floors, holds the run.

Not run: on the Zero, or on arm64.

### The heartbeat step (2026-12-07)

`./scripts/setup.sh --only heartbeat` ran `../tools/healthchecks.py` against a
local healthchecks v5.0.3. It made `standby heartbeat` beside the gateway's
check and found it again by its name, storing the same URL. It warned and
finished when healthchecks did not answer, and failed with its resume line on
a read-only key. `make validate` failed a read-only key and one of the wrong
shape. The gateway's docs/records.md, The heartbeat's check made from a key,
holds the run.

Not run: on the Zero, or against healthchecks.io itself.

### keepalived's probes, its restart and a reload it refuses (2026-12-25)

In a box of the sandbox's image (`../docs/sandbox.md`), on Debian 13 with
keepalived 2.3.3 and AdGuard v1.0.3, on an x86 host at 2.1 GHz, with no internet
and no NTP. `../tests/pi.sh` repeats the failover step over a refused reload,
the watch's report of one and the start once a missing `LAN_IF` is there. It
does not repeat these:

- The clock probe, run as `keepalived_script`, failed with no file of
  timesyncd's and a kernel that said the clock was not synchronised. It passed
  with either. A run took 1.2 ms of processor time with the file, and 7.6 ms
  where it asked `timedatectl`. A run of the AdGuard probe took 17 to 19 ms.
- The heartbeat, run by its unit under `../tools/unit-sandbox.conf` against a
  stand-in for healthchecks.io, sent the clock to `/log` and then to `/fail`.
  With timesyncd's file there it sent the success ping.
- `make smoke` failed over a refused reload with the line keepalived wrote, and
  passed that check once keepalived had been restarted.
- Without `Restart=`, keepalived was still down 44 s after the `LAN_IF` it had
  started without was there. With it, it was up after 6 s, came back after a
  SIGSEGV and stayed down after a `systemctl stop`.
- With no way out, AdGuard answered the first change to its DNS settings after
  the wizard 19.7 s later, once its look-up of its own default list had ended.

Not run: on the Zero, or with timesyncd itself.

### Unbound's sizing (2026-10-22)

At 1.26.2, beside 1.26.1, the image's own `unbound-checkconf` passed, and `-o`
gave the same effective values at both: this host's overrides and the gateway's
for everything else. The daemon answered the `alive.gw-health` record and
refused `version.bind`.

Not run: recursion, for want of upstream DNS on the test host. On the Zero.

### The stack's wait and its limits (2026-12-25)

On 2026-12-25, `tools/stack.sh up` ran in boxes of
`localhost/estate-sandbox:trixie`, on systemd 257.13, Podman 5.4.2 and crun
1.21 with no network. `tests/stack.sh` repeats what it says of a unit that
fails, and not these, which ran before `up` exited 3 rather than 1 where a
service is not up:

- Before its starts were queued, with a unit whose start never turned healthy,
  restarted always, and two units ordered after it: `systemctl start` of their
  target was still waiting at 90 seconds, its job queued, while systemd
  restarted the first unit 20 times.
- Three services, each waiting for the one before it to be healthy, the last
  alone given to `up`: it returned 0 at 0:17, with `all 3 up and healthy`.
- A setting of the first one changed while all three were healthy: `up`
  restarted that one alone, and returned 0 only once it was healthy again.
- Eight of the estate's images at their pins, each with a fault. Postgres had
  another cluster's files, Jellystat and Authentik no database, Sonarr a data
  folder it could not make, Traefik and ntfy a setting they refuse, gluetun no
  route out and Homepage a script that throws in place of its own. `up` failed
  for each between 0:06 and 1:12, with the reason in the lines it printed. None
  of the passwords and keys in their `.env` was in any of them.
- The standby's own install, in a sandbox box made fresh with `--images`
  (`../docs/sandbox.md`). Its preflight, validate, host and firewall steps
  passed. At 10:15 the stack step named `sb-unbound`, which cannot pass its
  health check with no internet, with `error sending query: Could not send or
  receive, because of network error` from its last check. Setup stopped there,
  naming `--from stack` to resume. The packages check then failed `sudo` under
  its floor, as the run left out the packages step.

In a QEMU guest on Debian's own kernel, 6.12.122, with AppArmor and Debian's
profile for crun loaded, a stand-in for a database signalled its own process
every 2 seconds and never turned healthy. `up` was given the one service that
waits for it.

- With that service alone waited for, `up` ended at 10:02, naming it as queued,
  with nothing on the database.
- With those it depends on waited for too, `up` ended at 5:08, at the
  database's second restart. It printed the end of the database's log, how its
  starts had ended, its last health check's answer and `The kernel's log holds
  135 AppArmor denials for it: sh was refused signal usr1 (send) with peer
  containers-default-0.62.2//&crun.`

Not run: the media VM's stack, or any on a host. No real unit ran out gluetun's
300-second start budget twice.

### Unbound's restart after a pull (2026-12-23)

In a sandbox box made fresh with `--images` (`../docs/sandbox.md`), on Debian
13.8 with Podman 5.4.2 and cgroup v2, with no internet, after the stack step
had installed both units.

- Before `STACK_STATIC`, a line appended to `gateway.conf` after `sb-unbound`
  started left `stack_stale` naming nothing, so no `up` would have restarted
  it.
- With it, `make up` started both containers. The same line made
  `stack_stale` name `sb-unbound` alone, and the next `make up` printed
  "Restarting what changed: sb-unbound". Unbound's start moved from 11:31:48
  to 11:41:55, and AdGuard's stayed at 11:31:49.
- After that restart, `stack_stale` named nothing and `stack_install` changed
  no unit, so a further `up` restarts nothing.

Not run: on the Zero. Unbound cannot recurse in the box, so its health check
never passed, and each `make up` stopped waiting for it after 10 minutes, as
the stack step does there.

### The two services' hardening (2026-11-16)

Under Docker 29.9.2, with the gateway's services, which are these images at
these pins: AdGuard Home and Unbound passed their health checks with
`NET_RAW` dropped, as with it. AdGuard ran 8 tasks at rest and Unbound 2, on
the gateway's `unbound.conf`. `tests/validate.sh standby` failed with
Unbound's `cap_drop` or its PID limit taken out, on that check alone.

Not run: under Podman. On the Zero.

### AdGuard's work volume (2026-12-22)

In a box set up from nothing under Podman 5.4.2, AdGuard v1.0.2 and v1.0.3
alike stopped at their first start: `creating dns data dir`, permission denied.
The work volume, made empty by the host step, was 65534's at 0755. Podman
gives an empty volume, at each start until it holds a file, the owner and mode
of the image's directory where it is mounted (`fixVolumePermissionsUnlocked`
in libpod at v5.4.2), and `nocopy` does not stop it. AdGuard runs as root with
no capability to override permissions, so it could not write there.

The host step now makes both volumes with `o=uid=0,gid=0` (`stack_volume` in
`tools/podman.sh`), which Podman leaves as they are. Made so, the work volume
stayed root's at 0700 and the configuration volume root's at 0755 through the
first start, the wizard and a restart, and AdGuard wrote its data. Under
Podman 4.9.3, `stack_volume` made again an empty volume made without an owner,
kept one that held a file as it was and refused one in use, saying what to stop.
The gateway's host step does the same for its two.

On 2026-10-17, from this `compose.yaml`, under Docker 29.8.2 with a test
override, on a fresh volume given the `chmod 0700` that `host-prep.sh` applies:
the directory stayed 0700 and root's through the first start, the wizard and a
restart, and AdGuard logged no permissions warning. Without `nocopy`, the first
start left it 0755 and owned by 65534, the image's, and AdGuard warned at every
start. A volume left 0755 by the old mount, given the `chmod`, stayed 0700 and
65534's, which AdGuard, running as root, still writes, with no warning.

Not run: on the Zero, or on arm64.

### sudo-rs in sudo's place (2026-11-23)

In a Debian 13 container with Raspberry Pi OS's four sudoers drop-ins, and a
first account granted sudo with no password, as `010_pi-nopasswd` grants it.
The host step set aside `010_global-tty`, whose one setting sudo-rs 0.2.5
does not know, so sudo asks in each terminal. The original sudo stays
installed, without its setuid bit, since `rpi-eeprom` depends on it.

The gateway's Pi has since run it on Raspberry Pi OS and arm64, through a whole
install (the gateway's docs/records.md, sudo-rs in sudo's place). Not run: on
the Zero.

### The firewall step's refusals (2026-12-11)

`firewall-setup.sh`'s two refusals, the gateway's ported, ran in Debian 13
containers on one Podman network with tmux, screen and sudo 1.9.16p2, root
given `CAP_SYS_PTRACE` as root on a host has it:

- With another container at `STANDBY_LAN_IP`, the step named its MAC and
  changed nothing. It passed a free address, this host's own and one whose
  holder had left with its neighbour entry still `REACHABLE`.
- Through sudo from a login to another address on `eth0`, it refused. Inside
  tmux and inside screen it passed, saying how to log in to
  `STANDBY_LAN_IP` and attach.
- It passed a login to `STANDBY_LAN_IP`, to `DNS_VIP`, to an address off
  `LAN_IF` and from the console. With `DNS_VIP` empty, it refused a login to
  the address that had been `DNS_VIP`.

Not run: on the Zero, and the switch itself after either check.

### A clean install (2026-12-01)

In the personal VM's test host, with an `sb-` container, a schedule unit and the
`sb_` volumes and network planted: `make purge` removed them and kept `tls/`.
`make reinstall RESTORE=1` was refused, the standby keeping no backup.

Not run: on the Zero. The rest of `setup.sh` after a purge, which the next
entry gives as far as the sandbox ran it.

### Setup from nothing, and after a purge (2026-12-24)

On 2026-12-24, `fresh` ran preflight and validate from nothing, each as
`estate` under the `PATH` OpenSSH's server gives an account but root on
Debian, without `/usr/sbin`, once `scripts/lib.sh` added `/usr/sbin` to it.
Both passed, preflight with no note of a missing tool. The runs of
2026-12-14 follow.

In sandbox boxes made fresh with `--isolated --images` (`../docs/sandbox.md`),
on Debian 13 with OpenSSH 10.6p2 from the backports, Podman 5.4.2 and cgroup
v1, with no internet.

- `setup.sh` ran every step. packages, env, preflight, validate, host and
  firewall passed, the firewall applied and kept. The stack step stopped after
  10 minutes on Unbound alone, which cannot recurse there, and AdGuard came up
  healthy.
- The adguard step closed the wizard, made the certificate and matched the
  gateway's settings, then found 3 problems, each a blocklist AdGuard could not
  fetch, and said AdGuard was not ready to stand in. failover, heartbeat and
  schedule passed.
- `make smoke` passed 41 checks. Each FAIL left came of the missing internet,
  the clock that never synchronised, the memory controller the box lacks or
  the SSH policy, with no key in that box.
- In a second box, by `tests/sandbox.sh fresh` with the fixture's `.env` and the
  run's own Ed25519 key set over it as `ADMIN_SSH_KEYS`, `make purge YES=1`
  before any install found nothing and exited 0. Setup's packages, preflight,
  validate, host and firewall steps passed. The host step made the network and
  the 2 volumes, put sudo-rs in place and applied the SSH policy. `estate` then
  logged in over SSH by the key from the admin's address on the box's stand-in
  LAN, through the firewall the step had kept, and `host-baseline.sh --check`
  and `host-packages.sh --check` passed with no FAIL line. A purge removed the 2
  volumes and the network, and the host step and the baseline's check passed
  again.
- Not run: the stack and the steps after it with the internet, or on a cgroup2
  machine.
