# Records: what was run, and what it showed

The latest run of each part of the gateway that no automated check repeats: when
it ran, what ran, what it showed and what it did not run. A new run replaces its
part's entry. Earlier runs are in this page's history up to commit 6e0eafe, each
pin's earlier releases among them, as are the lettered sections, §7a to §7bm,
that older commits cite. `make validate`, `make smoke` and
`../tests/validate.sh` repeat the rest on every change.

Runs dated before 2026-11-27 used Docker, before the estate moved to Podman
(`../docs/podman.md`). Later runs name their engine. A test host is a Debian 13
machine under systemd with rootful Podman 5.4.2, and a box is the sandbox's
(`../docs/sandbox.md`). On the Pi itself the install has run whole twice, under
Docker and then under Podman. What neither run reached is docs/gaps.md, item
46.

## The install and the host

### The Pi's first install (2026-10-18)

`make setup` on the Pi, arm64, with Docker on the iptables backend over
nf_tables 1.8.9, from an earlier install's volumes and ruleset. Every step
through `schedule` passed. `make smoke` then failed only on what the steps after
the install settle: AdGuard's account in `.env`, wg-easy's TOTP and password,
`akadmin`'s second factor, the router's management narrowed to `ADMIN_SUBNET`,
`WG_HOST`'s public record and the guests, which no container reached.

- Authentik's blueprints took 27 minutes to apply, with 22 of the worker's own
  first-pass blueprints still queued. A test host takes under two.
  `APPLY_TIMEOUT` has been an hour since.
- `make smoke` passed every Dozzle block: Dozzle on its two networks alone, its
  proxy serving each read and refusing each write, and its setup window shut.
- Found and fixed: the firewall step asked for `keep` twice in one install, and
  `host-prep.sh` printed bare IDs. The filters step blamed AdGuard's wizard for
  an account AdGuard had refused.

### The Pi's install under Podman (2026-12-13)

`make setup` on the Pi, a Raspberry Pi 4 Model B on kernel
6.18.65+rpt-rpi-v8, Raspberry Pi OS on Debian 13, with Podman and sudo-rs
0.2.5-5+deb13u1 from the packages step. Failover was off, and no VM, DMZ host,
peer, heartbeat, alert or off-box copy was set.

The run of 2026-12-13 passed all 19 steps. The validate step printed about a
hundred passing checks in 47 seconds, the stack step built `gw-traefik` in
about three minutes and the smoke step took about two. `make smoke` failed on
the steps after the install, as on 2026-12-11 below, and on Squid, which took
the connection on 192.168.0.2:3128 and gave no answer for `deb.debian.org` in
ten seconds. The smoke step began just after the filters step, which gives
AdGuard its lists, some 65 MB of rules on 2026-12-11. What changed after it:

- Setup and `make reload` run no smoke test on any host, and their validate
  step runs `validate.sh --install`, which prints only failures and notes and
  leaves out the tests of the repository itself. On the fixtures, all eight
  runs printed 80 lines in 61 seconds on an x86 machine with Podman 4.9.3, and
  the gateway's printed 15 lines, not 136. Without its images here the
  gateway's took 13.3 seconds, not 14.3: the comparisons it leaves out ran on
  the Pi, which holds them.
- Squid resolves at AdGuard's address on `gw_edge` (Squid, below).
- The firewall step no longer prints the first lines of the ruleset, nor the
  bouncer step the LAPI's bouncers, the tables and a note.
- `make smoke` says, when Squid is silent, whether it fetches
  `http://1.1.1.1/` by address, which tells its resolver from the internet.
  Its router lines no longer say every container reaches the router: the
  forward chain drops them, and only the Pi's own namespace, wg-easy's
  included, does.

The run of 2026-12-11 passed all 19 steps in 5 minutes 37 seconds, from
`main` with wg-easy's hooks emptied by hand.

- The firewall step found `eth0` already at 192.168.0.2. It moved it to
  systemd-networkd, made `eth0.20` and loaded the policy. A fresh login
  answered, and `keep` persisted the ruleset and the units.
- The bouncer step installed 0.0.38 from CrowdSec's repository, and the LAPI
  took both bouncers' keys. CrowdSec registered with the Central API, its
  allowlist holding the LAN, the peers' range, the containers' and loopback.
- The schedule step started the geoblock's first run, which built 12,477
  prefixes for AU from DB-IP's list for 2026-12. The step took 44 seconds, the
  download and the build among its work.
- The filters step added 18 lists, which AdGuard downloaded: about 65 MB of
  rules.
- `make smoke` then passed:
  - 18 containers up, none restarted or unhealthy, each within 75% of its PID
    limit
  - AdGuard answering a public name through Unbound, and split horizon
  - ACME's wildcard for `DOMAIN`, served on 443 and alone in `acme.json`,
    and Traefik agreeing X25519MLKEM768
  - a ban dropping a forged datagram on the input rule
  - `table inet gateway` at policy drop, loaded at boot by `nftables.service`
  - sudo-rs as sudo, the original not setuid, and SSH's policy
  - 5,971 MiB of memory free and the hottest sensor at 68°C
- It failed only on the steps after the install: wg-easy's TOTP, `akadmin`'s
  second factor, the router's management, which took 192.168.0.2 on 80 and
  443, and `WG_HOST`'s public record.

The runs before it stopped at the vpn and firewall steps, and each cause was
fixed:

- At the vpn step, systemd had started `gw-wg-easy` 292 times. Each start's
  `wg-quick up` ran the seeded PostUp's legacy iptables, which found no `nat`
  table: this kernel has no legacy iptables. wg-easy 15.5.0 at its pin, its
  iptables a stand-in that fails as the Pi's did, under Podman 4.9.3 on Ubuntu
  24.04.5, exited as on the Pi, and with its four hooks emptied it stayed up
  with `wg0`. `wg-easy-config.sh` now empties them with wg-easy stopped, and
  `gateway_nat` masquerades `${WG_SUBNET}` out of `${LAN_IF}`
  (docs/decisions.md, wg-easy's hooks are empty, and the firewall masquerades
  peers). Its `--check` fails hooks that are not empty.
- sudo asked for the password again at the monitors step, as Authentik's step
  had outlasted its grace of 15 minutes. Every host's setup now renews a login
  sudo holds each minute while the run lasts. With a grace of two minutes, one
  renewed so still held after 210 seconds under sudo 1.9.15p5 and sudo-rs
  0.2.2, and one left alone had lapsed under both.
- The firewall step reverted twice, its fresh-login question unanswered.
  First, another host held 192.168.0.2. Then the switch removed 192.168.0.10,
  which NetworkManager held with no expiry and the step's terminal used, so its
  prompts froze. The step now refuses a `PI_LAN_IP` another host answers ARP
  for and, outside tmux or screen, a terminal the switch would cut off. Inside
  one, it says before `Proceed?` how to answer from a login to `PI_LAN_IP`, and
  after the switch it prints the `ssh` line. In Debian 13 containers on one
  Podman network, it named the MAC of a host at the address and passed a free
  one, the Pi's own and one whose holder had left with its neighbour entry
  still `REACHABLE`. Through sudo 1.9.16p2 from a login to another address on
  `eth0`, it refused, and passed inside tmux and inside screen with the
  matching attach command. It passed a login to `PI_LAN_IP`, to an address off
  `LAN_IF`, to `DNS_VIP` and from the console. Root reads the login's variables
  only with `CAP_SYS_PTRACE`, which root on a host has and a container lacks by
  default: without it, the check finds no login and passes.
- That revert left `systemd-networkd.socket` running, and a netlink event on it
  started networkd again. Under systemd 257 in a Debian 13 container, the old
  revert left it so, and one address added to `lo` started networkd. The
  revert now stops the sockets its run started, and after it the same event
  started nothing. A socket already active before the run stays so.

Not run: these fixes on the Pi, which reach it with `main`, and a peer's
traffic through `gateway_nat`, the standby, a DMZ host or a VM there
(docs/gaps.md, item 46).

### The whole install under Podman (2026-11-28)

On a Debian 13 test host given the Pi's addressing, `setup.sh` ran step by step
as its operator with sudo: packages, preflight, validate, host, firewall
(applied and kept), stack, authentik, monitors and schedule, then the health
check, a backup and its drill. `make smoke` passed 35 checks. A relay passing
only named hosts, among them Traefik's plugin catalogue, CrowdSec's hub,
packagecloud.io and Debian's archive, then let the rest run: the stack step with
all 18 units up, then authentik, monitors, vpn, bouncer, failover (off),
schedule and filters. `make smoke` passed 59 checks.

- AdGuard, Authentik with Postgres, Dozzle, Homepage, security.txt, Uptime Kuma
  and Vector came up healthy. The three proxies, Squid, Unbound and
  `config-render` ran, each on its real unit.
- Traefik loaded its plugin and routed on 443. The plugin and the host bouncer
  pulled decisions, and a ban dropped a datagram forged from its address. AppSec
  answered with 213 virtual patches, and CrowdSec attributed a Traefik log line
  to its client.
- wg-easy applied its legacy iptables hooks and agreed with `.env`, on
  wireguard-go through a TUN device given to the test host alone.
- Found and fixed: the preflight asked the operator's own Podman for the
  architecture. Uptime Kuma's build named its base with no registry. `smoke.sh`
  ran its probes through `timeout pm`, though `timeout` cannot run a shell
  function. The stack step pulled images it held, and `smoke.sh` read the empty
  `acme.json` Traefik keeps until its first save as a missing volume.
- Not run: ACME's issuance or Unbound's recursion, and so the blocklists'
  downloads. Nor the kernel's WireGuard, keepalived's failover with the standby,
  the DMZ's VLAN, the PID limits or any service on arm64 (docs/gaps.md, item
  46).

### The sandbox (2026-12-02)

`tests/sandbox.sh` on Ubuntu 24.04.5 with its Podman 4.9.3 and cgroup v1, each
box Debian 13 with systemd 257.13 and Podman 5.4.2.

- `build` made the image in under 30 seconds, and `pull gateway` pulled 15
  images in 1 minute 21 seconds.
- `up gateway --isolated --images` ran the preflight and host steps as on the
  Pi: Podman's settings, 8 networks, 22 volumes, the secrets, the security
  updates and sudo-rs. It warned that no account had an SSH key the policy
  takes.
- At each start the box's systemd brought up the whole gateway. 13 containers
  ran, and the 7 with a health check were healthy. Traefik, CrowdSec, Unbound
  and wg-easy failed for want of the internet or the WireGuard module, and
  Uptime Kuma for want of the `stack` step that builds its image.
- `sync`, `snapshot`, `restore`, `down`, `up`, `ls` and `rm` each did what
  `../docs/sandbox.md` says. A restored snapshot had Authentik ready in 84
  seconds.
- `check` ran all eight of CI's runs in 41 seconds, once the box held none of
  the hosts' addresses.
- Found and fixed: cgroup v1 gave the box no controller, so a box sets every PID
  limit to none and says so. A container started by `run` lost its `conmon` when
  the unit ended, so the unit is `KillMode=process`.
- Not run: a whole install of any host, or the services that need the internet.
  Nor has a box run on a cgroup2 machine, where every limit applies.

### The sandbox's checks and its copy off the box (2026-12-08)

On the machine of the entry above.

- `build` installed shellcheck-py 0.11.0.1, the pin `.github/workflows/ci.yml`
  gives, and its ShellCheck 0.11.0 ran in the box. The box also held `chattr`
  and age-keygen 1.4.0, which since 2026-12-25 is beside age in
  `/usr/local/bin`.
- `check shellcheck estate` ran `tests/shellcheck.sh` over every script and
  `tools/estate.py check`. Its first run failed on two semicolons in the
  Containerfile's new comment, since reworded.
- `check gateway` passed under `--strict`, 119 OK, with Vector's redaction run
  on sample lines in the pulled image. Read, not run: without that image the
  check leaves a note `--strict` fails, so `tests/validate.sh --pull` and
  `check` now pull Vector as well.
- `offbox personal` and `offbox gateway` each ran on an isolated box, against a
  backup made by hand. Each push encrypted to the box's key, uploaded and said
  it could not delete the probe it wrote. `make backup-verify` read each copy
  back whole, each decrypted to its archive, and root's own `rm` of the personal
  copy was refused.
- Pointed at a directory that can delete, the personal push uploaded and then
  failed, exit 1, naming its page.
- After `down` and `up` the copies had gone with the tmpfs, and the key and the
  remote had stayed. A push before `offbox` ran again failed its probe, and
  `backup-verify` found no copy. After `offbox`, `--force` pushed again and the
  copy verified.
- `offbox --off` put the fixture's values back and took the remote, the key and
  the mount away.
- Run again on 2026-12-25 in a box from the image with that change,
  `offbox gateway` made its key pair, and the push and `make backup-verify`
  passed. The copy opened to its archive, and the `env.age` in that to `.env`'s
  own bytes.
- Not run: against B2, or a key scoped by prefix as `../docs/backups.md` §3
  gives one.

### A stop, a purge and a reinstall (2026-10-24)

`scripts/gateway-ctl.sh`, behind `make stop`, `make start`, `make purge` and
`make reinstall`, on Docker 29.8.2.

- A harness of 185 checks, with `sudo`, `systemctl`, `docker` and `ip` stubbed.
  It proved the handover before anything stops and the timers disabled before
  their services. Every volume was purged but the certificates' (those too with
  `ACME=1`), with `.env` and the drop-ins kept. Every refusal changed nothing,
  and a failed reinstall resumed with `FROM=`.
- The purge against Docker removed every `gw_` container, volume and network. It
  left those of other names.
- Not run: on the Pi, a real handover or a reinstall through a real backup and
  restore. The purge under Podman is the next entry's.

### A purge and setup from nothing (2026-12-24)

On 2026-12-24, `fresh` ran preflight and validate from nothing, each as `estate`
under the `PATH` OpenSSH's server gives an account but root on Debian, without
`/usr/sbin`, once `scripts/lib.sh` added `/usr/sbin` to it. Both passed,
preflight with no note of a missing tool. The run of 2026-12-14 follows.

By `tests/sandbox.sh fresh` (`../docs/sandbox.md`), in a new isolated box, on
Debian 13 with OpenSSH 10.6p2 from the backports and Podman 5.4.2, with the
fixture's `.env` and the run's own Ed25519 key set over it as `ADMIN_SSH_KEYS`.

- `make purge YES=1` on a box no install had touched found nothing and exited 0.
- `setup.sh` ran packages, preflight, validate, host and firewall from nothing.
  The host step made the 8 networks, 21 volumes and the secret files, put
  sudo-rs in place and applied the SSH policy: keys alone, post-quantum key
  exchange alone and no root.
- The firewall step switched `eth0` to its static address, made VLAN 20 and
  loaded the default-drop ruleset, then found the router answering on the box's
  stand-in LAN. `fresh` logged in afresh as `estate` by the key from
  192.168.0.225, the first address in `ADMIN_SUBNET`, through that ruleset, and
  answered `y` and `keep`. The step persisted the ruleset.
- `host-baseline.sh --check` passed, and `host-packages.sh --check` too, its one
  FAIL line naming the bouncer step, which the run did not take.
- `make purge YES=1` then removed 20 volumes and 8 networks and kept
  `gw_traefik_acme`. The host step ran again over what was kept, and the
  baseline's check passed again.
- Found and fixed in `fresh`: it had skipped the firewall step, whose question
  whether a new login gets in had no computer to log in from. The box's LAN
  interface is now a veth pair's end, whose other end holds the admin's address
  and the router's in the namespace `lan`, and `fresh` logs in from there. Its
  first runs sent from the router's address, which the VMs' rules refuse as they
  should, so the admin's address is now the one it sends from.
- Not run: the stack and the steps after it, which the next entry's whole
  install ran.

### The setup taken again over an install (2026-12-25)

On 2026-12-25 the operator's `make setup`, taken again over an install whose
ruleset a `keep` had installed, asked again whether a new login gets in. It
printed 28 notes for the monitors of VMs not installed yet and said nothing
in the `crowdsec` step. Each fix was tested with the step's code extracted
and its commands stubbed.

- The firewall step, with `/etc/nftables.conf` holding `table inet gateway`.
  An install taken again skipped it while the ruleset and units matched. On a
  change it ran. A first install ran it as before. A dry run said it would run
  if what it installs differs, and asked root nothing. A reload compared as
  before, and so did a run whose stack step had run it.
- Uptime Kuma's notes. A result with 17 media, 5 apps VM and 6 personal VM
  monitors down, each group for one reason, printed one line for each group,
  with the count and the names. A push monitor's note kept its job's reasons
  below it. A reason holding `$(id)` and `[x]` was printed as it was, and not
  run. `node --check` passed the client's script.
- The `crowdsec` step's closing line, in each of the Central API's states:
  registered, off for now and off by `DISABLE_ONLINE_API`.
- The schedule's line for wake on request, with `PROXMOX_HOST` set and
  `PROXMOX_QUIET_HOURS` empty, says it is not needed, as the host never
  sleeps. Its column lines up with the other lines'.
- Not run: the whole setup on the Pi, which the operator's next run takes.

### The registry step, and pulls without a token (2026-12-25)

On 2026-12-25 the setup's `registry` step ran under a pseudo-terminal, on
Python 3.13.18, against a stand-in for GitHub's API on the loopback, which
`SETUP_GITHUB_API` named. It answered `/user` with a login and
`X-OAuth-Scopes` for three tokens, and 401 for any other.

- Enter at the user's question left `.env` as it was, saying so.
- A fine-grained token, `github_pat_` and the rest, was refused, naming the
  classic token to make. A classic token with `repo` beside `read:packages`
  was refused, as each VM's `.env` holds a copy. One with `read:packages`
  alone was written with its user, and the step said each VM takes them from
  `make vm-env`.
- With both set, it asked only whether the token had changed, and Enter kept
  both. Said changed, another account's token was refused, naming both
  accounts, and one GitHub answered with 401 was named revoked, expired or
  mistyped. Enter then left `.env` as it was.
- With the stand-in stopped, `.env` was left as it was, naming
  `make registry` to ask again. Off a terminal the step was skipped, saying
  why, and the dry run said what it would ask.

`tools/images.sh` then ran for the media VM with every profile against a
stand-in `podman` on `PATH`, which logged each call and answered each pull as
set.

- With no token it dropped any login to `ghcr.io` and pulled each image
  without one. A login refused was noted, then the same. With a login, it
  logged in once, the token on standard input, and pulled.
- Each image the stand-in refused was built, saying why. It took
  `manifest unknown` as the registry having none for its inputs, a 403 as a
  refusal whether a token was given or not and a name that did not resolve
  as the registry not answering.
- Podman 4.9.3, logged in nowhere, gave GHCR's `manifest unknown` for a tag
  this repository never published and `invalid status code from registry
  403 (Forbidden)` for the token to a package that does not exist, the words
  the script matches.
- Not run: the step within a whole setup, a token on a real account or a
  host pulling from GHCR.

### The backups' key pair (2026-12-25)

On 2026-12-25 `tests/age-key.sh` ran `make age-key` and the setup's `agekey`
step as an account of the Pi's on tmux's terminal, in a Debian 13 container,
with the age and age-keygen 1.4.0 `tests/age.sh` had built: 81 of 81.

- Before the step was added, `tests/validate.sh` with `BACKUP_AGE_RECIPIENT`
  emptied failed the personal VM's run, naming it, while the gateway's passed
  with 131 checks OK and never named it.
- Off a terminal the step said what an empty recipient costs and went on,
  leaving `.env` as it was. So it did for an X25519 one, saying why
  `make validate` refuses it. One with a carriage return after it, as Windows
  ends a line, did not count as set.
- An X25519 recipient given at the prompt was refused with the reason, as was
  a private key, which was not shown. A post-quantum one was taken with its
  label and two line breaks pasted in it, Enter pressed a second later.
- A pair made: the test read the private half off the screen, as the operator
  does, and it opened what age encrypted to the recipient then in `.env`. Once
  off the screen it was in no file, in no process's arguments or environment and
  nowhere in the scrollback, at 40 columns on a terminal with no alternate
  screen as well.
- Given back, a part of it was refused: the second of the two lines it takes in
  60 columns, and the key without its beginning, which a double click copies
  where a terminal ends a word at a hyphen. The check before took either.
- With the script's own names exported by the shell, no command it ran was handed
  the private half. Before it unset them, the `stty`, `cat` and Python it ran
  were.
- Ctrl-C, Ctrl-\, Enter, a closed terminal and an `.env` that could not be
  written, each with the pair made and not yet given back, left `.env` as it
  was. Seven characters of the key, or twelve that were not its end, did not
  pass for it.
- Four faults planted in the script were each caught: the key's cells not
  overwritten, the pair put through a file, the recipient written before the
  key was given back and the terminal's modes not put back.

The same day, in the sandbox's gateway box, isolated, with the same two
commands:

- `setup.sh --from env`, over an `.env` already there, asked for the recipient,
  made a pair and went on through `validate`, which passed with no remote set.
  A whole `make setup` in a new box, whose `env` step skipped that `.env`,
  asked too, at its sixth step of 25, and went on to `validate`.
- strace of the script and its children, from that question to the end: two
  system calls alone wrote the private half, or any eight characters of it,
  age-keygen's to its pipe and the script's to the terminal. The one file
  written was `.env`, replaced whole.
- The box's journal, files and processes held it nowhere afterwards. The same
  search found a line planted in each.
- `make backup` wrote `env.age`, which the key read off the screen opened to
  `.env`'s own bytes, by the two commands docs/01-install.md gives.
  `schedule.sh` installed the backup's timer and none for a copy out of the
  house.
- Not run: any of it on the Pi, or in another terminal than tmux's.

### The whole install in an isolated box (2026-12-14)

In the sandbox's gateway box, `--isolated --images`, on the machine of the
sandbox's entries above, Traefik's image built there for amd64 from its
downloads checked by hand, since its Podman 4.9.3 lacks `ADD --checksum`.
`setup.sh` ran every step, then `make reload`, `make smoke` and the filters
step, with no internet.

- packages, env, sso, preflight, validate and host passed. The stack step waited
  out its 600 seconds on wg-easy, with no WireGuard module, CrowdSec, which
  could not fetch its hub, and Unbound, which could not recurse. Every other
  unit came up healthy.
- adguard, authentik and monitors converged. vpn, bouncer and crowdsec failed
  for the reasons above.
- `make reload` stopped at the stack step on wg-easy. Resumed from adguard,
  authentik found the last apply of `look.yaml` failed, on the deadlock
  docs/failure-modes.md gives, applied it again and converged.
- The firewall step, on the box's stand-in LAN, applied and kept. SSH from the
  admin's address got in, and port 3000 from it was dropped.
- schedule loaded every timer. `gateway-geo.service` failed on its download.
- The filters step took 2 minutes 9 seconds and applied the rules, with no list
  to download.
- `make smoke` passed 70 checks. Each FAIL left came of the missing internet
  and WireGuard module, the bouncer step not taken, akadmin without MFA or a
  restart planted to test the check.
- Found and fixed: with AdGuard up and Unbound unable to recurse, `smoke.sh`
  said nothing answered on 53, since it asked first for example.com, whose
  answer waits on Unbound. It now asks first for `media.${DOMAIN}`, which
  AdGuard answers on its own, and names Unbound when only the public name goes
  unanswered.
- Found and fixed: the filters step said its lists and rules were not applied
  when only some had failed, and named one reason where there were several.
- Not run: the internet's part, which the whole install of 2026-11-28 above
  ran, or the Pi's arm64.

### sudo-rs in sudo's place (2026-11-23)

`tests/sudo-rs.sh` in `debian:trixie` with Debian 13's sudo-rs 0.2.5-5+deb13u1:
81 checks in 19 cases, each passed. They passed again on 2026-12-02 on Debian
13.8. They cover the switch through either sudo, a password on standard input
and on a terminal, `-u`, `-i` and `-l`, as well as the umask raised to 0022.
They also cover either sudo's removal refused by apt and dpkg, `--undo` and
`--release`, a refusal before any change and Raspberry Pi OS's four drop-ins.

- Found and fixed: sudo-rs prints its version on standard error. dpkg looks a
  statoverride up by the package's own name for the file. A package of no files,
  `selfhost-sudo-rs`, now keeps either sudo from removal. `/usr/bin/sudo` runs
  sudo-rs under `umask g-w,o-w`, since sudo-rs 0.2.5 passed Debian's 002
  through.
- On the Pi, Raspberry Pi OS on arm64, on 2026-12-11: the host step found
  sudo-rs 0.2.5-5+deb13u1 already in sudo's place, and every step of a whole
  install ran its root steps through it. `make smoke` found it as sudo, and the
  original, kept as `sudo.ws`, not setuid (The Pi's install under Podman).
- Not run: on a VM over SSH.

### SSH on every host (2026-12-25)

`tests/ssh.sh` in a Debian 13 container, with OpenSSH from trixie-backports at
1:10.6p2-1~bpo13+1 through the source and pin `tools/host-packages.sh --sources`
writes: 124 of 124 checks.

- On a host with no server, another process held dpkg's and apt's locks for
  eight seconds. The step named it and waited, then installed 10.6 with the
  policy in place before dpkg unpacked it, and the package made the ML-DSA-44
  and Ed25519 host keys alone. The baseline as it was before gave up at once.
- From `ADMIN_SSH_KEYS`, RSA of 2048 bits and unreadable lines were refused.
  ML-DSA-44 with Ed25519, Ed25519, ECDSA and RSA of 3072 bits were added, once
  each, and each logged in.
- The host signed with ML-DSA-44 and Ed25519 for a client that asked for it,
  and with Ed25519 for one that knew only that. A client that trusted the
  post-quantum host key alone logged in. One that asked for compression got
  none.
- Logins were admitted over `mlkem768x25519-sha256` and
  `sntrup761x25519-sha512@openssh.com`. Refused: X25519 alone,
  ChaCha20-Poly1305, AES-CTR, an ECDSA host key, a password, RSA of 2048 bits,
  `authorized_keys2`, root and an account in neither group.
- `ssh -J` and `ssh -L` worked, `ssh -R` was refused and `ssh -A` left no agent.
- A change made from an SSH session through sudo, answered `n` or hung up on,
  put the earlier policy back, and so did `sshd -t` refusing it.
- 10.6's `sshd -T` prints each keyword as sshd_config(5) spells it, where 10.0
  printed it in lower case, so `--check` failed every setting until it read
  them in lower case. Every host's `make smoke` would have failed after the
  upgrade.
- With trixie's 1:10.0p1-7+deb13u4 put back, as a host stands before its
  `packages` step, the policy left the post-quantum host key out, `sshd -t`
  took it, `--check` failed naming 10.6 and the operator still logged in.
- In fresh sandbox boxes under systemd, the host step of the gateway, the
  standby and the media, personal and Renovate VMs applied the policy with the
  ML-DSA-44 host key first, and `--check` passed on each. In the standby's box
  a login with an ML-DSA-44 key agreed `mlkem768x25519-sha256` and the
  `ssh-mldsa44-ed25519` host key.
- Not run: Raspberry Pi OS, arm64 or a client older than OpenSSH 9.0.

### The scheduled units' sandbox (2026-12-11)

`tools/unit-sandbox.conf`, written by each host's `scripts/schedule.sh`, in
the sandbox's boxes with systemd 257.

- The apps VM's box, with an off-box remote from `tests/sandbox.sh offbox`
  and a backup made by `make backup`: `apps-backup-push.service` encrypted
  and pushed the archive, probed the remote and exited 0.
  `apps-offbox-verify.service` read it back whole and exited 0.
- `apps-alert@.service`, with `ALERT_URL` at a listener in the box: a unit
  that failed was reported at once. The push's alert was held at its first
  failure, sent at its second, and its two files under `/var/lib/apps-alert`
  were cleared by the next good push.
- The Pi's box: `gateway-log-prune.service` removed a day directory owned by
  another account and left unreadable to the rest, and a stale directory,
  and kept the day's. `gateway-alert@.service` reported a failed unit.
- The standby's box: `standby-heartbeat.service` reported to
  `HEARTBEAT_URL`, unhealthy as an isolated box is, and
  `standby-alert@.service` reported a failed unit.
- `systemd-analyze security`: 2.6 for each unit with the sandbox, 9.6 for
  the apps VM's backup and resources check without it.
- `tools/estate.py check` failed the sandbox added to the Pi's backup unit,
  for `backup.sh` and for its Uptime Kuma push, and to the apps VM's
  resources check, for `tools/host-health.sh`.
- Not run: on a host, the media and personal VMs' push and read-back, and
  Renovate's alert.

### The weekly reboot (2026-12-22)

`scripts/weekly-reboot.sh`, with `gateway-reboot.service` and its timer as
`scripts/schedule.sh` writes them, sandbox included, in a box from the
sandbox's image under systemd 257 with no network. The script's wait was cut to
10 seconds and its day's uptime to a minute.

- The timer's next run was Sunday 04:45 in `Australia/Sydney`, which was
  Saturday 17:45 UTC.
- `--dry-run` in the sandbox named the internet as its one hold. With a
  `block` inhibitor held, it quoted systemd's refusal, with the inhibitor's name
  and reason and without the advice meant for a terminal. A `block-weak` one
  held nothing.
- Held by the internet, the unit waited out its wait, recorded the hold, ended
  in success and paged nothing.
- Stopped mid-wait, its script died of SIGTERM and the unit ended in success. A
  copy without `SuccessExitStatus=SIGTERM` ended in `signal` and paged.
- With a probe answering on loopback, an inhibitor taken during the handover
  made logind refuse the reboot ("Access denied"). The handover's stand-in
  wrote keepalived's flag through the sandbox and nothing else under `/etc`.
  The flag went back to 0, and the unit failed and paged.
- With nothing held, the unit ran the real `failover-ctl.sh`, failover off,
  and rebooted the box through logind without `CAP_SYS_BOOT`. The shutdown
  ended the unit as "Deactivated successfully". After the boot the record read
  "rebooted", nothing had paged and the timer waited for Sunday.
- `tests/weekly-reboot.sh` passed its 37 cases. Four copies of the script, each
  broken in one place, failed the cases that guard that place.
- `systemd-analyze verify` passed both units. `make validate`'s check refused
  03:16 and 04:29 against the router's 04:00 and passed 03:15 and 04:30. It
  refused a clash across Sunday's midnight, a time it cannot read and a
  `ROUTER_REBOOT` it cannot read. Uptime Kuma's maintenance rendered
  `0 4 * * 0` for 15 minutes on every group and `45 4 * * 0` for an hour on the
  gateway's.
- `make smoke`'s check, given a stand-in record and uptime, passed a Pi up 3
  days, noted one up 9 with its record's reason and failed one up 16.
- Not run: a Pi with keepalived and the standby, a real login or SSH session,
  or the router's own reboot.

### The kernel's settings on every host (2026-12-25)

On 2026-12-25 Debian 13 booted under QEMU on its own kernel, 6.12.122, with
systemd 257.13 and procps 4.0.4, and took the estate's host steps. Each reboot
was a real one, and the 23 settings and each host's own were read back in
`/proc/sys`, 35 values of the file's with its patterns spread.

- With the file still `60-selfhost-hardening.conf`, beside the `98-rpi.conf`
  Raspberry Pi OS ships (raspberrypi-sys-mods), the baseline ran and all 35
  held. A reboot left `kernel.printk` at `3 4 1 3`, and `--check` failed it as
  `kernel.printk 3 4 1 3, not 4 4 1 7`.
- The baseline as it is wrote `zz-selfhost-hardening.conf`, removed the old
  file, and `--check` passed.
- After a reboot, and again after `sysctl --system`, every value was the
  estate's: 41 on the gateway with its own `99-gateway.conf` and 41 on the
  standby with its `99-standby.conf`, each beside `98-rpi.conf`, and 35 beside
  the three files Proxmox VE 9 ships. So were 32 with the apps VM's
  `90-apps.conf`, on a fresh kernel after `systemd-modules-load` and
  `systemd-sysctl`, as a boot runs them.
- With `kernel.printk = 7 4 1 7` added to Proxmox's `pve-firewall.conf`, a boot
  took that value over the estate's file under the name
  `99-selfhost-hardening.conf`, and the estate's under `zz-`.
- Three files planted, one read after the estate's, one before it with a full
  name for a setting the estate gives by pattern, and one in `/run/sysctl.d`
  that keeps the pattern off a setting, each failed `--check` by name. The
  boot's own unit then undid just those three settings.
- Read for the name: every file in a `sysctl.d` that Debian 13's and Raspberry
  Pi OS's archives list, and those of the 139 packages of a Proxmox VE 9
  install. Of those a host here installs, `98-rpi.conf` alone gave a setting of
  the estate's another value after `60-`.
- The Proxmox host's script did the same against a stand-in for
  `systemd-sysctl` (The Proxmox host's script, below).

Earlier runs, whose findings stand:

- Before the file was applied, a line of the firewall's log, an AppArmor denial
  and an error each reached the console. After, the error alone did, and the
  kernel's own log held all three each time. A panic then printed whole, its
  call trace included.
- In a privileged container the apply wrote nothing and said the kernel was
  left to the machine, and `--check` noted the same.
- `systemd-sysctl` passed over a setting the kernel lacked, silently with the
  leading `-` and with a line of its own without it. procps's `sysctl -p` 4.0.4
  refused a missing setting despite the `-`, which is why the scripts apply
  the file with `systemd-sysctl`.
- `tools/estate.py check` failed a line added to the file alone, naming
  `kernel_text` in `scripts/proxmox-host.sh`.
- Not run: on the Pi, the standby, a VM or a Proxmox host. Raspberry Pi's
  kernel may lack some settings, which `--check` then notes rather than fails.

### The journal kept across a boot (2026-12-25)

Debian 13 (kernel 6.12.122, systemd 257.13) under QEMU, with the
`40-rpi-volatile-storage.conf` Raspberry Pi OS ships (raspberrypi-sys-mods).
The gateway's whole host step ran on it, then the standby's on a second one,
with real reboots between.

- As the host steps were, journald wrote to `/run/log/journal` after the
  gateway's as before it, and after a reboot the journal held one boot, the
  current one.
- As they are, `--check` failed that state first. After the gateway's host step
  journald wrote to `/var/log/journal`, with the lines since the boot, and the
  check passed. After a reboot `journalctl -b -1` held 1295 lines of the boot
  before, one logged ahead of the host step and one after it among them.
- The standby's whole host step on the same settings moved the journal from
  `/run/log/journal` to `/var/log/journal`, the line logged before it kept. A
  second one left it there. After a reboot `journalctl -b -1` read the lines
  logged before the first, after it and after the second.
- 150,000 lines of some 150 bytes under the standby's cap of 32 MB left 30.6 MB
  of journals, which held the last 27,165.
- The guest reset by sysrq, with nothing synced, 100 seconds into a line a
  second: the journal kept the first 71.
- `--check` passed beside a file of raspi-config's own that asks for a volatile
  journal, which a boot reads first. It failed one read after the estate's, and
  a `/var/log` on a tmpfs.
- What lines cost, by the disk's own count of what it was given to write, the
  journal alone on an ext4 file system mounted `noatime`:

| Lines a minute | Bytes a line | Written in a day |
|----------------|--------------|------------------|
| 5              | 76,868       | 0.5 GB           |
| 60             | 15,781       | 1.2 GB           |
| 600            | 7,364        | 5.7 GB           |

- Read, not run: Debian's and Proxmox's builds of systemd 257.13 make
  `/var/log/journal` on a new install by the same script, and the VMs' pinned
  cloud image has it.
- Not run: Raspberry Pi OS itself, a card's own wear, or log2ram.

### su for the group sudo alone (2026-12-12)

`tests/sudo-rs.sh` in its Debian 13 container, util-linux 2.41 from Debian's
archive that day: 94 of 94.

- After the baseline's apply, `/usr/bin/su` was root's, of the group `sudo`
  and 4750, under the override, and `--check` passed it.
- An account outside `sudo` was refused su with "Permission denied", before
  any password was asked. The operator ran it, and root still switched to
  another account through it.
- With util-linux reinstalled, su came back as held.
- With the override removed and su set to 4755, `--check` failed it by name,
  and the account outside `sudo` ran su again. The override put back without
  the file failed `--check` too. The next apply set the file and said so.
  `--check` then passed.
- `tests/ssh.sh`, whose applies take the su step: 123 of 123.
- `tests/sandbox.sh fresh media standby --steps packages,host`: 20 steps of
  20. Both applies on each box said su was held, and both checks passed it.
- `tests/sandbox.sh check`: every host passed.
- Not run: on the Pi, the standby or a VM.

### Every package's files read each week (2026-12-12)

`tests/host-health.sh` in a Debian 13 container with dpkg 1.22.22 and 79
packages, on 2026-12-25: 40 of 40. On 2026-12-15, before it passed over a
file its own package's script writes into, 34 of 34.

- The first run read every package once, finished the sweep and passed.
  The next run read none.
- A byte added to `/usr/bin/tac` went unseen until a sweep was due. The
  sweep then failed the run, naming the file, coreutils and the reinstall.
  `--check` failed it without reading a package, and each later run read
  coreutils again and nothing else. A second file, in `less`, made the
  message "2 files", each with its package.
- With coreutils reinstalled and `less` removed, the next run passed, with
  nothing held.
- A changed configuration file, a changed file under `/etc` and a missing
  file under `/usr` passed, while `dpkg --verify` named all three.
- A stand-in for rpi-usb-gadget 1.0.6, built with `dpkg-deb`, its
  `g_ether.conf` as that release ships it and its postinst writing a serial
  number in. The run passed and named no file, while `dpkg --verify` saw the
  checksum differ. Another change to the file failed the run, naming it and
  the package. Installed again, the next run passed.
- With each read slowed to half a second, the first run stopped at its 20
  seconds, having read packages in order, and kept the next one's name. Later
  runs went on from there and finished the sweep, each package read once.
- A `nofail` line in `/etc/fstab` whose filesystem was not mounted failed
  the run, naming it. A line marked `noauto` and one for a mounted
  filesystem were passed over, and with the line gone the run passed.
- On 2026-12-12, in a box of the media VM, with every package
  `tools/host-packages.txt` names, 254 packages and 564 MB under `/usr`: the
  first run read them all in 2 seconds and passed. After the packages and host
  steps, sudo-rs's diversions and the su override among them, a sweep made due
  passed too.
- Not run: on the Pi, the standby or a VM, where a card reads far slower than
  the build machine's disk.

### age built from source (2026-12-25)

`tests/age.sh` built age and age-keygen with `tools/go/Containerfile` at the
pin, v1.4.0, with Debian's Go 1.27.5 from trixie-backports, through Go's module
proxy and its checksum database: 23 of 23, `tests/age-key.sh`
([above](#the-backups-key-pair-2026-12-25)) the last of them.

- The result held the two commands and nothing else, each static.
  `age --version` said v1.4.0, as `tools/host-packages.sh` reads it.
- age-keygen made a post-quantum key by default, `age1pq1` and 1952 more, which
  `tools/age_recipient.py` took. An archive encrypted to it had one header
  stanza, `mlkem768x25519`, and opened again with the key.
- `tools/age_recipient.py` refused an X25519 recipient, a post-quantum one with
  a character changed, its last one gone or a carriage return after it, a
  private key's line and a plugin's recipient, each with its reason, and any
  argument, as it reads its standard input alone.
- `tools/host-packages.sh media --check` in Debian 13 failed age missing and age
  at v1.3.0, naming `make packages` and the module, and passed the build in
  `/usr/local/bin`. For the gateway it failed age-keygen missing too, and passed
  both.
- `tools/host-packages.sh`, as `make packages` runs it, took the gateway's own
  list in the sandbox's box image, with age at its pin and age-keygen taken
  away, as on a Pi installed before. It built age-keygen alone, left age
  untouched and no image or container behind, and built nothing when run again.
- Not run: the same on a host. The test machine reached Go's module proxy
  through a proxy of its own, whose certificate each build was given.

### The tests' Debian image (2026-12-22)

On 2026-12-22 the tag's index was published again with its riscv64 build
alone changed. Its amd64 and arm64 manifests are those of 2026-12-18, byte for
byte, so the pin moved to the new index and each run below holds.

`debian:trixie`'s build of 2026-12-18, Debian 13.8 with 78 packages, in place
of that of 2026-11-23, taken before the three days the estate waits. It is the
image of each test below, of `tools/go/Containerfile` and of the sandbox's box.
It moves glibc from 2.41-12+deb13u5 to 2.41-12+deb13u6, OpenSSL's library from
3.5.9-1~deb13u1 to 3.5.10-1~deb13u1, zstd's to 1.5.7+dfsg-1+deb13u1, and
`login.defs` and `passwd` from 1:4.17.4-2 to 1:4.17.5-0+deb13u1. Each test ran
under Podman 4.9.3 on this build:

- `tests/sudo-rs.sh`: 94 of 94.
- `tests/ssh.sh`: 123 of 123.
- `tests/host-health.sh`: 34 of 34.
- `tests/proxmox-host.sh`: 240 of 240.
- `tests/proxmox-vm.sh --quick`: 69 of 69.
- `tests/data-disk.sh`: 58 passed, 0 failed and 1 skipped, as before.
- `tests/media-vm.sh`: 88 passed, 0 failed and 0 skipped, DKMS building
  NVIDIA's module for trixie's kernel.
- `tests/age.sh`: 17 of 17, age built afresh at its pin.
- `tests/sandbox.sh build`: the box's image, with every package
  `tools/host-packages.txt` names and age at its pin.

Not run: `tests/proxmox-vm.sh` whole, which boots each VM under QEMU.

### Debian's floors (2026-12-24)

On 2026-12-24, `tools/estate.py floors` against trixie, its point updates, its
security suite and its backports, on amd64 and arm64: sudo's floor was behind
trixie-security's 1.9.16p2-3+deb13u9 and was raised. That build undoes a
regression of deb13u7's, sudo failing where `libsss-sudo` is installed but sssd
is not running, by its changelog. The other 40 stood at the archive's newest
builds. Not run: the new build on a host or in a box.

On 2026-12-22, `tools/estate.py floors` against trixie, its point updates, its
security suite and its backports, on amd64 and arm64: sudo's floor was behind
trixie-security's 1.9.16p2-3+deb13u8 and was raised. Its three builds since
1.9.16p2-3+deb13u5 copy the environment even when it is empty, stop sudoedit at
`..` and fix CVE-2026-149763, CVE-2026-150135, CVE-2026-155918 and
CVE-2026-155025, by its changelog. The other 40 stood at the archive's newest
builds. Not run: the new build on a host or in a box.

On 2026-12-04, `tools/estate.py floors` against trixie, its point updates and
its security suite, on amd64 and arm64: openssl's floor was behind
trixie-security's 3.5.10-1~deb13u1, a security release of thirteen fixes, and
was raised. The other 38 stood at the archive's newest builds.

- In the gateway's box, openssl and libssl3t64 moved from 3.5.9-1~deb13u1 to
  the security archive's packages. Their hashes matched its index, whose
  signature verified against Debian's keys. Every use of `openssl` in the
  gateway's and the standby's scripts gave the same result on both builds. It
  made the secrets `setup.sh` writes, Dozzle's pair and the standby's
  certificate, and it read keys and certificates as `validate.sh` and
  `smoke.sh` do. Traefik agreed X25519MLKEM768 offered alone or beside X25519,
  as `smoke.sh` asks it, and served the wildcard. `tools/host-packages.sh
  gateway --check` then found Debian's 33 packages at or above their floors.
- On 2026-12-02, six of Podman's dependencies were newly floored. In the test
  host's image, `tools/host-packages.sh gateway --check` failed crun, conmon,
  netavark, aardvark-dns or podman taken from outside its package, an
  unconfined seccomp profile and `runtime = "runc"`, each by its path: 16 of
  16. Rootless, in the personal VM's image: 4 of 4.
- On 2026-12-07, with trixie-backports read too for OpenSSH alone, every one of
  the 42 floors, the three OpenSSH packages' among them, stood at the
  archive's newest build on amd64 and arm64.
- Not run: arm64's build or a real host's `make smoke`.

### The packages step on another release (2026-12-08)

The gateway's Pi, on Raspberry Pi OS's Debian 12 (bookworm), ran `setup.sh`.
The packages step wrote `bookworm-backports` and a pin for it, then found that
bookworm's archive offered none of the 35 packages at its floor, and listed
each. It now refuses any release but trixie before it writes anything. That
day, Raspberry Pi Imager's list offered the Pi 4 Raspberry Pi OS Lite (64-bit)
of 2026-12-05, on trixie, and bookworm's images only as Legacy.

- In a Debian 12 container with no network, holding the source and pin that run
  wrote and a pin written by hand, `tools/host-packages.sh gateway` and its
  `--sources` each exited 1 naming the release, having taken away the two files
  it wrote. The pin written by hand stayed, and nothing else was written: no
  CrowdSec key or source, and no `/var/backups/selfhost-apt`. `--check` printed
  one FAIL line naming the release.
- In Debian 13's container, `--check` named no release, and `--sources` wrote
  `trixie-backports` and its pin as before.
- Not run: on a Pi, or in Raspberry Pi OS's own images of either release.

### Raspberry Pi's keyring and apt's lock (2026-12-09)

The gateway's Pi, on trixie with Raspberry Pi's keyring 2021.1.1+rpt1, ran
`make setup`. apt refused Raspberry Pi's archive, whose key that keyring binds
by SHA-1, which apt 3.0.4's own policy refuses from 2026-02-01
(`/usr/share/apt/default-sequoia.config`). The step then failed on dpkg's lock,
which another apt held. Raspberry Pi's 2025.1+rpt1 binds the same key,
`CF8A1AF502A2AA2D763BAE7E82B129927FA3303E`, by SHA-512. Its trixie images of
2026-12-05 and 2026-12-09 ship it, and its archive keeps every keyring since
2016.

- In Debian 13's container, apt 3.0.4, with 2021.1.1+rpt1 installed and a
  trixie source for the archive: `apt-get update` printed the Pi's error and
  `--check` failed the keyring. With another process holding dpkg's lock for 15
  seconds, `--sources` installed 2025.1+rpt1 from its URL at the SHA-256 the
  script holds, saying once which process it waited on and for how long. The
  next `apt-get update` took the archive's lists, and `--check` passed it. A
  second run changed nothing.
- `sqv`, under apt's policy, refused the archive's signature with the 2021 key
  alone and accepted it with 2025.1+rpt1's, beside the 2021 file the upgrade
  leaves in `/etc/apt/trusted.gpg.d`.
- apt's own `DPkg::Lock::Timeout` waits for dpkg's lock but prints its waiting
  line once a second, so the step waits itself and keeps apt's at 60 seconds.
- On the Pi, the process holding the lock was `apt full-upgrade -y`, started
  the day before with no terminal. The step now refuses at once a holder older
  than an hour, naming its command and what to look at. In the container, with
  the limit lowered to 5 seconds, a holder of 1 second was waited for and one
  of 8 seconds was refused at once.
- Killing that upgrade leaves packages unpacked or half configured, which apt
  will not build on. In Debian 13's container, with `hello` unpacked by
  `dpkg --unpack` and not configured, `--check` failed it by name and the step
  refused, printing `dpkg --configure -a` and `apt full-upgrade`, and wrote no
  source. `--sources` still ran. After `dpkg --configure -a`, `--check` no
  longer named it. In `tests/sandbox.sh fresh`, every host's packages step
  passed the check on a clean box.
- Not run: on a Pi.

### The env step's questions (2026-12-09)

`setup.sh --only env` ran in a copy of the checkout with no `.env`, its Podman
a stand-in that listed no volumes, on a host routed by `eth0` on a /24.

- Driven prompt by prompt on a pseudo-terminal, the step showed the LAN it read
  and took the five answers. The Cloudflare token appeared nowhere in what the
  terminal showed, and was in `.env`, which stayed at mode 600. With every value
  set, the run went on and ended `Step 'env' done.`
- Fed all at once, it asked again after `Example.COM`, `not-an-email`, a token
  of five letters and a `WG_HOST` inside `DOMAIN`, and `SECURITY_CONTACT`
  defaulted to `mailto:` and `ACME_EMAIL`.
- With no terminal it asked nothing, wrote the LAN and paused after `env`,
  naming the five values still to set. Run again on a terminal over that
  `.env`, it asked for those five alone, and with four left empty it paused
  again, naming the four.
- A stand-in `ip` giving a route by `end0` on 192.168.1.0/24 wrote
  `PI_LAN_IP=192.168.1.57`, `ROUTER_IP=192.168.1.1` and
  `ADMIN_SUBNET=192.168.1.224/28`. The host's own route, on 192.0.2.0/24, which
  is not private, left the example's LAN and named its five keys as still to
  set.
- `validate.sh` on the `.env` the terminal run wrote passed every check of
  the five values and of the LAN's addresses. Seven firewall checks failed,
  each because 192.0.2.0/24 is not a private range, which the step now refuses.
- Not run: on a Pi, where `timedatectl` gives the zone, or through `make setup`
  to its end.

### The accounts step's offers (2026-12-24)

`setup.sh --only accounts` in a copy of the checkout, its two checks and two
commands stand-ins that logged each call and exited as each case set:

- With both checks passing, it said each account was closed and ran nothing
  else.
- With wg-easy's check failing and no terminal, it printed the check's words
  and skipped, naming the command. On a pseudo-terminal, Enter ran
  `wg-easy-totp.sh`, and `n` skipped it.
- With TOTP already on, the check's advice names no command, so the step
  printed it and asked nothing.
- With `wg-easy-totp.sh` failing, it still offered `akadmin`'s command and ran
  it on Enter, then failed, naming `--only accounts` to resume.
- A check that could not tell skipped, saying so, and `--dry-run` ran nothing.
- On 2026-12-25, with `account_offer` alone and a check whose words broke
  between `make` and `authentik-password`, as `authentik-password.sh --check`
  wrapped them before: the words were read as one line and folded at 74
  columns with the command kept whole, and the command ran. The operator's run
  that day had printed the words and offered nothing. The check now prints a
  line alone.
- Not run: the step against a live wg-easy and Authentik, whose checks ran
  apart from it (`akadmin`'s password by command).

### Every host's health checks at two minutes, and the Pi's radios (2026-12-12)

- `tools/estate.py check` read 60 health checks across the six directories,
  each with a startup check every 5 seconds and run every 120 seconds. A
  `start_interval` of 30 seconds and an interval of 60 seconds, each planted in
  the standby's Unbound, were failed by name.
- `tools/quadlet.py units` rendered the media VM's `vpn` profile from
  `tests/fixtures/media.env`. Each of its six containers carried
  `HealthInterval=2m0s` and a startup check every 5 seconds, gluetun's among
  them, and gluetun's unit still waits for it to read healthy.
- Not run: the VMs' and the standby's stacks under the new units, for which the
  gateway's timings below stand, and the radios' overlays on a Pi 4, as the
  sandbox's box has no `config.txt`.

### Health checks kept out of the journal (2026-12-12)

An isolated box of the media VM on Podman 5.4.2, with a container of Debian
13's image whose check ran every 2 seconds, first under Podman's defaults and
then with `healthcheck_events = false` in a drop-in under `[engine]`.

- Under the defaults, the journal took seven lines in 20 seconds, each a
  `health_status` event of `podman`'s and nothing else. With the events off it
  took none, the container still read healthy and `systemctl` still listed
  its check's timer.
- `podman wait --condition=healthy` returned 0 within one interval of the
  check's file appearing at 8 seconds: at 9 with the events on and 10 with
  them off. On a container whose check always failed, it ran until its
  20-second `timeout` stopped it (124), reading unhealthy.
- Podman's Docker-compatible API, read as Dozzle reads it, sent each check as
  `Action` `health_status` with the result in a `HealthStatus` field of
  Podman's own, never Docker's `health_status: healthy`, which Dozzle 11.6.2
  waits for (`internal/container/store_events.go`). Vector 0.63.0's
  `docker_logs` asks for `start`, `die`, `pause` and `unpause` alone
  (`src/sources/docker_logs/mod.rs`).
- `tests/sandbox.sh fresh media --steps packages,host` passed, its host step
  writing the file. `stack_conf_refuse_undone` refused a later drop-in that
  set `healthcheck_events = true`, naming it, and left be one that set it
  false beside a key of its own.
- Not run: a host's whole stack under the new file, the apps VM's rootless
  host step, which the sandbox skips on this machine's kernel, and any real
  host.

### Health checks at a server that never answers (2026-12-25)

A server that takes each connection and says nothing, as an app that has hung
does, and the checks' own command lines against it.

- Podman 5.4.2 in a box, with checks every 2 seconds and a timeout of 3, by
  curl, GNU's wget and busybox's. Without a limit of its own each check hung
  and its container read healthy, 0 failed in a row, for the 960 seconds
  watched, though busybox's gave up once, at its own 900. With the limit the
  units now give, each read unhealthy within 20 seconds and its failures went
  on being counted.
- Each check that hung held a `podman healthcheck run` of 45 MB, a conmon of
  2 MB and the client. Its container stopped as fast as one whose check ended.
- Started while the server was mute, and the server then let answer: with the
  limit the container read healthy 5 seconds later, and without it still
  starting after 60, its first check waiting on the old connection.
- `tests/stack.sh`, with a service whose check asks a socket that never answers:
  44 of 44, up naming it unhealthy with curl's own message. With
  `tools/quadlet.py` as it was, both of that service's cases failed, up naming
  it as starting. There a third failed too, of a service this leaves as it was,
  still stopping after 90 seconds on a machine under load.
- The clients, each in its own image on the build machine. With the limit
  `tools/quadlet.py` now gives, 2 seconds here, wget ended within 3.5 seconds
  in 12 images, busybox's on musl and GNU's among them, and curl within 2.5 in
  10. GNU wget's `-T` alone did not end it, as it tries 20 times, hence the
  `-t 1`.
- Clients that end by themselves: gluetun's in 4 seconds, `pg_isready` in 5,
  Traefik's in 11, `drill` in 18 and Uptime Kuma's in 29.
- Clients that do not: `valkey-cli ping`, 651 seconds and ended only with the
  server, `cscli lapi status`, over 5 minutes, `ollama list` and Dozzle's, both
  still running after 130 seconds. Node's `fetch` gave up at 307.
  `valkey-cli` and `ollama` now run under `timeout` and each `fetch` under a
  signal of its own. Dozzle's image holds nothing that could end its check.
- `timeout` in CrowdSec's container, whose PID 1 is CrowdSec: ten checks left
  ten processes named `timeout` in state Z. With `pids.max` lowered to 34, the
  third check failed as it could start no thread, the ninth left no room for
  another exec, and a burst of requests then ended CrowdSec with SIGABRT.
  Through wget at `/health` ten checks left none. Ten checks beside Valkey's
  `tini` and five beside Ollama, whose `timeout` is not BusyBox's, left none
  either.
- `tools/estate.py check` failed the ten lines of the stacks before the change
  that could wait for ever, by name, and passed the tree.
- Rendered from the fixtures before and after, 39 units differ, each in its
  health command alone.
- Not run: the clients of 14 images that were not at hand, among them janitorr,
  Linkding and Ghostfolio, and any host.

### Health checks at two minutes (2026-12-09)

The gateway's stack in an isolated sandbox box with 4 vCPUs on Podman 5.4.2,
under the units of the stacks before the change and after it.

- Ten runs of each check by `podman healthcheck run` inside the box took 91 to
  118 ms of CPU each, CrowdSec's 332, where `podman exec` of `true` alone took
  139. Times the runs a second, the eleven checks came to 43 ms of CPU a second
  at the old intervals and 12 at two minutes.
- Measured at rest, the old checks added 36 ms of CPU a second over three
  minutes. The new ones, Traefik stopped, since it restarts without its plugin
  there, and Unbound's check stopped, added 4 over six minutes, within what the
  rest of the stack varies by.
- Every unit was stopped and `gateway.target` started, and the time from that
  to each container reading healthy noted:

| Container                              | Old units | New units |
|----------------------------------------|-----------|-----------|
| AdGuard Home                           | 1.4 s     | 2.6 s     |
| AdGuard's theme                        | 1.4 s     | 1.4 s     |
| security.txt                           | 2.6 s     | 2.6 s     |
| Postgres                               | 23.2 s    | 1.4 s     |
| Authentik's server and worker, started | 23.2 s    | 2.6 s     |
| Dozzle                                 | 32.1 s    | 7.2 s     |
| Vector                                 | 34.2 s    | 8.3 s     |
| Homepage                               | 35.4 s    | 9.4 s     |
| Uptime Kuma                            | 61.4 s    | 7.2 s     |
| CrowdSec                               | 96.3 s    | 68.9 s    |

- Unbound, which cannot recurse in an isolated box, read unhealthy under the old
  units and starting under the new, and the stack step's wait named it so after
  600 seconds. Twenty minutes after its start, `smoke.sh` failed with
  `containers running but unhealthy: gw-unbound(starting for 20 min)`.
- At rest, the proportional set sizes were Authentik's server 382 MiB, its
  worker 154 and its Postgres 75, Uptime Kuma 165, Homepage 153, CrowdSec 106,
  Vector 90, Dozzle 47, Squid 37, AdGuard Home 27 and Unbound 17. The box used
  1.6 GiB in all, Traefik stopped.
- Not run: the Pi.

## The network and the firewall

### The order check's caches (2026-12-19)

`validate.sh`'s check of the firewall's rule order, before and after it kept
each rule's parsed addresses, ports and coverage for every packet that asks,
on the fixtures' rendered `gateway.nft`:

- The check took 4.5 to 5.4 seconds before and 1.5 to 2.2 after, on this
  host.
- Both gave the same output, byte for byte, on the file as rendered and on 12
  mutations of it: rules deleted, drops turned to accepts, an accept put first
  and a chain's policy turned to accept. Eight of them failed it.
- Not run: on the Pi.

### The rendered firewall, walked in namespaces (2026-12-25)

`gateway.nft` with failover on, rendered from the fixtures, was loaded into
network namespaces standing for the Pi, the LAN and what the router routes, a
DMZ host, a WireGuard peer and each container on its bridge, with stand-in rules
for netavark's translation and masquerade. From 29 sources, each VM, the standby
and a container on each bridge among them, 816 connections were opened before
the last change to the rules and after it.

- The four VMs and the standby lost a DMZ host's 22 and 8080. LAN devices, the
  admin range and Proxmox kept them.
- AdGuard, Unbound and CrowdSec lost Proxmox, the media VM, a television, an
  appliance on the IoT network, a work laptop, the standby's 53 and the DMZ
  host. AdGuard and Unbound lost the standby's 3443, which the sync kept. A
  socket AdGuard bound to its `gw_edge` interface had reached all of them but
  3443, and was refused them as well.
- A container on `podman0` lost the router, at its LAN address and its shared
  one.
- Nothing else changed: the internet, the published ports, Traefik by `gw_edge`,
  Dozzle, the DDNS updater, the IoT, work and guest networks and the peer.
- Of 29 faults planted in the rules, among them a drop removed, moved below the
  accept, narrowed to a protocol, a range, an interface or one of AdGuard's
  addresses, and the sync's grant widened to its bridge, each failed the walk in
  `validate.sh`.
- Not run: IPv6 from the DMZ, on the Pi, with the router, a real DMZ host or a
  household peer.

### Broadcast and multicast unlogged on every host (2026-12-25)

Each of the six hosts' tables, rendered from its fixture, was loaded with nft
1.1.3 into a network namespace of its own, with a second one standing for the
LAN. That sent each 13 packets as discovery does, to 255.255.255.255, the
subnet's broadcast address and 224.0.0.1, an IGMP query among them, then opened
a connection to a port nothing serves.

- As the chains were, the 13 took all five lines the log's limit lets through
  at once, and the connection was dropped with none.
- As they are, the 13 were dropped with no line and the connection was logged,
  on all six.
- A DHCP answer sent by broadcast reached port 68 on the four VMs both times.
- `tools/estate.py check` failed each of 11 faults planted in the apps VM's and
  the Pi's templates: the drop missing, an accept between the last three rules
  or after them, and eight with some of the ending inside a render guard. It
  passed seven of those eight before it read the guards.
- Not run: IPv6 at the Pi's, the standby's and the runner's tables, which the
  build machine's kernel lacks, so neighbour discovery above the drop is read
  there. The other three VMs' met it in a guest (`apps/docs/records.md`, The
  IPv6 check through the VM's own firewall). No table was loaded on a host.

### The client check from the work network (2026-12-25)

`client-check.sh` run from a client in a network namespace, with AdGuard Home
v1.0.3 holding what `adguard-filters.sh` gives it for `WORK_SUBNET`, a listener
at every port the script tries and a firewall that refused them all.

- From the work network it passed, where before it failed as behind a box still
  NATting. Then each of these failed by name: a lease from another server,
  another gateway, Squid's port and the router's page open, and AdGuard without
  the network's rules. With no `work.txt` beside the script, the names it
  refuses were counted as not checked.
- From the IoT network it said what it had, but for the wording of three lines,
  and from the LAN exactly what it had.
- Not run: from a device on the work network, which is not built.

### AdGuard's 53 from outside the private ranges (2026-12-02)

In scratch namespaces, with the fixture's rendered `gateway.nft` and 53 on
`PI_LAN_IP` DNAT'd to AdGuard as netavark does it.

- The LAN and a routed private segment were answered over UDP and TCP. The
  internet and the carrier's shared range were not. The same rules without the
  drop answered all four.
- Five faults each failed `validate.sh` on the failover fixture. Four moved the
  drop: removed, below the bridges' accept, narrowed to `lan_nets` and widened
  to every source. The fifth removed `iot_forward`'s grant.
- Not run: on the Pi.

### What a WireGuard peer reaches (2026-12-03)

Read in wg-easy 15.5.0's bundle and migrations: an enabled peer's allowed IPs
are its own /32, a disabled peer is left out of `wg0.conf`, and the file is
written from the database at each start.

- On a kernel, with `wg0` a veth and the rendered ruleset loaded in namespaces,
  61 of 68 connections went as wanted and the other 7, all IPv6, could not run.
  A peer reached Traefik, AdGuard and the internet. It reached no LAN host,
  Squid, DMZ host, Authentik server, SSH on the Pi, wg-easy's API, VM or other
  peer.
- A packet sent as another peer's address passed. Only WireGuard's allowed IPs
  refuse it, and `wg-easy-config.sh --check` now holds them.
- That check, on a database from 15.5.0's migrations and a stand-in `podman`, in
  11 cases: a peer given another peer's address, an IPv6 range or a LAN range on
  `wg0` failed it. Idle peers were named, and failed reads were noted as
  unverified.
- Each of five faults planted in the firewall's WireGuard drops failed
  `validate.sh`'s walk.
- Not run: on the Pi, with a real peer or with any IPv6, which this kernel
  lacked.

### wg-easy's routing table (2026-12-22)

wg-easy 15.5.0 ran on wireguard-go with `NET_ADMIN` alone, in a pod whose
network namespace outlived it and whose `src_valid_mark` was 1, as
`host-prep.sh` sets it on the Pi. `podman stop` and `podman start` stood in for
`systemctl`.

- Seeded, the routing table was `auto`. A peer given `0.0.0.0/0` in Server
  Allowed IPs, then Restart Interface, added two rules for table 51820 and a
  default route through `wg0` there, and `ip -4 route get 1.1.1.1` named `wg0`.
  `--check` as it stood failed that peer only as a disguise, and one given
  `1.1.1.0/24` instead, routed through `wg0` in table `main`, it only noted.
- After each start, wg-easy's own `wg syncconf` cleared `wg0`'s fwmark, which
  exempts WireGuard's own packets from table 51820. `wg-quick down` then left
  the rules, and each Restart Interface added two more.
- `--check` now fails the table and each route through `wg0` outside the tunnel,
  in any table: `0.0.0.0/0` in table 51820, `1.1.1.0/24` in `main`, a numbered
  table and a route added by hand with the table `off`. With wg-easy stopped, it
  noted the routes as unread.
- The converge, with admin's TOTP on and off, set the table to `off` while
  wg-easy was stopped, and on a fresh install did so in the restart that emptied
  the seeded hooks. `1.1.1.1` then went by `eth0` and `wg0` held only its own
  range's route. The peer handshook and reached the UI through the tunnel.
  wg-quick's rules stayed, sending nothing anywhere. A second run changed
  nothing, and with no Server Allowed IPs and TOTP on, `--check` was clean.
- Under wireguard-go, which shares node's process group, `dumb-init` passed the
  stop's SIGTERM to it too, so wg-easy's own `wg-quick down` met no `wg0` and
  left the rules though the fwmark was set.
- Not run: on the Pi, whose kernel WireGuard keeps `wg0` through that signal,
  with IPv6 or with a peer away from home. The cleared fwmark should cut such a
  peer off.

### wg-easy's first start (2026-12-25)

In an isolated box of Debian 13 with the whole gateway up, wg-easy's volume was
made anew and `setup.sh` went on from the stack step. The seeded hooks fail
there as on the Pi. This kernel has legacy iptables, which the unit's
`NET_ADMIN` alone does not open, and the Pi's has none.

- As it stood, the step failed after 96 seconds with all else up. wg-easy had
  exited at each of six starts, at the seeded hooks' iptables, and `up` gave it
  up. The steps after it, the vpn step that empties the hooks among them, never
  ran.
- With `wg-easy-config.sh --first-start` ahead of `up`, over the hooks that run
  had left, the step passed. On a new volume it passed too: 23 seconds after
  wg-easy's first start its hooks were empty, its routing table was `off` and it
  was starting again, with `wg0` up from then on. No other container was started
  again for it.
- Once more, it said nothing of wg-easy and started nothing.
- From a new volume, each of the 16 steps from the stack step on passed, with
  wg-easy's TOTP turned on in the accounts step, and `--check` was clean.
- `tests/wg-easy.sh` passed its 25 cases on wg-easy 15.5.0, and each of six
  faults planted in the script or the step failed it.
- Not run: on the Pi, or after a restore onto a new card.

### The endpoint's address, `make wan` (2026-12-11)

On a Debian 13 test host behind a provider's NAT, with no `.env`:

- Four services gave the WAN address. Here they disagreed, the connection
  leaving by several addresses, and the note named each. A `ROUTER_WAN` among
  them passed, as did a `WG_HOST` that resolved to any of them.
- With `ping` stood in for, four paths: a hop in `100.64.0.0/10` after the
  router failed as carrier-grade NAT, a private hop was a note, public hops
  passed, and no answer after the router was a note.
- `ROUTER_WAN` in `100.64.0.0/10`, private and another public address each
  failed with its own remedy, and one malformed stopped it at exit 2.
- `WG_HOST` with no record and one that resolved elsewhere failed, and one at a
  Cloudflare address failed as proxied. With `dig` stood in for, an AAAA record
  failed as well.
- Not run: on the Pi, behind a real carrier-grade or double NAT, or with a real
  `ping` meeting a router's time-exceeded reply.

### `${WG_HOST}`'s record held DNS-only (2026-12-25)

`tests/wg-record.sh` against a stand-in for Cloudflare's API on a loopback
port: 19 of 19. The stand-in held two zones, one inside the other, and refused
any token but the one it knew.

- A proxied record and its duplicate, one named in capitals, were set
  DNS-only in the zone nearest the name, each write `proxied` false and
  nothing more. The AAAA record of the name, 150 other records and the outer
  zone's record of the name were left as they were. The records were read
  across two pages.
- A second run said both were DNS-only and wrote nothing. A record DNS-only
  already was said to be, and a name with no record yet left to the updater.
- With no token nothing was sent. The token travelled in the header alone and
  was never printed.
- A CNAME holding the name exited 1 with its target named, where the updater can
  make no A record. So did a token refused, a name in no zone the token reads
  and an empty `WG_HOST`. Answers of 429 and 500 exited 2 with nothing written.
  A redirect was not followed. An API in clear off the host was refused before
  anything was sent, and an API out of reach exited 2.
- Not run: against Cloudflare itself, or in the vpn step on the Pi.

### Post-quantum WireGuard and TLS (2026-12-01)

- wg-easy 15.5.0, read: each new peer's preshared key comes from `wg genpsk` and
  is carried as `PresharedKey` on both sides, and its database column is
  `NOT NULL`.
- `wg-easy-config.sh --check`, on a database from 15.5.0's ten migrations, named
  two peers sharing a key, one with none and one whose key was not a key.
- Traefik v3.8.0 with `tls.yaml.tmpl`'s options, asked from OpenSSL 3.5.9,
  agreed X25519MLKEM768 offered alone and preferred it to X25519 offered beside
  it. Go 1.27.4's default leads with the hybrid, and a `curvePreferences` list
  narrows that default, so `validate.sh` fails a list that does not lead with
  it.
- Not run: wg-easy's interface, for want of the WireGuard module. `make smoke`'s
  probe on the Pi has not run either.

### The heartbeat's check made from a key (2026-12-07)

`tools/healthchecks.py`, which both hosts' heartbeat step runs, against
healthchecks v5.0.3's upstream image with `PING_ENDPOINT` at
`https://hc-ping.com/`, under Podman 4.9.3 on Ubuntu 24.04.5 and Python 3.13.
Two projects, one with two email integrations and one with none, each held a
read-write and a read-only key made as healthchecks makes them:

- Neither value set, `HEARTBEAT_URL` set, and both set: nothing was sent and
  `.env` was unchanged. The last named the key unused.
- A read-only key and a key of the wrong shape were refused before anything was
  sent. A key of the right shape that no project holds was refused with 401, and
  `.env` stayed as it was.
- On the project without integrations it made `gateway heartbeat` with a period
  of 300 s, a grace of 600 s, any method, its filters off and no integration,
  and said so. It wrote the ping URL and emptied the key in one write, keeping
  the file's mode. On the other project it made the check with both
  integrations, and the standby's `standby heartbeat` beside it.
- With the check's period, grace, methods, filters, manual resume and
  integrations changed by hand, a run with the key found it by name, set each
  back and stored the same UUID. A POST to the instance's `/ping/` with the
  stored UUID counted on that check.
- At the plan's check limit healthchecks answered 403 and nothing was made. With
  nothing listening, the step warned and the run went on.
- From a stub server, 500, 429 and a reply broken off midway warned. 400 and a
  redirect failed, the redirect unfollowed, so the key reached no other host. An
  http ping URL, one ending in `/fail`, a period not kept, a reply that was not
  JSON and a JSON list each failed with nothing stored.
- With `.env`'s directory mounted read-only, the check was made and the run
  failed saying so. The next run found the check and stored its URL.
- `HEALTHCHECKS_API` over http to a host other than this one was refused before
  anything was sent.
- Through each `setup.sh`, `--only heartbeat` made or found the check, warned
  and finished when healthchecks did not answer, and failed with its resume line
  on a wrong or read-only key. `--dry-run` and the gateway's `--reload` ran it
  as they run the other steps.
- Each `validate.sh` failed a read-only key and one of the wrong shape, noted a
  key beside `HEARTBEAT_URL` as unused and noted a key with `HEARTBEAT_URL`
  empty as the step's to use.
- Not run: against healthchecks.io itself, which needs an account's key, on the
  Pi or the Zero, or a timer pinging the stored URL.

### ntfy, where every alert goes (2026-12-23)

ntfy v2.38.4 at its pin, run as `stacks/observability.yaml` runs it, under
Podman 4.9.3: UID 2586, a read-only root, every capability dropped,
`no-new-privileges`, the rendered `server.yml`, `config/static/ntfy/start.sh`
as its entry and the two passwords as root's files of group 2586, mode 0440.
It had no network, and each request came from inside its namespace.

- It started healthy, `/v1/health` answering `{"healthy":true}`. `estate`
  published to `alerts` and `household` and was refused another topic (403)
  and every read (403). `reader` read both and was refused every publish
  (403). An anonymous request was refused (403), a wrong password (401) and
  a sign-up (400).
- A password in the URL's user part, given to curl's configuration on
  stdin, and Kuma's form, a Basic header to `ntfy:8080` with no user part,
  were each taken.
- No line of its log held a password or a hash. `/proc` showed UID and GID
  2586, no capability effective or permitted and `NoNewPrivs` 1. A write to
  its root was refused.
- A password changed in its file was in force after a restart, the old one
  answering 401. An empty file stopped the start with exit 1, naming it.
- Each publish made a poll request to `NTFY_UPSTREAM`, refused here for
  want of a network. It named the message's ID and a SHA-256 of the topic's
  URL, never the message.
- `scripts/ntfy-setup.sh`, on a copy of the fixture with the four keys emptied,
  made both passwords, 24 letters and digits, and pointed both URLs. A second
  run changed nothing. It left a third party's `ALERT_URL`, saying so, and
  replaced a stale password. With `DOMAIN` still `example.com` it changed no
  URL. `.env` kept mode 0600.
- Uptime Kuma's notification, from `scripts/uptime-kuma.sh`'s own code: the
  Pi's URL, `:443` or not, went to `http://ntfy:8080/alerts` with a Basic
  header. ntfy.sh's went as it was, with none. Another service's user part
  became a header, decoded. Kuma 2.5.13 holds axios 0.32.0, whose
  `lib/adapters/http.js` drops a header given beside a user part, so the
  user part is taken out of the URL.
- The heartbeat's test of `ALERT_URL` took the Pi's ntfy with a user part,
  without one and at `:443`, and not `xntfy.<domain>` or ntfy.sh.
- `validate.sh`'s ntfy checks failed, each by name, empty passwords, a
  short one with a `$`, the same password twice, an `http:` relay, a stale
  password, the wrong topic, `reader` as publisher, an `http:` URL and
  `?auth=`. They noted an empty relay, another service's URL and no URL.
  The standby's `validate.sh` failed an `ALERT_URL` under `DOMAIN`.
- `tests/validate.sh --strict`: no FAIL, and each host's notes on checks
  this machine cannot run, as before.
- `tests/proxmox-host.sh`: 249 of 249, as The Proxmox host's script says.

Not run: ntfy on the Pi behind Traefik, the phones' apps and an iPhone woken
through ntfy.sh. The heartbeat's probe on a Pi. Kuma's notification from a
running Kuma.

On 2026-12-23, v2.39.0, read against v2.38.4 and taken before the three days the
estate waits. It adds a register of Firebase devices, links to terms of service
and an administrator's call for a primary address, moves clustering out of its
trial under new names and is built with Go 1.27.5. Every option `server.yml`
sets is still read, and the poll request still names only a message's ID and a
SHA-256 of its topic. Run as above, with no network: v2.38.4 made both
databases, then v2.39.0 started healthy on them in a second, moving the user
database from schema 11 to 13 with two additions. v2.38.4 started again on
schema 13, saying that is newer than it knows but backwards compatible, and
v2.39.0 once more. Under each the passwords were taken from their files,
`estate` published to `alerts` and `household` and was refused another topic and
a read (403), `reader` read both and was refused a publish (403), and an
anonymous publish was refused (403) and a wrong password (401). No line of the
last start's log held a password or a hash.

On 2026-12-25, ntfy v2.39.0 behind Traefik v3.8.3 on the rendered routes. A
token made as `reader`, sent as its web app sends it in `?auth=`, opened a
WebSocket on `/alerts/ws` through `ntfy-token`, which carried a message `estate`
then published, and neither Traefik's access log nor ntfy's own held the token.
`?authorization=` and a percent-encoded key wrote no line either, and `?Auth=`,
which ntfy does not read, was logged as on any route. `validate.sh` failed by
name the router with its access log on, its rule on `auth` alone and its monitor
without it. Not run: a browser's web app itself.

On 2026-12-25, the Pi's own alerts with Traefik, AdGuard and every resolver
gone: the scripts on Debian trixie beside ntfy v2.39.0 alone on a network of its
own, with the fixture's `ALERT_URL`. Sent to its name, `alert.sh` could not
resolve it at any of four tries, exited 1 and left ntfy nothing. Sent as
`scripts/alert-url.sh` has it, `alert.sh` exited 0 and `reader` read the message
with its title, priority and tag, and so did `crowdsec-summary.sh` for a ban,
with a stand-in for `podman`. No command line of curl's held the password.
`heartbeat.sh` named ntfy once it was stopped and not before. `validate.sh`
failed by name an address that is not ntfy's, planted in the script and in the
stack. Not run: on a Pi.

### The email aliases' routing and sending (2026-12-23)

`tools/email-aliases.py` against a stand-in for Cloudflare's API on a loopback
port (`../tests/email-aliases.sh`), under Python 3.13. The stand-in held what
Cloudflare holds and refused what its API reference says it refuses: a forward
to a destination not verified (400, code 2054), a rule without exactly one
matcher (422, code 2007), a token it did not know (403), and on Email Sending's
paths any token but the sending one. All 190 cases held:

- With `EMAIL_ALIAS_DOMAIN` empty, setup and check sent nothing. A domain that
  is no domain, a mailbox at the alias domain, under it or of two addresses, a
  catch-all other than the three, an empty token, one holding a space and an
  http API base off this host were each refused before anything was sent.
- A first setup started routing on the zone, naming the domain, turned
  subaddressing on and made the mailbox a destination, saying a link was sent.
  It set no catch-all and no rule while the destination waited, and `add` was
  refused. Every request carried the token as a bearer header, and no output
  held it.
- Once the mailbox was verified, a second setup set the catch-all to forward and
  made a rule for security.txt's contact and one for `ACME_EMAIL`. A third
  wrote nothing.
- `add` made a named alias with its note, a random one of ten letters and digits
  and put a burnt one back. `burn` made a drop rule keeping the note, and burnt
  a name never made. A second run of each wrote nothing. Both refused the
  gateway's own addresses, a malformed name, another domain and an alias on
  another mailbox.
- `list` showed each alias with its state and note. `check` passed six lines
  naming no alias and no mailbox. It failed a catch-all changed by hand, which
  setup put back, and a burnt security.txt contact, which setup failed too.
- A new mailbox took the catch-all and left the aliases, saying how to move
  them. `--move` moved all five, the burnt one staying burnt, and a second run
  wrote nothing.
- `drop` and `reject` each set the catch-all, and burnt aliases stayed burnt
  through both. A status not ready just after routing started was said and
  passed, and failed a later run. A catch-all answered 404 read as refusing,
  and setup set it.
- With the stand-in holding the mailbox with capitals and matching spelling
  exactly, the catch-all and a new alias named it as the account does.
- 121 rules were read across three pages of 50, another domain's left out.
  403 exited 1, 429 and 500 exited 2, a redirect was refused unfollowed and a
  closed port exited 2.
- With `EMAIL_SEND_FROM` set, a sender outside the domain, one with two dots in
  a row, a sending token equal to the routing token or empty, 501 members'
  addresses, a members' file that could not be read and a repeated `--members`
  were each refused before anything was sent. With it empty, `--members` was
  read and nothing sent to Email Sending.
- A first setup started Email Sending for the domain, turned its copies off,
  gave the sender an alias forwarding to the mailbox and made each new member's
  address a destination once, in lower case, leaving out one at the domain and
  a line that was no address. It counted one verified, none waiting and two
  added, and printed no member's address. Every request to Email Sending
  carried the sending token, and every other the routing token. A second setup
  wrote nothing and counted two waiting.
- `check` passed Email Sending, noted two of three addresses not verified, the
  one at the domain and the odd line, naming none, and once each was verified
  passed the members read from a file. It failed sending turned off, the
  copies kept and sending never set up, and setup put each right with one
  request. The domain was found on the third page of 46 sending domains, 20 to
  a page, and a sending token the stand-in refused exited 1, naming it and the
  permission it needs.

Beside it:

- `smoke.sh`'s block alone, with `dig` and the tool stubbed: Cloudflare's three
  MX hosts passed. A second provider's beside them, none, NXDOMAIN and SERVFAIL
  failed, and REFUSED and no reply skipped. The tool's lines became OK, FAIL
  and note, an unknown one failed, its exit 2 skipped and its exit 1 failed
  with the message on one line.
- On 2026-12-22, `validate.sh` on planted values passed the aliases on, and
  failed a mailbox under the domain, a catch-all of `bounce`, a token equal to
  `CF_DNS_API_TOKEN`, a token with no domain, placeholders and malformed
  values. Off, it passed.
- `validate.sh`'s recovery block alone, on planted values: on passed, as did a
  sender in capitals. A sending token with recovery off, a sender with the
  aliases off, at another domain, at a subdomain, with two dots, with no local
  part or of two addresses failed, as did a token missing, holding a space or
  equal to the routing, DNS or DDNS token.
- `make alias` passed a note holding quotes and backticks as one argument, and
  took no `NAME` from the login shell's environment. On 2026-12-22, a note of
  ``a $x $(id) `id` it's "q" $$ \ end`` and a name of `o'x$y` each reached the
  tool as typed, and `$(shell ...)` in a note ran nothing. Neither was in the
  recipe's environment.
- `../tests/validate.sh --strict`: no FAIL, and each host's notes on checks this
  machine cannot run, as before.

Not run: against Cloudflare itself, which needs an account's token and a zone,
a message sent through an alias or by Email Sending, and the step on the Pi.

### wg-easy's TOTP and password by command (2026-12-07)

`make wg-easy-totp`'s script, against wg-easy 15.5.0 at its pin, seeded from
the fixture's `.env` as the stacks seed it, under Podman 4.9.3 on Ubuntu
24.04.5, with qrencode 4.1.1, the upstream release Debian 13 carries. That
kernel has no WireGuard module, so `wg0` ran on the image's wireguard-go. A
driver on a pseudo-terminal answered as the operator would, with codes from the
key the script printed:

- With its output not a terminal, it refused and changed nothing.
- On a fresh install it ran `wg-easy-config.sh`, printed the key as a QR code
  and as text, took a code, printed a password of 32 characters and turned TOTP
  on. zbarimg read the QR code, redrawn as an image with a dark terminal round
  it, as the `otpauth` address of the key printed as text, which was the key
  wg-easy stored. The new password answered `TOTP_REQUIRED`, and a code from
  that key then signed in. `WG_ADMIN_PASSWORD` was refused, and
  `wg-easy-config.sh --check` and `--check-password` passed. A second run said
  TOTP was on and changed nothing.
- Five codes the key does not give were refused here, one by one, and the run
  ended with TOTP off and the password as it was.
- With the password changed by hand after the install's `wg-easy-config.sh`,
  it asked for the password, refused one too short for wg-easy's schema and
  went on with the right one. Three wrong ones ended it with nothing changed.
  Where wg-easy also differed from `.env`, `wg-easy-config.sh`'s login was
  refused, and the run stopped before any change with that script's repair.
- With `gw-wg-easy` stopped, it said so and changed nothing.
- `wg-easy-config.sh --check-password` named `make wg-easy-totp` while the
  install's password opened the account with TOTP off, and the UI's Password
  page once TOTP was on with that password unchanged.
- Through a proxy that refused the first confirming code, it asked for a fresh
  one and finished. Refused three times, it left TOTP off and the password it
  had printed in place. A second run given that password printed a new key and
  password and finished, and the first password was then refused.
- The first version took wg-easy's 400 for a password under 12 characters as
  wg-easy failing, and stopped. It now counts as a wrong password.
- Not run: on the Pi, under the stacks' units, with a phone's authenticator app
  or through Traefik's route.

### The geoblock's list (2026-11-30)

`download.db-ip.com` served `dbip-country-lite-2026-11.csv.gz`, 4,623,153 bytes,
in 0.7 seconds with `geo-allow.sh`'s own curl flags. Its builder made
Australia's set in 0.67 seconds: 12,277 IPv4 prefixes in 207,781 bytes. Loaded
in a scratch namespace with `geo.nft` rendered, it refused 8.8.8.8 and admitted
1.1.1.1 and 139.130.4.5.

On the Pi on 2026-12-11, the schedule step's first run built 12,477 prefixes
from the list for 2026-12, and `make smoke` found them in `geo_allow` (The
Pi's install under Podman). Not run: its restore at a boot, and a handshake
from abroad.

### The robot vacuum's rules (2026-11-20)

AdGuard Home v1.0.0 on one bridge standing in for the IoT network, the robot and
a phone at addresses of their own, and an upstream answering Roborock's names
with CNAMEs for AWS load balancers.

- With `IOT_VACUUM_HOST` set, `adguard-filters.sh --rules` added its block after
  the operator's rules. The robot was refused a name outside `vacuum.txt` and
  answered each name in it, CNAMEs included. The phone was answered every name.
- A block edited by hand failed `--check` and was replaced. With
  `IOT_VACUUM_HOST` emptied, the block went and the operator's rules stayed.
- Not run: against a Roborock.

### The work network's rules (2026-12-09)

AdGuard Home v1.0.2 on two bridges standing in for the work network,
`192.168.40.0/24`, and the LAN, one client on each, with `WORK_SUBNET` naming
the first and `IOT_VACUUM_HOST` set beside it.

- `adguard-filters.sh --rules` wrote the vacuum's block and the work network's,
  and made the *Work network* client. `check_host`, asked as `192.168.40.3`,
  found a name under `svlive.serraview.com` refused by the block's rule and
  every other name excepted. Asked for anyone else, it found the first name
  untouched. A second run changed nothing, and `--check` passed.
- On the wire, busybox `nslookup` from `192.168.40.23` got `0.0.0.0` for
  `acme-svlive.svlive.serraview.com` and an answer for `ads.example`, which a
  household rule refuses. From `192.168.77.23`, on the LAN bridge, it got the
  reverse. The query log held the LAN client's lookups alone.
- Four faults, each failed by `--check` and put right by the next run: the
  client's settings edited, the block deleted, the range given to another
  client first, which the run named and left alone, and `WORK_SUBNET` emptied,
  after which the run removed the block and the client.
- Not run: against SVLive on a Windows laptop.

### The household's blocked topics (2026-12-09)

AdGuard Home v1.0.2 at its pinned digest, with a stand-in serving the topics'
lists and Badware risks as downloaded that day, and a DNS stub. `TV_HOST`,
`IOT_VACUUM_HOST` and `WORK_SUBNET` were set, the operator's own rules held
`||operator-own.example^` and `@@||samsungads.com^`, and Roblox was blocked on a
schedule pausing it early on Sundays.

- With `.env.example`'s `tiktok,dating,gambling`, `adguard-filters.sh --rules`
  added the three lists, set ten services in Roblox's place with the schedule
  kept, and wrote the television's block beside the vacuum's and the work
  network's. `check_host` found each service's own address refused,
  `tiktok.com`, `tinder.com` and `betano.com` among them, and `facebook.com`,
  `reddit.com` and `x.com` answered. The television was refused its 19 names
  despite the exception for `samsungads.com`, and nobody else was touched. A
  second run changed nothing, and `--check` passed.
- Four faults at once, each failed by `--check`: Roblox ticked on the page, the
  dating list disabled, the television's block edited and an exception for
  `tiktok.com` among the operator's rules. The next run put the first three
  right and failed on the fourth, naming the exception, which is the operator's
  to remove.
- A schedule pausing the services at the time of the run: `--check` and the
  reload each noted the five addresses that no list holds, `tiktok.com` among
  them, and passed.
- `ADGUARD_BLOCK` moved through `tiktok,dating`, `adult,roblox`,
  `tiktok,fortnite` and empty, then left `.env`. Each move disabled the lists of
  the topics no longer named and added or enabled the rest. `fortnite`, which
  v1.0.2's catalogue lacks, changed nothing, and the run named the catalogue's
  groups. Left out, the value was `.env.example`'s.
- Offline, `topics.tsv` with a list `filters.tsv` also names, a row short of its
  columns and a topic twice were each refused. `make validate` refused `TV_HOST`
  at the Pi's address, at the vacuum's, outside both subnets and inside
  `ADMIN_SUBNET`, noted it on the IoT network, and refused
  `ADGUARD_BLOCK=tiktok,TikTok`.
- Not run: against a Samsung television, on the Pi or with the lists from their
  own hosts.

### The services the household does not use (2026-12-25)

AdGuard Home v1.0.3 at its pinned digest, in a scratch container, its wizard
completed through the API.

- Its catalogue held 142 services in 12 groups, each of the 52 asked for among
  them by its ID. The resolver `adguard-filters.sh` runs at a reload took
  `.env.example`'s new line against that catalogue: 62 services, the topics'
  ten and the 52, and an address to probe for 61 of them. Valorant's rules
  name no whole host, so it has none.
- `PUT /control/blocked_services/update` with the 62 answered 200, and
  `/control/blocked_services/get` held exactly those. `check_host` refused each
  of the 61 addresses as a blocked service, and resolved `facebook.com`,
  `reddit.com`, `x.com` and `steampowered.com`.
- Spot checks: `ai.meta.com`, `qq.com`, `grok.com`, `plex.tv`, `tidal.com`,
  `samsungtvplus.com` and `valorant.secure.dyn.riotcdn.net` were refused.
  `graph.oculus.com`, `www.meta.com`, `weixin.qq.com`, `riotgames.com`,
  `www.samsung.com` and `www.youtube.com` resolved.
- SearXNG's `searx/settings.yml` at its pinned commit turns its Bilibili,
  Flickr, iQIYI, Odysee and Grokipedia engines off.
- Not run: `make reload` on the Pi, the topics' lists or the television.

### The topics of names files (2026-12-14)

AdGuard Home v1.0.2 at its pinned digest, with `TV_HOST`, `IOT_VACUUM_HOST` and
`WORK_SUBNET` set, the operator's own rules holding `||operator-own.example^`
and a comment, and `ADGUARD_BLOCK=delivery,ps5_updates,roblox`. AdGuard reached
no list's host, so no topic of a list was named.

- `adguard-filters.sh --rules` set Roblox's service and wrote the topics' block
  of 58 names after the vacuum's, the television's and the work network's.
  `check_host` found each name refused the household under `probe.`, and the
  first answered for `192.168.40.3` by the work network's exception. A second
  run changed nothing, and `--check` passed.
- On the wire, busybox `nslookup` as the household got `0.0.0.0` for
  `doordash.com`, `www.ubereats.com`, `api.menulog.com.au`, and `fus01` and
  `feu01` under `ps5.update.playstation.net`. From `192.168.40.23`, on a bridge
  standing in for the work network, AdGuard sent `doordash.com` and
  `fus01.ps5.update.playstation.net` upstream instead.
- Faults, each failed by `--check` and put right by the next run: a name of the
  block edited, the block deleted, and `ADGUARD_BLOCK` moved to `delivery`, to
  `roblox`, after which the run removed the block, and to `ps5_updates` with
  `WORK_SUBNET` emptied. An exception for `wolt.com` among the operator's own
  rules failed the run, naming it, which is the operator's to remove. The
  operator's own rules stayed first throughout.
- Offline, `--print-topics` refused a malformed `delivery.txt` while
  `ADGUARD_BLOCK` left `delivery` out, an empty `ps5_updates.txt`, and in
  `topics.tsv` a names file that is `tv.txt`, one that is missing, a source that
  is neither a file nor an https URL and services not in lower case.
- The Game Console list's 18 rules among the custom rules: `check_host`, asked
  for a client with no tags, found `arc.msn.com` refused by its `$ctag` rule,
  and the PlayStation 5's, the Switch's and the Xbox's telemetry hosts refused.
- Not run: against a PlayStation 5 or a delivery app, on the Pi, or with the
  Game Console list from its own host.

### The Quest's rules (2026-12-23)

AdGuard Home v1.0.3 at its pinned digest. Its upstream was a DNS stub that
answered Meta's names as Google's public resolver did that day, with test
addresses: `securecdn.oculus.com` and `scontent.oculuscdn.com` as CNAMEs for
`oculus.xx.fbcdn.net`, `graph.oculus.com` for `oculus.c10r.facebook.com` and
`static.xx.fbcdn.net` for `scontent.xx.fbcdn.net`. `QUEST_HOST` and `TV_HOST`
were set, with `ADGUARD_BLOCK=ps5_updates`, and the operator's own rules held
`||operator-own.example^` and `@@||fbcdn.net^`.

- `adguard-filters.sh --rules` wrote the Quest's block beside the television's,
  `fbcdn.net` refused and two names kept. `check_host` found `probe.fbcdn.net`
  refused the headset despite the operator's exception, the household
  untouched, and each kept name answered by its own exception. A second run
  changed nothing, and `--check` passed.
- On the wire, busybox `nslookup` from the headset's address got `0.0.0.0` for
  `scontent.fams1-1.fna.fbcdn.net`, `static.xx.fbcdn.net` and a test name that
  is a CNAME for `scontent.xx.fbcdn.net`, refused by its target. It got
  answers for `securecdn.oculus.com` and `scontent.oculuscdn.com` through their
  CNAMEs, for both kept names, `graph.oculus.com` and `www.facebook.com`.
  Another address got answers for every one. The Query Log named the Quest's
  rule beside each refusal.
- Faults, each failed by `--check` and put right by the next run: a kept name's
  exception taken out of the block in the UI, and the block deleted. An
  important exception for `fbcdn.net` among the operator's rules failed the run
  and `--check`, naming it. `QUEST_HOST` moved to another address took the
  refusal with it, and emptied removed the block, the television's left as it
  was.
- Offline, `quest.txt` was refused with a kept name under no refused one, kept
  names alone, a name both refused and kept, a kept name under another, nothing
  named and a name in capitals, and `tv.txt` with a line marked `@@`.
  `make validate` refused `QUEST_HOST` at the television's address, the
  vacuum's and the Pi's, outside both subnets, inside `ADMIN_SUBNET` and at the
  LAN's broadcast address, and passed it on the IoT network.
- Not run: against a Quest, so the name its next update comes from is unproven
  (docs/decisions.md, The Quest is refused Meta's shared CDN), on the Pi, or
  through the standby sync.

### Steam's and Meta's names under the lists (2026-12-24)

AdGuard Home v1.0.3 at its pinned digest, with the 20 lists of `filters.tsv` and
the lists of the `tiktok`, `dating`, `gambling` and `adult` topics, as
downloaded that day, loaded as local files: 2,324,391 rules. Its upstream was a
DNS stub that answered every name with a test address. `QUEST_HOST` was set,
with `ADGUARD_BLOCK=delivery,ps5_updates`.

- Before any rule of the estate's, `check_host` found none of 38 of Steam's,
  Valve's and Meta's names refused the household: `steampowered.com`,
  `steamcommunity.com`, `steamstatic.com`, `steamcontent.com`,
  `steamserver.net`, `valvesoftware.com`, Steam's Akamai names,
  `graph.oculus.com` and `securecdn.oculus.com` among them. `ad.doubleclick.net`
  was refused, so the lists were in force.
- `adguard-filters.sh --rules` then wrote the topics' block and the Quest's, and
  reported `steampowered.com` resolving beside Facebook's, Reddit's and X's
  names. From the headset's address `check_host` found none of the 38 refused,
  and the two names the Quest keeps were answered by its block's exceptions.
  `--check` passed.
- On the wire, busybox `nslookup` from a container at the household's address
  and one at the headset's got the stub's answer for `steampowered.com`,
  `store.steampowered.com`, `steamcommunity.com`, `cdn.steamstatic.com`,
  `cache1.steamcontent.com`, a name under `steamserver.net`,
  `valvesoftware.com`, `steamcdn-a.akamaihd.net`, `graph.oculus.com`,
  `securecdn.oculus.com` and `oculus.xx.fbcdn.net`. Both got `0.0.0.0` for
  `doordash.com`, and the headset alone for `static.xx.fbcdn.net`.
- `ADGUARD_BLOCK` naming `steam` set the service, and the run proved
  `steampowered.com` refused, as it did with `gaming`, whose 22 services include
  Steam's. Named, `twitter` was proved refused at `x.com`, with
  `steampowered.com` still resolving. Until this change the run proved a named
  `steam` at `csgo.wmsj.cn`, its catalogue's first name. It now proves a kept
  service, once named, at the name it otherwise proves open.
- A rule of the operator's own, `||steampowered.com^`, failed `--rules` and
  `--check` once AdGuard had applied it, each naming the rule. Taken out, both
  passed.
- `make validate` noted a `QUEST_HOST` on `IOT_SUBNET`, naming the decision, and
  said nothing of one on `LAN_SUBNET`.
- Not run: AdGuard fetching the lists from their hosts itself, the Pi, or any
  stream (docs/gaps.md, 60).

### The media VM's rules (2026-12-23)

AdGuard Home v1.0.3 at its pinned digest, holding the default set's twenty
lists as copies fetched that day, 1,895,015 rules with AdGuard's own DNS
filter, and none of the operator's rules.

- `check_host` answered 114 of 116 public names the estate reaches, those its
  files name and those its images and apps call. It refused two, both by
  HaGeZi's DoH/VPN/TOR/Proxy Bypass list's `||mullvad.net^`:
  `api.mullvad.net`, which `mullvad.sh` asks, and `am.i.mullvad.net`, which
  nothing here asks.
- `adguard-filters.sh --rules` with `VM_MEDIA_HOST` set wrote the media VM's
  block and reported every other kind as none. `check_host` then answered
  `api.mullvad.net` and `probe.api.mullvad.net` for that address by its
  exception, still refused both to another address and to no client, and
  still refused `mullvad.net` itself to the VM. A second run changed nothing,
  and `--check` passed.
- With the block deleted, `--check` failed and named `make reload`.
  `VM_MEDIA_HOST=media.lan` was refused as no IPv4 address, and emptied, the
  block was removed.
- Podman's bridge showed AdGuard every container at its gateway's address, so
  for the run on the wire `VM_MEDIA_HOST` named that address. A container
  resolving through AdGuard got `0.0.0.0` and `::` for `api.mullvad.net`
  without the block, and no refusal with it (docs/records.md of the media VM,
  Mullvad's device).
- Not run: on the Pi, through the standby sync, or against Mullvad's API.

### The relay check in `make smoke` (2026-12-23)

`make smoke`'s judgement of AdGuard's settings ran on AdGuard's answers as
files, its statistics in the shape of `/control/stats` at v1.0.3
(`internal/stats/http.go`). With 5,000 queries counted, the router at 2%
passed. The router at 78% failed, naming `PI_LAN_IP` and docs/05-router.md.
An address outside the estate at 62% passed the router's line, with a note
naming it as a likely relay. With 300 queries counted, and with none, it
wrote no line. Not run: against a live AdGuard, or on the Pi.

### The LAN's DHCP, its IPv6 and the VMs' addresses, from the Pi (2026-12-25)

`tests/lan-smoke.sh` in a privileged Debian 13 container, with dnsmasq
2.91-1+deb13u2 and iputils-arping 20240905-3: 29 of 29. Network namespaces stood
in for the Pi, the LAN's switch, two servers, two VMs with Proxmox's MAC prefix
and a device. The Pi's input chain dropped at its policy, and counted what it
dropped on port 68.

- `tools/dhcp-offers.py` printed the one server's address, its MAC and the
  DNS server it handed out. Its packet socket saw the offer the Pi's input
  chain dropped, and no lease was made. A second resolver was printed in the
  offer's order, and an offer with none as an empty list. Two servers were
  printed once each, and with none it printed nothing and passed. A missing
  interface, no `CAP_NET_RAW` and a time that is not a number each exited 2.
- The smoke's checks, cut from `smoke.sh` and sourced as `make smoke` runs
  them: the router handing out the Pi alone passed, and with failover on,
  `DNS_VIP` alone. A second resolver failed, naming both and docs/05-router.md
  §2. A second server failed by its address and MAC, while the router's offer
  passed.
- A stand-in router answered `tools/router-adverts.py` only once its
  solicitation passed the checks a router makes of one (RFC 4861 §6.1.1), sent
  from no address. The tool printed the router's lifetime, prefixes and DNS
  servers, left out those offered for no time, printed two routers once each,
  and passed over an advertisement in another VLAN and one with 64 hops, which
  it printed with either of those filters taken out.
- The smoke failed a router that offered a way out, a public prefix and a DNS
  server, naming each with its MAC, and noted one that advertised a private
  prefix alone. With none it passed.
- With no DHCP server it noted so. A VM alone at its address passed. A device
  at a VM's address failed as not a Proxmox guest, and a device beside a VM
  failed, naming both MACs. An address nothing answered for was noted.
- Two faults were found before commit, each fixed. A Pi without failover held
  no `arping`, so the check of the VMs' addresses skipped, which the daily
  smoke fails under `--strict`. The packages step now installs
  `iputils-arping` on every Pi. ShellCheck 0.12.0 named a race in the test's
  own wait for each server.
- Not run: on the Pi, against the router and the household's devices, or against
  the Pi's input chain with IPv6, which the test machine's kernel is without.

### The Proxmox host's script (2026-12-25)

`tests/proxmox-host.sh` ran `scripts/proxmox-host.sh` in a Debian 13 container
dressed as a fresh Proxmox VE 9 host, its enterprise repositories on, trixie's
OpenSSH running, root's `authorized_keys` a link into `/etc/pve` holding
Proxmox's own key for root and the node's name its address in `/etc/hosts`. Then
an account of the Pi's ran `make proxmox-host` and the gateway setup's `env` and
`proxmox` steps against it: 412 of 412. On 2026-12-24, before the kernel's
settings ran against a stand-in, 405 of 405, before `root@pam`'s second factors
were read, 398 of 398, before the resolvers and the firewall came from `.env`,
373 of 373, before `vmbr0` was made VLAN-aware, 364 of 364, before the check for
`/dev/kvm`, 359 of 359, before a restart still due was offered again, 357 of
357, before the restart and ssh's failures told apart, 344 of 344, before
those steps, 289 of 289, and before Proxmox's own key was set aside, 288 of 288.
On 2026-12-22, before a fetch apt could not make stopped the install, 281 of
281, and earlier that day, before the disks were watched, 249 of 249. On
2026-12-15, before `ALERT_URL` could carry a user part, 240 of 240. Earlier
that day, before `--hdd`, 215 of 215, and before `--gpu auto`, 210 of 210, and
on 2026-12-14, before the quiet hours' new holds and the refusal below,
201 of 201.

- `--dns 192.0.2.2`, through a stand-in `pvesh` that writes `resolv.conf` as
  Proxmox VE 9's API does (`update_etc_resolv_conf` in pve-common's
  `INotify.pm`): `home.arpa` searched, the gateway then `1.1.1.1`, and the
  `options` line kept. A second run asked Proxmox nothing. `--check --dns`
  failed the resolvers before, naming the command, and passed after. The host's
  own address, a network and a refusal from Proxmox each exited 1, leaving
  `resolv.conf` as it was.
- `make proxmox-host`, its `.env` holding `PI_LAN_IP`, `ADMIN_SUBNET` and
  `LAN_SUBNET`, set those resolvers and turned the firewall on for
  `ADMIN_SUBNET` and the Pi, and `CHECK=1` compared both. With failover on,
  `DNS_VIP` came first. Reached from a LAN address outside `ADMIN_SUBNET`, with
  no terminal, it named that machine and left the firewall as it was, and from
  inside it asked nothing. `ARGS` naming both took its own, and with
  `ADMIN_SUBNET` empty the run said so and left the firewall alone.
- `root@pam`'s second factors, as a stand-in `pvesh` listed them for
  `GET /access/tfa/{userid}`: none, a TOTP disabled, recovery keys alone, a
  WebAuthn key alone, and TOTP with recovery keys. `--check` noted each of the
  first four and passed the last, its exit code the same throughout. A refusal
  from Proxmox was noted, and the check went on. The first version ended the
  whole check there, as `set -e` took the failed pipeline.
- Proxmox's own key for root, RSA of 4096 bits, alone in `authorized_keys`, as
  a fresh host holds it: the first run exited 1 naming `ssh-copy-id`, said the
  host's own key was not counted and wrote no policy. The count before this,
  run alone on the same file, took that key, so a run over a password wrote
  the policy with no key of the operator's in place. With the operator's key
  gone and the host's own left, `--check` failed, saying nobody can log in.
- With AMD's processor listing `svm_lock` but no `svm`, and no `/dev/kvm`,
  `--check` failed, naming SVM Mode and docs/08-proxmox.md §2. A run said the
  same as it ended, and exited 0. With the node made, `--check` passed it.
- `vmbr0` as the installer leaves it, its stanza without VLAN lines and its
  `vlan_filtering` 0: `--check` failed it. A run exited 1, with nothing
  changed and no reload, while `interfaces.new` held the web UI's changes,
  and where no stanza named `vmbr0`. A stand-in `ifreload` that failed left
  the file as it was and the bridge unaware, and the run showed what it said.
  Then a run wrote the two lines the web UI's tick writes, reloaded once and
  `--check` passed. A second run reloaded nothing. A stanza saying
  `bridge-vlan-aware no` on a bridge still aware failed `--check` as aware
  until the next boot alone, and a run set it to `yes` in place.
- trixie's apt 3.0.4, with no network, exited 0 from `apt-get update` and 100
  with `--error-on=any`, each failed fetch an `E:` line with the host it could
  not resolve. With a stand-in answering so, a run with every package in
  place showed apt's lines, named deb.debian.org, download.proxmox.com and
  security.debian.org once each with the one resolver in `resolv.conf`, said
  what to set, went on and installed nothing. A repository answering 404 went
  on without a word of the resolvers. With unattended-upgrades purged and no
  resolver named, a run exited 1 before installing anything, saying so.
- An `ALERT_URL` with a user part, as the Pi's own ntfy takes it, made the
  webhook send a Basic `Authorization` header built from a secret `auth`,
  `estate` and the password in base64, with the topic the secret `path`. The
  password was nowhere in the public file, and `--check` passed against the
  URL. A URL without a user part took the header and the secret away again.
- With stand-ins for `smartctl`, `df`, `systemctl` and `apt-get`, and three
  disks, `--check` failed smartd's file, smartd, `/usr/bin/mail`, root's
  forward and `selfhost-disks`, passed a disk that passes, noted one asleep
  without waking it and failed one that says it is failing. A run installed
  `bsd-mailx`, wrote smartd's own file with every disk's daily short and
  monthly long self-test and the drop-in that keeps `$smartd_opts`, started
  smartd on it, enabled the timer and mailed root one test. A second run
  changed nothing and mailed nothing, and `--check` passed each part. smartd
  stopped and root's mail sent elsewhere each failed, and a run started
  smartd again, writing nothing and mailing no test.
- `selfhost-disks` mailed root at once when the HDD's pool reached 93%, the
  pool in the subject, kept quiet within the day as it filled and reminded a
  day on. The root filesystem past 85%, its inodes, the pool's metadata alone
  and the pool gone were each told at once. A mail that failed exited 1 and
  kept what was found, so the next run told it, and all well again was told
  once, then not again.
- The quiet hours held while a disk ran its self-test, naming it, and a disk
  asleep was not asked, so nothing held.
- A run that said `Restart due:` left the host running off a terminal, and on
  one when answered `n`, naming `REBOOT=1`. Answered with Enter, and with
  `PROXMOX_RESTART=yes` off a terminal, it restarted the host, waited until
  the host answered on a new boot ID, then checked it. `REBOOT=1` did the
  same with no run, was not taken from the environment and refused another
  option. A host that never came back was named after the wait, with where to
  look. A restart systemd refused, as an inhibitor refuses one, exited 1 at
  once with systemctl's words, the host still on its old boot. The first of
  these runs exited 127 before asking anything: listing
  the guests with `qm list`, which the stand-in host lacks, failed under
  `pipefail`. Fixed, the list is left empty.
- `--gpu` run again with its files in place, no boot since they were written
  and the card still on its own driver, changed nothing and still said to
  reboot. From the Pi, it said `Restart due:`, so the restart was offered
  again.
- A host that answered nothing gave exit 255 and said it is off, starting or
  asleep, with no word of the post-quantum hold. A session cut while the
  script ran said so, and that a restart cuts one. A host offering Ed25519
  alone named the hold, as before. Under the Pi, the run printed the host's
  keys without the steps by hand that make proxmox-host takes itself.
- `--quiet-hours` without `--sleep`, on a host that had never had the quiet
  hours, ended at once without a word, as reading their missing settings
  failed under `pipefail`. Fixed, it powers off, the default.

- With no key for root it exited 1, naming `ssh-copy-id`, and wrote no policy.
  It had turned the enterprise repositories off, in deb822 files and a `.list`,
  and the no-subscription one on. `apt-get update` read download.proxmox.com
  with the archive key whose checksum Proxmox's Package_Repositories page
  gives. OpenSSH came from the backports at 1:10.6p2-1~bpo13+1, and nothing
  else did. unattended-upgrades allowed the backports' OpenSSH and Debian's
  security suite, and the post-quantum host key was made.
- With root's key it wrote the policy, which `sshd -t` took. Root logged in
  over ML-KEM with X25519, the host signing with ML-DSA-44 and Ed25519.
  Compression, an ECDSA host key and a password were refused.
- A second run changed nothing. `--check` passed, then failed an enterprise
  repository turned back on, a file read first allowing passwords and root's
  key gone, each by name. `sshd -t` refusing a change put the earlier policy
  back.
- The first run set `notify: package-updates=always` in `datacenter.cfg`.
  Set back to `never` beside `fencing=always`, `--check` failed it, and the
  next run set `always` and kept `fencing=always` and the file's other lines.
- An `ALERT_URL` over http was refused, with nothing changed. A good one sent
  ahead of the script on stdin wrote the webhook to the URL's host, with its
  path and query as a secret in `priv/notifications.cfg`, in base64, and in
  no public file. Beside it went a matcher with no rules, naming the target.
  An existing gotify target, its secret and `default-matcher` were kept. A
  second run changed nothing, a run without the URL kept the target, and
  `--check` found it. Given another URL, `--check` failed and a run replaced
  the secret alone.
- Over SSH, as the guide sends it, `ssh root@ bash -s -- --check` with the
  script on stdin passed, read the node's address, and with `ALERT_URL` ahead
  of the script on the same stdin compared the target to it.
- `make proxmox-host`, from an account holding the host's Ed25519 key alone in
  a hashed `known_hosts`, sent the script with `.env`'s `ALERT_URL` ahead of
  it, and the host changed nothing. The account's `known_hosts` gained the
  post-quantum key, hashed. `~/.ssh/config.d/selfhost-proxmox.conf` named that
  key alone, at mode 600, and the first line of `~/.ssh/config` included it,
  the rest kept with its mode. `ssh -G` gave the host that key alone, and
  another host the account's own settings. A login then went over ML-DSA-44
  with Ed25519. A second run changed nothing, and `CHECK=1` passed, noting the
  account held.
- `CHECK=1` with another `ALERT_URL` in `.env` exited 1, naming the target.
  `ARGS` reached the script, and a bad option exited 2 with its usage alone.
  An empty `ALERT_URL` sent none, saying so, and the host kept its target.
- With the host offering Ed25519 alone, as one posing as it would, the held
  account was refused. `make proxmox-host` stopped at ssh, exiting 255 and
  naming the hold. `HostKeyAlgorithms ^ssh-mldsa44-ed25519`, with both keys
  known, took that host on Ed25519.
- A fresh login that failed, by a stand-in for ssh, put back the hold as it
  was, a caret hold by hand, and exited 1 saying so. An ssh too old for the
  key, another post-quantum key already in `known_hosts`, no `.env` and an
  empty `PROXMOX_HOST` each exited 1, naming the cause, with nothing changed.
- Under `--dry-run`, the gateway setup's `proxmox` step said what it would
  offer. It skipped off a terminal and on `n`. On Enter, root took the
  account's key already, so `ssh-copy-id` did not run and warned of nothing.
  The step ran as `make proxmox-host` does and held the account. With the key
  gone from root, which refused passwords, it exited 1, saying where to add
  it. An empty `PROXMOX_HOST` skipped it. A first run of this round failed
  the next two checks: the logins refused there, one more than before, put
  127.0.0.1 past the threshold of sshd's `PerSourcePenalties`, which then
  refused it for a while. The test now waits for a login to pass, as the Pi
  would.
- The `env` step asked for `PROXMOX_HOST` after the operator's values. It
  refused the Pi's address, one off the LAN, a VM's, one in `ADMIN_SUBNET`
  and one with a leading zero, then wrote the next, `.env` still at 600. Enter
  left it empty and the install carried on. Once set, it was not asked again.
- `--firewall` over SSH from 127.0.0.1, which the entries did not hold, was
  refused with nothing written, as were an entry holding the host's address
  and one that is no IPv4 address. From an address in `ADMIN_SUBNET` it turned
  the firewall on, made `local_network` the host's `/32` and the set the two
  entries, and kept the operator's option, alias, rule and group. A second
  run, one at the console and one over the file as Proxmox sorts it changed
  nothing. `--check` failed the alias gone, the alias the LAN and
  `pve-firewall` not enforcing the file, and a run put the alias back.
- `--gpu` against a sysfs of stand-in devices: the GTX 1070 Ti's two
  functions as the boot display, a SATA controller and a USB controller.
  Refused with nothing changed: an address `lspci` never prints, the SATA
  controller's, the IOMMU off and the USB controller in the card's group.
  Given `01:00`, it wrote both functions' IDs to `vfio-pci` ahead of
  `nouveau`, `nvidia` and the sound driver, vfio's modules,
  `iommu=pt initcall_blacklist=sysfb_init` in GRUB's drop-in, and ran
  `update-initramfs` and `update-grub`, saying to reboot and that the screen
  goes dark. A second run changed nothing. `--check` failed the functions
  before the reboot, as the file was newer than the boot, and a kernel
  without `iommu=pt`, then passed after it. It failed `nouveau` holding the
  card after a later boot and the framebuffer's option lost. On a host
  booted by `proxmox-boot-tool`, the options went to `/etc/kernel/cmdline`,
  refreshed by it, with no GRUB file.
- `--gpu auto` on the same sysfs took the card at `0000:01:00`, naming its
  IDs, and changed nothing, as `--gpu 01:00` had written the same files.
  Beside an AMD iGPU the host booted on it took the card again. With neither
  booted on it exited 1, naming both and asking for an address.
- In the container, the kernel's settings were neither written nor read, and
  `--check` noted it. Run as on the host itself, with a stand-in for
  `systemd-sysctl`, the script wrote `tools/kernel-hardening.conf` as
  `/etc/sysctl.d/zz-selfhost-hardening.conf`, applied it, removed the file of
  its earlier name and changed nothing when run again. `--check` passed it
  beside what Proxmox ships and failed a file a boot reads after it.
- `--quiet-hours` against a sysfs of stand-ins: a bridge port, a guest's tap
  port and the clock's alarm, with VM 101 holding a card and VM 102 holding
  one in a snapshot alone. Refused with nothing written: `--sleep` alone and
  a domain with a space. Given `home.example.net --sleep suspend`, it wrote
  the settings, the script, the two units, the timer and the resume hook,
  enabled the timer, armed Wake-on-LAN on the port and printed its address
  as the Pi's `PROXMOX_MAC`. A second run kept suspend and changed nothing.
- `selfhost-quiet --dry-run`, against answers written for the stand-in `curl`,
  stayed up and said why for each of: the Pi not answering, no hours named,
  outside the hours, no traffic measure yet, a request five minutes before, no
  count of the requests from the Pi, about 100 KiB/s of traffic and the hold
  file. Idle, it would suspend until the hours' end. The real run set the alarm
  to that minute, shut VM 101 down, left VM 102 running, suspended and listed VM
  101. `--woke` started it, cleared the alarm and the list, and the next run
  stayed up as just woken. With poweroff it listed every running guest, shut
  none down itself and powered off. `--check` passed, failed Wake-on-LAN off,
  and `--quiet-hours off` removed every file.
- With stand-ins for `ss` and `pgrep`, the dry run stayed up for a client on
  the LAN connected to the web UI and SSH, naming it once, and not for the
  host's own connections or the Pi's, at the address curl reached. With no
  answer, it gave curl's error line alone. It stayed up for a backup by its
  schedule and an apt update, as Proxmox names their workers, naming each,
  for unattended-upgrades upgrading and for dpkg, and not for
  `unattended-upgrade-shutdown` waiting. An inhibitor on suspend held it up
  by name. One taken after the dry run made the run exit 1, clear the alarm,
  start VM 101 again and drop the list. Suspend and poweroff each asked
  systemd with `--check-inhibitors=yes`.
- Outside the test, in Debian 13: a Perl process that set `$0` as Proxmox's
  workers do was named `task UPID:pve:0`, and `pgrep -x vzdump` found
  nothing. `ss` from iproute2 6.15.0 printed an established connection's
  peer as its fourth field, as the stand-in does.
- In the container the governor was neither written nor read, and `--check`
  noted it. Outside the test, its functions read three stand-in cores on
  `performance` with `schedutil` offered, and `systemd-tmpfiles --create`
  given the line it writes set all three.
- The radios, in the container, got their file and no rfkill block,
  `--check` noted the machine's and `--radios maybe` was refused. Run as on
  the host itself, against a sysfs of stand-ins for a Wi-Fi card, a Bluetooth
  adapter and a modem, a run while the Wi-Fi interface was up was refused,
  with nothing written or blocked. `--check` failed both radios on,
  by name. With the interface down, it wrote the file, blocked both radios
  and left the modem, and a second run changed nothing. `--check` passed
  them blocked, Bluetooth blocked by its switch alone and, with their entries
  gone as after a boot, no radio at all. `--radios on` emptied the file,
  unblocked Wi-Fi and removed systemd-rfkill's saved blocks for Wi-Fi and
  Bluetooth but not the modem's. A run without `--radios` kept that, and
  `--radios off` turned both back.
- Against Proxmox's own kernel, 7.0.14-33-pve, its package checked against
  the no-subscription repository's index: `cfg80211` and `bluetooth` are
  modules (`CONFIG_CFG80211=m`, `CONFIG_BT=m`). Of 195 modules under
  `drivers/net/wireless` and 26 under `drivers/bluetooth`, all but three
  helpers that drive no radio (`ath9k_pci_owl_loader`, `brcmutil`,
  `wlcore_sdio`) depend on one of the two. kmod's `modprobe`, given the
  file, ran its install command and inserted nothing after it for `iwlwifi`,
  `iwlmvm`, `mt7921e`, `rtw88_8822ce`, `ath10k_pci`, `ath11k_pci`,
  `brcmfmac`, `rtl8xxxu`, `r8723bs`, `btusb`, `hci_uart` and `btmtksdio`,
  each module ahead of the core in its order given `/bin/true`.
- `--hdd` against stand-in disks and LVM: an SSD, a 2 TB HDD holding an empty
  GPT, the media VM's partitioned library disk, a USB disk, a second blank HDD
  and a DVD drive, the SSD's pool as the installer leaves it on 250 GB.
  `--check` passed that pool at 61%, noted its guests' 144 GiB on its 137 and
  noted no storage `hdd`. Refused with nothing changed: a name under `/dev` that
  can change at boot, the library disk and a disk VM 101 has, the library disk's
  refusal naming its partitions. `auto` with two blank HDDs was refused, naming
  both by maker and neither the USB disk nor the DVD drive. With one left,
  `--hdd auto` wiped the empty GPT and made the volume group and a thin pool of
  1903051864 KiB with 16 GiB of metadata, as Proxmox's Disks > LVM-Thin sizes
  1.82 TiB. It added storage `hdd`. A second run, by `auto` or by the disk's
  name, changed nothing. `--check` passed the pool and failed it 93% full and
  gone with its disk. It noted a data disk whose VM was gone, naming
  `--vmid 103 --hdd keep`, but not one VM 101 has. Another disk once the pool
  was made and a storage `hdd` of another kind were refused. A pool made in
  Disks > LVM-Thin without the storage was adopted, the storage added alone.
- A stand-in `lvs` that failed for the new pool ended `--check` after the pool's
  line, without a word, under `pipefail`. The check now counts no guest disk for
  an `lvs` that fails.
- Outside the test, the pool's functions ran against LVM 2.03.31 in a Debian 13
  VM, kernel 6.12.121+deb13-amd64, on a 20 GiB disk: 31 of 31. The pool took
  17690624 KiB of data and 1048576 KiB of metadata, as Proxmox's sizing gives,
  with 1179648 KiB left in the volume group. `--check`'s lines held for the pool
  in use, overcommitted and inactive, and the adoption and the refusals held
  against real volume groups.
- Not run: on a Proxmox host. `pveversion` and `pve-firewall` were stand-ins,
  `/etc/pve` an ordinary directory and `pvesh` absent, so no test notification
  was sent and Proxmox never parsed the `cluster.fw` written.
  No card was bound to `vfio-pci` by a real boot. No host slept, woke by its
  alarm or by a magic packet, or ran its cores on `schedutil`. No real radio
  was blocked, and no host booted with the radios' file. No HDD became a pool
  on a Proxmox host, and Proxmox never read the storage added for it. No
  disk ran a self-test, and no mail went through postfix and
  `proxmox-mail-forward` to a notification target.
  The files follow Proxmox's own writer (proxmox-section-config), which
  writes each property as a tab, its name and its value, in order of name.

### The LAN VMs' script (2026-12-25)

`tests/proxmox-vm.sh` ran `scripts/proxmox-vm.sh` against stand-ins for `qm`,
`pvesh` and `pvesm` that booted the pinned cloud image,
debian-13-generic-amd64-20261217-2695, under QEMU on q35 with OVMF and Secure
Boot's keys enrolled, but for the media VM with its card: 293 of 293. On
2026-12-24, before the passwords came ahead of the restart, 287 of 287. Earlier
that day, before the restart's wait and the card's warning, 280 of 280, and
`--quick` alone, 136 of 136. Before the bridge's check, the disks' contents and
the first boot's console, 237 of 237, and `--quick` alone, 110 of 110. Before
builds that did not finish and hosts without KVM, `--quick` alone, 86 of 86,
with a stand-in `ip` showing `vmbr0`. On 2026-12-15, on the image's
20261209-2687, 184 of 184, after a first run failed one check, which still
expected the size refusal's earlier wording. Earlier that day, before the apps
VM's data disk, 157 of 157, and before the boot without the library disk, 153
of 153. On 2026-12-12, before `--gpu auto`, 148 of 148.

`--survey` printed whether the host can start a VM, whether `vmbr0` is
VLAN-aware and whether the host has storage `hdd`. It printed each VM by its
ID, name, state and MAC, marking a build that did not finish. Each display
card's first function came with its maker, driver and boot flag. Each whole
disk came once, by its first name under `/dev/disk/by-id`, with the VM that
has it, the host's own or free. A VM whose
disk path resolves to nothing, which stopped the survey before, was passed
over. An address given without its prefix took the /24 of `vmbr0`'s address
on its network, though a /32 came first, and the kernel's route's with a /32
alone. A /32 alone with no route, or `vmbr0` on another network, was refused,
naming what `vmbr0` holds and the fix. A library disk named under
`/dev/disk/by-id` that no disk has was refused, listing the host's whole
disks by their names there, and the kernel's name for one gave its name
there.

- Refused before anything was touched: an unknown VM, root as the operator,
  `--convert` for the media VM, an address past 255, a /31, a default route
  outside the prefix, an RSA key of 2048 bits and root's keys only weak or the
  host's own. Refused on the host, with no VM made and nothing left to import: a
  VM already called apps, an address that answers ping, a ping that cannot run
  and an image whose SHA-512 is not the pin's.
- A host without `/dev/kvm`, AMD's processor listing `svm_lock` but no `svm`:
  the build was refused before anything was touched, naming SVM Mode and
  docs/08-proxmox.md §2, and `--survey` printed the same. With `svm` listed
  it named `kvm_amd` instead. Intel's processor named its own setting without
  `vmx` and `kvm_intel` with it. Another maker's named the firmware's
  virtualisation.
- `vmbr0` with `vlan_filtering` 0: the build was refused before anything was
  touched, saying the VM would reach nothing and naming `make proxmox-host`,
  and `--survey` printed the same. With no `vmbr0` at all, both said so.
- `--survey` said what each free disk holds: nothing, ext4 on a partition
  with its label, a filesystem labelled `media`, ext4 on the whole disk, an
  empty partition table, or signatures `wipefs` could not read, taken to be
  something. A disk the host had mounted was the host's, with nothing more
  said. `--wipe` refused the kernel's name, a partition, a name no disk has,
  a disk the host had mounted, a VM's disk by another of its names and a disk
  the device mapper held, and wiped none of them. Given a free disk, it wiped
  the partition, then the disk, and said what they had held. Run again, it
  said the disk was blank and wiped nothing.
- `--survey` marked a VM whose `cicustom` named the build's snippets as a
  build that did not finish. It marked neither a VM made whole nor one naming
  snippets of its own. `--remove` refused both of those, an ID no VM has, no
  ID at all and a VM holding a volume on storage `hdd`, which it named. It
  changed nothing. Running, the build that did not finish was stopped, then
  removed with its snippets, another snippet kept.
- `--render`: cloud-init's schema took the user data and the network config. One
  account, in sudo alone and with a password, no default user, root's hash of
  the other password shown, passwords off for SSH, OpenSSH from trixie-backports
  and the NIC matched by its MAC as ens18, with a fixed address and no DHCP or
  router advertisements. The account's `authorized_keys` held root's ML-DSA-44
  and Ed25519 keys, written after the account was made, as cloud-init 25.1 drops
  a key of a type it does not know, ML-DSA-44's among them, without a word.
  Before the guest agent was started, a probe that `sh -n` took looked, where
  the agent had not installed, at `ens18`'s address, the gateway's and the
  resolver's ARP, and the mirror or apt's proxy.
- The media VM's options, refused before anything was touched: `--gpu` and
  `--data-disk` for the apps VM, a library disk by a name that can change at
  boot, a partition as the disk and a card at an address `lspci` would not
  print, on no display card or by a maker the stacks do not serve. Refused on
  the host with no VM made: a card still on its own driver (the refusal naming
  `proxmox-host.sh --gpu` and the reboot), a card another VM has and a library
  disk that is absent, a partition, mounted by the host, holding its LVM, open
  as an encrypted volume or another VM's.
- `--hdd`, refused before anything was touched: for the media VM, past 4096 GiB,
  written with a leading zero and `keep` without `--vmid`. Refused on the host
  with no VM made: `keep` for an ID with no data disk on storage `hdd`.
- `--gpu auto` took the one display card on `vfio-pci`, and refused with none
  there, naming `proxmox-host.sh --gpu auto` and the reboot, and with two,
  naming both. The card it took was still refused while another VM had it.
- `--render` for the media VM with NVIDIA's card: the user data kept nouveau off
  the card from the first boot, `blacklist nouveau` and `modeset=0`. With
  Intel's card or none it left nouveau alone.
- The apps VM was made in 5 minutes, the restart's wait among them, as
  apps/docs/01-proxmox.md sizes it, with every line of its config the script
  sets, `tablet: 0` among them, and a data disk of 64 GiB from storage `hdd` as
  `scsi1`, out of the host's backups. The script returned once the guest agent
  found sshd listening after the restart, and sshd answered at once. Before that
  wait, it took 46 seconds. A first run on this image, which logged in at once,
  had every login reset by the guest before sshd listened, so the test waits for
  sshd's banner. cloud-init was then off, its drive, serial port and snippets
  were gone and Start at boot was on. The first boot's console, which the serial
  port carried, held cloud-init's closing line, and the host's copy of it was
  gone with its reader. The script printed the ML-DSA-44 and Ed25519 host keys.
- The operator logged in with the ML-DSA-44 key over ML-KEM, the VM signing with
  ML-DSA-44. Inside were the hostname, the fixed address, its route and
  resolver, cloud-init off by its marker, no debian account, a UEFI boot and
  OpenSSH 10.6 from the backports. sudo took the password shown and refused a
  wrong one, sshd offered no password login and root's password was the other
  one shown. A second run for apps was refused.
- The apps VM's data disk: the guest saw 64 GiB under the name
  `tools/data-disk.sh` looks for. With the stack's account made and a stand-in
  image layer in its home, the step partitioned the blank disk, 13107 MiB
  labelled `backup` and the rest `podman`. It moved the home onto `podman`,
  mounted `backup` at `BACKUP_DEST`'s parent and started the account's manager
  again, the layer whole and the home still the account's at mode 700, and its
  check passed. With both labels changed, as a disk gone at boot would leave
  them, the VM came to a login, not in emergency mode. The manager stayed down
  for want of the home's mount, and nothing was written beneath the home.
  Labelled again, the step mounted both and started the manager.
- The SSD lost, as a stand-in: with VM 100's own files gone and its data disk
  left on storage `hdd`, a plain run was refused, naming the kept disk,
  `--hdd keep` and `pvesm free`. `--vmid 100 --hdd keep` attached the kept disk
  as it was, and the summary named it. In the new VM, the step partitioned
  nothing, mounted both and started the account's manager, the image layer and
  the newest archive still there.
- A first boot whose apt went through a proxy that refused it: the VM powered
  itself off, and the script exited 3. It said the VM reached the gateway and
  the resolver, but no connection opened to the proxy. It named the console's
  copy on the host, readable by root and its group alone and holding the
  probe's lines, and `--remove` to start again, with no word of a Console
  login. It left the VM stopped with its drive and snippets and Start at boot
  off, and showed no password.
- The media VM with NVIDIA's card at `01:00`, found by `--gpu auto`, and a
  library disk of 20 GiB, the card a stand-in in the host's config alone: VM 102
  was made in 5 minutes as media/docs/01-proxmox.md sizes it, with EFI and no
  keys enrolled, the card as `hostpci0` with PCI Express, the disk as `scsi1`
  out of backups with its own I/O thread and Start at boot off until the card is
  proven. The stand-in's `qm start` printed qemu-server's warning that the card
  could not be reset, and the script followed it with a line saying it is
  harmless. sshd answered as the script returned. Before the restart's wait, it
  took 45 seconds. Inside, `blacklist nouveau` was in the initramfs the VM
  booted, Secure Boot was off and the disk was a `/dev/sd` device. media's
  `scripts/storage.sh` partitioned it, mounted `media` at `DATA_ROOT` and
  `backup` at `BACKUP_DEST`'s parent, both ext4 and in `fstab` with `nofail`,
  and its check passed. After a reboot, `fstab` mounted both again. With both
  relabelled, as a disk gone at boot would leave them, the VM came to a login
  with neither mounted and not in emergency mode. Labelled again, the step
  mounted both. A first run, on a machine busy with other work, failed there:
  the old boot's sshd answered the wait, and the login after it met the
  shutdown. The test now waits for a login to another boot ID.
- After those builds, `--survey` marked the personal VM's, left by the first
  boot above, as a build that did not finish, and not the media VM. `--remove`
  refused the media VM and removed the personal VM's build with its snippets.
  The Renovate VM, its size read as `1 core`, met a first start refused as
  `qm` refuses one without KVM. It showed `qm`'s reason, was removed with its
  snippets as nothing was on it, and showed no password.
- A first boot on a network that reached nothing, its frames going nowhere:
  the script exited 3, saying the VM held its address but neither the
  gateway nor the resolver answered its ARP. It named the router's port the
  host is on, as `vmbr0` is VLAN-aware. `--remove` then removed it.
- A restart whose guest agent never answered, given one minute: the script
  exited 1, saying the agent did not answer and that Debian is made all the
  same. It had shown the host keys and both passwords by then, and did not call
  the VM running. The VM ran on, made, with no `cicustom` left and Start at boot
  on.
- A build whose reader left as the first boot began, as sshd leaves with a
  session that drops: the script ended at its first words after that boot had
  passed, and nobody saw the passwords. It had changed nothing since. The VM ran
  on with cloud-init still on, the console's reader had stopped, `--survey`
  marked it as a build that did not finish, and `--remove` removed it. The
  script as it was went on past that boot: it turned cloud-init off, cleared the
  mark and started the VM afresh, so the next run took it for one made before.
- A first boot given one minute: the script exited 1 soon after, with the
  console's last lines, and named its copy. The reader had stopped with the
  script, the VM ran on, and `--remove` stopped and removed it.
- The first run of this round failed three checks, each the test's own: two
  looked for the console's reader with a pattern their own command line
  held, and a later start's console overwrote the first boot's. In the
  second, the media VM's kernel stalled on its first boot, starved of timer
  interrupts under emulation. The build gave up after 20 minutes, but the
  console's reader lived on, holding the output the test read, and the test
  hung. Over SSH it would have held `make proxmox-vm` the same way. Fixed,
  the reader is stopped with the script and holds none of its output, and
  the one-minute case above checks it.
- Not run: on a Proxmox host, or with a card passed through. The operator's
  first run on the host made each VM, the media VM with its card (the record of
  `make proxmox-vm` below).

### The LAN VMs made and installed from the Pi (2026-12-25)

`tests/vm-install.sh` ran `make proxmox-vm` and the gateway setup's `vms` and
`monitors` steps as an account of the Pi's in a Debian 13 container: 209 of 209.
A stand-in Proxmox host answered root's SSH with stand-ins for `qm`, `pvesm` and
`pve-firewall`. Four stand-in VMs answered the operator's, each an sshd in a
mount namespace of its own offering ML-DSA-44 and Ed25519 host keys. The host's
`proxmox-vm.sh` printed what the real script prints and made nothing. Each VM's
`make setup` asked its questions through sudo, or sudo-rs on the personal VM.

- A host that could start no VM stopped the run before any question. It said
  why and that `make proxmox-host CHECK=1` passes once it can, and made
  nothing. A host without `vmbr0` stopped it the same way.
- The media VM, offered and made: the library disk listed among the free
  disks with what each holds, the host's own left out, and the plan said back
  before anything changed. A library holding a filesystem labelled `media`
  was taken as it was, with no wipe asked. The card went to `vfio-pci` and
  the host restarted first. The
  build took the card, the disk, the LAN's prefix and `DNS_VIP`. The Pi's
  `.env` gained the VM's address and its Dozzle agent, and `make reload` ran
  once, before the install. The account's ssh took the VM's post-quantum key
  alone. The checkout held `media/` and `tools/` alone, the operator's, and
  `.env` the Pi's values at mode 600.
- sudo was answered on the run's own prompt,
  `[estate-<16 hex digits>] password: `, which no run's terminal showed, whole
  or in part. Mullvad's number was sent without its spaces and shown nowhere.
  `keep` and the question after it were answered once a fresh login passed, the
  driver's line on the line after each answer. The firewall, printed on the Pi,
  was kept after a fresh login through it. Then `make transcode` as root, Start
  at boot, `make smoke` as root and the Pi's `make smoke`, with no summary of
  the pins run first, as no Renovate VM was installed. The run ended with what
  Uptime Kuma finds, the router's reservation with the VM's MAC and the
  passwords again.
- The personal VM named while the Pi's `.env` held no `BACKUP_AGE_RECIPIENT`, on
  a Pi with no `age-keygen`: its packages step ran, then the recipient was asked
  for before anything else. Where that step failed, Enter left the VM out, and
  the line that says so named `make packages` before `make age-key`. No VM was
  left to make, and the run exited 3. Where it passed, the question made a pair,
  up to a terminal that could not take a key off its screen. The apps VM named
  with it went on, the run's last lines saying again what was left out. Ctrl-C
  at the question ended the run, and an X25519 recipient stopped it for any VM.
  None of these made anything or touched `.env`. One in the personal VM's own
  `.env` was enough for a VM made before.
- The apps, Renovate and personal VMs in one run, the recipient given at that
  question and then in both VMs' `.env` that take one: each build took its own
  options, `--convert --omada` for the apps VM. The apps VM's `.env` took
  SearXNG's contact and the Omada devices, which a sentence after the Pi's
  values named. Its firewall admitted the devices to the controller's ports
  alone. The Renovate VM's `.env` took the token, shown nowhere, and the Pi's
  key for it, which `renovate-key.sh` made. A fresh login refused, its setup's
  `keep` went unanswered and the change reverted, so it stopped there with no
  firewall written.
- sudo-rs wrapped the prompt as `[sudo: <prompt>] Password: `, which was
  answered. Given a wrong password from the build, sudo-rs said
  `Authentication failed`, and the run left the password to the operator,
  who typed it at a prompt naming the account and the VM. A fresh login refused
  through the personal VM's firewall took the file away again. The media VM,
  outside the run, was given the apps VM to link and reloaded, its sudo answered
  with the password asked for before the go-ahead. No Pi smoke followed the
  failures. The run ended with where each of the two stopped and the command
  that goes on, and `make` exited 2.
- Enter for that password: the go-ahead said that the VMs would ask for what was
  left to type, and the media VM's sudo was typed at the end. While its own
  setup had not finished, it was neither asked about nor reloaded.
- Run again over the Renovate and apps VMs, once a pull on the Pi had taken a
  new commit: nothing was made and the Renovate VM's host key came from the
  guest agent. Asked whether its token had changed, Enter said no, and no
  token was asked for or shown. Each VM's checkout was fast-forwarded to the
  Pi's revision, saying so. A rule admitting every source, appended to the
  Renovate VM's own `proxmox-firewall.sh`, stayed in its checkout and never
  reached the host, as the Pi printed the file from its own checkout. The apps
  VM's file was unchanged, its devices offered as the default. Just before the
  Pi's `make smoke`, the dashboard's summary of the pins was restarted as
  root, the Renovate VM being installed.
- The apps VM's build left unfinished: named and declined, it was left as it
  was and nothing was done. Offered with no VM named, it was removed by
  `proxmox-vm.sh --remove`, then storage `hdd` was made, with no restart, on
  the one free disk the media VM's library did not hold. Then the VM was
  made, in that order. The plan said both. The VMs installed were left to
  their own runs, and the personal VM, whose firewall a fresh login had
  refused, was offered again.
- The apps VM afresh on a host whose `vmbr0` was not VLAN-aware, the one free
  disk holding ext4: Enter at the wipe asked again, and `wipe` took it. The
  plan named the wipe, the bridge and the pool. The build was removed, the
  disk wiped by `proxmox-vm.sh --wipe`, then one run of the host's script made
  the bridge VLAN-aware and the pool, with no restart, and then the VM was
  made, in that order.
- A disk with an empty partition table was offered for the pool as it was.
  The host's script refusing it, its words were shown, and the apps VM was
  not made without its data disk. The run said how to make the pool, then the
  VM, and tried no build.
- The apps VM's first boot reaching nothing, the build's exit 3: its words
  were shown, and the personal VM after it was not tried, saying why. With
  the personal VM's first boot failing so after the apps VM's build, the apps
  VM was installed all the same. A review of the change found it would have
  stopped too, and the case came with the fix.
- `vmbr0` still not VLAN-aware after the host's run: no VM was made, saying
  why.
- The personal VM's build, its restart not back: the build's words were shown,
  and that VM stopped at its build with no step after it. Its passwords were
  shown again at the end, under the ID the build's first line gave, as such a
  build prints no closing line. `make` exited 2.
- The Renovate VM made before, its `.env` holding no token, as an install
  stopped before its `.env` step leaves it: the guest agent read the file, and
  the question offered no Enter to keep a token, refusing Enter. The token typed
  was written to its `.env`.
- The media VM made before, its `.env` holding Mullvad's key: asked whether
  the account had changed, `y`, then the new number, a short one refused
  first. The plan named a new key on the account given.
  `mullvad.sh --replace` took the number without its spaces before the VM's
  `make setup`, which asked for none, as the key was held. The number was
  shown nowhere. Run again with the account unchanged, Enter at the question:
  no number was asked for, and `mullvad.sh` did not run.
- `vm-drive.py` alone, on a terminal, its `ssh` a stand-in. sudo's prompt and
  sudo-rs's, cut at every byte with a wait there longer than the driver's own,
  and sent a byte at a time, showed one line in their place and were answered
  once whole. Quoted in other text, neither was answered, and the ordinary
  prompt showed instead. With no password given, and with the one given refused,
  the prompt named the account and the VM and took what the operator typed. A
  database's refused password, quoted by the command just after sudo took its
  own, was not read as sudo's. Every other byte passed on as it came, a bracket
  at the end of the output within a second. Ctrl-C reached the command, and the
  driver exited 130 though the command then ended with 0. Against a closed port
  it showed ssh's own error and its 255.
- The `vms` step: a dry run said what it would offer, off a terminal and with no
  host it left the VMs, and a host taking no key of the account's was left
  alone. With one that did, it ran the installer, and the real survey found each
  VM made. A VM whose smoke timer was not yet enabled, as an install that did
  not finish leaves it, was offered again and its steps taken again once taken
  up. One whose guest agent was silent was named and left alone. An installer
  that ended with 3, every VM installed and something left, passed the step, and
  the setup ended pointing back at what the installer had named. One that ended
  with 1 failed it, naming `make proxmox-vm` alone. Each VM's `make setup` and
  `make reload` ran the very command the installer runs for its status.
- The `monitors` step gave `uptime-kuma.sh` no VM while each was installed. With
  the media VM a build that did not finish, the apps VM not on the host and the
  personal VM's own setup not finished, it gave those three, and left out the
  Renovate VM, whose guest agent was silent. With a host that did not answer it
  gave none, and went on. Nor did it give any while `qm` printed the process
  alone, as it does for a command that does not end in its time. The script as
  it was gave an installed media VM then, and offered to take its install up
  again.
- Each VM's own setup, stopped at preflight, named the Pi's `make proxmox-vm`
  where the Pi ran it, and its own command where it did not.
- The Pi's reload failing before the Renovate VM's install stopped that VM with
  nothing run on it. The next run repeated the reload, though `.env` no longer
  changed, and the one after it did not. One run by hand settled it as well.
- The media VM again, the Pi's `make smoke` failing: the VM was installed, its
  first run named, and the script's exit was 3.
- The media VM's setup going on without `sso` and `transcode`, `make transcode`
  failing again, then its smoke test and the apps VM's failing too: each VM was
  installed with its firewall, the Pi's `make smoke` ran, and the exit was 3.
  Under the media VM's line came each late step with what tries it again, Start
  at boot, which stayed off, with the command that sets it, and its smoke test.
  Under the apps VM's came its smoke test alone. An escape character planted in
  the lines the VM's setup had written never reached the terminal.
- `make transcode` passing at that second try: Start at boot was set and the end
  no longer named `transcode`. In the same run the apps VM's setup ended with 3
  and had written no late step, so it was taken as stopped there, with no
  firewall written, and the exit was 1.
- The media VM with no card had Start at boot set at once, and `make transcode`
  was not run. One whose card failed `make transcode` with Start at boot on
  already kept it on, and only `transcode` was named.
- The apps VM alone, the media VM's reload for it going on without `plugins`:
  the end said the dashboard links the new VMs and named that step, and the exit
  was 3.
- The scripts as they were before this failed 13 of the same cases: a VM that
  served and failed its smoke test, or whose setup had gone on past a step, was
  said to have stopped, and the media VM was left with Start at boot off.
- With no VM named after those runs, the media VM was offered again under the
  lines its own last run and its reload had left. The apps VM, with all of it in
  place, was not. Taken again, the media VM passed, and the next run asked
  nothing about it.
- Before the runs marked what they left, five faults were each followed by
  `./scripts/setup.sh --from vms`, then a plain `make proxmox-vm`: a smoke test
  that failed, `make transcode` failing, a late step, the Pi's own smoke test
  failing and a session lost in `make transcode`. Both commands said the VM was
  installed and did nothing, the first ending with "Setup complete.", and
  **Start at boot** stayed off where the card had not been proven. With the
  marks, the VM was offered each time, taken and passed, and **Start at boot**
  came on. The Pi's own smoke test alone leaves no VM to offer, and the run it
  failed names `sudo make smoke`.
- Ctrl-C ended the run in the media VM's setup, in the Renovate VM's clone, once
  the personal VM's build had shown its passwords, with a firewall on trial, at
  the Pi's smoke test and at a hidden question. Its last words said where each
  VM stood, or that none was changed. No VM after it was touched, nor the Pi's
  smoke test run. The setup in the VM ended too, and the clone left nothing, so
  a run at once after it installed the VM. The build's passwords were shown
  again. The firewall on trial was taken away where there had been none. Where a
  session dropped instead, the one before was put back. The next run offered the
  VMs taken. No terminal was left changed, no work folder and no command at
  work.
- Before that, Ctrl-C in a VM's `make env-import`, clone, setup or smoke test
  ended that step alone, and the next VM's began. A clone went on in the VM, and
  a run at once after it stopped there. A firewall on trial that shut the Pi out
  stayed on the host, as it did after a lost session. The next run for that VM
  could not log in, and one with no VM named said it was installed.
- 25 sessions dropped at a hidden question left no work folder. Where the end
  was left to the trap on `EXIT` alone, 6 of 25 had.
- Ctrl-C in the `vms` step of the gateway's own `setup.sh` ended with the same
  words, then with this Pi's own steps done and `make proxmox-vm` to go on.
- The media VM made afresh with its card kept back: `ollama` left
  `MEDIA_PROFILES` on the Pi before the reload, and so never reached the VM's
  profiles, the rest as they were. The run said so before the go-ahead, named
  nothing as left and exited 0.
- The same VM with its card given and still on the host's driver after the
  restart: it was made without the card and without `ollama`. The end named
  both, with what attaches the card, and the exit was 3.
- The installer as it was before those two failed four of their cases: both VMs
  were given `ollama`, and the second run named the card and exited 0.
- The host lost once the go-ahead was given: the run ended with a line for the
  VM it had not finished, and the command that goes on.
- The first runs found five faults, each fixed. `tee /dev/stderr` could not open
  another account's terminal. The apps VM's printer reads its ports through the
  whole model, which needs secrets only the VM holds, so the Pi gives those
  placeholders. The survey stopped on a disk path resolving to nothing. The test
  expected `make` to exit 1, and read a log's last line through a substitution
  that drops its newline. The first run of this round found one more:
  `make proxmox-vm` passes an empty name when given none, which the check for
  builds that did not finish took for a named run, so nothing was made. Fixed,
  that check reads only the names given. The first run with the restart's wait
  hung, a fault of the test's own: the personal VM's case waited to answer an
  offer to remove a build the case before had already removed.
- The operator's first run, on the real host the same day: the four builds an
  earlier run had left were removed, two disks wiped and storage `hdd` made.
  Each VM was then made, each build ending with its host keys and passwords, and
  the media VM took its card and library disk (media/docs/records.md, the card
  at the VM's start). The Renovate VM, made last, timed out the Pi's login,
  which came seconds after its build returned, as its restart began. The other
  three VMs took their checkouts, each directory made through the guest agent.
  Their `make setup` stopped at preflight, run as the operator without
  `/usr/sbin` on its `PATH`. Fixed, each directory's `scripts/lib.sh` puts
  `/usr/sbin` on the operator's `PATH`, and the build waits for sshd after its
  restart.
- The same run showed two cosmetic faults. Each VM's packages printed
  systemctl's two lines on netavark's unit under firewalld, which no host
  runs. The apps VM's `set SEARXNG_CONTACT_URL` followed the summary of the
  Pi's values, as a stray. Fixed, `tools/host-packages.sh` drops those two
  lines from apt's output, and the operator's values are named in a sentence
  after the Pi's. In a Debian 13 container with systemd, the script's own
  install of netavark printed neither line and kept the rest. An install of a
  missing package there still exited 1 with apt's error.
- The operator's `make setup` on 2026-12-25: its `vms` step passed over the
  media, apps and personal VMs as made, though each install had stopped at
  preflight. The Pi's smoke read the Renovate VM's tiles from the summary the
  reload had run, before the VM held the Pi's key. The driver's line came
  before the answer the VM echoed. Each is fixed as above.
- The operator's next run took up the three VMs not installed, and each
  `make setup` stopped again: the media VM's at its stack, for Jellystat's
  Postgres and Ollama (media/docs/records.md), the apps VM's at `validate`,
  which wanted the Omada devices of a profile that was off, and the personal
  VM's there too, for a `BACKUP_AGE_RECIPIENT` nothing had asked for. The Pi's
  `monitors` step, run before them, counted three of the media VM's as down.
  Each is fixed, and `tests/install-env.sh` makes each VM's `.env` as an install
  from the Pi leaves it and holds it to that VM's own checks.
- Not run: a VM installed whole on the host (docs/gaps.md, item 56), and a run
  ended there by Ctrl-C or a lost session.

### The Proxmox pages (2026-11-07)

docs/08-proxmox.md was read against Proxmox VE 9.2, its manuals at 9.2.13 and
qemu-server at its commit of 2026-11-05. A restore comments out a drive marked
`backup=0`. `qmrestore` takes a storage volume ID. Every `qm`, `qmrestore` and
`pvesm` option the pages use exists. 9.2's nftables firewall is still opt-in.
`sysfb_init` is still a `device_initcall` in Linux 7.4-rc1, so
`initcall_blacklist=sysfb_init` still names it on Proxmox VE 9.2's kernel.
Not run: any of it on a Proxmox host.

## Authentik

### From empty, and upgraded in place (2026-12-18)

On 2026-12-18, under Podman 4.9.3, taken before the three days the estate waits
for a release. Authentik 2026.11.0's server and worker and Postgres 19 at its
pin started from empty, as the stack runs them, with the fixture's `.env` and
the estate's blueprints. Every migration applied and 36 of the 37 blueprints.
`look.yaml` failed on a deadlock in Postgres against the worker's other
applies, as the converge expects, and its apply, run again as the converge runs
it, succeeded.

- Stopped, then started at 2026.11.1 over the same database, the server was
  ready in 10 seconds and the worker healthy 3 seconds later. Neither applied a
  migration, and the database's list of applied migrations held the same 809
  rows. Every blueprint stood successful once the worker's pass ended, with no
  error logged.
- At each release, `akadmin` took `AUTHENTIK_BOOTSTRAP_PASSWORD` through the
  default authentication flow and was asked for a second factor. The brand read
  PurpleCoral with `look.css` as its styles, and served its icon.
- Not run: `make authentik`'s converge and check, the outpost, a member's
  sign-in or the Pi.

On 2026-12-04, in a box at Authentik 2026.11.0, from an empty database, the
`authentik` step converged in 3 minutes 52 seconds, waiting out 622 migrations
and the worker's own first pass over 37 blueprints. That pass left the brand and
nine flows as upstream draws them, the five alert rules telling no one and
Authentik's bootstrap blueprint enabled. The converge named each, applied
`look.yaml` and `alerts.yaml` again and set the settings. The check then named
only `akadmin`'s missing second factor, as on any first install, and a second
converge found Authentik matching.

- Upgraded in place from 2026.8.7, where `pat` had joined, Authentik migrated
  its database as it started, and the converge found it matching in 4 seconds.
  `pat` signed in as before. Each account with a usable password held it as a
  password device, where 2026.11.0 keeps passwords. The settings held, and the
  check named only `akadmin`'s second factor.
- `akadmin`'s first sign-in, as the install guide gives it, took
  `AUTHENTIK_BOOTSTRAP_PASSWORD` and offered a passkey or an authenticator app.
  With an app enrolled and the offer answered, it was signed in as a member of
  `gateway-admins`, and the check named it no more.
- The worker applies a blueprint when its file is written, and looks over them
  all when one is made anew. At 2026.8.7, applies side by side once failed on a
  deadlock in Postgres, and an apply of `require-mfa.yaml` or `sources.yaml`
  that ended after `look.yaml`'s put upstream's heading back. So the converge
  waits for each apply to end and applies `look.yaml` last. At 2026.11.0, each
  sync of the tree put the heading back, and each converge set it again.
- A blueprint's hash now covers the values its `!Env` tags read, so when `.env`
  changed, the worker applied `sources.yaml` again by itself. Three times the
  converge's own apply met it, as "a worker task held the same rows", and
  applied at its second attempt.
- On 2026-11-27, `make smoke`'s outpost check sent all thirty-two forward-auth
  hosts to sign in: with no session, with the cookie's signature altered and
  with the cookie as issued.
- Not run: on the Pi.

### A check that changes nothing (2026-12-25)

Authentik 2026.11.1's server, worker and Postgres at the pins, in one pod under
Podman 4.9.3, converged with the fixture's `.env` and the gateway's blueprints.

- With the MFA stage set by hand to skip, `authentik-blueprints.sh --check`
  named it and exited 1 in 19 seconds. The stage still said skip, and
  `require-mfa.yaml`'s last apply kept its time. Before the check ended where it
  reports, the same run went on into the apply, put the stage back and exited 0,
  after which `make smoke` passed it.
- With the stage as declared and `akadmin` without a device, it printed the
  account's line alone and exited 3. `smoke.sh`'s own lines then passed what the
  blueprints declare and failed the account. The converge before it had printed
  the same account as a note.
- `tests/authentik.sh` found the fault where the check went on, and held it to
  one read of the worker once it ended.

### What the check names (2026-12-25)

On the same Authentik 2026.11.1, with what an administrator's session could
leave behind planted by hand, `authentik-blueprints.sh --check` named every one,
exited 1 in 42 seconds and changed nothing.

- **Code and scripts.** A permission check, permission checks turned on, a
  redirect stage bound to the sign-out flow and a footer link whose address was
  a script. The converge set the flag and the links back itself.
- **The providers' sign-in.** With no provider on, the second factor's stage
  taken from `household-source-authentication` and a policy bound to its login,
  neither of which the check before had named.
- **Accounts and roles.** Beside `akadmin`, an account made by hand in
  `gateway-admins` with a password and no device, and a role with the right to
  reset a password, held by two members. An account in `personal` with no way to
  sign in was not named, nor a role no one held.
- **Tokens.** One of a member's that never expired, and two of `akadmin`'s, one
  of which did. A member's with an expiry was not named, nor were the
  outpost's own.
- **The converge after it** put the second factor's stage back as well, left the
  permission check, the redirect stage and the policy for a person, named them
  again and exited 1. The command it prints removed the permission check. With
  the rest put right by hand, `--check` named `akadmin` alone and exited 3.

### Each failed sign-in counted (2026-12-25)

On the same Authentik 2026.11.1, through its own server from addresses of the
run's own, each case with every score cleared first.

- With Authentik's own limits on a name's score, -5 and 5, a device that failed
  once and loaded the page again had 100 wrong passwords judged in 205 seconds,
  and the right one then went on to the second factor. A member who had signed
  in had 37 judged at another's name over five sign-ins, 8 in each after the
  first, where the run stopped trying. Their own sign-in had left a score of 1
  for the failures to use up.
- The converge named the limits and set them to -1000 and 0. The first device
  then had 5 judged after its reload and the member 5 in all, and every sign-in
  either opened next was turned away before a name was asked.
- With eight sign-ins open at the password page before the first failure, 12
  were judged under either pair of limits, since each still had its first try.
- Not run: through Traefik, whose own rate limit does not cover the sign-in.

### A client's secret from a file (2026-12-25)

On the same Authentik 2026.11.1, with a client made for the run whose secret its
blueprint read by `!File`:

- The file's text, without its line break, became the client's secret, and a
  changed file the new one. With the file gone the apply was refused and the old
  secret stayed.
- An empty file was applied and left the client an empty secret. A token request
  with a made-up code and no secret then failed on the code alone
  (`invalid_grant`). With a secret set again, the same request was refused as
  from no client (`invalid_client`).
- An empty variable, read by `!Env`, was refused.

### The personal VM's clients, as an upgrade (2026-12-04)

In a box at Authentik 2026.11.0, restored to a gateway converged before the
seeds and openGym's client, with openGym behind a forward-auth provider named
`openGym` and an `.env` holding eight client secrets and no seed:

- The `sso` step made `MEDIA_SSO_SEED`, `PERSONAL_SSO_SEED` and
  `OPENGYM_OIDC_CLIENT_SECRET`, kept the eight and left `.env` at mode 600 and
  its owner's. Run again, it found every seed and secret there.
- `make validate` passed, comparing six personal clients, openGym's among them.
- The worker, restarted with the new secret in its environment, applied
  `access.yaml` itself. openGym's forward auth was the hidden application `gym`
  on a provider named `openGym forward auth`, bound to `personal` and on the
  outpost. The client `openGym` was confidential, with the ID `opengym`,
  `authorization_code` alone, a 64-character secret, a strict return to
  `https://gym.<domain>/api/oidc/callback` and the scopes `email`, `opengym`,
  `openid` and `profile`. Its application, `opengym`, was bound to `personal`.
- The converge applied `look.yaml` alone, for the sign-in heading the worker's
  start had put back, and found Authentik matching. A second converge found it
  matching at once.
- `openGym household` gave a member of `personal` `["personal"]` as
  `opengym_groups`, and an account outside it an empty list. Both test accounts
  were then removed.
- With `OPENGYM_OIDC_CLIENT_SECRET` emptied, `make validate` failed `gym` in
  `PERSONAL_PROFILES`, naming `make reload`, and the `sso` step made the same
  value again.
- On copies of the three examples, the seeds derived each VM's clients alike on
  both sides: nine secrets of 64 characters, each equal to its gateway copy, and
  openGym's to `openssl`'s HMAC-SHA256 of the label and its client ID. The VM's
  side, with neither a seed nor a secret, wrote nothing and exited 3.
- With personal/ beside, `../tests/validate.sh` compared openGym's client with
  `opengym-api`, the service behind the web container its route reaches. A
  return address named on another host failed, and one left unnamed was noted as
  not compared.
- The stack step restarted the worker, then stopped on what needs the network,
  which a box lacks: CrowdSec's hub, Traefik's plugin, Unbound and wg-easy.
- On 2026-12-02, `Personal email` and `Wallos household account`, run by
  Authentik's own test of a mapping, answered as decided for a member, a member
  without the attribute and an account outside `personal`.
- Not run: a sign-in through the personal VM's clients (its docs/gaps.md, item
  3), or on the Pi.

### Passkeys (2026-12-04)

At 2026.11.0, through the flow executor as a browser drives it, with a software
authenticator:

- At enrolment, Passkey and Authenticator app were offered. `kim` joined with a
  passkey, which alone then signed in, with no password, code or offer. The
  sign-in page asked for it with user verification required.
- A passkey was refused without user verification, and so was a counter that did
  not rise.
- The same authenticator, enrolled again from the settings, was turned down, as
  the page excludes each credential the account holds.
- `lee` joined with an app, took the offer at a sign-in and then signed in by
  passkey alone.
- In Chromium's virtual authenticator, `mia` joined with an app, took the offer
  after the code and enrolled a passkey. With the cookies cleared, the sign-in
  page's own request for a passkey, which that authenticator answers at once,
  signed `mia` in before a name was typed. The settings then said the key was
  already registered.
- The setup stages are the gateway's own, `gateway-passkey-setup` and
  `gateway-app-setup`, since upstream's blueprints put upstream's names back at
  a first start.
- On 2026-12-01, at 2026.8.7, the offer after an app gave now, next time and
  never, each answer kept. Planted, then named by `--check` and put back: user
  verification preferred, a passwordless flow linked and passkeys taken through
  the second-factor stage.
- Not run: a browser's own passkey prompt, where a person picks the passkey, or
  on the Pi.

### qui's sign-in (2026-12-01)

qui v1.37.0 with the stack's settings. An administrator signed in by passkey
came back with a code and was given a session. A household member was given no
code. On Traefik v3.8.0, `qbit.<domain>` served qui's page while qui ran, and
qBittorrent's own 3 seconds after qui stopped. Not run: through the gateway's
TLS and forward auth.

### OpenID (2026-12-04)

At Authentik 2026.11.0, through the test Traefik, the run playing each client's
part:

- For Jellyfin's client, `pat` signed in by password and code and came back to
  its redirect with a code and the state as sent. The code, with the client's
  secret and its `S256` PKCE verifier, gave an access token and an ID token for
  an hour. The ID token's RS256 signature verified against the provider's keys.
  It named the provider's own issuer, Jellyfin as its audience, the nonce as
  sent, `sso-pat`, the address and the groups `jellyfin-users` and
  `household-music`. Userinfo named the same subject.
- The same code a second time was refused as `invalid_grant`.
- At qui's client, which admits `gateway-admins` alone, `pat` was refused at the
  provider with "Permission denied".
- Not run: Jellyfin's or qui's own handling of the answer, or the personal VM's
  clients (its docs/gaps.md, item 3).

### Sign in with Apple, Google and GitHub (2026-12-04)

In a box, with one HTTPS stand-in answering as each provider under a CA made for
the run, GitHub at Authentik 2026.11.0:

- `alex` joined by GitHub from an invitation's page, asked only for a username
  and a name, then an authenticator app, into `jellyfin-users` and
  `household-music`, the groups the link named. The exchange carried an `S256`
  PKCE verifier of 128 characters. Renamed under the same number, `alex` still
  signed in.
- Another GitHub account holding `alex`'s old login was refused without an
  invitation and given no session, and so was `alex`'s spent link.
- A join by GitHub sets no password, so it went through while Have I Been
  Pwned's range API failed.
- The check named a GitHub source planted among an OpenID provider's federation
  sources.
- With both set, the sign-in page offered GitHub and Google. Switched off, each
  source stayed with its links, its button went and GitHub's start and callback
  answered 404. Switched on again, `alex` signed in by GitHub, then the app's
  code.
- On 2026-12-03, at 2026.8.7: with none set, neither page offered a button, and
  the join page refused anyone without an invitation. Members joined by Google
  and by Apple, each asked only for a username and a name, then an
  authenticator app. Apple's client secret, signed by Authentik, verified as
  ES256. An account at Google holding a member's address was refused without an
  invitation. Authentik's Apple and Google sources did not change by 2026.11.0.
- On 2026-12-25, at 2026.11.1 with a stand-in for GitHub, `olive` joined and
  left at the second factor. The account had no link and no password, and the
  next sign-in by GitHub was refused. With the link kept as the account is
  written, `peter` did the same, and the next sign-in by GitHub asked for an
  authenticator app, then opened a session. `quinn` joined in one go, `sam` by a
  password, and `rosa`, whose invitation's group lost its mark meanwhile, was
  told so and had no account made.
- Found and fixed: a removed binding broke `sources.yaml`'s apply, which a
  `!Find` now guards. An identification stage with no user fields was refused
  whole, so the entry states upstream's two.
- Not run: against Apple, Google or GitHub themselves, a browser's handling of
  Apple's cross-site POST or a sign-in on the LAN through the Pi's certificate
  (docs/gaps.md, item 50).

### Groups by invitation (2026-12-04)

At Authentik 2026.11.0:

- `authentik-blueprints.sh --check` named the three marks the policy refuses, on
  a group under `gateway-admins`, a superuser group and `personal`. It named the
  first group's parent as well.
- `make invite` refused eight lists of groups, each saying why, and made no
  link. A link naming `jellyfin-users` and a marked group put its member in
  both. A link naming none, or made in the admin interface, gave
  `jellyfin-users` alone.
- Two links forged in Authentik, naming `gateway-admins` or a group the policy
  refuses, were refused as they were opened.
- A group unmarked while someone was at the prompt stopped the join with nothing
  written, and the page said why (`household-enrollment-not-joined`).
- With a stand-in for Have I Been Pwned's range API, a breached password was
  refused at joining and at a change, and the stand-in saw only the first five
  hex digits of each hash. With it down, a change failed after 31 seconds,
  naming it. Answering 503, it failed a change with Python's own words, "not
  enough values to unpack". A join by a provider sets no password, so it went
  through while the API failed.

### Hardened by Authentik's own guide (2026-12-04)

At Authentik 2026.11.0, through a Traefik of the run's own on the gateway's
rendered configuration, CrowdSec's plugin left out:

- Every page carried `authentik-csp`, `X-Frame-Options: DENY` and HSTS for a
  year, subdomains included. An upload came back under Authentik's own
  sandboxing policy, and without its token answered 404.
- Writes to expression policies, property mappings, sources' mappings, prompts,
  blueprints and CAPTCHA stages answered 418, 57 requests in every spelling
  tried, a method in lower case among them. Reads answered 200, and a write
  elsewhere still reached Authentik. Straight to the server, a write spelt with
  an encoded slash made a policy, so the spellings reach Authentik's routes.
- On 2026-12-25, at Traefik v3.8.3 on its own, 13 writes to a permission check
  or a redirect stage answered 418: by each method that writes, in capitals,
  with every slash encoded and with a letter encoded. The rule before had let
  all 13 by. The five it refused still answered 418. Reads of the two, and
  writes to a role, a prompt stage, a login stage, the system settings and the
  sign-in, went by.
- A failed sign-in naming another address in `X-Forwarded-For` was scored
  against the caller's own.
- Read back after each step, a wrong password scored -1, a wrong code -2 and a
  name that matches no one -2. A sign-in set its name's score to 0 from below,
  then added 1, which the limits held since keep at 0. Each score kept the time
  of the failure or sign-in that first set it, and an expiry an hour after it.
- When the address's scores summed to -5, it was turned away before a name was
  asked, while `pat` signed in from elsewhere. Once its scores were deleted, it
  was let in again.
- Eight failed sign-ins and five errors raised by hand put thirteen notices in
  an administrator's bell. An event for a changed model, raised the same way,
  put none there.
- With the settings as converged, impersonation answered 401. Changed by hand,
  impersonation on, no reason asked and Gravatar were each named by the check,
  and the converge set each back. The initial setup flow admitted no one.
- An app password sent to the outpost as Basic, from Traefik's own address, came
  back 200 as `akadmin`. Through Traefik, with no header, Basic or a bearer
  token, it was sent to sign in, as Traefik sends the outpost no
  `Authorization` (`intercept_header_auth` in `access.yaml`). From any other
  address the outpost answered 404.
- Not run: on the Pi, or through CrowdSec's plugin.

### PurpleCoral's look (2026-12-04)

In a box at Authentik 2026.11.0, the pages drawn in Playwright's Chromium, light
and dark, wide and phone-sized:

- The flow pages drew the logo of their theme over the page's reef, with
  "PurpleCoral" in the tab's title, under `authentik-csp` and with no refusal
  reported. Each flow, the library and the settings drew the reef `look.yaml`
  gives it.
- Signed in as a member, the library and settings drew in the brand, and drew
  otherwise with the brand's styles cleared. The admin interface's pages drew
  the same, pixel for pixel, with the styles and without them. The check named
  the cleared styles, and the converge put them back.
- A session from a recovery link drew without the brand's styles, as Authentik
  draws such a session.
- `/if/admin/` alone came under `authentik-csp-admin`, now without
  `'unsafe-eval'`. Seven of its pages drew with no refusal, the Applications
  guide, notes written in Markdown and a provider's setup panels among them.
- Less transparency, more contrast, less motion and forced colours, each
  emulated, drew as `look.css` intends. Under forced colours, the card and the
  tiles stood on the system's ground within its border. As a Pixel 7, every page
  drew, none wider than the screen. One load of the library under less motion
  failed to fetch the applications, and three more drew.
- Chromium's accessibility tree names the logo PurpleCoral and the signing-out
  page's heading "Signing out". The loading card's spinner drew in the palette's
  violet, light and dark.
- On 2026-12-03, at 2026.8.7, the reefs held through a turn of the theme, and
  the second factor's two forms drew no PatternFly blue in any state, hovered,
  focused or pressed. `validate.sh`'s checks of the look refused each of the 45
  faults planted on copies of the files in three runs, and passed the files as
  they stand.
- On 2026-12-14, `look.css` in a stand-in page, in its head and adopted into
  shadow roots named as Authentik's, in Chromium, light and dark. Each glass
  button and tile, the second factor's choices and the library's tiles among
  them, brightened over 0.35 seconds, where the file before it snapped at once.
  With less transparency asked for, each stayed opaque under the pointer, where
  before it turned translucent and the tertiary buttons were translucent
  throughout. At rest each drew as before. Mixed by `color-mix()`, a hovered
  fill's top reached the colour the file before it drew, 0.2 white dark and
  0.88 light.
- Not run: Firefox, Safari, a phone's own browser or a screen reader
  (docs/gaps.md, item 51).

### `akadmin`'s password by command (2026-12-24)

On 2026-12-24, `authentik-password.sh --check` against Authentik 2026.11.1's
worker and Postgres 19.0 at the pins, under Podman 4.9.3, with `akadmin` made
by the bootstrap:

- It exited 1 naming `.env` and the worker's environment while both held the
  bootstrap password, and the worker's alone once `.env` held another value.
  The password device's failed attempts stayed 0, and its hash as it was.
- After the command on a terminal, which showed a password of 32 characters
  and wrote `.env`, it exited 0. With `akadmin` deactivated it exited 0, saying
  so, and with the worker stopped it exited 2.
- Not run: `make smoke` on a whole install, which runs the same command.

On 2026-12-07, `make authentik-password`'s script, against Authentik
2026.11.0's server and worker and their Postgres at the pins, under Podman
4.9.3 on Ubuntu 24.04.5, with the fixture's `.env` and Authentik's own
blueprints alone:

- Before it, the bootstrap password signed `akadmin` in through the default
  authentication flow. With its output not a terminal, the script refused and
  changed nothing.
- On a terminal it showed a password of 32 characters, and the flow then signed
  `akadmin` in with it alone. The bootstrap password and the value it wrote to
  `.env` were both refused. `.env` kept mode 600 and every other line, and a
  second run showed another password, which replaced the first.
- With `akadmin` deactivated and its password locked, the run said both. The new
  password was refused while the account stayed deactivated, and signed in once
  it was activated, with no unlock by hand. Authentik recorded the unlock event
  against `akadmin`. A lock kept, as the first version kept it, refused the new
  password while the account was active, and 2026.11.0's admin interface had no
  unlock to offer.
- With no account named `akadmin`, with the worker stopped and with `.env`
  immutable, the run failed and said why. The first two changed nothing. The
  third showed a password that then signed in, left `.env` as it was and named
  the error.
- Not run: a Pi, or the estate's own blueprints, whose second factor the sign-in
  flow then asks for.

### Password recovery by email (2026-12-23)

Authentik 2026.11.1's server, worker and Postgres at the pins, in one pod under
rootful Podman, with the fixture's `.env`, the estate's blueprints and the
stacks' settings for the three. Beside them, a stand-in for Cloudflare's relay
took implicit TLS on port 465 under a certificate the worker trusted. It took a
login as `api_token` with the token's file and no other, refusing another with
`535 5.7.8`, refused a sender outside the domain with `550 5.7.1 Sender
denied`, and kept each message. The flow was driven through Authentik's flow
executor as a browser drives it, for three accounts: one with an authenticator
app, one with no second factor and one deactivated. 36 checks held:

- With `EMAIL_SEND_FROM` set, `authentik-blueprints.sh` found Authentik matching
  the files: the flow, its five stages, the sign-in page's link and the
  brand's.
- The sign-in page named the flow. The mail came from `EMAIL_SEND_FROM`, as
  envelope and header, with the subject the blueprint gives. Its link opened on
  the page asking to continue, then asked for the second factor: a wrong code
  was refused, and the right one led to the password. A short password was
  refused. With the breach check off for the run, since the run's network
  could not reach Have I Been Pwned, the new password was written and nobody
  was signed in. The new password then signed in and the old one failed. The
  link, opened again, led back to the start.
- The account with no second factor was turned away after the link. The
  deactivated one reset its password and stayed deactivated. A name matching no
  one met the same page, and no mail was sent. The fourth mail asked for within
  the hour was not sent.
- Every login at the relay was `api_token` with the token's file.

Beside it:

- With the breach check on and Have I Been Pwned out of reach, every new
  password was refused, as at joining.
- Emptied, with the server and worker made again: the flow, its stages and its
  prompts were deleted, and Authentik cleared both links. All seven of the
  estate's blueprints read successful, the converge found Authentik matching,
  and `--check` named only `akadmin`'s missing second factor, as on any fresh
  install. Set again from there, the converge made all of it afresh and the
  drive held again. A first form of the file, whose flow entry had no
  condition, failed every apply once the flow was gone, and the worker retried
  it without end. The condition ended that.
- `scripts/recovery-mail.sh relay` passed the stand-in. It failed a wrong token
  and a sender outside the domain, naming each, and noted the relay out of
  reach. `members` printed each active account's address, the deactivated one
  left out, and refused a terminal. `test` sent Authentik's test message, and
  with the token refused gave the worker's timeout and the relay's answer.
- On 2026-12-25, `scripts/recovery-mail.sh relay` met relays that were not
  Cloudflare's, by their certificates. One that signed itself, and one from a CA
  the worker trusted for another name, each failed it, saying which, and was
  sent nothing. One from that CA for the relay's own name passed. Before the
  command checked the certificate, the first was sent `api_token` and the token,
  and the command passed.

Not run: Cloudflare's relay and Email Sending themselves, a real mailbox, a
phone's browser and the Pi.

## Traefik and the routes

### Traefik v3.8.3 (2026-12-22)

On 2026-12-22, v3.8.3's index was published again with a riscv64 build added.
Its amd64, arm64, arm/v6, ppc64le and s390x manifests are the pin's, byte for
byte, so the pin moved to the new index and what ran on 2026-12-18 holds. The
amd64 build gave v3.8.3 and Go 1.27.5.

On 2026-12-18, under Podman 4.9.3, taken before the three days the estate waits
for a release. `images/traefik/Dockerfile` built on it with the plugin's v1.8.5
archive copied in, as Podman 4.9.3 refuses `ADD --checksum`, and the archive
hashed to the sum the `ADD` pins. Its own checks in the build passed.

- Run read-only with every capability dropped, on a test `traefik.yaml` with
  `localPlugins` and `abortOnPluginFailure`, it logged `Plugins loaded.` and
  served within 2 seconds, built with Go 1.27.5.
- The rendered `crowdsec` middleware, pointed at stand-ins for the LAPI,
  AppSec and a backend, gave the results under The CrowdSec plugin v1.8.5, and
  the rendered Ghostfolio refusal those under The routes the apps keep to
  themselves.
- Every file the estate cites at v3.8.2 is unchanged at v3.8.3, so each
  citation moved with its lines as they were. Its changes are fixes and
  dependency bumps, the handshake of a TCP router bounded by its entry point's
  `readTimeout` among them, and a `TLSCurve` field in each access log line,
  which the log keeps, as it keeps every field but the headers.
- Not run: the 59 routers' comparison with the release before, HTTP/3, an arm64
  build, the sandbox or the Pi.
- On 2026-12-25, what an image's labels could do through the Docker provider.
  `auth.` answered 403 from a file's router on an allowlist. A container then
  ran with no network and no `traefik.` label of its own, its image's labels
  naming a router at a higher priority and a server's address. The same request
  answered 200 with that server's page until the container stopped.
- The same day, the routes the labels gave against the same in files, on the
  tree rendered for the tests, with a stand-in for the engine's API: 70 routers
  each way, alike in rule, priority, entry point, TLS and middlewares, and alike
  in each service's address, strategy and forwarded host. By label, `ntfy.`
  answered 404 while its container was starting or unhealthy, though it served.
  From the file it answered 200 throughout.
- The same day, a body that took 75 seconds to send, on the rendered static
  configuration. At `readTimeout: 60s` Traefik stopped at 1,245,184 of its
  1,500,000 bytes, with 499 over HTTP/1.1 and 502 over HTTP/2. At `1h` both
  arrived whole and answered 200. An answer that took 75 seconds to send came
  whole over both at either setting. Not run: HTTP/3, or an hour.
- The same day, the routes of `.env.example`'s profiles for 95 seconds, with
  every guest unreachable. With each health check always there, 16 of the
  warnings `Health check failed.` were for the six services whose profiles are
  off, and with each in a block on its profile none was. A check every 30
  seconds that fails writes 2,880 of them a day, so the six wrote 17,280, some
  256 bytes each. mawk and Alpine's busybox awk kept the same blocks.
  `validate.sh` failed by name a check on another profile, in no block and on
  another path, qui's in a block, and `config-render` without
  `PERSONAL_PROFILES`, the `ntfy` tree or `ADMIN_PEERS` as the host derives it.
- The same day, by label, in a box with every service at work: eleven minutes
  after a restore, `traefik.`, `admin.`, `status.` and `logs.` still answered
  404, each container healthy since 8 to 38 seconds after Traefik's start.

### The CrowdSec plugin built into Traefik's image (2026-12-09)

`images/traefik/Dockerfile` at v3.8.1 and the plugin's v1.8.4, with the
rendered `traefik.yaml`. Podman 4.9.3 on the test host refuses
`ADD --checksum`, so its steps ran there with the archive copied in, and the
`ADD` line ran under Podman 5.4.2, Debian 13's, in the sandbox.

- The archive the catalogue serves Traefik hashed to the sha256 the `ADD` pins.
  Under 5.4.2 the line fetched it with `PLUGIN_VERSION` filled into its
  address, and the same line with one digit of the sum changed failed the
  build with `checksum mismatch`.
- The image held the plugin at `/plugins-local/src/<module>`, owned by root
  and read-only to Traefik. Run with no network, Traefik logged
  `Plugins loaded.`, built a router through the `crowdsec` middleware and made
  no `/plugins-storage`.
- In the sandbox's isolated gateway, which reaches no catalogue, `make reload`
  took the image under the reference `tools/images.sh` names, and `gw-traefik`
  read healthy. The pulled image with the plugin fetched at start had stayed at
  `starting` there. `smoke.sh` found HTTPS served on 443, every refusal on its
  route, AppSec answering Traefik's key with 214 virtual patches, and the
  plugin pulling decisions from the LAPI 2 s earlier.
- `validate.sh` passed the image and the plugin's declaration, and failed each
  fault planted on a copy, naming it: the plugin under `experimental.plugins`,
  a module the Dockerfile does not fetch, `abortOnPluginFailure` off and an
  `ADD` with no sha256.
- Not run: an arm64 build, CI publishing the image, the Pi, or a ban through
  the plugin from an untrusted address.

### The CrowdSec plugin v1.8.5 (2026-12-18)

On 2026-12-18, taken before the three days the estate waits for a release,
built into Traefik v3.8.3's image with the rendered `crowdsec` middleware.
Python stand-ins played the LAPI, AppSec and the backend, each logging what
reached it, over HTTP/1.1 and h2c from a trusted proxy's address.

- Bodies of 0, 998, 65274, 65280, 65288, 298839 and 1992397 bytes, then of
  exactly 65535, 65536 and 65537, each reached the backend whole, its sha256 the
  same as sent, and each answered 200. AppSec was sent the whole body under
  65536 bytes and the first 65536 at or over it.
- A body AppSec refused answered 403, as did `/.env`.
- Once the stream had given its decisions, `X-Forwarded-For: 192.0.2.66`, a
  banned address, answered 403, and so did `::ffff:192.0.2.66`, the same
  address written another way. An address inside a banned range answered 200,
  as did a clean one. The plugin logged that it skipped one decision whose
  value is not an address, the range's.
- On 2026-12-09, v1.8.4 beside v1.8.3 against CrowdSec v1.8.3: an
  absolute-form request reached AppSec in origin form, and every 403 carried
  `Cache-Control: no-store, private`.
- Not run: CrowdSec itself, HTTP/3, the captcha page or the Pi.

### The CrowdSec plugin v1.8.3 (2026-12-07)

Beside v1.8.2, each fetched from Traefik's catalogue by Traefik v3.8.0 with the
rendered `crowdsec` middleware, against stand-ins for the LAPI, AppSec and a
backend that logged what reached them. It was taken before the three days the
estate waits for a release.

- Both refused the LAPI's ban, a decision of an unknown type and `/.env`
  through AppSec with 403, and let a trusted address through uninspected. A
  `DELETE` over h2 with no `Content-Length` reached AppSec with its headers
  alone under both.
- An `allow` decision let its address through, where v1.8.2 refused it.
- A client's `X-Crowdsec-Appsec-Transaction-Id` no longer reached AppSec, as
  it did under v1.8.2. A client's `X-Crowdsec-Appsec-Ip` was replaced under
  both.
- An h2 `POST` with no `Content-Length` passed empty and at 100 KiB, of which
  AppSec was sent the first 65536 bytes and the backend all 102400. v1.8.2
  refused both. A gRPC one was refused under both.
- Not run: HTTP/3, or the Pi.

### Compression (2026-12-09)

Traefik v3.8.1 at its pin, on a test host with 4 vCPUs, compressed two of the
Omada controller's assets from a stand-in backend: ECharts' script of 1,012,066
bytes and an Ant Design stylesheet of 379,889. Each encoding answered 100
requests, twice, and the CPU is Traefik's own.

| Asset      | Encoding | Bytes   | CPU per request | Wall per request |
|------------|----------|---------|-----------------|------------------|
| Script     | none     | 1012066 | 2.6 to 2.8 ms   | 8.4 to 11.5 ms   |
| Script     | zstd     | 364117  | 12.2 ms         | 17.8 to 19.3 ms  |
| Script     | gzip     | 339712  | 19.4 to 20.1 ms | 26.2 to 26.6 ms  |
| Script     | Brotli   | 303450  | 56.7 to 58.9 ms | 63.5 to 68.0 ms  |
| Stylesheet | none     | 379889  | 1.9 to 2.2 ms   | 8.1 to 8.4 ms    |
| Stylesheet | zstd     | 56678   | 4.1 to 4.5 ms   | 9.6 to 10.0 ms   |
| Stylesheet | gzip     | 50914   | 5.3 to 5.5 ms   | 10.9 to 11.1 ms  |
| Stylesheet | Brotli   | 40977   | 12.3 to 12.4 ms | 17.4 to 18.1 ms  |

- With `compress: {}`, `Accept-Encoding: gzip, deflate, br, zstd` was answered
  with gzip, as were `gzip, deflate, br` and `gzip, deflate`.
- With the template's list, zstd then gzip, the first was answered with zstd,
  the other two and `zstd;q=0.5, gzip` with gzip, and `br` alone and `identity`
  uncompressed.
- Not run: the Pi, HTTP/3, or an answer under Traefik's 1,024-byte minimum.

### Capabilities at each root start (2026-12-19)

Each pinned image under Podman 4.9.3 with `ALL` dropped and the set its stack
now adds, beside a run with the engine's set:

- Unbound 1.26.3 on `unbound.conf` with `NET_BIND_SERVICE`, `SETGID` and
  `SETUID` answered `alive.gw-health` as `unbound`, with no effective
  capability, and logged as with the engine's set. Without `SETGID` and
  `SETUID` it stopped, unable to set its group, and without
  `NET_BIND_SERVICE` it could not bind 53.
- AdGuard Home v1.0.2 with `NET_BIND_SERVICE` alone completed its wizard,
  bound 53, answered, passed its health check and restarted, its log as with
  the engine's set but for timings and addresses.
- Postgres 19.0 through `start.sh` with `CHOWN`, `DAC_OVERRIDE`, `FOWNER`,
  `SETGID` and `SETUID` made a cluster, kept a row through a restart and ran as
  `postgres` with none, and `start.sh` refused to make an empty cluster beside
  one of 18, as with `DAC_READ_SEARCH` in its place. Without `CHOWN` the first
  start failed, and without `SETGID` it could not become `postgres`. Without
  either DAC capability the restart failed at the entrypoint's `find`, and
  `start.sh` did not see the cluster of 18. Without `FOWNER` each start logged
  two failed `chmod`s.
- CrowdSec v1.8.3 through `start.sh` with none, on fresh volumes with the
  Central API off, brought up its LAPI with both bouncers, answered AppSec's
  probe of `/.env` with 403, parsed three lines of a root-owned `access.log` at
  mode 600 and restarted.
- Vector 0.64.0 with none, on the fixture's render, archived three lines of a
  root-owned `access.log` at mode 600 and kept its checkpoints.
- `config-render` with `DAC_OVERRIDE` alone rendered 29 files and pruned one
  into a checkout that uid 1000 owns, as with the engine's set. With none it
  could not write `config/rendered/crowdsec`.
- Authentik 2026.11.1 and Squid 7.2 ran as 1000 and 584792 with no permitted
  or effective capability under either set.
- wg-easy 15.5.0 on wireguard-go, as this kernel has no WireGuard, in a
  namespace of its own: with `ALL` dropped and `NET_ADMIN` alone, its hooks
  emptied as `wg-easy-config.sh` leaves them, it brought `wg0` up, answered its
  API, handshook with a peer made through that API, which reached the UI
  through the tunnel, and restarted. With the engine's set, `NET_ADMIN`
  and `NET_RAW`, and with `ALL` dropped for those two, its seeded hooks applied
  their iptables rules too. With the seeded hooks and `NET_ADMIN` alone, legacy
  iptables could not open the `nat` table and wg-easy exited.
- On 2026-11-16, Traefik v3.7.19 with every capability dropped but
  `NET_BIND_SERVICE` answered its 25 probes as with Docker's default set, and
  the socket proxy v0.5.0 answered alike with none, on a read-only root once
  `/tmp` and `/run` were tmpfs.
- On 2026-12-25, with the same sets, Traefik v3.8.3, Vector 0.64.0 and
  `config-render` on a writable root and then a read-only one. On the writable
  one `podman diff` showed no change but the mount points in either of the first
  two. On the read-only one Traefik loaded the CrowdSec plugin, passed its
  health check and gave the same answers, a 3 MB body among them, Vector
  archived 60 lines and answered its health check, and `config-render` rendered
  the same 32 files byte for byte. Without a tmpfs at `/tmp` it stopped at
  `mktemp` and rendered none.
- `validate.sh` failed a model with a capability taken from Unbound,
  `SYS_ADMIN` added to Vector, CrowdSec back on the engine's set and
  `SYS_MODULE` added to wg-easy, each by name.
- The one-shot servers on Postgres 19.0, with `ALL` dropped and the five
  `pg_caps` reads from the stack: the drill's throwaway made a cluster on an
  empty volume, took a replay as `postgres` and restarted. `pg-upgrade.sh`'s
  new cluster, in a subdirectory with its password from a file at mode 400,
  took the replay and `vacuumdb`. Its old cluster started on that data. Each
  stopped with status 0.
- Not run: on the Pi or arm64, AdGuard's answers through Unbound, CrowdSec's
  Central API or Authentik's or Squid's whole start. Nor wg-easy on the kernel's
  WireGuard or in the host's namespace, or a whole `pg-upgrade.sh` from 18.

### The routes the apps keep to themselves (2026-12-02)

Through a running Traefik v3.8.0 on the fixture's rendered routes, each refusal
also spelt with `//`, `/./`, `/x/../`, a percent-encoded letter, capitals and a
query:

- Homarr's MCP registration, a discovery document and an `ApiKey` request to
  `mediahub.` answered 418 from the LAN (2026-11-30).
- `ghostfolio-refused`, as rendered beside a `ghostfolio` router on a stand-in
  under Traefik v3.8.3, answered 418 to fifteen spellings of its five routes,
  `GET /api/v1/auth/anonymous`, `POST /api/v1/user?x=1`,
  `POST /api/v1/user/%61ccess-token` and
  `POST /API/V1/Users/c0ffee/Access-Token/` among them. Thirteen others reached
  the stand-in: `GET` and `PUT` on `/api/v1/user` and its setting,
  `POST /api/v1/user/c0ffee` and `/api/v1/user/c0ffee/access-token`, the
  administrator's list, read and removal of an account under `/api/v1/users`,
  `POST /api/v1/users`, `POST /api/v1/users/a/b/access-token`,
  `GET /api/v1/users/c0ffee/access-token`, `POST /api/v1/auth/anonymous/x`, the
  health route and the OpenID callback (2026-12-18).
- Inbox Zero's 28 paths for the features turned off and for its relay answered
  418, and the rest reached the app.
- Nametag's 21 refused spellings answered 418, and its 16 admitted paths reached
  a stand-in.
- Actual's and Ghostfolio's routers wrote no access-log line, a token in a
  sign-in's URL included, while `tools.` and `chef.` were logged. `tools.`
  answered `X-Frame-Options: SAMEORIGIN` and the rest `DENY` (2026-11-30).
- In the sandbox, under this tree's render, `media.` answered
  `X-Frame-Options: SAMEORIGIN` and `requests.` `DENY`, and Jellyfin's sign-in
  passed the SSO plugin's page, where it had stopped under `DENY`
  (media/docs/records.md). `make validate` failed Jellyfin back on
  `chain-internal`, its chain without `compress` or with `security-headers`, and
  Seerr on it (2026-12-05).
- Not run: through Authentik, or `make smoke`'s probes on the Pi.

### openNutrition's routes (2026-12-08)

Traefik v3.8.1 on a file holding `opennutrition-integration` and
`security-headers` as rendered, in front of openNutrition 0.3.1 under Podman
4.9.3 in a test host, with a new `CF-Connecting-IP` on every wrong pairing code:

- With the header emptied, ten answered 401 and the eleventh 429. With the line
  taken out, all twelve answered 401, never limited. New values of
  `X-Forwarded-For` and `X-Real-IP` were limited either way, as Traefik
  replaces both.
- `validate.sh` with four faults, each in a fresh copy: `opennutrition-refused`
  removed, the integration router on `chain-personal`, its rule widened to the
  prefix `/api/v1/integration`, and `opennutrition`'s access log on. Each
  failed, naming the spellings or the router it let through. With the emptied
  header taken out of both middlewares, it failed that alone, naming it.
- Not run: the refusals and the preflight through the Pi
  (personal/docs/gaps.md, item 50).

### The bills' calendar's route (2026-12-22)

Traefik v3.8.3 on `personal-polled.yaml.tmpl` and the four middlewares of
`chain-internal` as rendered, `lan-only` admitting 127.0.0.1 alone for the
test, in front of the calendar's server in the household job's image, read
only with no capability. Only the TLS was the test's own, a certificate
made for it, which curl verified on every request:

- The address answered 200, the file byte for byte, with the headers
  `security-headers` sets, `text/calendar` and an ETag. `HEAD` answered 200, a
  `POST` 405 and another 64 characters the server's own 404.
- Before `bills-refused`, a path holding the real address with a trailing
  slash, or another file's name, matched no router and was logged in full.
  With it, those and the address in capitals, 63 characters, the host's
  root, `/health` and `/.well-known/caldav` each answered 418, and none
  was logged. A router added for the test on another host was.
- From 127.0.0.2, outside `lan-only`, both the address and a mistyped one
  answered 403.
- With the server stopped, the address answered 503 within 16 s, and 200
  within 28 s of its start.
- `validate.sh`, given six faults by `tests/validate.sh --patch`, each in a
  fresh copy, failed each by name: the rule widened to the whole host, the
  route's access log on, `wake` on it, `bills-refused` removed, its access log
  on and it given a priority above the route's.

Not run: through the Pi, or from a phone on the LAN and the VPN
(personal/docs/gaps.md, item 54).

### Who may read ntfy (2026-12-25)

`smoke.sh`'s check on ntfy, against ntfy 2.39.0 with the settings of
`config/templates/ntfy/server.yml` and both accounts.

- It passed as they ship: reader read the topic, and got 403 for sending, as
  did estate for reading and a caller with no account for either.
- With `auth-default-access` at `read-write` and no grants it failed, naming
  all four. With a wrong reader password it failed on the 401.
- Not run: on the Pi.

### Dawarich's routes (2026-12-25)

Traefik v3.8.3 on the estate's whole configuration as rendered, its access log
and the CrowdSec plugin with it, in two network namespaces holding the estate's
addresses. A program stood in for Authentik's outpost, the waker, CrowdSec and
every app, and kept what each was sent. Only the TLS was the test's own, a
certificate made for it, which each request verified:

- Each of 3,408 requests at `places.` went where it should. The 74 pairs of path
  and method a phone may ask reached the app by a key in the header or the
  address, from the LAN and from WireGuard, and the app answered a wrong one
  401. With no key each met the sign-in. Upstream's other routes under
  `/api/v1`, and every other method on each, answered a key with 418, as did a
  key of another form. A key in the body alone, or sent as a password, met the
  sign-in.
- `/setup` in 18 spellings by six methods, and every change at
  `/api/v1/users/me` in ten, answered 418, with a session, with a key and with
  neither. 203.0.113.9, the DMZ and a container got 403 from each router, also
  while claiming a LAN address.
- `Forwarded` was sent to all 46 hosts. 39 reached a backend and none was told
  it.
- The access log held no line of the four routers. Neither it nor Traefik's own
  log, at `INFO` and at `DEBUG`, held a key, with the app up, unwell and
  stopped, and the outpost was told none. The redirect on port 80 logged a key
  in an `http://` address in full until its entry point's log was turned off,
  and a host no router takes still does.
- With the app unwell an upload was answered 503 within 23 s, and with it
  stopped 502. A request that took longer than a minute to send was cut at 60 s,
  over HTTP/1.1 and HTTP/2 alike.
- Traefik's health check took the app for down without `hostname` or without
  `X-Forwarded-Proto`. Without `status` it took the redirect for well.

The same Traefik in front of Dawarich 1.26.1 itself, with PostGIS and Valkey,
each as personal/stacks/places.yaml describes it, and the program as its OpenID
issuer:

- A point in the form each of Dawarich's app, OwnTracks, Overland and Traccar
  Client sends was answered 200 or 201, with the key in the header and in the
  address, and drawn on the map. Each got 401 for a key Dawarich never made. Of
  the reads, 23 were asked with the key, and Dawarich answered each.
- `countries/borders`, on the list until then, took over a minute on the loaded
  test host. Dawarich answered nobody else in that time, and Traefik took it for
  down.
- Six spellings that pass the refusal behind a sign-in, `/setup%2Fnew`,
  `/%2Fsetup`, `/setup%00`, `/setup%5Cnew`, `/setup;x` and `/setup%20`, answered
  404, as did a change at `/api/v1/users%2Fme`.
- Chrome 158 signed in by the page's own button, opened 40 pages, turned on the
  map's layers and sent a GPX file through the page. The map's tiles, its
  lettering and its live updates came. The policy refused nothing but the list
  of emoji. The page that shows the key kept its own policy, and gave its
  addresses with `https://`.
- Uptime Kuma 2.5.13, given its monitors by `uptime-kuma.sh`, sent the two
  headers for Dawarich alone and found it up, and `--check` then found nothing
  to change. With Dawarich's headers emptied or changed in Kuma's database, and
  one given to Wallos, `--check` named each and the next run put it back.
- `smoke.sh`'s two lines on Dawarich's routes passed, and each failed by name
  with its router taken out. Its check of the library's icons passed all 39
  against the style sheet of the pinned Authentik image, and failed a name the
  sheet lacks and a sheet not served.

`make validate`, with both checkouts beside each other, failed each of 51 faults
planted one at a time, by name: in the four routers, their order, chains and
logs, in the policy, in `Forwarded`, in the health check on each side, in the
client's secret on each side and in the monitor, the binding and the redirect.

Not run: the blueprint applied to Authentik and a sign-in completed through it,
the routes through the Pi, the map's poster and video, or any app on a phone
(personal/docs/gaps.md, item 56).

### Jellyfin's first-run API at the gateway (2026-12-25)

Traefik v3.8.3 on the tree rendered for the tests, with nothing behind
`media.${DOMAIN}`. `/Startup/User`, `/startup/configuration/`,
`/%53tartup/User`, `//Startup/User`, `/x/../Startup/User` and
`/./startup/Complete` each answered 418 from `jellyfin-refused`. `/`, `/web/`,
`/System/Info/Public`, `/StartupX`, `/sso/OID/redirect/authentik` and
`/Startup%2FUser`, one segment to Jellyfin, reached `jellyfin`.

`make validate`'s walk of the routes passed, and failed by name with the router
on another host, its rule without `(?i)` and its priority at 1. `make smoke`'s
three first runs passed against that Traefik, and named each router when it was
gone.

Not run: a Jellyfin without its configuration behind it, or `make smoke` on the
Pi itself.

### The Proxmox host held to its own CA (2026-12-25)

Traefik v3.8.3 on the tree rendered for the tests, and a stand-in for the host,
whose certificates came from the commands Proxmox runs
(`src/PVE/Cluster/Setup.pm` in pve-cluster). A request carried a session's
cookie:

- On `insecure`, a device in the host's place, under another CA's certificate,
  was handed the request with its cookie.
- On `proxmox`, the host's own certificate got a 200. Another CA's, and one the
  host's CA signed for another address, got no request. The route answered 500,
  then 503 from the first health check on.
- A CA renewed as Proxmox renews one, under the same key and name, changed
  nothing: the copy from before vouched for the certificate the new one signed.
- `make smoke`'s check passed for the host and for the renewed CA, and named the
  other two by what OpenSSL said of them.

`tests/proxmox-host.sh` has `make proxmox-host` store the CA, and leave `.env`
alone for each of the other two and with nothing on 8006.

Not run: against a Proxmox host.

### Audiobookshelf's routes and client (2026-12-22)

Traefik v3.8.3 on `media.yaml.tmpl` as rendered, without `wake`, in front of
Audiobookshelf 3.0.0 still without an account. Only the TLS was the test's own,
a certificate made for it:

- `POST /init` in nine spellings, `/init`, `/INIT`, `/init/`, `/Init/`,
  `//init`, `/%69nit`, `/init?x=1`, `/./init` and `/a/../init`, each answered
  418 from `audiobookshelf-refused`, and Audiobookshelf was still without an
  account.
- A token in the query, alone, after another key or with its key
  percent-encoded, reached `audiobookshelf-token`, answered 200 and wrote no
  line. An empty one answered 401 and wrote none. `TOKEN`, `tokenx` and `x`
  reached `audiobookshelf`, wrote a line each and answered 401. `/status` and
  `/login` were logged as on any route.
- On 2026-12-25, `/login?accessToken=`, where a sign-in through Authentik ends,
  wrote a line with the token whole. With `accessToken` in the rule it wrote
  none, the key first, last or percent-encoded, and `/init` with it answered
  418.
- Its Authentik button, asked through Traefik, returned to
  `/auth/openid/callback` on the host it was asked at, and the phone apps'
  request to `/auth/openid/mobile-redirect`.
- `../tests/validate.sh gateway` with the media checkout beside it passed, then
  failed each of nine faults planted one at a time, by name:
  `audiobookshelf-token` with its access log on, `audiobookshelf-refused` at
  priority 1, the token rule on the key `TOKEN`, the refusal without `(?i)`,
  `AUDIOBOOKSHELF_OIDC_CLIENT_SECRET` empty, the media VM's secret differing,
  the client's phone return moved and the media VM's script asking another
  application or reading its roles from another claim.

Not run: the blueprint applied to Authentik, a sign-in completed through it,
the routes through the Pi and `make smoke`'s refusal asked from it
(media/docs/gaps.md, item 61).

### Aurral's routes and client (2026-12-08)

`../tests/validate.sh gateway` with the media checkout beside it, clean and with
faults planted in the files. The clean run passed, the refusal walking fourteen
requests at `music.${DOMAIN}`.

- `aurral-refused` on Aurral's own service in place of `noop@internal` failed
  the six onboarding requests by name. The rule without `(/|$)` failed
  `/api/onboardingx`, a path of Aurral's own, and without `(?i)` failed `POST
  /API/Onboarding/Complete/`, which then reached Aurral.

- The media VM's Aurral with another issuer, another return address, a group the
  client does not admit, `jellyfin-admins` among its administrators and every
  member an administrator by default failed, each named in one line.

- `AURRAL_SSO_CLIENT_SECRET` in the media `.env` that differed from
  `AURRAL_OIDC_CLIENT_SECRET` failed.

- After review, `aurral-subsonic` with its access log on failed once by name,
  `PathPrefix(`/rest/`)` in its place failed `/REST/getCoverArt.view` and
  `/rest` reaching `aurral`, and `(?i)^/rest` without `(/|$)` failed
  `/restore` reaching `aurral-subsonic`.

On 2026-12-09, the blueprint's client was applied to Authentik 2026.11.0 and
the routes ran on Traefik, with Aurral beside them on its pin. A member of each
group and one of none signed in, and signing out opened the client's
end-session page. `make validate` failed Aurral's sign-out page emptied and
pointed at another client's (the media VM's docs/records.md, Aurral's sign-in
through Authentik).

### What the off-box log blanks (2026-12-25)

Read at Aurral v3.3.0: a Subsonic client signs each call to `/rest/` with `p=`
or with `t=` and `s=` in the query string, which Traefik's access log keeps. At
Authentik 2026.11.1, a flow's page passes its whole query to
`/api/v3/flows/executor/` as `query=`, percent-encoded, and Authentik logs that
address itself as Traefik does.

- `validate.sh`'s nineteen sample lines went through the program in Vector
  0.64.0, and each came back as it should. `p`, `t`, `apiKey`, `api_key`,
  `itoken`, `code`, `state`, `token`, `id_token_hint`, `rd`, `next`, the flow
  executor's `query` and a Ghostfolio `/auth/` JWT came out `REDACTED`. `p=2`,
  `t=week` and `p=3` off `/rest/`, `q=tokenomics`, `ard=1`, `query=` on another
  path and `/api/v1/auth/anonymous` came out whole. The program before it let
  the executor's lines through with an invitation's and a recovery link's
  tokens in them, and `next` whole.
- Lines as Authentik logs them, an invitation's and a recovery link's, came out
  `REDACTED` too.
- On 2026-12-08, with `t` dropped from the `/rest/` rule,
  `../tests/validate.sh gateway` failed, naming the `t=` line. With a brace
  missing from the program it failed, saying Vector refused it.

### The access log's rotation under logrotate's unit (2026-12-09)

In the sandbox's gateway, Debian 13 under systemd with logrotate 3.22.0, after
`./scripts/setup.sh --reload --only schedule` wrote
`/etc/logrotate.d/gateway-traefik`. The state file was set to show
`access.log` last rotated on 1 December, and `systemctl start logrotate.service`
ran the rotation as the timer does, with the unit's `MemoryDenyWriteExecute` and
`RestrictNamespaces` both on.

- The unit finished with `Result=success`. The postrotate's `podman inspect`
  and `podman kill --signal=USR1 gw-traefik` both ran, and the journal held no
  `gateway-logrotate` line.
- `access.log` became `access.log.1` on the same inode, with its 26 lines.
  Traefik wrote the next request to the new `access.log` within the second.
- Not run: the Pi, or a rotation while Podman was wedged, which
  docs/failure-modes.md covers.

### The waking page and the host's question (2026-12-15)

The pinned busybox ran the page as nobody, with the request file in a
directory of its own and no network:

- The page wrote the time to its request file, left it as it was when asked
  again at once and wrote it again 11 seconds on. A file holding words, or
  nothing, was written over with nothing on stderr, and each time the page
  was served whole.
- Under systemd 257 in a Debian 13 container, 25 writes to the request file
  0.3 seconds apart started a stand-in `gateway-wake.service` five times. The
  path unit then failed with `unit-start-limit-hit`, and a later write
  started nothing. With `StartLimitIntervalSec=0` the same writes started it
  25 times, the path stayed active and a later write started it again.
- Not run: on the Pi, with a host to wake.

On 2026-12-14, under Podman 4.9.3, Traefik v3.8.2 counting by service on its
ping entry point, beside a busybox waker as `core.yaml` runs it: as nobody,
read-only, each file its own read-only mount and the route templates read-only.
A stand-in guest answered with a health check every 2 seconds, another address
had nothing listening, and Actual's route kept no access log.

- The dead guest's route answered 502 with the waking page and the waker's
  headers, `Retry-After: 20` among them, and the waker touched its request
  file as nobody.
- `/cgi-bin/quiet` gave the hours, their zone and `last`, the time of the
  first question with nothing counted before it. Six seconds of health
  checks, two requests to a Pi route and seven questions of its own left
  `last` as it was. A request to Actual moved it, with no line in the access
  log, and so did the dead guest's 502.
- Traefik restarted, its counts fell to 0, and `last` moved to that question.
  Stopped, it left `last` empty.
- `tests/validate.sh --strict gateway` passed, rendering the waker's unit
  among 20, and failed a guest route without `wake` last and another route
  with it.
- On 2026-12-15, BusyBox 1.38.0-musl's index, which the waker, `security-txt`
  and `adguard-theme` run, moved to a republished build, taken before the
  three days the estate waits. Its files are the same, size for size, and its
  image is still dated 2026-05-13. It was not run.
- Not run: on the Pi, with a host to wake or `gateway-wake.path` under
  systemd.

## The services

### AdGuard Home v1.0.3 (2026-12-22)

A security release, taken the day after it came out. It keeps the contents of
an upstream file out of the web interface and the logs (GHSA-m4q5-2f42-6fcx),
is built with Go 1.27.5, takes ML-DSA certificates and compares ClientIDs in the
allowed and disallowed lists in any case. The TLS settings' `port_dnscrypt` and
`dnscrypt_config_file` are now the configuration file's alone: the API reads
them and keeps the file's values whatever a request sends
(`confFromTLSSettings` in `internal/home/tls.go`), so `adguard-setup.sh`, which
sends back what it read, changes neither. Every line the scripts on both hosts
cite holds at v1.0.3, each citation moved with its lines, and the schema stays
35. The standby's docs/records.md holds its run at v1.0.3, in which a fresh work
volume stopped AdGuard's first start under Podman 5.4.2 (AdGuard's work volume,
there).

On 2026-12-07, v1.0.2 fixed panics in the library AdGuard Home builds on
(GHSA-8xv2-p3c9-j63f), the statistics of parallel requests answered `SERVFAIL`
and the TLS handshake timeout HTTPS upstreams left unset.

At v1.0.1 (2026-12-02), read against v1.0.0 for every endpoint the scripts on
both hosts call: the query log reads `limit` and `offset` as numbers, and naming
either lifts its scan's limit. Answers under `/control/` carry `no-store`. A
`clients` block needs `runtime_sources`. In a test host, the Pi's AdGuard and
the standby's ran side by side, each set up by its own scripts.

- From nothing at v1.0.0, `adguard-setup.sh` completed the wizard and set the
  account, upstream, rate limit and rewrite. It wrote the theme as well.
  `adguard-filters.sh` added 17 lists and the vacuum's rules.
- The standby moved first, as docs/07-standby.md §9.4 orders, and the next push
  failed on the versions differing, as it should. Then the Pi moved, the
  converge wrote the theme under v1.0.1's stylesheet names, and two pushes
  matched.
- A standby rebuilt at v1.0.1 took a push with `FORCE=1`.
- `make vacuum-report` over a log of 800,000 queries: naming `limit=500`, as it
  did, read the whole log at v1.0.1, 1.07 seconds against 0.49. It names none
  now, and took 0.53.
- The theme drew in Chromium, light and dark, over v1.0.1's own colours, with no
  request failed.
- The blocklists, measured on 2026-12-01 as local files: the nine added brought
  92,506 domains beyond the nine before, and all eighteen loaded in 380.9 MiB.
- Not run: on the Pi or the Zero, on arm64, with the real blocklists or with
  Unbound behind AdGuard.

On 2026-12-25, v1.0.3's image restarted with a list of 1.9 million planted
rules, on four processors under a heavy load. Its login page, and so its health
check, answered 2.5 seconds after the start, and DNS after 39. Until then
`/control/rewrite/*` and `/control/filtering/*` gave 404, `/control/status` said
it was not running and a change of the DNS settings timed out, so
`adguard-setup.sh` failed at its first question. Both hosts' scripts now wait
for the lists first. With a million rules each waited 5 to 15 seconds and went
on, and a first install, its wizard open, waited for nothing.

### AdGuard's menu in liquid glass (2026-12-25)

AdGuard Home v1.0.3 at its pinned digest in a scratch container, its wizard
completed through the API and its statistics filled with 734 queries. Chromium
drew the dashboard light and dark, with the theme served at AdGuard's stylesheet
addresses as Traefik serves it, at 390 by 844 with the drawer open and at 1440
by 900.

- Each menu row's text was measured against what lies behind it, drawn again
  with the text hidden, at the worst pixel in each glyph's box. Before, rows in
  the drawer fell to 1.0:1 in both themes where the page's text crossed them,
  and icons to 1.0:1. On the columns the page's own link held 2.3:1 in the dark
  and 3.8:1 in the light. After, the page's own link held 5.4:1 or more, every
  other row 11.8:1 or more and every icon 4.7:1 or more.
- With Settings open, its five links held the same, and on its General page
  that link took the capsule. A window 1100 pixels wide had the drawer.
- Reduced transparency took the blur away and tinted the pane to 97 per cent.
  More contrast did the same and outlined the pane and the page's own link.
  Reduced motion stopped the drawer's slide and its dimming's fade. Forced
  colours outlined both in the system's colours. No pane overflowed at 600
  pixels tall.
- `adguard-setup.sh --check` found both ids in AdGuard's script. Through a
  proxy renaming the column's id, it failed naming `menu`, and a converge noted
  it and exited 0.
- The sign-in page drew as before.
- Not run: in Safari or Firefox, on a phone or on the Pi.

### AdGuard's rate limit (2026-12-25)

AdGuard Home v1.0.3 at its pinned digest in scratch containers under Podman
4.9.3, each set up by `adguard-setup.sh` from its wizard. A script sent UDP
queries from one socket for new names under the rewrite, each asked once for
each type. It counted the answers that came within 3 seconds of the last send,
and the names AdGuard's query log held a second later.

- At AdGuard's own 20 a second, with `ratelimit_subnet_len_ipv4` 32: 8 names as
  A and AAAA in half a second were all answered. 30 names as A and AAAA in half
  a second, 120 a second, had 40 of 60 unanswered. 60 names as A, AAAA and
  HTTPS in one second had 160 of 180 unanswered. The query log held only the 20
  answered each time.
- `adguard-setup.sh` over that AdGuard set `ratelimit` to 1000, and `--check`
  passed. From the wizard on a second AdGuard, it set both settings.
- At 1000, the same bursts were answered in full, and so were 300 names as A,
  AAAA and HTTPS in one second, 900 a second. 5100 sent from one socket as fast
  as it could, in 18 milliseconds, had 1000 answered. The query log held every
  answered query and no other.
- Both hosts' smoke checks, run over these AdGuards' own answers, passed at
  1000 and failed at 20, each naming its fix.
- systemd v263's resolved, read from its source: a query left unanswered is
  retried on the link's next server, which stays the current one
  (`dns_transaction_retry` in `src/resolve/resolved-dns-transaction.c`). Each
  loss also counts against the server, logged as `Using degraded feature set`.
- Not run: on the Pi, with a browser's own page loads or over TCP, which AdGuard
  never limits.

### AdGuard's lookups of private addresses (2026-12-25)

AdGuard Home v1.0.3 with a stand-in at Unbound's address and at each of its
container's resolvers, `1.1.1.1` and `9.9.9.9`, writing down what it was asked.

- As AdGuard ships, the first question from a device it had not met made it ask
  `1.1.1.1` for the name of that device's address, and a device's own reverse
  lookup of another private address went to `9.9.9.9`.
- Once `adguard-setup.sh` had run, neither was asked anything, by a device met
  before or a new one. The reverse lookup was answered NXDOMAIN, as it had been,
  and that of a public address went to Unbound.
- Not run: on the Pi.

### AdGuard's filters in one process (2026-12-25)

AdGuard Home v1.0.3 past its wizard, with every block's address set, the names
files as they stand and stand-ins for the 24 lists: 113 rules of its own and
1,333,796 of the lists. On four cores that other work was using too, a run of
`adguard-filters.sh` took, with a curl and a python3 for each question before,
and in one python3 since:

| Run | Before | Since |
|---|---|---|
| All of it, on a fresh AdGuard | 482 s, 377 processes, 14.0 s of CPU and 31.7 s of AdGuard's | 26 s, 0.2 s of CPU and 6.6 s of AdGuard's |
| All of it again | 118 s, 377 processes, 9.8 s of CPU | 0.3 s, 0.1 s of CPU |
| `--rules`, nothing to change | 294 s, 373 processes, 10.2 s of CPU | 0.3 s, 0.2 s of CPU |
| `--check` | 97 s, 365 processes, 9.3 s of CPU | 3.9 s, 0.2 s of CPU |

- The time is mostly the machine's: before, a run waited for hundreds of
  processes to be given a turn. The CPU is the run's own.
- It asks AdGuard as much as it did, 171 requests on a run with nothing to
  change where it made 176. A fresh AdGuard is spared five of its six
  `set_rules`, each of which loads every list again.
- Over one AdGuard in 26 states, with three names to each file, the two said the
  same line for line in every mode, but for one name of the work network's,
  which is now singular. Among the states were a block without its END mark, an
  exception that lifted a topic, a schedule that paused the services, a list
  disabled, the client edited, its range held by another, a filterless client
  over the vacuum's address, a word nobody knows, everything emptied and a wrong
  password.
- Over 40 values of `.env` and names files, most of them faulty, `--print-rules`
  and `--print-topics` printed the same and exited alike.
- Not run: on the Pi.

### adguardhome-sync (2026-12-25)

v0.10.4, read against v0.10.3 and taken before the three days the estate waits
for a release. No setting, flag or default changed. `standby-sync.sh` ran it as
its service does, read-only with no capability, under Podman 4.9.3 on amd64,
between two AdGuard Home v1.0.3s set up by each host's `adguard-setup.sh`, and
judged every push by its own check.

- To a standby fresh from its setup it sent the DNS settings, a rewrite, two
  allowlists, the rules, the blocked services and two clients. The next push
  sent nothing.
- An allowlist switched off on the Pi arrived switched off. v0.10.3 left it on
  until its next pass, so the first push failed the check.
- A rule moved out of a comment line reached the standby. v0.10.3 compared the
  rules as one line, never sent it and failed the check at every push after.
- With either AdGuard's password wrong, or another certificate at the standby's
  address, the tool logged the refusal, exited 0 and failed the check.

Not run: arm64, or the Pi.

### The sync while nothing has changed (2026-12-25)

Two AdGuard Home v1.0.3s, the second behind a certificate of its own, and
adguardhome-sync v0.10.3 with `stacks/dns.yaml`'s settings, every request
counted on its way:

| A run of `standby-sync.sh` | Requests | Password checks | CPU of the two AdGuards |
|---|---|---|---|
| Before, with nothing changed: it pushed | 58 | 58 | 4.2 s |
| Since, with nothing changed: it does not | 28 | 2 | 0.2 s |
| Since, with a push | 82 | 30 | 2.3 s |

- The tool read of each side the paths `standby-sync.sh` now reads, and the
  settings of the query log and statistics of this Pi besides, which it never
  sends.
- A rule added on this Pi, and a client's own setting, safe browsing and private
  reverse lookups changed on the standby each brought one push, after which the
  two agreed.
- After 80 lookups from two addresses and a refresh that found nothing new, an
  AdGuard's answers were as before. A restart changed its start time and turned
  three nulls into empty lists, which brings one push.
- Not run: on the Pi or a Pi Zero 2 W, and in the tool's own container, whose
  start a run with nothing to push is spared too.

### The DDNS updater's and the sync's secrets as files (2026-12-25)

Under Podman 4.9.3, read-only with every capability dropped, on the files
`scripts/secret-files.sh` wrote on Debian trixie: `sync` alone made its
directory where none was, a run without a name wrote the rest, and one more
wrote nothing.

- adguardhome-sync v0.10.3, with the arguments the stack gives it, ran as
  1001:2588 between two AdGuard Home v1.0.3s, the standby's over HTTPS on a
  certificate of its own. It carried a rewrite over, and `standby-sync.sh`'s
  check of its log passed. Neither its environment nor its log held a password.
  As another group it could not read them, said so and exited 1.
- cloudflare-ddns 1.18.0, with no network, took its token as 65534:2587. As
  65534:65534 it could not read the file, and on an empty one it found no token.
  Both times it said so and stopped.
- `validate.sh` failed each by name: a password or the token in the environment,
  a group the script does not give the directory to, a directory of another
  service's, root as the user, one more mount and a `*_FILE` variable that
  switches verification off.
- Not run: on a Pi, or the updater against Cloudflare.

### Unbound 1.26.3 (2026-12-22)

On 2026-12-22 the tag was built again. Of its 41 files only `root.key` changed,
in its comments, and it holds the same two root keys. In the standby's box,
behind AdGuard v1.0.3, it started as Unbound 1.26.3 and answered
`alive.gw-health`. It read unhealthy there, as Unbound does in an isolated box,
which it cannot recurse from.

On 2026-12-11, a release of security fixes alone, read from its source against
1.26.2: CNAME and RRSIG parsing, the query mesh under pressure, TCP replies and
per-netblock connection limits, DNSCrypt's refusals and DNS64's PTR names. No
option or default changed, nor the configuration parser the standby's file
relies on. `unbound-checkconf` passed with this Pi's file and the standby's.
Each, under the stack's flags, started as `unbound` with no effective
capability, logged no error and answered `alive.gw-health`, and the health
check's lookup returned. It was taken before the three days the estate waits for
a release. Not run: recursion, which the test host could not reach, or the Pi.

### Unbound's recursion (2026-12-25)

Unbound 1.26.3 at its pinned digest, in pairs: one with `unbound.conf` as it
was, one as it is, each with root hints naming a stand-in that answered for
the root and a zone `lab.` under it. The validator was off for the first two,
whose stand-in signs nothing, and `drill` asked each from inside its container.

- 0x20. The stand-in answered names under `lb.lab` with one of four addresses
  at random and the question lower-cased, as a load balancer that ignores
  case does. Of ten new names, the old file gave SERVFAIL for all ten and the
  new one an address for each.
- An outage. With one name warmed in the cache, the stand-in stopped
  answering for 431 s. Both failed each of the 33 new names asked during it,
  with SERVFAIL or no answer, and both answered the warmed name throughout,
  from the cache, served expired with a TTL of 30 once its 300 s had run.
  Once the stand-in answered again, the new file resolved new names at once,
  and the old one gave SERVFAIL for 446 s more.
- The referral path. The stand-in held 122 zones, 66 of them signed, the root
  and the TLDs among them, and answered after 20 ms. Twenty new names, each a
  CNAME into a CDN's zone, cost 425 questions with `harden-referral-path` on
  and 179 with it off, a median of 224 ms and 211 ms. Ten names with four
  nameservers each, under four TLDs, cost 350 and 88, at 180 ms and 104 ms.
  Every answer was NOERROR, and those of signed names validated. With the
  referral for a zone forged, then with the one for its TLD, a signed name gave
  SERVFAIL and an unsigned one the forged address, on and off alike.
- `scripts/recursion.sh`, pointed at a third Unbound with the new file,
  passed twice with NOERROR. With the stand-in silent it failed twice after
  8 s, naming no answer, while the warmed name still answered with a TTL
  of 280.
- Not run: on the Pi, against the internet's own servers, or through
  `gateway-recursion.timer` and its push to Uptime Kuma.

### PostgreSQL 19 on the Pi (2026-12-09)

19.0 (`sha256:5486f5ec5895`) under Authentik 2026.11.0 in a box, its database
carried from 18.7 by `pg-upgrade.sh`, with `config/static/postgres/start.sh` as
its entrypoint. The box held Authentik as setup made it from empty: 241 tables,
4 users, 46 applications and 17 flows.

- `make up` stopped Authentik, dumped 18's cluster with 18 itself, replayed the
  dump into a new 19 cluster in one transaction, gathered statistics, found
  every table's row count equal and moved the cluster into place. Authentik
  started on 19, the flows kept their titles, and `make smoke` said
  `Authentik's Postgres runs 19, the major the stack pins, with start.sh's
  settings`. A second `make up` changed nothing and said 18's cluster was kept.
  `make pg-upgrade DROP_OLD=1` removed it and its dump, named the clusters set
  aside, which it left, and changed nothing when run again.
- 19 applied by `../tools/stack.sh . up authentik-postgres` alone was refused
  by start.sh, `/var/lib/postgresql/18/docker holds PostgreSQL 18's cluster and
  /var/lib/postgresql/19/docker none`, with nothing written. `make up` then
  read 18's cluster through a one-off container of the 18 image, carried it as
  above and left no container behind.
- A TERM during the replay (exit 143) and a replay planted to fail (exit 1)
  each removed the staging cluster and the one-off container, left 18's
  cluster as it was and started Authentik on it again, which they said. Both
  had first said that Authentik could not be started, when it had been:
  `pm_ctl`'s bare `return`, run from the trap, passed on the trap's own status.
  `tools/podman.sh` now returns the command's.
- The pin reverted to 18 beside 19's cluster was refused by `pg-upgrade.sh` and
  by start.sh, and no cluster was made. With 19's cluster renamed `19.aside`,
  18 started on its own data, and the next pin of 19 carried it again, passing
  over `19.aside`. Under this machine's Podman, 17.12, whose `PGDATA` is
  `/var/lib/postgresql/data`, was refused beside 19's cluster too.
- A backup taken on 18, its `MANIFEST` naming `postgres_major=18`, drilled into
  19: 241 tables, 4 users, 46 applications and 17 flows.
- pgbench at scale 20, four clients for 90 seconds, on 19.0 with four CPUs of a
  16 GB machine and 12% planned for: 4,099.9 transactions a second and 446 MB
  of WAL at the image's defaults, against 4,176.9 and 205 MB under start.sh.
  Neither run reached a checkpoint, so the WAL saved is lz4's compression of
  full page images. start.sh logged `16087 MiB, 12% planned for:
  shared_buffers 482MB, effective_cache_size 1447MB, maintenance_work_mem
  120MB, work_mem 14MB`, and Postgres reported each value. A share of `abc`
  fell back to 10% with a warning, and `postgres --version` and `pg_dump
  --version` passed straight through.
- `make smoke`'s outpost check had answered 404 for all 36 forward-auth hosts
  since Authentik 2026.11.0, on the Pi too. Authentik takes `X-Forwarded-Host`
  only from `TRUSTED_PROXY_CIDRS`, which holds Traefik's address alone
  (`packages/ak-axum/src/extract/host.rs`), so the check now sends the host in
  `Host` as well, and all 36 were sent to sign in.
- On 2026-12-11 the tag's index moved to `sha256:5ff02674c0b2` for a riscv64
  rebuild alone. Its amd64 and arm64 images are the ones above, the amd64 one
  the same files, layers and creation time, so nothing run here changed.

Not run: the Pi, a memory limit under cgroup v2, which this machine's cgroups
do not give a container, or a database larger than the box's.

### Dozzle (2026-12-24)

On 2026-12-24, v11.6.6, read at its tag, commit 1bc0bdc6, against v11.6.5 and
taken before the three days the estate waits. Its 44 commits fix swarm and
Kubernetes hosts, alerts, search and the level read from some logs. Two files
the estate cites changed: `internal/container/agent/client.go` gains swarm
service calls, and `internal/web/cloud_chat.go` keys its user reference with a
secret that swarm nodes share. What is cited of each holds. The agent's new
service update refuses with actions off, as its other actions do. Its Docker
client and go-arg are unchanged. Under Podman 4.9.3 the hub, with the mounted
`dozzle.yml`, this stack's settings and Podman's API in the engine's place,
gave its version, served its page in a second and passed its health check.
`GET /api/setup` answered 200, and each of the seven setup routes refused a JSON
write with 403 and a form with 403 or 415, as before. The agent was not run.

On 2026-12-23, v11.6.5, read against v11.6.4 and taken before the three days the
estate waits. It hardens its sign-in and setup: request bodies capped,
credential files written private, users signed out when `users.yml` changes and
passwords over 72 bytes refused. With the shell on, inspect now shows a
variable's value only to a request by address, by a name of one label, by a name
under a local domain such as `.lan` or by one `DOZZLE_SHELL_ALLOWED_HOSTS` lists
(`internal/web/inspect.go`). The shell stays off here. The files the estate
cites are unchanged, as are its Docker client and its parsing of
`DOZZLE_REMOTE_AGENT`. Under Podman 4.9.3 the hub, with the mounted
`dozzle.yml`, this stack's settings and Podman's API in the engine's place, gave
its version, served its page in 2 seconds and passed its health check.
`GET /api/setup` answered 200, and each of the seven setup routes refused a JSON
write with 403 and a form with 403 or 415, as before. The agent was not run.

On 2026-12-22, v11.6.4, read against v11.6.3 and taken the day it came out.
Under Podman 4.9.3 the hub, with the mounted `dozzle.yml`, this stack's
settings and Podman's API in the engine's place, gave its version, served its
page and passed its health check, and listed the socket's two containers.
`GET /api/setup` answered 200, and each of the seven setup routes refused a
JSON write with 403 and a form with 403 or 415, as before. The agent was not
run.

On 2026-12-15, v11.6.3, read against v11.6.2 and taken before the three days
the estate waits for a release. It waits for a slow health check while it
swaps a container, finds `/data`'s persistence under Podman and Kubernetes,
fixes a notification's event attributes and moves its Docker client to
v0.6.4, whose network types are unchanged. None of the files the estate cites
changed. Under Podman 4.9.3 the hub, with the mounted `dozzle.yml` and Podman's
API in the engine's place, gave its version, served its page and passed its
health check. `GET /api/setup` answered 200, and each of the seven setup
routes refused a JSON write with 403 and a form with 403 or 415, as before.
The agent was not run.

On 2026-12-11, v11.6.2: the hub with this stack's settings and the mounted
`dozzle.yml`, and the agent with the media VM's, each behind its own socket
proxy and sharing a test pair, beside v11.6.1, under Podman 4.9.3 in a test
container. The two shared one engine, so the test agent alone was given
`DOZZLE_HOST_ID`: without it the hub dropped the agent as a duplicate of its own
host. Podman hands a container the test host's proxy variables unless told not
to, and the hub then dialled the agent through them, so each ran with
`--http-proxy=false`.

- Both releases were healthy, the agent connected and each host was listed with
  the five test containers. A container writing a line a second was read
  through each host, and each of the hub's write routes for a container
  (restart, prune, exec and attach) answered 404.
- The setup window stayed shut: `GET /api/setup` answered 200, and every setup
  route refused a JSON write with 403. A form was refused with 415 where the
  route asks for JSON and with 403 elsewhere. Every answer and setting matched
  v11.6.1's.
- Each socket proxy served the ping, version, info, the container list and a
  container's inspect and logs, and refused the disk usage call, the image list
  and a restart with 403. Neither log held a warning or an error.
- New at v11.6.2: `action_filters` in the users file, which confine where a
  user's actions apply. The `none` provider reads no users file and gives every
  caller every role, and actions stay off here. Of the files the estate cites,
  only `cloud_chat.go` and `setup.go` changed, and neither in the part cited.
- Its tag was taken before the three days the estate waits for a release.
- Kept from v11.6.0's run on 2026-12-02: a removed container dropped from the
  lists, and without the mounted `dozzle.yml` the setup window opened, so the
  mount is what keeps it shut.
- Dozzle kept apart, on 2026-10-17: it was reached from `gw_logs` alone, its
  proxy served reads and refused writes, and its default route was by `gw_edge`.
  Each of 22 crafted breakages failed `make validate`.
- Not run: on the Pi, the agent on the VM itself or under Podman 5.4.2.

### Vector (2026-12-15)

On 2026-12-15, 0.64.0, read against 0.63.0 and taken before the three days
the estate waits for a release. Its breaking changes drop the Boolean
shorthand for a sink's `healthcheck` and `acknowledgements`, a source's own
`acknowledgements`, two counters without `_total` and Datadog's signing key
for its packages, none of which the estate's files use. It fixes the `file`
source's gzip detection, a disk buffer's reader stalling and two panics in
`remap`. `docker_logs` and the `file` sink's time zone read as the cited
lines did. On the rendered `vector.yaml` and, with a test `LOG_REMOTE_URL`,
`remote.yaml`, `vector validate` passed under Podman 4.9.3.

On 2026-12-02, 0.63.0: on the rendered `vector.yaml` and, with a test
`LOG_REMOTE_URL`, `remote.yaml`, `vector validate` passed. 0.62.0 and 0.63.0
took the access log's checkpoint over from each other four times while it grew.
Of 250 lines none was missing or archived twice, a test key kept in each line
archived here and blanked in each line sent off-box. A container's lines written
while no Vector ran were not archived, the limit `docker_logs` has.

- On 2026-10-22, without `container_once`, a container's last line reached the
  archive once for each of Vector's repeated asks: 85 times at 0.59.0, 128 at
  0.60.0 and 69 in the run that proved the fix. With it, once.
- On 2026-12-25, 0.64.0 under Podman 4.9.3, on `vector.yaml` without the
  containers' source, with a line a second for a minute. It wrote its place 58
  times and 692,224 bytes at the default `glob_minimum_cooldown_ms`, and once
  and 57,344 bytes at 60000. Each archived the 60 lines once.
- The same day, with lines still going to the renamed log for three seconds
  after each rename: at the default, three rotations cost 35 of 86 lines, and
  at 60000 one rotation cost none of 36. Killed after 41 lines in 40 seconds, it
  had ten bytes of that stream on the disk, and none of its lines. Stopped and
  started again at 60000, it archived each of 19 lines once. Killed instead,
  within a minute of its first line, it archived each and 11 of them twice.

### Squid (2026-12-25)

- The tag's build of 2026-12-25 against the pin's of 2026-12-21, under Podman
  4.9.3 and taken before the three days the estate waits. Of 4,631 files in the
  amd64 build and 4,638 in the Pi's arm64 build, 28 changed in each and none was
  added or removed. They move glibc from 2.43-2ubuntu2.8 to 2.43-2ubuntu2.9 and
  krb5 from 1.22.1-2ubuntu4.3 to 1.22.1-2ubuntu4.4, both security updates, and
  the rock's own lists. No file of Squid's changed, and both are Squid 7.7.
- In each amd64 build, `squid-gnutls -k parse` read the `gateway.conf`
  rendered from `tests/fixtures/gateway.env`, exited 0 and printed the same
  five warnings. Under the unit's arguments each ran as `_daemon_` with no
  capability, on two networks of a test host: one in `DOCKER_SUBNET` with a
  stand-in resolver at 172.28.0.12 and one at 198.51.100.0/24 with a web
  server. Each fetched from the server by address and by name, gave 503 for a
  name that does not exist and served a package again from its memory. Each
  refused with 403 a LAN host, a container by address, the DMZ, the carrier's
  shared range and a `CONNECT` to a private address. On TERM the new build
  logged `Exiting normally` and stopped within 5 seconds. Not run: the arm64
  build, which this machine cannot run.
- On 2026-12-13, in the box `tests/sandbox.sh up gateway --isolated --images`
  makes, Podman 5.4.2 and netavark 1.14.0 with its nftables driver, the box's
  `eth0` at 192.168.0.2 and the host step's networks: a stand-in DNS server that
  answers every A query with 10.1.2.3, on `gw_edge` at 172.28.0.12 and `gw_dns`
  at 172.28.1.10, publishing 192.168.0.2:53, in AdGuard's place. The pinned
  Squid at 172.28.0.16 with `dns_nameservers 192.168.0.2`, and a second at
  172.28.0.17 with `dns_nameservers 172.28.0.12`. Each request for a new name
  ended in `ERR_CONNECT_FAIL`, the box having no internet, so each lookup was
  answered. The first Squid's queries arrived from a bridge's gateway at one
  source port throughout, through netavark's DNAT and masquerade. The second's
  arrived from 172.28.0.17 itself. Both resolved with the gateway's rendered
  ruleset loaded, after the stand-in restarted, while `eth0` held no address and
  after it was put back. So the failure on the Pi of 2026-12-13 was not
  reproduced (The Pi's install under Podman, above).
- Not run: the firewall step itself under a running Squid, AdGuard loading
  the filters step's lists while Squid asks it and 172.28.0.12 on the Pi.
- On 2026-12-02, with its logs on stderr, on Docker 29.9.2, each request's line
  reached the container's log once and Pebble's restart repeated none. Squid's
  stop lines arrived once. `cache-report.sh` read its copy.
- On 2026-12-02, `log-prune.sh`, on a scratch archive in Sydney's zone at 14
  days, kept today's directory and the 14 before it, and removed the day a
  repeat had written to again, which the old `find` kept.

### Uptime Kuma 2.5.13 (2026-12-06)

Built as `images/uptime-kuma` builds it, under Podman 4.9.3, the image held no
health check: upstream's declares `extra/healthcheck`, and a Podman build
writes OCI's format, which holds none. With the stack's own declared again and
run as the stack runs Kuma, read-only with every capability dropped, it was
healthy once Kuma listened, the program logging a 200 from
`http://127.0.0.1:3001`. With nothing listening, the program exited 1. The
rendered unit carries the check at upstream's timings.

- On 2026-12-02, 2.5.12 converged from empty with the fixture's 50 monitors in
  8 groups and the page, then 2.5.13 ran over its volume with `--check` clean.
  A monitor renamed and another deleted through the UI were named by `--check`
  and put back.
- On 2026-12-02, `--push` and `heartbeat.sh` read the newest beat. The page
  served its script and its flag font itself, without jsDelivr.
- On 2026-12-02, Kuma waited past 24.8 days: its `setTimeout` is
  `unlimited-timeout`'s, and a push monitor of 2,150,000 seconds logged no beat
  in 82 seconds.
- The status page, on 2026-11-30 at 2.5.12: `--check` named its look and the
  converge set it. It drew in glass in Chromium, light and dark, wide and as an
  iPhone 14, degraded and with an incident. The logo was served with the
  declared file's hash, and a PNG saved over it through the UI was named and put
  back.
- On 2026-12-14, the quiet hours' window, under Podman 4.9.3 with the
  fixture's 50 monitors and `PROXMOX_QUIET_HOURS` set. The first converge
  added "Proxmox quiet hours" over six groups, and the second found it as
  declared. Given another window, `--check` named its cron and duration and
  exited 1, and the converge updated it: cron `45 23 * * *`, 375 minutes, in
  the server's zone. With the window over the current time, the guests'
  monitors showed under maintenance, Jellyfin, Proxmox VE and Actual Budget
  among them, while the Pi's were still checked. With the variable empty, the
  converge removed the window.
- On 2026-12-22, the email aliases' MX monitor, under Podman 4.9.3 with the
  fixture and `EMAIL_ALIAS_DOMAIN` set. The converge added it, and Kuma held it
  as an MX lookup at `1.1.1.1` ending in `.mx.cloudflare.net`. Kuma's own
  evaluator passed Cloudflare's two hosts and failed `mx.mailbox.test` and
  `route1.mx.cloudflare.net.evil.test`. Set back to an A lookup with no
  condition, it was named by `--check` and put back. With the variable empty,
  the converge removed it. `make validate` refused a TXT lookup and a suffix
  that is not Cloudflare's.
- On 2026-12-25, the VMs' monitors, under Podman 4.9.3 with the fixture from an
  empty database, each VM an address of the container's own loopback with
  stand-in services. While none answered, the converge named each VM's monitors
  with the reason, the media VM's 17 timed out in one line. Given each VM as not
  installed, it said so in one line for each, and the notes on the Pi's own
  monitors stayed as they were. With seven services up and the media VM given as
  not installed, `--look` counted the apps VM's 4 of 4 and the personal VM's 3
  of 7 up in 8 seconds, and named each that was not with its reason. The media
  VM's services then came up within half a minute, and the look right after
  found all 17 up in 5 seconds, where Kuma itself asks each once a minute. With
  every service up it counted all 29, and `--check` found nothing changed.
  Before the admin account was made it said so and exited 1.
- On 2026-12-25, two minutes between checks, under Podman 4.9.3 with the shipped
  profiles, the 45 monitors Kuma asks itself and their 8 groups, a stand-in
  answering each. Over the same ten minutes the monitors as they were stored 530
  rows and wrote 24.8 MB, and as declared now 290 rows and 13.7 MB: 3.6 GB and
  2.0 GB a day. On the database converged before, `--check` named the interval
  of 42 monitors and the 8 groups and exited 1, the converge set them, and
  `--check` then found nothing changed. AdGuard's monitor and the two of DNS
  were not among them.
- Not run: on the Pi, in Safari or against real targets.

### Homepage v2.11.0 (2026-12-23)

Beside v2.10.0 on the configuration rendered from the gateway fixture, v2.11.0
was healthy in 3 seconds, with "Gateway" the title after a start, a restart
and a kill. A foreign `Host` was refused with 400 on the page,
`/api/healthcheck` and `/api/services`. The custom stylesheet was served whole,
and a stylesheet the page loads still sets Tailwind's cascade layers. The icon
bases are still jsDelivr's. Every answer matched v2.10.0's. The release's
changes are to widgets no tile here uses (Omada, BookOrbit, TrueNAS, Tracearr,
SABnzbd and GameDig), and its Tailwind and Next.js are v2.10.0's. Taken before
the three days the estate waits for a release. Not run: the CrowdSec tile.

Beside v2.9.1 on the rendered configuration, v2.10.0 was healthy in 2 seconds,
with "Gateway" the title after a start, a restart and a kill. A foreign `Host`
was refused with 400 on the page, `/api/healthcheck` and `/api/services`, and
the CrowdSec tile was served through the service proxy under
`Content-Security-Policy: sandbox; default-src 'none'`. The custom stylesheet
was served whole, and Tailwind v4.3.3 still sets the cascade layers it relies
on. Every answer matched v2.9.1's. The release's changes are to widgets no
tile here uses (Glances, Minecraft and RomM), the quick launch's search, and
the revert of v2.9.1's fallback to selfh.st's icons. The icon bases are still
jsDelivr's, and no tile here names an icon.

- Podman 4.9.3 on the test host takes no `uid=` on a tmpfs, so the cache was
  mounted with its `U` option, which gives it to the same user.
- Its tag was taken before the three days the estate waits for a release.
- The liquid glass, on 2026-12-14 at v2.10.0, with stand-ins for every tile and
  the engine: in Chromium, light and dark, from an iPhone 14 to 2560 px wide.
  The banner stood apart from the tiles and was never wider than 7.2 to 1. The
  Pi's figures and the clock drew as one line of tiles from 1280 px, two even
  lines of three at 820 to 1180 px and lines of two on the phone. A card's
  hover, taken at 80, 200 and 700 ms, brightened its rim at the edge with no
  second outline inside it. A collapsed group left no gap, and the console
  stayed clear. Quick launch, keyboard focus, less transparency, more contrast
  and less motion each drew as the file intends.
- Renovate's two tiles, on 2026-11-20, drew from a summary of the fixture's.
- Not run: on the Pi, or in Safari.

### The Hardware group (2026-12-21)

In a box under Podman 4.9.3, with the pinned Homepage as nobody on a read-only
root with no capabilities, over a stand-in for a Pi 4's `/sys`: one thermal
zone of type `cpu-thermal`, its hwmon with no label and `rpi_volt`'s with only
its alarm, as Raspberry Pi OS gives them.

- The Pi tile's temperature, through the call the tile makes, read the zone:
  52582 gave 52.6°C and 61835 gave 61.8°C.
- `scripts/hardware-summary.sh`, with the fixture's `.env`, a zone bound over
  `/sys/class/thermal` and a stand-in `vcgencmd`: the seed wrote dashes as a
  644 file in a 755 directory and left a real summary as it was. A run in
  Sydney's zone gave "52.6°C at 12:15", *Alerts at* 80°C and *No* for each
  flag. A sample over a day old, one dated ahead and a line of junk were each
  dropped. Of equal readings the latest was named, one from the day before was
  marked *yesterday*, and 75050 gave 75.1°C, as the Pi tile rounds it.
- `get_throttled` 0x50000 gave *Since boot* for under-voltage and throttling,
  0x20000 for the cap, 0x80008 *Now* for the soft limit and 0xF000F *Now* for
  all four. Output of another shape, or no `vcgencmd`, gave *Not read*, as did
  the temperatures with no zone and no samples.
- `HEALTH_TEMP_C` at 70 and then 75 gave 75°C, the last, as `host-health.sh`
  reads it. A word gave a dash and none gave 80°C. A wrong argument printed the
  usage with status 1, and no run left a temporary file.
- `../tests/validate.sh --strict gateway` counted the group's two tiles on the
  summary with no new note and failed each of three faults planted in turn:
  the seed gone from `host-prep.sh`, the mount from the stack and the timer
  from `schedule.sh`.
- End to end, Homepage on the rendered configuration and the three summaries:
  the service proxy served both tiles, and the groups drew as Gateway,
  Security, Hardware, Servers, Updates and Containers. The loop `make smoke`
  runs over the summaries passed, and failed a summary made 20 minutes old,
  naming the timer. `systemd-analyze calendar` put the timer ten seconds into
  each odd minute.
- In Chromium at 1280, 1024, 820 and 390 px, the four columns lined up with the
  Security group's. At 1024 px *yesterday* took a second line, as other tiles'
  text does there.
- Not run: the Pi's own zone and `vcgencmd`, the timer under systemd, a reboot
  or Safari.

### CrowdSec v1.8.3 (2026-12-09)

The image at the pin under Podman 4.9.3, with the estate's environment,
acquisition, whitelist and `start.sh`:

- Over the configuration and data v1.8.2 had made, holding a ban, on a network
  with no way out, the LAPI and AppSec answered within 12 seconds. `start.sh`
  named the version host's failure and the hub branch it chose. The ban was
  served, both bouncers' keys were taken and a wrong one refused with 403, and
  AppSec answered a request without a key with 401. No process was left a
  zombie.
- v1.8.2 answered `/debug/pprof/` with 200 on its metrics port, `0.0.0.0:6060`,
  which Traefik reaches on `gw_security`. v1.8.3 answered 404 there, and served
  the profiler on loopback alone, on port 6092.
- From empty, with the hub reachable and the Central API off, the LAPI was up
  in 14 seconds and AppSec loaded 218 in-band rules, as v1.8.2 did. AppSec
  refused `/.env` with 403 and passed `/` with 200. Fifteen missing paths from
  a DMZ address in Traefik's JSON log earned a ban of four hours.
- It took 49 MB of memory, and stopped in 1.2 s with exit 0.
- Not run: the Central API, a console, `crowdsec-setup.sh` or a Pi.

### CrowdSec v1.8.2 (2026-12-02)

Against a stand-in Central API, with the estate's acquisition, whitelist and
environment:

- The allowlist converged exactly, and a list holding `0.0.0.0/0` or a word
  stopped the run before any change. A LAN address could not be banned. AppSec
  refused a DMZ host's `/.env` with 403.
- With its credentials emptied, CrowdSec ran with the Central API off, and the
  converge registered it.
- `--enrol` gave the console's link with no key, and the instance was enrolled
  within its poll.
- `--hub` moved 43 items, 18 of them new virtual patches, with no restart, and
  AppSec then loaded 218 rules.
- A DMZ address asking for 14 missing paths earned a four-hour ban. The summary
  job told `ALERT_URL` once, naming no address, and with the receiver down kept
  the alert for the next run.
- Not run: a real console's enrolment, or the Central API itself.

### CrowdSec without the internet, and enrolment by key (2026-12-06)

The image at the pin under Podman, with the estate's environment and
acquisition, and stand-ins on loopback for the Central API and
`version.crowdsec.net`, CrowdSec's hosts pointed at them:

- Without `start.sh`, a start whose version host did not answer ended in the
  entrypoint, at the hub branch's lookup. With the branch named, one whose saved
  token had expired ended at the LAPI's login. Each restarted in a loop.
- With `start.sh`, a start with both hosts refusing, and one with the Central
  API holding its connection open, came up within 36 seconds: the LAPI
  answered, AppSec answered a request without a key with 401, and a ban made
  before the outage was served. The log named what failed with cscli's error,
  "no answer within 30 seconds" for the held connection.
- Once the hosts answered, the next try took out both parts and reloaded
  CrowdSec, which logged in, pulled the stream and sent metrics, with no
  restart. A start with both answering wrote nothing, and the LAPI took the
  token the script's own try had saved, with no login of its own. A
  `config.yaml.local` the script had not written was left as it was.
- The first version timed its tries with BusyBox's `timeout`, and each left a
  zombie under CrowdSec, six in fifteen minutes. The script's own timer left
  none through rounds of failures and the recovery.
- By key: a refused key failed the step with the console's reason. A console
  that accepted at once was seen, and CrowdSec reloaded and started PAPI. One
  that held the engine made the step wait a minute and say so, and `--check`
  failed while it was held and again once accepted, until the next run reloaded
  CrowdSec, once. A second run changed nothing. With the Central API down the
  step went on, and with CrowdSec started without it, the step left the console
  alone and `--enrol` refused.
- Not run: the Central API and the console themselves, or a Pi.

## Backups and checks

### Root's reads of the containers' volumes (2026-12-19)

`../tools/nofollow.py`, and the Python of each script that opens a volume's file
as root, cut out and run as root against scratch folders, before the change and
after it. Each ran in a container of the sandbox's Debian 13 image, with Python
3.13.5, SQLite 3.46.1, coreutils 9.7 and logrotate 3.22.0, as did logrotate's
rotation of Traefik's log and `log-prune.sh`.

- `nofollow.py` read a regular file and refused a link, a folder on the way that
  was a link, a FIFO, a link to `/dev/zero`, a folder and a file of 64 MiB and a
  byte, each within a millisecond. A link at a database's journal or WAL failed
  SQLite's query and left the file it named as it was. A link put at the
  database, or another database renamed there, after the check and before
  SQLite connected, was refused with nothing read. A socket swapped for a link
  after the check was still the one reached.
- `heartbeat.sh`, with Kuma's newest row an hour old: a link at `kuma.db` to
  another database read that one's, 5 seconds old, and a FIFO held the read
  until it was killed at 8 seconds. After, both were refused at once, which the
  heartbeat reports as Kuma's database unread.
- `backup.sh`: a link at `crowdsec.db` to another app's database put that
  database's rows in the snapshot. After, the snapshot failed naming the link,
  with nothing copied. A FIFO there, which the backup passed over as no
  database before, now fails it as not a regular file.
- `wg-easy-config.sh`: `--check` read another database through a link, and
  `empty_hooks` read another database's hooks through one, stopped wg-easy and
  emptied them there. After, each failed naming the link, the other database as
  it was, and a FIFO at `wg-easy.db`, passed over before, failed `empty_hooks`
  too. Its own database's hooks were emptied, and a second run left them.
- `wg-easy-totp.sh`: a link to a database with admin's TOTP off read as off, and
  a FIFO held it until it was killed. After, both were refused.
- `smoke.sh`'s Dozzle check, with stand-ins for the proxy and for Podman: a link
  at the proxy's socket to Podman's sent all 23 requests there, the stop,
  restart, exec and attach among them. After, the check failed unprobed, and
  Podman's stand-in took none. Through the proxy's own socket, both versions
  sent all 23 to the proxy.
- `host-prep.sh`'s request file, with the waker's account swapping a link to a
  host file in as each was made, in two runs of 20 seconds: `install` set that
  file to 0600 in both, 13 times in 4,900 runs and 6 in 5,132. Made by its
  descriptor, the file was swapped 1,280 and 1,358 times and the host file
  stayed at 0644. A link already at the name was left, and a missing file was
  made nobody's at 0600.
- logrotate skipped a link at Traefik's log, failed on a link at `access.log.1`
  and refused a FIFO there in 4 ms. `log-prune.sh` removed a link in the archive
  as a link and kept what it named.

Not run: on the Pi, or in the sandbox's gateway box against its containers.

### Alpine 3.25.0 (2026-12-04)

Its BusyBox moves to 1.38.0, which changes ash's evaluation and tar's
extraction. Each use here ran on it and on 3.24.4, on Docker 29.9.2, with its
container's flags:

- `config-render` wrote this tree byte for byte alike, modes and log included,
  with every optional variable set and with none. A template naming a variable
  outside `VARS` and a block left open stopped both alike, and a file with no
  template was pruned on both.
- A volume shaped like Postgres's data, with owners 70 and 1000, a link, a
  hard link and dotfiles, went through `backup.sh`'s archive and
  `restore.sh`'s emptying and extraction, the archive each release made
  extracted by each. Every copy came back with its modes, owners, links,
  contents and files' times. A directory that holds files takes the time of
  the extraction, on both.
- `restore.sh`'s copy aside, the put-back in docs/01-install.md, Backup and
  restore, `chmod`, `test -f` on the backup's mount, the snapshot copies and
  `cache-report.sh`'s `du` answered alike.

Later that day the tag's index was pushed again with riscv64 added, and both
pins moved to it. Its amd64 and arm64 images are unchanged.

Not run: on the Pi's arm64.

### ShellCheck 0.12.0 (2026-12-18)

shellcheck-py 0.12.0.1, taken before the three days the estate waits for a
release, over every script `tests/shellcheck.sh` checks, as CI runs it. Its new
SC2337 named 64 places in 29 scripts, in five of the six directories, the tests
and the tools, where `pipefail` met a producer piped into `grep -q`, `-m` or
`-L`. Such a `grep` ends at its first match, the producer can then die of
SIGPIPE, and the pipeline fails though the line was found. Each now reads its
producer through a process substitution, `grep -q PATTERN < <(producer)`, which
leaves the producer's status out of the test. Every changed script passed
`bash -n`, and the whole set then passed with no finding. systemd's
`PrivateDevices` keeps `/dev/fd`, so the substitution works in the sandboxed
units too.

Not run: the changed scripts on their hosts, or the sandbox's image built
again with the new pin.

### The copy off the Pi, against S3 (2026-12-02)

No MinIO image could be pulled, so SeaweedFS 4.56 stood in: its S3 gateway with
versioning on, each identity holding an IAM policy as written. Each host's push
and `tools/offbox-verify.sh` ran from the tree, with rclone 1.60.1 and age 1.1.1
as Debian 13 ships them.

- The scope the pages first gave refused every upload. rclone sends an ACL with
  each upload, which needs `s3:PutObjectAcl`, and reads the head back by its
  version, which needs `s3:GetObjectVersion`.
- Under the scope the pages give now, with both and `s3:PutObjectAcl` for
  `bucket-owner-full-control` alone, each of the four hosts pushed and said it
  could not delete the probe it wrote. `offbox-verify.sh` read each copy back
  whole, and each decrypted to its archive byte for byte.
- The scoped key could not delete the newest copy, list versions, upload with
  `public-read`, suspend versioning or delete a version. A copy the admin key
  replaced failed `offbox-verify.sh`.
- Under a key that could delete, `--force` pushed and then failed, naming its
  page.
- Not run: AWS, a bucket with ACLs disabled, B2 or the hosts themselves.

### The estate audited (2026-12-06)

An audit of the whole estate. Its page was removed once each finding was fixed
or held as a gap: the gateway's 44 and 52, the media VM's 55 and the personal
VM's 49. What ran for it:

- The containers, from each directory's model: 76 services, none privileged,
  each with `no-new-privileges` and a PID limit, 73 pinned by digest or built
  here, and three running an image their stack builds.
- ShellCheck 0.11.0 at warning level over the 146 scripts, each from its own
  directory as CI runs it: clean. `tools/estate.py check` passed.
- No script hands curl an `Authorization` as an argument.
- GitHub's rulesets on `dev` and `main`, read again, are as on 2026-12-03: each
  refuses a deletion and a force-push, asks for a pull request and lets the
  administrator role past (docs/gaps.md, item 52).
- Trivy 0.76.2 over the 63 pinned references, the Pis' for arm64 and the rest
  for amd64, each its tag's newest digest: on the Pi, 317 HIGH and 9 CRITICAL
  findings with a fix in 12 of 17 images, none on a path from outside
  (docs/gaps.md, item 44).
- On 2026-12-03, `tools/estate.py workflows` refused each of 13 plants.
- Not run: on any host.

### The estate rechecked (2026-12-09)

- `tests/sandbox.sh check`: all eight runs passed with no FAIL, the gateway's
  three among them.
- `tests/sandbox.sh fresh` over all six hosts: 71 steps passed and none
  failed, as on 2026-12-07 (each directory's records). It skipped the gateway's
  firewall step, which asks a question a box cannot answer, and the apps VM's
  host step, which needs IPv6.
- Trivy 0.77.0 over the four images on the Pi's boundary, each its tag's
  newest digest of its newest release, as `check-tags.sh` read them that day:
  - Traefik and CrowdSec, 7 HIGH each in Alpine's OpenSSL and BusyBox. Their
    binaries, `traefik`, `crowdsec` and `cscli`, are static and load neither.
  - Authentik, 64 HIGH and 1 CRITICAL in Debian's packages. The CRITICAL is
    libxml2's, with no fix, and no SAML source or provider here hands it XML
    from outside.
  - wg-easy, 60 HIGH in its Node libraries and `amneziawg-go`, as the audit
    found them.

  None lies on a path from outside (docs/gaps.md, item 44). The Omada
  controller's are the apps VM's (its gaps, item 33).
- No credential in the tree or its history. A search for private keys and for
  GitHub, AWS, GitLab and Slack tokens found only the templates that build
  Apple's key from `.env` and the patterns that check a token's form. No
  `.env` or key file is tracked.
- GitHub's rulesets read as on 2026-12-06 (docs/gaps.md, item 52).
- `actions/checkout` at its newest tag, v7.0.1, by the same commit. Debian's
  41 floors at the archive's newest builds (`tools/estate.py floors`).
- Not run: on any host, or Trivy over the other images, which Renovate's VM
  scans weekly.
