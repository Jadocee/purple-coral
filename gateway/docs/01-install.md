# Installation

## Bring-up

Flash Raspberry Pi OS Lite (64-bit), which is Debian 13 (trixie), with Raspberry
Pi Imager, where it is under Raspberry Pi OS (other). Its Legacy images are
Debian 12 (bookworm), and the first step refuses them, since every floor in
`../tools/host-packages.txt` is a trixie build. In the OS customisation, create
a user and enable SSH with a public key rather than a password. Then, over SSH:

```bash
sudo mkdir -p /opt/selfhost && sudo chown $USER: /opt/selfhost
git clone https://github.com/Jadocee/purple-coral.git /opt/selfhost   # the whole estate, of which the Pi's part is gateway/
cd /opt/selfhost/gateway
make setup
```

`scripts/setup.sh` runs the whole install in the order the pieces require, and
every step is idempotent, so re-running it is how you resume rather than how
you start again. A run that failed names the step to resume from. After a
`git pull`, run the whole of it instead, as what was pulled may change a step
before that one, the packages' among them. Run it as the user who owns the
checkout. The steps that need root escalate individually, through sudo: the
stacks run under root's Podman, as systemd units
([docs/podman.md](../../docs/podman.md)), so every step that touches them is
root's.

That user needs sudo, and no group of Podman's: Podman runs no daemon, and its
API socket, which the socket proxies read, is root's alone. Do not run the
install under sudo instead, because `.env` would then be created owned by
root, and every later command as you could not read it.

| Step | Root | What it does |
|---|---|---|
| `packages` | yes | `../tools/host-packages.sh`: Podman, netavark, aardvark-dns, crun, conmon and catatonit from Debian's archive, at or above their floors in `../tools/host-packages.txt`. It adds CrowdSec's distribution-neutral source for the bouncer step, under the key in `../tools/apt-keys/`, and installs Debian's other packages at or above their floors, PyYAML, dig, arping, logrotate, qrencode and rclone among them. keepalived joins them while `DNS_VIP` is set. It builds age and age-keygen from their source at their pin, a few minutes the first time and at each move of the pin. Where age-keygen alone cannot be built it says so and goes on, as only `make age-key` runs it. First because the env step asks Podman for an earlier install's volumes. Again at each `make reload`, so a floor raised in the repository reaches the Pi at its next reload. Refuses a release other than Debian 13 (trixie) before it writes anything, and takes away the backports source and pin an earlier run wrote for that release. It also refuses a package past its pin, and a host with Docker's engine. It installs Raspberry Pi's archive keyring at 2025.1+rpt1 where an older one binds the archive's key by SHA-1, which apt refuses, and waits for another apt that holds the lock, as the daily update does just after a boot. Then it refuses packages that dpkg left unpacked or half configured, as a stopped upgrade leaves them |
| `env` | no | creates `.env` at mode 600, reads the LAN and the zone from this host and, on a terminal, asks for the values only you know. It generates the secrets, `WG_ADMIN_PASSWORD`, `AUTHENTIK_BOOTSTRAP_PASSWORD` and `UPTIME_KUMA_PASSWORD` among them, each VM's seed with the OpenID clients' secrets derived from it, and the pair Dozzle and its agents authenticate each other with, by `scripts/dozzle-pair.sh`. It refuses while an earlier install's volumes still hold the old ones ([Reinstalling](#reinstalling)), and while Podman cannot be asked whether they do, which it asks through sudo |
| `sso` | no | makes each VM's seed, and derives every OpenID client's secret from it, where `.env` holds none (`../tools/sso-secret.py`). It names what it made, and `make vm-env` carries it to each VM |
| `ntfy` | no | makes the two passwords of the Pi's own ntfy where `.env` holds none, and points `ALERT_URL` and `HOUSEHOLD_ALERT_URL` at it where each is empty (`ntfy-setup.sh`, and [Being told when something fails](#being-told-when-something-fails)) |
| `registry` | no | on a terminal, asks for `GHCR_USER` and `GHCR_TOKEN`, which every host pulls the estate's images with ([registry.md](../../docs/registry.md)). The packages are public, so Enter leaves both empty and each host pulls them without one. A token must be classic, `ghp_` and the rest, as GHCR takes no fine-grained one, and GitHub's API must say it is `GHCR_USER`'s with `read:packages` alone, since each VM's `.env` holds a copy. Once both are set, it asks only whether the token has changed, no by default. GitHub out of reach leaves `.env` as it was. `make reload` leaves it out |
| `agekey` | no | on a terminal, asks for `BACKUP_AGE_RECIPIENT`, the public half of the key pair every host's backups are encrypted to, or makes the pair and shows its private half once ([The backups' key pair](#the-backups-key-pair)). It asks nothing while `.env` holds one `make validate` takes. Each VM takes this Pi's, and the personal VM's install stops at its validate step without one. Enter leaves `.env` as it was. `make reload` leaves it out |
| `preflight` | no | checks for podman, python3 and PyYAML, which the packages step installed, then warns if nft or logrotate is missing. It checks that `.env` is mode 600, narrowing it if not. It also checks that Podman runs 64-bit and that `.env`'s `LAN_SUBNET` and `ROUTER_IP` are this host's own network and route |
| `validate` | no | the pre-flight checks below, as `validate.sh --install` ([Validation](#validation)) |
| `host` | yes | networks, volumes, sysctls, Podman's settings and its API socket, the journal's cap, Wi-Fi and Bluetooth off from the next boot, then the OS baseline, `../tools/host-baseline.sh`: unattended-upgrades for Debian's security suite and point updates and the Raspberry Pi archive, a reboot they need at `HOST_REBOOT_TIME` or none, sudo-rs as sudo once it reads the policy cleanly (`../tools/sudo-rs.sh`), su for the group `sudo` alone, the kernel's settings in `../tools/kernel-hardening.conf` ([03-security.md](03-security.md#the-kernel-on-every-host)), the journal kept on the card, and SSH, installed if it is not and held to the estate's policy ([03-security.md](03-security.md#ssh-on-every-host)), keys alone among it, once an account that can sudo holds a key, which on a terminal it asks for. Without one, password logins stay on and `make smoke` fails |
| `stack` | yes | `../tools/stack.sh . up`: the units rendered and put where Quadlet reads them, `gateway.target` started and each unit waited for until healthy, a line every 30 seconds naming those it still waits for. One that systemd has restarted twice is given up, and the step fails once every other is up or none has come up for 10 minutes, naming what is not up with the last lines each has logged ([docs/podman.md](../../docs/podman.md#running-and-restarting)). Then restarts any of Traefik, Squid, Vector and CrowdSec still running on an older render, whichever command rendered it, and any service still running on an older file it mounts from `config/static`: CrowdSec's `acquis.yaml` and `start.sh`, Unbound's `unbound.conf`, Dozzle's `dozzle.yml` and the three socket proxies' configurations. First, the firewall step, when the loaded ruleset does not name every bridge the host step made. On a new volume wg-easy starts once ahead of the rest, to make its database, and the hooks it seeds there are emptied, as it exits at each start while they stand (`wg-easy-config.sh --first-start`) |
| `adguard` | yes | completes AdGuard's setup wizard from the host, with `ADGUARD_USER` and the `ADGUARD_PASSWORD` the `env` step generates, at AdGuard's own address, where nothing else reaches it. Then it holds the settings the gateway depends on, the household's look among them: the upstream, the rate limit, the cache and the `*.${DOMAIN}` rewrite, with filtering and rewrites on (`adguard-setup.sh`, and `make adguard` alone) |
| `authentik` | yes | waits for Authentik's first start for as long as it makes progress, saying each minute how many migrations have run. It stops, with the log lines that say why, if a container stops, restarts twice or nothing moves for ten minutes (`STALL_TIMEOUT`, and `READY_TIMEOUT` bounds the whole at an hour). Then compares it with the blueprints and applies those it differs from: the groups, every forward-auth route's provider and bindings, Jellyfin's and Homarr's clients, the invitation flow and the sign-in pages' look (`authentik-blueprints.sh`) |
| `monitors` | yes | makes Uptime Kuma's admin account on its first start, then gives it exactly the monitors in `config/templates/uptime-kuma` and the `ALERT_URL` channel (`uptime-kuma.sh`). It notes each monitor down at the time. A VM not installed yet, as the Proxmox host tells this account, gets one line for all of its monitors. For a push monitor, systemd says why its job went quiet: its timer stopped, or its last run failed, overran or passed without the report arriving. A failed health check adds the first breach it found |
| `vpn` | yes | keeps wg-easy to `.env`: the endpoint, port and DNS it gives peers, its device and the peer keepalive. It empties its hooks and sets its routing table to `off` (`wg-easy-config.sh`) |
| `firewall` | yes | VLAN and default-drop policy, auto-reverting unless you type `keep` within 120 seconds. On a first run, and whenever `trusted_admin` changes, it first asks you to confirm a fresh SSH login from a second terminal, inside the same 120 seconds. It refuses a `PI_LAN_IP` another host answers on, and outside tmux or screen a terminal that reached the Pi at an address the switch removes ("Applying it safely" in [02-networking.md](02-networking.md)). Once a `keep` has installed the gateway's ruleset, a later run skips it while the ruleset and network units it would install are installed and loaded, as a reload does |
| `bouncer` | yes | CrowdSec decisions enforced in nftables. It registers either bouncer key again if the LAPI refuses it |
| `crowdsec` | yes | CrowdSec's own state, which its environment cannot declare (`crowdsec-setup.sh`): registered with the Central API, which a first start without egress leaves undone, sending a console neither alert context nor bans by hand, the LAPI allowlist `gateway` holding the whitelist's ranges and `CROWDSEC_ALLOWLIST`'s, and enrolled in the household's console where `CROWDSEC_ENROL_KEY` is set ([03-security.md](03-security.md#operating-it)) |
| `failover` | yes | with `DNS_VIP` and `STANDBY_LAN_IP` set, keepalived: this Pi holds the floating DNS address while healthy and hands it to the standby otherwise. With both empty, failover is off and the step removes what an earlier run installed |
| `heartbeat` | no | with `HEALTHCHECKS_API_KEY` set and `HEARTBEAT_URL` empty, makes the heartbeat's check on healthchecks.io, or finds the one already named `gateway heartbeat`, stores its ping URL as `HEARTBEAT_URL` and empties the key (`../tools/healthchecks.py`, and [Being told when the Pi goes quiet](#being-told-when-the-pi-goes-quiet)). A refused key fails the step. healthchecks.io out of reach leaves `.env` as it was, for the next `make reload` |
| `schedule` | yes | rotation, pruning, nightly backup, weekly drill, daily smoke test, CrowdSec's daily upkeep, the dashboard's CrowdSec and updates summaries, the off-box copy once `BACKUP_OFFBOX_REMOTE` and `BACKUP_AGE_RECIPIENT` are set, the standby sync once its account is in `.env`, the heartbeat once `HEARTBEAT_URL` is and the WireGuard geoblock's list once `GEO_ALLOW` is, its first list loaded at once ([03-security.md](03-security.md#geoblocking-wireguard)), and the Pi's weekly reboot at `WEEKLY_REBOOT` after the router's ([decisions.md](decisions.md), The Pi reboots once a week, after the router) |
| `filters` | no | the default AdGuard blocklists, twenty of them, the topics `ADGUARD_BLOCK` names, and the rules for the robot vacuum, the television, the Meta Quest, the work network and the media VM. A reload applies all but the blocklists |
| `email` | no | with `EMAIL_ALIAS_DOMAIN` set, keeps Cloudflare Email Routing to `.env`: routing on with subaddressing, `EMAIL_FORWARD_TO` a destination, the catch-all as `EMAIL_CATCH_ALL` says and an alias for each of the gateway's own addresses at the domain (`../tools/email-aliases.py`, and [Email aliases](#email-aliases)). With `EMAIL_SEND_FROM` set as well, Email Sending on for the domain with no copy kept, and each active member's address a destination, read from Authentik and never printed ([Password recovery by email](#password-recovery-by-email)). A refused token, or a problem it reports, fails the step. Cloudflare out of reach leaves everything as it was, for the next `make reload` |
| `accounts` | yes | on a terminal, offers `make wg-easy-totp` while a password Dozzle and Vector can read opens wg-easy's `admin`, and `make authentik-password` while `AUTHENTIK_BOOTSTRAP_PASSWORD`, in `.env` or in the worker's environment, opens `akadmin` ([Post-install](#post-install) steps 3 and 4). Each shows its new password once. Off a terminal it names the command alone, and `make smoke` fails until each has run. `make reload` leaves it out |
| `proxmox` | no | with `PROXMOX_HOST` set, on a terminal, offers the Proxmox host its own setup. `ssh-copy-id` puts this account's key on root there where the host does not take it already, an Ed25519 key made first where the account has none, then it runs what `make proxmox-host` runs ([08-proxmox.md](08-proxmox.md) §6). After the Pi's own steps, so a host out of reach holds up nothing of the Pi's. `make reload` leaves it out |
| `vms` | no | with root on the Proxmox host taking this account's key, on a terminal, offers each LAN VM the host and `.env` do not both hold, afresh each whose build did not finish and again each whose install did not or whose last run left something, then makes and installs those taken, as `make proxmox-vm` does ([08-proxmox.md](08-proxmox.md) §10). A host that can start no VM, or has no `vmbr0`, stops it before any question. A disk offered that holds anything is wiped only once `wipe` is typed. It asks first for what only you know, Mullvad's account number, SearXNG's contact, the Omada devices and Renovate's token among it. With the personal VM chosen and no `BACKUP_AGE_RECIPIENT` here or in that VM's `.env`, it asks for one as the `agekey` step does, after the `packages` step on a Pi with no `age-keygen` yet, and leaves that VM out without it. For a VM made before whose `.env` holds Mullvad's key or Renovate's token, it asks only whether the account or the token has changed, no by default, and a new Mullvad account gets a new key by the media VM's `mullvad.sh --replace`. It ends with how many of each VM's monitors are up, then a line for each VM taken that says what is next for it, and under it whatever failed without stopping that VM, with what tries it again. Neither that nor this Pi's own smoke test, which fails until what only you can settle is done, fails the step: the setup then ends pointing back at those lines. Last, after the host's own step. `make reload` leaves it out |

The `env` step reads the LAN from this host's default route: `LAN_IF`,
`LAN_SUBNET`, `PI_LAN_IP` as the address the Pi has now, `ROUTER_IP` and
`ADMIN_SUBNET` as the LAN's `.224/28`. It takes them only from an interface on a
private /24, and on a terminal it shows them first. `TZ` becomes the host's zone
unless that is UTC. Then, on a terminal, it asks for the values only you know:
`DOMAIN`, `ACME_EMAIL`, `CF_DNS_API_TOKEN`, which is not shown as you type it,
`WG_HOST` and `SECURITY_CONTACT`. Each is checked as `validate.sh` would check
it, so a typo, a placeholder or a `WG_HOST` inside `DOMAIN` is asked again.
After them it asks for `PROXMOX_HOST`, for a Proxmox host already installed: an
address of its own on the LAN, outside `ADMIN_SUBNET`, which Enter leaves empty.
The Cloudflare token needs `Zone:DNS:Edit` and `Zone:Zone:Read` on `DOMAIN`'s
zone alone: the template "Edit zone DNS" lacks the second, and no certificate
comes without it (Post-install, step 5).
Once the values only you know are set, the install carries on. Enter leaves one
for later, and without a terminal none is asked. The run then stops after `env`
and names what is still to set: fill it in `.env`, and resume with
`./scripts/setup.sh --from env`, which asks on a terminal for any still unset.

Your SSH public key goes in `ADMIN_SSH_KEYS`, ML-DSA-44 with Ed25519, Ed25519,
ECDSA or RSA of 3072 bits or more: the `host` step adds it to your
`authorized_keys`, then holds SSH to the estate's policy, keys alone among it.
Left empty, on a terminal, it asks you to paste one. Without a key there,
password logins stay on and `make smoke` fails.
Your SSH client must be OpenSSH 9.0 or later, or PuTTY 0.78 or later, for the
post-quantum key exchange the policy alone offers
([03-security.md](03-security.md#ssh-on-every-host)).

**`ADMIN_SUBNET` is the one people miss.** It is the range you administer
from, and `chain-admin` accepts nothing else on the LAN: leave it at the
example and Proxmox, Dozzle and the \*arr UIs answer 403 from your laptop.
Reserve your admin machines into a contiguous range on the router, exclude that
range from the DHCP pool, and put it here: a reservation puts your machines
inside the range but keeps nothing else out. Validation rejects a range
covering `LAN_SUBNET`, which reads as a restriction and is not one, and a range
containing `PROXMOX_HOST` or any VM, which are hosts `chain-admin`
protects.

```bash
${EDITOR:-nano} .env
./scripts/setup.sh --from env
```

The order is not arbitrary. `bouncer` registers against the LAPI that
`stacks/security.yaml` publishes on `127.0.0.1:808`, so the stack has to be up
first. It refuses to proceed rather than installing a bouncer that silently
enforces nothing. `failover` comes after `firewall`: keepalived hears the
standby only through `standby.nft`'s VRRP accept, and without it each node
would take the other for dead and both would claim the address, so
`failover-setup.sh` refuses until the loaded ruleset has it. `schedule` needs
the volumes `host` creates.

**Failover is optional, and off in `.env.example`.** With `DNS_VIP` and
`STANDBY_LAN_IP` empty, the router advertises `PI_LAN_IP`. The `failover` step
then says so and removes anything an earlier run installed. The standby is a Pi
Zero 2 W running standby/. [07-standby.md](07-standby.md) §8 turns failover on
before building it: this Pi then holds `DNS_VIP` alone until the standby
answers, and `make smoke` says "no standby". With `ADGUARD_USER` and
`ADGUARD_PASSWORD` set, `failover-setup.sh` also keeps keepalived's probe names
out of AdGuard's query log and statistics, the `adguard` step having completed
AdGuard's wizard first.

**The Proxmox host is optional too, and absent from `.env.example`.** With
`PROXMOX_HOST`, each `VM_*_HOST`, `DMZ_WEB_HOST` and `DMZ_API_HOST` empty,
this Pi routes to, watches, tiles and names none of the host's guests, and
`make validate` holds no VM's directory to it. Set each as it comes up and
`make reload`. A host installed before the Pi can be named at the `env` step.
The `proxmox` step then sets it up, and the `vms` step makes and installs its
VMs, setting each `VM_*_HOST` itself. [08-proxmox.md](08-proxmox.md) §13 has
the steps, and what waits until then.

Individual steps, when something needs redoing:

```bash
./scripts/setup.sh --list
./scripts/setup.sh --only firewall
./scripts/setup.sh --dry-run
```

## Validation

`validate.sh` is the gate for every change, not just the first:

- every required variable is present and no placeholder survives, and no key
  is given twice: the stacks and the scripts read only its last line.
- `.env` is readable by its owner alone, mode 600, as the env step creates it.
  A restore decrypted with a redirect, or a copy, leaves it at the umask.
- every `.env` line is plain `KEY=value`: no quotes, no whitespace around the
  value or the `=`, no `export`, no ` #` comment and no CRLF ending. The stacks
  read each of those one way (`../tools/quadlet.py`) and the scripts, which
  parse `.env` literally, another, so a container and a script would disagree on
  the same password.
- a value left as `.env.example` ships it is a placeholder too, and the example
  ships only placeholders the check recognises by their look.
- `WG_ADMIN_PASSWORD` is at least 12 characters, and wg-easy's first start is
  seeded completely: no `PASSWORD_HASH`, `DISABLE_IPV6` exactly `"true"`, all
  four of the `INIT_*` group that closes its setup wizard, the CIDR pair
  together and an exact image tag. `WG_PORT` is a port, and not a UDP port
  another service publishes where wg-easy binds it, as Traefik does 443.
- the stacks parse, in a clean environment so the check matches what
  `make up` will actually read, and render to units Quadlet's own generator
  reads, where Podman is installed.
- **every template renders** with the real values, with no unsubstituted
  variable left behind and none silently blanked.
- the rendered YAML parses, with no key given twice in one mapping (Traefik's
  decoder refuses one), and so does the rendered nftables ruleset. The latter
  needs root, so run under `sudo` to include it. Unprivileged runs say the check
  was skipped rather than reporting the ruleset invalid.
- `chain-admin` is genuinely narrower than `chain-internal`: it uses
  `admin-only` where `chain-internal` uses `lan-only`, and `admin-only` covers
  neither `${LAN_SUBNET}` nor any part of `${WG_SUBNET}` outside
  `WG_ADMIN_SUBNET`, which must lie in its upper half.
- Traefik's dashboard, AdGuard and wg-easy are on `chain-recovery`, which
  carries `home-only` and no Authentik, and `home-only` covers the whole LAN and
  no part of `${WG_SUBNET}`. On their hosts, `recovery-refused` sits ahead of
  their routers. It takes every request a VM sends and none from any other LAN
  address.
- a WireGuard peer, walked through the ruleset as `nft` reads it, reaches
  AdGuard, Traefik and the internet and nothing else: no LAN or DMZ host, no
  other peer, no other published port, not sshd or wg-easy's API. Nothing at
  home opens a connection to a peer, and nothing on `wg0` sends as an address
  outside `${WG_SUBNET}`.
- every router carries exactly one `chain-*` from the file provider, and every
  router's chain, expanded, carries `lan-only`, `home-only` or `admin-only`, so
  none would answer the internet even if the router forwarded to it. The routers
  are read as Traefik reads them, from every `.yaml`, `.yml` and `.toml` file
  under the dynamic directory and its subdirectories. A name defined twice
  fails, and so does any source of routes but those files. A TCP router must
  carry an allowlist of `lan-only`'s or `admin-only`'s range, and a UDP router,
  which can carry none, fails.
  `gateway.nft` drops such callers before Traefik as well. `WG_HOST` lies
  outside the private `${DOMAIN}`, read as the DDNS updater reads it. Its labels
  are ASCII letters, digits and inner hyphens, with a final dot at most.
- `LAN_SUBNET`, `WG_SUBNET`, `DMZ_SUBNET` and `DOCKER_SUBNET` do not overlap,
  and `DOCKER_SUBNET` holds every network `host-prep.sh` makes.
  `LOG_REMOTE_URL`, when set, is https.
- Authentik's blueprint makes its MFA stage force enrolment, and the worker
  mounts it.
- `PI_LAN_IP` and `ROUTER_IP` are two distinct hosts on a /24 `LAN_SUBNET`.
  `12-lan.network` routes through `ROUTER_IP`, and a gateway off that /24 is one
  the kernel will not install: the Pi would keep answering on the LAN and reach
  nothing past it. Each VM is a host there too, at an address of its own, since
  the firewall's drops, `recovery-refused` and `lan-only` meet a VM there alone.
  The VMs `validate.sh` judges are exactly the `VM_*_HOST` variables
  `.env.example` defines and the ones `dmz-setup.sh` checks before it loads the
  firewall.
- `DNS_VIP` and `STANDBY_LAN_IP` are both set or both empty, and when set are
  two distinct addresses inside a /24 `LAN_SUBNET`, clear of every declared host
  and outside `ADMIN_SUBNET` and the DMZ. The standby's AdGuard account needs
  `STANDBY_LAN_IP` and a password that is not the Pi's. Neither AdGuard user
  name contains a `$`.
- `COMPOSE_PROFILES` names no profile but `ddns`, and names it exactly when
  `CF_DDNS_API_TOKEN` is set, a token that is not `CF_DNS_API_TOKEN`. Whether or
  not the DDNS updater is on, its service, read from the stacks' model with its
  profile on, keeps `WG_HOST`'s A record and no other, with `PROXIED` exactly
  `"false"`, IPv4 alone, its own token, `DELETE_ON_STOP` off, as `65534:2587`
  with no capability on a read-only root, on `gw_ddns` alone. `gw-ddns` reaches
  public addresses on 443 and 53 and nothing else, by any protocol and through
  any interface, walked as the chain walks. While the updater runs, an Uptime
  Kuma monitor asks a public resolver for `WG_HOST`.
- AdGuard publishes 53 on `PI_LAN_IP` alone, with `DNS_VIP` added when failover
  is on. Unbound sits at `172.28.1.53`, AdGuard's upstream. With failover on,
  `net.ipv4.ip_nonlocal_bind` is 1 on the gateway itself. The rendered
  `keepalived.conf` passes `keepalived -t` where that can run: as root, with
  `${LAN_IF}` and the installed probe script present. Anywhere else it says "not
  checked".
- `standby.nft` and `keepalived.conf` render exactly when failover is on.
- the standby sync makes one pass and exits, leaves blocklists, query log and
  statistics to the standby, and has a log verdict that catches each of three
  canned bad logs.
- the empty standby chains are jumped to before the rules they must precede. The
  catch-all VRRP drop exists and comes before any accept that could admit VRRP
  from anyone else, `ct state established` among them. With failover off nothing
  accepts VRRP. With it on, the VRRP accept comes before `ct state established`
  and no VRRP drop comes before it. Every drop that keeps the standby and this
  Pi apart also comes before any accept that could admit what it stops. Those
  drops cover the standby's way to this Pi's SSH and wg-easy, its own SSH at
  `STANDBY_LAN_IP` and at `DNS_VIP`, its AdGuard API from anything but `gw-dns`
  and its traffic to Traefik. The first is judged with `trusted_admin` holding
  the whole LAN, even when `TRUSTED_ADMIN_NARROW=1`. The ruleset is read as
  `nft` reads it, quotes, comments and braces included. A standby chain is read
  in place of its jump, up to sixteen chains deep. The check counts a rule it
  cannot read as one that may admit: a verdict map, a `$variable` or a protocol,
  connection state or interface pattern it does not recognise. Everything after
  a word it does not know, such as `ct reply`, counts the same way. A ruleset it
  cannot read, such as one with an `insert rule` or an `include`, fails every
  order check as unverified.
- with a checkout of standby/ beside this one (or
  `STANDBY_REPO`), the two agree on image pins, the files they share and
  keepalived's VRRP parameters. Without it the check says "not checked".
- with a checkout of media/, apps/ or personal/
  beside this one (or `MEDIA_REPO`, `APPS_REPO`, `PERSONAL_REPO`), that VM's
  published ports are the ones its routes file forwards to, each monitor
  waits for its service's profile and asks its healthcheck's path, each
  OpenID client returning there is the one its service signs in with, and,
  where the checkout has a `.env`, the shared values and `COMPOSE_PROFILES`
  agree with this one's (docs/04-services.md, Each VM against its checkout).
  Without one the check says "NOT checked".
- `chain-personal` is `chain-household`'s composition, and `chain-personal-map`
  is that with the policy Dawarich's map needs. Every application on either
  admits the group `personal` alone. Nothing forwards to `${VM_PERSONAL_HOST}`
  on another chain but `chain-admin` and three routes that take a credential of
  the app's own, each held to its paths. `personal` is no invitation's group,
  sits under no group and holds none.
- at `places.${DOMAIN}`, every route of Dawarich's API, by every method and with
  a phone's key in each place it may be, reaches the router it should, and its
  first-run page reaches none but the refusal (docs/04-services.md, The one API
  that passes the sign-in).
- `host-prep.sh` creates every external network and volume, and `setup.sh`
  references every installer script.

The last group enforces the invariants in AGENTS.md mechanically. If a check
fails, the fix is the configuration, not the check.

`make setup` and `make reload` run it as `validate.sh --install`. A check that
passes is not printed, so what is left is each failure, each note and the last
line. The checks that test the repository rather than this host are left out:
the CrowdSec entrypoint and the socket proxy's template against their images,
Vector's redaction run over samples, `standby-sync.sh`'s self-test and the
diagrams. CI runs those on each release candidate that reaches the gateway,
and `make validate` runs everything. Neither install nor reload ends in
`make smoke`: run it once the post-install steps are done, and the daily timer
runs it after that.

### Where a value in `.env` ends up

A variable that did not arrive is behind several of the failure modes in
[failure-modes.md](failure-modes.md), and it is hard to recognise: the
substitution has one choke point and nine callers, whose outputs are owned by
six different things.

```mermaid
flowchart TB
  ENV[(".env")] --> RS

  RS["scripts/render.sh<br/>the only substitution point<br/>VARS lists every variable it will expand"]

  RS --> G1{"does the template<br/>open with a # requires: line?"}
  G1 -->|"a variable it names is empty"| DEL(["previous output is DELETED,<br/>so a disabled feature leaves nothing stale"])
  G1 -->|"otherwise"| G2{"is each variable it uses in VARS<br/>and set in this caller's environment?"}
  G2 -->|"no"| FAILR(["render fails: an unsubstituted placeholder is never emitted,<br/>because an empty ipAllowList does not look like a failure"])
  G2 -->|"yes"| OUT

  OUT["rendered output<br/>0600 for bouncer/, traefik/crowdsec-lapi-key<br/>and vector/remote.yaml, readable otherwise"]

  subgraph CALLERS["eight callers, six owners"]
    direction TB
    C1["config-render container<br/>traefik squid vector crowdsec security-txt homepage"]
    C2["host-prep.sh: crowdsec"]
    C3["dmz-setup.sh: nftables network"]
    C4["bouncer-setup.sh: bouncer"]
    C6["failover-setup.sh: keepalived"]
    C9["uptime-kuma.sh: uptime-kuma"]
    C5["validate.sh: everything, twice"]
    C7["lan-inventory.sh: nftables traefik crowdsec squid"]
  end

  OUT --> C1 --> V1["named volumes:<br/>traefik-conf, squid-conf, vector-conf"]
  C1 --> V7["config/rendered/security-txt<br/>bind-mounted as a directory, so its<br/>server reads each render at once"]
  C1 --> V8["config/rendered/homepage<br/>bind-mounted as a directory,<br/>which Homepage reads in place"]
  OUT --> C2 --> V2["config/rendered/crowdsec<br/>bind-mounted as ONE file, because<br/>CrowdSec owns /etc/crowdsec"]
  C1 --> V2
  OUT --> C3 --> V3["/etc/systemd/network/ and<br/>/etc/nftables.conf, installed as root"]
  OUT --> C4 --> V4["/etc/crowdsec/bouncers/... at 0600"]
  OUT --> C6 --> V6["/etc/keepalived/keepalived.conf, root-owned,<br/>replaced only after keepalived -t passes on a candidate"]
  OUT --> C9 --> V9["Uptime Kuma's monitors and status page,<br/>made through its API from a throwaway tree"]
  OUT --> C5 --> V5["a throwaway tree: the check, not the deployment"]
  OUT --> C7 --> V10["a throwaway tree, read for the grants<br/>make inventory reports"]
```

The two gates are the whole mechanism. A new variable has to be registered in
**two independent places** (`VARS` in `render.sh`, *and* `config-render`'s
environment in `stacks/core.yaml`), and only the second, scoped render inside
`validate.sh` can catch the second omission, because it runs with `env -i` and
exactly that environment. Miss it and the template renders blank in production
while every other check passes, which is invariant 4's reason for existing.

`validate.sh` renders twice for that reason: once with the real environment to
prove the templates are coherent, and once with only what `config-render`
actually passes, to prove the container can do it too.

## Taking a new revision

```bash
git pull
make backup     # first, where Authentik, CrowdSec or wg-easy moves
make reload
make smoke
```

`make reload` applies the whole of a revision: packages, units, containers,
settings and timers. `make update` moves the images alone, and with failover on
hands DNS to the standby meanwhile. Where AdGuard or Unbound moves, the standby
goes first ([07-standby.md](07-standby.md) §9.4). Each VM takes the same
revision by its own `git pull` and `make reload`.

## Changing `.env` after the install

```bash
${EDITOR:-nano} .env
make reload
```

`make reload` is `setup.sh --reload`: the install's own steps, in the
install's own order, without those that belong only to an install, `env`,
`registry`, `agekey`, `preflight`, `accounts`, `proxmox` and `vms`. Its `sso`,
`ntfy` and `heartbeat` steps write to `.env` what it lacks, and its `filters`
step leaves the blocklists as they are. Each step changes only what differs:

| Step | In a reload |
|---|---|
| `sso` | makes a VM's seed and derives an OpenID client's secret where `.env` holds none, keeping every value already set, so a client added to `access.yaml` gets its secret here. A new seed is named, to be copied once into that VM's `.env` as `SSO_SEED` |
| `validate` | `validate.sh --install`, as at install. Nothing is applied from an `.env` that fails |
| `host` | this host's resolvers, sysctls and Podman's settings, with any network or volume that is missing |
| `stack` | runs the firewall step first when the loaded ruleset does not name every bridge the host step made, so no container is moved onto a network it drops. Then restarts each unit whose settings changed, and each that reads a rendered file that changed, or a changed file it mounts from `config/static` as it is: CrowdSec's `acquis.yaml` and `start.sh`, Unbound's `unbound.conf`, Dozzle's `dozzle.yml` and the three socket proxies' configurations. A restart is a new container from the unit, and Traefik watches only its routes. It starts the DDNS updater when `COMPOSE_PROFILES` names `ddns`, and stops and removes its unit when it no longer does |
| `authentik` | compares Authentik with its blueprints and applies only those it differs from: a changed `DOMAIN` moves every forward-auth host and the outpost's sign-in address, a changed `*_OIDC_CLIENT_SECRET` reaches its client, and an edit made in the UI since is undone. While they agree nothing is written |
| `monitors` | adds, changes and removes Uptime Kuma's monitors to match the files and `.env`: an address, a VM's profiles (`MEDIA_PROFILES`, `APPS_PROFILES`, `PERSONAL_PROFILES`) or `ALERT_URL` changed there, or a monitor edited in Kuma's UI. A monitor paused there stays paused |
| `vpn` | wg-easy's endpoint, port and DNS for peers, its listen port, device and keepalive, its hooks emptied and its routing table `off`. The tunnel's subnet moves only with `make reload RENUMBER=1` |
| `firewall` | skipped while the ruleset and network units it would install are installed and loaded. Otherwise it prints what changes, applies it and asks for `keep` within 120 seconds. When `trusted_admin` changes, it asks for a fresh SSH login first, inside the same 120 seconds. Then it restarts the DDNS updater if it runs, so its next cycle meets the new rules at once |
| `bouncer` | a key the LAPI refuses is registered again. The bouncer restarts only if its configuration changed |
| `crowdsec` | the allowlist brought to `CROWDSEC_ALLOWLIST` and the whitelist, a value removed from either leaving it as well. A console option turned on since is turned off, a missing Central API registration made and the enrolment sent where `CROWDSEC_ENROL_KEY` is newly set. CrowdSec reloads only when an option or the registration changed, or the console has accepted it since. A value it will not take stops `make validate` first |
| `failover`, `schedule` | rewritten, then reloaded where their inputs changed |

Every reload ends by naming what `.env` also describes and no script here can
change: the router, the public DNS records, AdGuard's own settings, each VM's
copy of its seed and of any client secret set by hand, the values every VM's
`.env` shares with this one (`DOMAIN`, `PI_LAN_IP`, `ADMIN_SUBNET` and its
address, which also needs the router's reservation), Uptime Kuma's and ntfy's
passwords, `BACKUP_AGE_RECIPIENT` on each VM, the link that confirms
`EMAIL_FORWARD_TO`, and the configuration each device already imported.

**wg-easy.** It takes `WG_HOST`, `WG_PORT`, `WG_SUBNET` and `PI_LAN_IP` once, on
its first start, into a database of its own. The vpn step sets them there
through wg-easy's API. While the database already agrees with `.env` it changes
nothing and needs no login, which is what keeps a reload working once TOTP is
on. When a value differs, it reads TOTP from the database as well: with TOTP on
it does not try a login wg-easy would refuse, but stops and names each value and
where in the UI to set it. A configuration is generated when it is downloaded,
so every download carries the new values at once, and every device that imported
one earlier keeps the old ones until it imports again. When the step writes
through the API, it lists those peers and the public record or router forward
that must move. With TOTP on it lists neither, and each of the following is done
by hand:

- `WG_HOST`: they keep dialling the old name, and connect for as long as it
  resolves publicly to the WAN address. Keep the old record until every peer
  has imported the new configuration, then delete it.
- `WG_PORT`: wg0 stops listening on the old port at once, so every peer is cut
  off until it imports again, and the router's forward must move with it
  ([05-router.md](05-router.md) §3).
- `PI_LAN_IP`: they resolve through the old address until they import again.
- `RENUMBER=1`: every peer gets a new address in `WG_SUBNET`, and none can use
  the tunnel until it imports again. Without it, a changed `WG_SUBNET` stops
  the step: the firewall, `lan-only` and CrowdSec would follow `.env` while
  wg-easy kept the old range, and refuse every peer.

**`WG_HOST` is in the public zone.** It names the WireGuard endpoint and nothing
else, and it is the one public record. `${DOMAIN}` is private, so
`make validate` refuses a `WG_HOST` inside it in any spelling the DDNS updater
would publish there. The updater drops a final dot or an empty final `xn--`
label, and it silently folds capitals, full-width letters and dots. So each
label of `WG_HOST` must be ASCII letters, digits and inner hyphens, with an IDN
in its `xn--` form. wg-easy's admin UI stays at `https://vpn.${DOMAIN}`, under
the wildcard certificate. The endpoint needs no certificate at all, so the
Cloudflare token and DNS-01 are unaffected. Two things follow:

- **its public record is its own.** Give it an A record at the WAN address,
  DNS-only if it is on Cloudflare, or, where that address is not static, let
  the optional DDNS updater keep it (Post-install, step 6). `make smoke`
  checks that it resolves publicly to this connection's WAN address, and with
  the updater on, to the address the updater last set.
- **AdGuard's `*.${DOMAIN}` rewrite no longer covers it.** At home it resolves
  to the WAN address, where `vpn.${DOMAIN}` resolved to `${PI_LAN_IP}`, so a
  peer at home reaches wg0 only if the router sends traffic for its own WAN
  address back inside (NAT loopback), which has not been verified on this
  unit. To keep the old behaviour, add the rewrite `${WG_HOST}` →
  `${PI_LAN_IP}` beside the wildcard. The standby sync copies it. It carries
  the old name's cost with it: a device that leaves the house keeps dialling
  `${PI_LAN_IP}` until its WireGuard client resolves the name again.

**Values a reload does not change**, because state that outlives `.env` is
bound to them:

- `WG_ADMIN_PASSWORD`: wg-easy hashes it once, and `make wg-easy-totp`,
  Post-install step 3, replaces it. Change the password in the UI after that,
  never here: with TOTP on nothing logs in with this line, and a new value
  would put the live password in the container's environment at the next
  reload. Or set the account back to this line's with
  `sudo ../tools/stack.sh . exec wg-easy cli db:admin:reset`, which asks for the
  password and also turns TOTP off, so run `make wg-easy-totp` again:
  `sudo make smoke` and the daily run fail until it is done.
- `PG_PASS`: Postgres takes it at initdb only, so a new value locks Authentik
  out of its own database ([Reinstalling](#reinstalling)).
- `AUTHENTIK_SECRET_KEY` is applied, and ends every session and every token
  signed with the old one, so the household signs in again. Change it when it
  may have been read (docs/secrets.md, procedure A).
- `AUTHENTIK_BOOTSTRAP_PASSWORD`: while an account named `akadmin` exists,
  Authentik never reads it again. `make authentik-password`, Post-install
  step 4, gives `akadmin` a new password, shown once, and this line a random
  value that opens nothing. If no account has that name, Authentik's own
  events blueprint makes `akadmin` again with this line's password on an
  upgrade that changes that blueprint, whatever this repository does, so
  deactivate `akadmin` rather than delete or rename it (step 4 of
  [Post-install](#post-install)). It cannot be emptied: the stacks require it.
- the two CrowdSec keys are applied, with a gap: from the stack step, which
  recreates Traefik with the new key, until the bouncer step registers it,
  Traefik's plugin cannot pull decisions. Nothing is published, so no caller
  sees it.

**`PI_LAN_IP`** is the address your SSH session is most likely using. The switch
removes the old one, so `dmz-setup.sh` refuses the reload outside tmux or
screen. Run it inside `tmux` or from a console, then connect to the new address,
run `tmux attach` and type `keep` there. The router needs the same change before
anything else works, in the WireGuard forward, the static route to the DMZ and
the advertised DNS. Each device picks up the advertised DNS only when its lease
renews, so lower the lease time a lease period beforehand
([05-router.md](05-router.md) §2). With failover on, DHCP advertises
`${DNS_VIP}`, which does not move.

**`LAN_IF`, `DMZ_IF` and `DMZ_VLAN_ID`** describe cabling rather than settings.
systemd-networkd creates a new VLAN interface on reload but never removes or
changes an existing one, so reboot after such a reload.

## Verification, after it is running

```bash
make smoke
```

`validate.sh` proves the configuration is coherent. `smoke.sh` proves the
deployment is alive. It asserts what only a running system can show: that no
container is crash-looping (the failure mode that presents as "running"), that
AdGuard answers and the `*.${DOMAIN}` rewrite is in place, that `acme.json`
holds one wildcard rather than a certificate per hostname, that Squid denies
private destinations, a LAN host's and a container's address alike, that the
host bouncer owns its nftables table, that it
and Traefik's CrowdSec plugin have both pulled decisions in the last two
minutes, which proves each is loaded and holds a key the LAPI accepts, that a
two-minute ban on a documentation address reaches the bouncer's set and drops a
datagram forged from it (docs/03-security.md), that Authentik's MFA stage still
forces enrolment and its outpost sends every forward-auth host to sign in when
no one has, that wg-easy's database agrees with `.env` and holds no enabled
admin account that opens with its password alone, that Uptime Kuma holds
exactly
its declared monitors, that the router offers the Pi no UPnP, NAT-PMP, SNMP,
SSH, Telnet or web UI (docs/05-router.md §11), that `${WG_HOST}` resolves
publicly to this connection's WAN address and not to a Cloudflare proxy (with
the DDNS updater on, to the address it last set, its newest cycle finished)
and that `${DOMAIN}` resolves publicly to nothing at all. What Kuma's monitors
report at that moment, down or paused, is printed as a note: telling you is
Kuma's job, through `ALERT_URL`.

With failover on, it also checks the failover as a client would meet it.
`${DNS_VIP}` must answer the rewrite and Unbound's TTL-0 probe, and so must the
standby at `${STANDBY_LAN_IP}`. keepalived must be active and in no FAULT,
with no line in its journal saying it dropped part of its configuration, and
`${DNS_VIP}` must sit where this Pi's own probes say it should. The last
standby sync must have succeeded within the hour. With failover off all of
that is one note, unless keepalived is still running this repository's
configuration, which fails. With `ADGUARD_USER` and `ADGUARD_PASSWORD` in
`.env`, it also reads AdGuard's settings back: the upstream, the rate-limit
prefix, `cache_ttl_min`, and, with failover on, the probe names kept out of
the query log.

`gateway-health.timer` runs `../tools/host-health.sh` every five minutes:
each filesystem's space and inodes past `HEALTH_DISK_PCT`, the memory
available under `HEALTH_MEM_PCT` of the total, the SoC at `HEALTH_TEMP_C`,
the firmware's throttling, and any container's tasks past `HEALTH_PIDS_PCT`
of its PID limit, 85, 10, 80 and 75 unless `.env` says otherwise.
`alert.sh` holds its first failure and reports the second, naming what it
crossed, then reminds hourly. Each success tells Uptime Kuma's push monitor,
which pages when twenty minutes pass silent. On 8 GB, with 2 GB kept for
Authentik, the minimum it states, memory is the one to watch.

`gateway-recursion.timer` runs `scripts/recursion.sh` every five minutes. It
asks Unbound for a random name under `${DOMAIN}`, which no cache holds, and
each answer tells Uptime Kuma's push monitor, which pages when twenty minutes
pass silent. Unbound's cache answers names already asked for an hour after
recursion stops, so this is the check that sees it stop. A WAN outage fails
it by design, so it alerts through Uptime Kuma alone, held through the weekly
reboots (docs/decisions.md, Recursion is proved by a name no cache holds).

The daily `gateway-smoke.timer` runs it with `--strict`, where a check that
could not run is a failure. Unset `ADGUARD_*` or `STANDBY_ADGUARD_*` is a
choice rather than a check that could not run, so it is reported as a note and
does not fail the run. A missing iputils `arping`, which the split-brain check
and the check of the VMs' addresses need and the packages step installs, does.

Two things it deliberately does not assert, because from the Pi they cannot
fail. Whether the chain split holds, `lan-only` admitting the LAN and
`admin-only` refusing it, cannot be seen from the gateway: a connection from the
Pi reaches Traefik from `PI_LAN_IP`, one LAN address among the rest, so it shows
what one address gets, not whether `admin-only` is narrow or reverted to the
whole LAN, which takes a client inside the admin range and one outside it. And
whether any given device is actually *using* AdGuard cannot be seen from the Pi
at all, because the Pi is not the LAN's router and LAN traffic never crosses it.
Both are questions a client has to answer for itself:

```bash
make client-env                     # on the Pi: prints twelve addressing values, nothing secret
eval "$(ssh pi 'cd /opt/selfhost/gateway && make -s client-env')"   # on a laptop, wired or wireless
./scripts/client-check.sh           # from the same checkout on that laptop
```

It reports whether that device holds a `${LAN_SUBNET}` address with the router
as its gateway (a Wi-Fi box still NATting fails this), and whether the Pi is one
layer-2 hop away (behind a box still routing there is no neighbour entry for it
at all, since the client never ARPs for an off-link address). It reports which
DHCP server issued the lease (a second one is the intermittent-DNS failure), and
whether the *only* advertised resolver is `${DNS_VIP}`, or `${PI_LAN_IP}` with
failover off (the Pi's or the standby's own address in its place is a failure
too). It reports whether the split-horizon rewrite reaches the device through
its own resolver and also when AdGuard is asked directly (the pair says whether
the device or the rewrite is at fault), whether the standby would give the same
answer if it took over (with failover on), and whether known-listed names are
blocked from there. Last, it checks both halves of the chain split, expecting
the forward-auth redirect rather than a 403 when the client is inside
`${ADMIN_SUBNET}`. Run it once wired and once wireless: the wireless run is the
test of the access point's bridging. With `TRUSTED_ADMIN_NARROW=1` a laptop
outside `${ADMIN_SUBNET}` cannot `ssh pi`. Paste what `make client-env` prints
on the Pi into its shell instead. A WireGuard peer reaches no sshd at all, so a
run from one takes the pasted values too, and expects the peer's answers: 403
from the recovery tools, and the forward-auth redirect only inside
`WG_ADMIN_SUBNET`.

A first run legitimately fails on `acme.json`, on wg-easy's password, which
only the operator changes, and, run as root or where sudo does not ask, on
wg-easy's TOTP, which needs a code from the operator's authenticator and so
no script here turns on. All three depend on the post-install steps below: run
it again once those are done. `make setup` runs it last and treats the result
as advisory for the same reason.

It cannot see two things, and says so: whether any given device honours the
advertised resolver, and anything resolving over DNS-over-HTTPS. Those are
outside what a gateway that is not the default route can observe: see
[02-networking.md](02-networking.md).

## Being told when something fails

The Pi runs its own ntfy, at `https://ntfy.<domain>`, reached from home and
over the VPN alone (`chain-internal`), and every alert goes there. The
install's ntfy step, which `make reload` repeats, makes its two passwords and
points an empty `ALERT_URL` and `HOUSEHOLD_ALERT_URL` at it:

```bash
make ntfy              # "made NTFY_PASSWORD", "pointed ALERT_URL at the Pi's ntfy, topic alerts"
sudo ./scripts/schedule.sh
```

It keeps two accounts and two topics, and nobody signs up. `estate` publishes,
by `NTFY_PASSWORD`, which each URL carries in its user part:
`https://estate:<NTFY_PASSWORD>@ntfy.<domain>/alerts`. `reader` reads, by
`NTFY_READER_PASSWORD`, which each phone signs in with. Neither may do the
other's part. `alerts` is the operator's, every failure below. `household` is
both partners', for the personal VM's notices, such as rent's
(personal/docs/06-household.md, section 13). A URL that is already another
service's, such as an `https://ntfy.sh/<topic>` from before, is left as it
is, and `make validate` notes that what it is sent leaves the house: empty it
and run `make ntfy` to move it here.

Each VM and the Proxmox host send to the same URL, so carry it to them once
it changes:

```bash
ssh <pi> 'cd /opt/selfhost/gateway && make vm-env VM=media' |
  ssh <vm> 'cd /opt/selfhost/media && make env-import'      # then make reload there, for each VM
```

and run `make proxmox-host` again, which carries it to the Proxmox host
([08-proxmox.md](08-proxmox.md) §9). Then, on each phone, install the ntfy app,
add the server `https://ntfy.<domain>` with the user `reader` and
`NTFY_READER_PASSWORD`, and subscribe to `alerts`, `household` or both. Away
from home a phone reaches the Pi over the VPN alone, which connects by itself
once the phone is set up as [02-networking.md](02-networking.md) says, under
"Connecting by itself away from home". An iPhone is woken through
`NTFY_UPSTREAM`, ntfy.sh by default, which is told a message's ID and a hash of
its topic's URL, never its title or text. The app then fetches the message from
the Pi itself. Android's app holds its own connection to the Pi instead.

That installs `gateway-alert@.service` and puts `OnFailure=` on the nightly
backup, the weekly restore drill and the daily smoke test. It does the same for
the off-box push, the standby sync and the heartbeat below, once each is
configured. The smoke test, the push, the sync and the heartbeat report their
second consecutive failure, not their first. The sync and the heartbeat run
every 15 and every 5 minutes, and then remind at most hourly while they keep
failing. The alert carries the unit name, its result and how old the newest
backup is: deliberately not the failing unit's log output, which holds tokens
and addresses that a notification service is a weaker place to keep than the
gateway.

Leave `ALERT_URL` empty and none of it is installed. Clearing it and re-running
`schedule.sh` removes it again. `make validate` reports the unset case rather
than passing silently over it.

Uptime Kuma, at `https://status.<domain>`, sends to the same `ALERT_URL`, with
`make reload` to give it a changed one. It watches every route at its backend,
AdGuard's rewrite and recursion, Squid and the wildcard certificate's expiry. It
also watches each scheduled job: the backup, the drill, the smoke test, the push
and the sync report success to it as they finish, so one that stops running goes
down after its period and a margin. A failure alerts at once. Silence alerts
too. Kuma's own messages read `[Sonarr] [🔴 Down] …`.

Prove the path works, because an alerting path nobody has tested is a belief:

```bash
sudo systemctl start gateway-alert@gateway-backup.service   # should notify
```

**What it cannot tell you** is that the Pi is off, or that its internet is down:
a failure notification needs the failing host well enough to send it, and both
Uptime Kuma and ntfy run on the Pi. The standby covers the first of those. It
alerts from its own `ALERT_URL`, a topic on a service outside the house, which
`make validate` there holds it to, when it has held `DNS_VIP` for five to ten
minutes ([07-standby.md](07-standby.md)). The reverse holds while the standby
sync is configured: a dead standby fails it, and this Pi reports that about 30
minutes in. A WAN outage is silence to both, and so is a power cut that takes
both boxes, or an ntfy that has stopped. Silence looks like success. The
heartbeat below turns that silence into an alert, raised outside the house, and
it fails while ntfy does not answer.

A phone reads ntfy through AdGuard, Traefik and the certificate. While
`ALERT_URL` is the Pi's own ntfy, the Pi's alerts and Kuma's go to it past all
three, so one about them is kept there and a phone shows it once they are
mended. What a VM or the Proxmox host sends meanwhile is lost. The heartbeat
tells you of AdGuard and Traefik from outside.

### Being told when the Pi goes quiet

The Pi pings a check on [healthchecks.io](https://healthchecks.io) every five
minutes, and the check alerts when the pings stop: a Pi that is off, a power
cut, a WAN outage or a Pi wedged as a whole. It is hosted on purpose, outside
the house's power and WAN (docs/decisions.md, An off-box heartbeat on
healthchecks.io).

1. Make a project on healthchecks.io. The free plan is enough. Point its
   integrations at something that does not run in this house: email, or one
   of its phone integrations, never an ntfy instance behind this Pi. The
   check gets every integration in its project, and an integration added
   later covers every check already there.
2. Under the project's **Settings**, **API Keys**, create a read-write key,
   never the read-only one, and put it in `.env`. The next `make reload`, or
   the install's heartbeat step, makes the check `gateway heartbeat` and
   stores its ping URL:

   ```bash
   # .env
   HEALTHCHECKS_API_KEY=<the key>
   ```

   ```bash
   make reload    # heartbeat: "Made the check ...", and schedule installs gateway-heartbeat.timer
   ```

   The step gives the check the **Simple** schedule, a **period of 5
   minutes**, a **grace time of 10 minutes**, any HTTP method and no
   filtering rules. It writes `HEARTBEAT_URL` and empties
   `HEALTHCHECKS_API_KEY` in one write. Revoke the key in the project then:
   nothing here uses it again (docs/decisions.md, The heartbeat's check is
   made from a key used once). A check of that name already in the project
   is the one the step takes, so a Pi rebuilt without its `.env` finds its
   old check again from a new key.
3. Or make the check by hand, with those settings, and put its ping URL in
   `.env` instead of the key, then install the timer:

   ```bash
   # .env
   HEARTBEAT_URL=https://hc-ping.com/<uuid>
   ```

   ```bash
   make validate                     # refuses anything but an https ping URL outside the house
   sudo ./scripts/schedule.sh        # installs gateway-heartbeat.timer
   ```

   An instance of healthchecks hosted somewhere other than this house takes
   the same URL. `make validate` refuses one under `DOMAIN` or on the Pi's
   own networks, but cannot see where another name resolves: an instance on
   the Proxmox host, under a name of its own, goes down with the house all
   the same.
4. Ping it once, by either route:

   ```bash
   sudo systemctl start gateway-heartbeat.service
   journalctl -u gateway-heartbeat.service -n 3    # "OK: AdGuard, Unbound, Traefik, ..."
   ```

   The check turns green at the first ping. The standby has one of its own,
   to a separate check ([07-standby.md](07-standby.md) §8).

The period and grace follow from the Pi's run. It pings on every fifth minute,
holds one failed run before it reports, and a run takes up to two minutes, so
a shorter grace pages for a ping that is merely late. A check that reads the
body for keywords ignores the empty success ping, or counts it as a failure,
so its filtering rules stay off.

A ping means healthy, not merely powered. `scripts/heartbeat.sh` sends it only
while AdGuard answers the `*.${DOMAIN}` rewrite on `${PI_LAN_IP}:53`, Unbound
answers behind it, NTP has set the clock since the boot, Traefik answers HTTPS
on `${PI_LAN_IP}:443`, both CrowdSec bouncers pulled decisions in the last two
minutes and Uptime Kuma recorded a check in the last five. Otherwise it sends
the reasons, one line each, to the check's `/fail`, which alerts at once and
shows them in the check's events. It holds the first failed run, which it
records at `/log` without changing the check's state, so a `make restart` pages
nobody. Nothing else is sent: no addresses, names or log lines, though
healthchecks keeps the house's WAN address and curl's version with every ping.
The ping leaves from the host through the router, as `ALERT_URL`'s alerts do. It
resolves through the host's own resolver list, whose last line is public, so a
Pi whose AdGuard has died can still say so.

It needs `dig`, from `bind9-dnsutils`, which the packages step installs and
`schedule.sh` asks for. It asks
AdGuard the names keepalived's probe asks, `vrrp-probe.<domain>` and
`alive.gw-health`, and `make failover` keeps those out of AdGuard's query log
and statistics only with failover on: with it off, both appear there every
five minutes, 576 entries a day. The unit fails only when the check could
not be told, and `ALERT_URL` reports the second such run, then hourly: a
deleted or mistyped check pages nobody by itself. Clearing `HEARTBEAT_URL` and
re-running `schedule.sh` removes the timer. `make validate` notes it unset.

Prove the path once, from the far end:

```bash
sudo systemctl stop gateway-heartbeat.timer    # the check pages about 15 minutes after the last ping
sudo systemctl start gateway-heartbeat.timer   # and recovers at the next
```

## Generating secrets

```bash
openssl rand -base64 60          # AUTHENTIK_SECRET_KEY
openssl rand -base64 36          # PG_PASS
openssl rand -hex 32             # CROWDSEC_BOUNCER_KEY
openssl rand -hex 32             # CROWDSEC_FIREWALL_BOUNCER_KEY  (must differ)
openssl rand -base64 24          # WG_ADMIN_PASSWORD
openssl rand -base64 24          # AUTHENTIK_BOOTSTRAP_PASSWORD
openssl rand -hex 32             # PERSONAL_SSO_SEED
openssl rand -hex 32             # MEDIA_SSO_SEED
openssl rand -base64 24          # UPTIME_KUMA_PASSWORD
```

`AUTHENTIK_BOOTSTRAP_PASSWORD` is `akadmin`'s first password. Authentik's own
bootstrap blueprint takes it on a database it has not set up, and again only if
no account named `akadmin` exists when an upgrade runs that blueprint. It is
required even so: started on an empty database without it, Authentik would offer
`akadmin`'s password to whoever opened `https://auth.<domain>/` first. Once
`make authentik-password` has run (Post-install step 4), it opens nothing.

Each OpenID client that `access.yaml` declares has its secret here, as
`<APP>_OIDC_CLIENT_SECRET`, and a copy in its VM's `.env`, as
`<APP>_SSO_CLIENT_SECRET`. Neither is copied by hand. Both sides derive it from
the VM's seed (`../tools/sso-secret.py`), so the seed is the one value copied,
once, when the VM is installed. Each VM has a seed of its own, so the media VM
cannot derive the couple's secrets. The env step makes both seeds and derives
every secret, and the `sso` step of each `make reload` makes a seed or derives a
secret that `.env` lacks, so a client added later needs nothing copied. A secret
already set is kept on both sides, which is how an install from before the seeds
keeps the copies it made by hand. `make validate` compares each pair when that
checkout, with its `.env`, sits beside this one.

| Seed here | In the VM's `.env` | Its clients |
|---|---|---|
| `MEDIA_SSO_SEED` | media: `SSO_SEED` | `jellyfin`, `homarr`, `qui`, `aurral` and `audiobookshelf` |
| `PERSONAL_SSO_SEED` | personal: `SSO_SEED` | `actual`, `ghostfolio`, `wallos`, `linkding`, `nametag`, `opengym`, `inbox_zero` and `dawarich` |

To rotate one client's secret, set the same new value by hand in both files,
which both keep, then run `make reload` on both hosts. To rotate all of a VM's,
empty its seed and its clients' secrets here and run `make reload`, which makes
a new seed and derives them again. Then copy the seed to the VM, empty its
secrets there and run its `make reload`. Jellyfin's takes `make sso` on the
media VM in place of its reload.

`make nametag` adds `circle` to `PERSONAL_PROFILES` and reloads, and
`make nametag OFF=1` takes the profile out again, keeping the client.
`make places` does the same for Dawarich's `places`. On a gateway installed
before Dawarich was here it also derives the client's secret, as any
`make reload` does. `make nutrition` does it for openNutrition's `nutrition`,
which has no client: its route and forward-auth application are there from the
install, and the profile decides only whether Uptime Kuma watches it. All three
run `scripts/personal-profile.sh`.

Every client's secret and each seed is held to `[A-Za-z0-9._~-]{32,}`, since a
secret crosses the stacks, the blueprint and a form-encoded token request, and a
seed reaches its VM by hand. `openssl rand -hex 32` always satisfies it. The
secrets sit in the worker's environment, with the bootstrap password, and the
seeds in no container's. The server is given none of them.

`WG_ADMIN_PASSWORD` is wg-easy's login as `admin`, in plain text. wg-easy takes
it once, on its first start, hashes it into its own database and never reads it
again, so changing it in `.env` later changes nothing. Reset it with
`sudo podman exec -it gw-wg-easy cli db:admin:reset`. It sits in the container's
environment, which container inspect exposes to Dozzle and Vector through their
socket proxies. Changing the account's password, as `make wg-easy-totp` does in
Post-install step 3, leaves that copy inert, as long as `.env` keeps the old
value. A new one there reaches the container's environment at the next reload.
Under `/containers`, the proxies serve them the list, inspect, logs and stats
alone. They refuse `archive`, `export` and `attach/ws`, which would hand out
wg-easy's database, keys and all (docs/decisions.md, docker-socket-proxy's pin,
IPv4 alone, confined by a template).

The two CrowdSec keys are deliberately separate: the Traefik plugin and the
host firewall bouncer register as different bouncers, so either can be revoked
without disarming the other.

## Stopping everything

`make down` stops the containers and nothing else: the timers go on, each
failing in turn, the host bouncer and keepalived keep running, and Uptime
Kuma, stopped with the rest, cannot say so. `make stop` stops all of it, and
it stays stopped through a reboot until `make start`:

```bash
make stop     # DNS_VIP to the standby, then every timer, container, the bouncer and keepalived
make start    # make reload, which starts each again in install order, then make reclaim
```

In order, `scripts/gateway-ctl.sh stop`:

1. hands `DNS_VIP` to the standby as `make handover` does. It stops there,
   having changed nothing, when the standby does not take it. With `FORCE=1` it
   goes on, and the LAN's DNS then goes with whatever holds the address. With
   failover off, nothing answers the LAN's DNS until `make start`.
2. disables and stops every `gateway-*` timer, then the services they start.
3. disables and stops `gateway.target`, which stops every unit and removes its
   container, then removes any a timer or a script ran under a `gw-` name of
   its own, and the anonymous volumes their images declare. Named volumes
   stay.
4. removes a `wg0` that wg-easy left behind, which would otherwise go on
   admitting every peer it knew.
5. disables and stops `crowdsec-firewall-bouncer`, and keepalived when
   failover is on.
6. checks that none of it still runs, and names what does.

`make start` brings each back through the step that installed it: the stack
step starts the containers, the bouncer and failover steps enable and start
their services, keepalived resetting the handover flag as it starts, and the
schedule step enables every timer. A plain `make reload` does the same.

Run it from the LAN or a console. A session through WireGuard ends when
wg-easy stops, and the stop with it, part way, so one from `WG_SUBNET` is
refused. `FORCE=1` is for one inside `tmux`. It refuses as well while a
backup, a restore or a drill runs.

While it is stopped, the VMs' routes and sign-ins are down with Traefik and
Authentik, and nothing on the Pi reports it. `HEARTBEAT_URL`'s service does,
off the device, once its grace period passes: pause the check there for
planned work.

## Reinstalling

`make reinstall` installs the gateway again from nothing. It stops and
removes nothing before the confirmation, and nothing without a backup that
restores:

1. `make validate`, since the install that follows reads the same checkout.
2. a backup, with Postgres started alone for its dump when the gateway is
   stopped, then a drill of that backup.
3. what it removes, loses and keeps, with `reinstall` typed to go on (`YES=1`
   does not ask).
4. `make stop`, then the removal `make purge` makes.
5. `./scripts/setup.sh`, the whole install. The env step finds `.env` and
   keeps it. The firewall step asks for `keep`, as on the first install.

[Post-install](#post-install) follows, as on the first install. What a backup
holds and the blueprints do not is lost. WireGuard's peers go, each device then
needing a new configuration, since wg-easy starts with new keys. Authentik's
accounts go, and with them the identity each app that signs in through it knew a
person by, since a new Authentik gives every account a new OpenID subject
(`make invite` brings people back). AdGuard's own settings go, and the
`adguard` step makes them again, the wizard included, with the account `.env`
names. Its query log and statistics do not come back. CrowdSec's decisions go
too. Uptime Kuma's history and the
log archive are in no backup, and start again either way.

**`RESTORE=1` keeps them.** After the removal it runs `host-prep.sh`, then
`restore.sh` with the backup it took, then `make reload`, which installs the
rest over the restored state, the host steps `restore.sh` leaves to you
among them. The firewall step then runs only if what it would install
differs from what is loaded.

```bash
make reinstall                # from nothing
make reinstall RESTORE=1      # everything again, its data from the backup taken first
make reinstall FROM=/srv/backup/gateway/20261024-030000   # that backup, drilled, not a new one
make reinstall NO_BACKUP=1    # no backup at all, for a gateway that cannot be backed up
make reinstall ACME=1         # the certificate store as well
```

What stays, either way:

| Kept | Why |
|---|---|
| `.env` | its seeds, the client secrets derived from them and Dozzle's pair are in the VMs' `.env` files too. A new one is [below](#a-new-env-over-an-old-install) |
| `BACKUP_DEST` | the backups, the one taken now among them, which is pruned like any other once fifteen are newer |
| `gw_traefik_acme` | Let's Encrypt issues a certificate for the same names five times a week. `ACME=1` removes it as well |
| the firewall, the VLAN and the network units | they keep SSH reachable, and the firewall step writes them again |
| `/var/lib/gateway-standby-sync` | its record of what the standby holds, which a reinstall does not change, so the sync still refuses to push over changes made on the standby |
| `/var/lib/gateway-inventory` and `/var/lib/gateway-geo` | the LAN's baseline, and the geoblock's last list |
| the images and the packages | the host bouncer and keepalived disabled until their steps run |

The rest goes: every `gw-` container, `gw_` volume and `gw_` network, the
`gateway-*` units and the logrotate file `schedule.sh` installed, the
failure counters, the heartbeat's and the smoke test's state, the dumps a
Postgres upgrade kept, the rendered configuration and the secret files under
`/etc/selfhost-gateway`. `.env` and the backups still hold every secret, so wipe
the card of a Pi leaving service. AppArmor's profile for
crun comes back on, if the host step turned it off.

With failover on, the standby answers the LAN from the stop until this Pi's
AdGuard answers again with its rewrite. The standby sync pushes nothing
before then, since it holds a push while this Pi's AdGuard fails its own
probe, and afterwards it mirrors this AdGuard's settings to the standby,
which the reinstall's `adguard` step has made again by then.
With failover off, the LAN has no DNS from the stop until AdGuard answers.

**A reinstall stopped part way** prints how to run it again, and records it
in `/var/lib/gateway-reinstall/unfinished` with the backup it took. Run
again without that, `make reinstall` refuses, since a new backup would hold
what the first run left rather than what it removed. `FROM=` that backup
goes on, and so does `NO_BACKUP=1` for a run that took none. One whose restore
stopped part way prints that restore's own command. Once the removal is done,
`setup.sh` is the way on, which it prints, and a whole run of it removes the
record. Finished by hand instead, remove the record.

`make purge` is the removal alone, leaving the gateway uninstalled: for a Pi
leaving service, or before a new `.env`. It takes no backup, and keeps what
the table keeps, `ACME=1` aside.

### A new `.env` over an old install

A new `.env` gets new secrets, and five volumes keep state bound to the old
ones:

| Volume | Holds | Bound to |
|---|---|---|
| `gw_wg_easy` | wg-easy's `admin` account | `WG_ADMIN_PASSWORD`, until Post-install step 3 changes it |
| `gw_authentik_db` | the Postgres role Authentik logs in as | `PG_PASS` |
| `gw_crowdsec_data` | the `traefik` and `firewall` bouncers | the two bouncer keys |
| `gw_uptime_kuma` | Uptime Kuma's `admin` account | `UPTIME_KUMA_PASSWORD` |
| `gw_adguard_conf` | AdGuard's `admin` account, with its clients and the rules and lists added by hand | `ADGUARD_PASSWORD` |

A new `.env` also has new seeds, and so new client secrets, while each VM keeps
the ones it derived from the old seed. Either put each VM's `SSO_SEED` back as
its seed here, empty the client secrets and run `make reload`, which derives the
old values again, or copy the new seeds to the VMs and empty their secrets
before their `make reload`. A secret set by hand before the seeds is copied back
from the VM's `.env`.

Deleting the checkout leaves them in place, and so does `make down`, which
never removes a volume. `setup.sh`'s env step therefore refuses to generate
secrets while any of the four exists, or while Podman cannot be asked. Either
keep the old state, by putting back the `.env` that made it and resuming with
`./scripts/setup.sh --from preflight`, or start clean:

```bash
sudo systemctl stop gateway.target
sudo podman rm -f --filter name=^gw-
sudo podman volume rm gw_wg_easy gw_authentik_db gw_crowdsec_data gw_uptime_kuma
./scripts/setup.sh
```

Never run `podman volume prune` or `podman system prune --volumes` here. Each
removes every volume no container uses, a named one included. A unit removes its
container when it stops, so with the stack down they would take every volume,
the certificate and Authentik's database among them.

`make purge` instead removes those four and everything else the install made, as
above. The other volumes can stay. Keep `gw_traefik_acme` in particular: Let's
Encrypt issues a certificate for the same names only five times a week, and
every install that loses it asks for another. What the scripts installed on the
host itself, from the firewall to the timers, is rewritten by its own step.

If one is missed, it shows up later:

- `gw_wg_easy`: the vpn step says wg-easy refused the login, and that the
  container never created the account. Once TOTP was on in it, the step reads
  that and does not log in: it passes, or names what to set in the UI, and
  the account keeps the password and TOTP it had.
- `gw_crowdsec_data`: the bouncer step finds the LAPI refusing a key and
  registers that key again, so this one repairs itself.
- `gw_uptime_kuma`: the monitors step says Uptime Kuma refused the login. Its
  monitors are declared and its history expendable, so remove the volume:

  ```bash
  sudo systemctl stop gw-uptime-kuma
  sudo podman volume rm gw_uptime_kuma
  sudo ./scripts/host-prep.sh && make up
  ```
- `gw_authentik_db`: `gw-authentik-server` and `gw-authentik-worker` restart
  with `password authentication failed for user "authentik"`. Put back the old
  `PG_PASS`, or, with nothing in Authentik yet, start it afresh:

  ```bash
  sudo systemctl stop gw-authentik-server gw-authentik-worker gw-authentik-postgres
  sudo podman volume rm gw_authentik_db && sudo ./scripts/host-prep.sh && make up
  ```

## Backup and restore

```bash
sudo ./scripts/backup.sh              # or: make backup
sudo ./scripts/restore.sh --drill     # or: make drill
```

All three backup targets need root, and `make backup`, `make drill` and
`make restore` all use `sudo` for that reason: the backup tree is created
root-owned at mode 0700, so an unprivileged drill cannot read the very backups
the nightly timer writes. `restore.sh` says so explicitly rather than reporting
that no backup exists.

Both run on their own once `scripts/setup.sh` has installed the schedule:
`gateway-backup.timer` nightly at 03:00 and `gateway-restore-drill.timer` on
Sundays at 04:00. Both read `BACKUP_DEST` from `.env`, so the backup and the
drill cannot end up pointing at different directories. Every time here is
`TZ`'s, named in each timer whatever zone the Pi itself keeps, and
`systemctl list-timers` shows them in the Pi's own ([the estate's
decisions](../../docs/decisions.md), Every timer keeps `TZ`'s time).

The backup archives the ACME store, AdGuard config, CrowdSec state, WireGuard
peers and Authentik media. It dumps Postgres with `--clean --if-exists` and
writes `SHA256SUMS` and a `MANIFEST`. It keeps fifteen generations.

```mermaid
flowchart TB
  subgraph STATE["state that cannot be rebuilt from this repository"]
    direction TB
    VOL["six volumes: traefik acme, adguard conf and work,<br/>authentik media and templates, crowdsec config"]
    CSV["gw_crowdsec_data"]
    WGV["gw_wg_easy"]
    PGV["gw_authentik_db"]
    ENVF[".env"]
  end

  VOL -->|"tar czf"| OUT
  CSV -->|"tar czf, --exclude crowdsec.db*"| OUT
  CSV -->|"SQLite online backup API: pages=-1,<br/>one read lock, then integrity_check"| OUT
  WGV -->|"tar czf, --exclude wg-easy.db*"| OUT
  WGV -->|"the same SQLite online backup"| OUT
  PGV -.->|"never tarred: a copy of a live data<br/>directory restores, and is torn"| NEVER(["absent from the archive by design"])
  PGV -->|"pg_dump --clean --if-exists"| OUT
  ENVF --> Q{"BACKUP_AGE_RECIPIENT set<br/>AND age installed?"}
  Q -->|"yes"| ENC["env.age, to a key that is not on the Pi"]
  Q -->|"no"| NAMES["env.variables: the variable NAMES.<br/>.env itself stays out of the backup either way"]
  ENC --> OUT
  NAMES --> OUT

  OUT[".partial-STAMP/: MANIFEST,<br/>then SHA256SUMS over everything in it"]
  OUT -->|"mv: only now is it named like a<br/>generation, and so a backup"| GEN["BACKUP_DEST/STAMP"]
  GEN --> PRUNE["retention: the newest fifteen kept"]
  GEN -.->|"only when BACKUP_OFFBOX_REMOTE and a<br/>recipient are both set, off by default"| PUSH["backup-push.sh<br/>tar, age, rclone copyto"]
  GEN --> DRILL{{"restore.sh --drill, weekly:<br/>checksums, every archive, crowdsec.db and wg-easy.db<br/>integrity, wg-easy setup closed and the dump<br/>replayed into a throwaway Postgres"}}
```

There are three kinds of state, with three treatments. The reason each differs
is the part worth carrying away.

**No database is tarred.** Postgres is dumped, for the reason the script
says: a tar of a live data directory is torn, and the torn copy is worse than
no copy because it restores. CrowdSec's SQLite database has exactly the same
problem and it is easy to miss, because a single file looks copyable. The
pinned agent ships `db_config.use_wal: false`, so it runs in rollback-journal
mode and the writer edits the main file in place. A reader going through it
once picks up pages from two different transactions. Measured on a stand-in
database under a write load, five of six plain copies would not open at all,
while six of six SQLite online-backup snapshots were clean.

So `crowdsec.db*` is excluded from the `gw_crowdsec_data` archive and taken
separately through SQLite's own backup API, which holds one read lock for the
whole copy. It lands beside the archives as `crowdsec.db`, is checksummed with
them and is recorded in the `MANIFEST`:

```
crowdsec_db=crowdsec.db (SQLite online backup, integrity_check ok)
```

The drill asserts both halves: that the snapshot passes `integrity_check` and
`foreign_key_check` and still has `alerts`, `decisions`, `machines` and
`bouncers` in it, and that the volume archive is *not* carrying a hot copy. A
backup with no `crowdsec_db=` line fails the drill by name rather than being
verified less.

wg-easy's database gets the same treatment for the same reason: it holds the
server's private key and every peer's, and it too runs in rollback-journal mode
(observed despite a WAL pragma in its first migration). `wg-easy.db*` is
excluded from the `gw_wg_easy` archive and snapshotted beside it. The `MANIFEST`
records it as `wg_easy_db=` together with `wg_easy_tag=`, and the drill asserts
its integrity, its tables, a closed setup wizard and a real server key.

**`.env` is not archived in plaintext.** It holds the Cloudflare token, the
Postgres password and the Authentik secret key, and a backup directory is a
weaker place to keep those than the gateway. With `BACKUP_AGE_RECIPIENT` set,
it is included as `env.age`, encrypted by the `age` the `packages` step builds.
Otherwise only the list of variable names is recorded and the script says so.
[The backups' key pair](#the-backups-key-pair) sets it, and opens `env.age`.

The drill is the part that matters. It verifies the checksums, checks every
volume archive is readable, then replays the Authentik dump into a throwaway
Postgres on a `none` network and asserts the schema and `authentik_core_user`,
`authentik_core_application` and `authentik_flows_flow` came back populated.
It replays exactly as a real restore does (into a cluster the image has just
initialised, in one transaction, then the same assertions), so a pass is a
statement about the restore. It also reports `env.age`, which it cannot open,
as present and matching `SHA256SUMS`.
Nothing running is touched, so it runs unattended every Sunday via the timer
`schedule.sh` installs: an hour after the nightly backup the same script
schedules, which is what gives the drill something to verify. Check both with:

```bash
systemctl list-timers 'gateway-*'
journalctl -u gateway-restore-drill.service -n 40
```

A real restore stops the stack, replaces the volume contents, replays the
database and brings everything back up:

```bash
make restore FROM=/srv/backup/gateway/20260101-030000
```

The database is never replayed over the live one. A dump's `--clean` drops only
what it names, so a table added by a later Authentik would stay behind, and
rolling back an upgrade would stop half way with the gateway down. So the
restore first replays the dump into a throwaway Postgres while the gateway still
runs, as the drill does. It stops there if that fails. Then it copies
`gw_authentik_db` to `gw_authentik_db_prerestore`, empties it, lets the image
initialise a cluster, replays the dump in one transaction and checks it again.
The copy is the way back. A restore that stops part way says so. Run it again
and it keeps that copy and starts the database from empty. Until it finishes,
the nightly backup refuses to run. A service that does not come up at the end
does not leave it unfinished. The restore names it and exits 3, and `make up`
tries it again. Once Authentik works on the restored database, remove the copy.
The next restore refuses while it exists:

```bash
sudo podman volume rm gw_authentik_db_prerestore
```

Going back to the copy instead puts back the database alone: the other volumes
stay as the backup had them. A copy from an older Postgres major is carried to
the pinned one by the `make up` below, as any older cluster is.

```bash
make down
sudo podman run --rm -v gw_authentik_db_prerestore:/from:ro -v gw_authentik_db:/to docker.io/library/alpine:3.25.1 \
  sh -c 'rm -rf /to/..?* /to/.[!.]* /to/* && cp -a /from/. /to/'
sudo rm -f /var/lib/gateway-restore/unfinished
make up
```

Stopping the stack stops AdGuard, so the restore first hands `DNS_VIP` to the
standby, and takes it back once the stack is up again. If the standby does not
take the address, the restore refuses before anything is stopped. Accepting
the LAN's DNS outage instead has to be asked for:

```bash
sudo ./scripts/restore.sh --from /srv/backup/gateway/20260101-030000 --no-standby
```

With failover off, or on a Pi where keepalived is not running yet (a rebuild
before `failover-setup.sh`), there is nothing to hand over, so it says so and
goes ahead. [07-standby.md](07-standby.md) §9.2 covers a restore that fails part
way.

A real restore also puts `crowdsec.db` back into `gw_crowdsec_data` from the
snapshot, because the archive deliberately does not carry it. Without that step
the agent would come up on an empty database: every ban gone, and both bouncers,
the Traefik plugin and the host firewall bouncer, needing to be registered
again before anything is enforced. It puts `wg-easy.db` back into
`gw_wg_easy` the same way. Without it wg-easy would start over from `INIT_*`
with new server keys, and every peer's configuration would be dead. It refuses
a database from a newer wg-easy than the stack pins, because that schema
migrates forward only.

Two things are outside the backup by design: `.env` unless you encrypted it, and
the host-level configuration. After rebuilding a Pi, re-run `dmz-setup.sh`,
`bouncer-setup.sh`, `failover-setup.sh` and `schedule.sh`. Then, with failover
on, copy the standby's certificate back to the path `STANDBY_ADGUARD_CERT`
names, which the backup does not hold either ([07-standby.md](07-standby.md) §8
step 4), and run `make standby-sync`, which pushes the restored AdGuard's
settings to the standby and proves the restored AdGuard still accepts
`ADGUARD_USER` and `ADGUARD_PASSWORD`. The standby itself is not backed up at
all: it is rebuilt from its repository and the first sync. A freshly rebuilt
standby holds only its `adguard-setup.sh` seeds, and the sync recognises that
and pushes. One that was only partly reset, or whose blocklists changed, is
refused as changed on the standby, and its first push is
`make standby-sync FORCE=1` ([07-standby.md](07-standby.md) §6).

Losing `gw_authentik_db` without a dump means rebuilding every provider,
application and flow by hand. That is the single artefact the drill exists for.

### The backups' key pair

`BACKUP_AGE_RECIPIENT` is the public half of an age key pair. Each VM takes this
Pi's, so one pair serves every host. The private half opens the `.env` in every
backup, the router's export and each copy out of the house, so no host keeps
it.

While `.env` holds none, or one `make validate` refuses, setup's `agekey` step
settles it on a terminal, and `make age-key` does the same at any time. It
offers three answers:

- **A pair made here**, by the `age-keygen` the `packages` step builds beside
  `age`. The private half is shown once, on a screen of its own that the
  terminal's scrollback leaves out. Store it, then press Enter, which
  overwrites it and takes it off the screen. Then give it back from where you
  stored it, the whole key or its last 8 characters, neither of which shows. A
  part of the key is refused, as one line of it copied from a narrow terminal
  is. Only then does the public half go in `.env`.
- **The public half of a pair you have**, `age1pq1` and 1952 more, which
  `age-keygen` prints after `public key:`. Make it on a machine of your own
  with age 1.4 or later, whose `age-keygen` makes a post-quantum pair by
  default, or 1.3 with `age-keygen -pq`.
- **Enter**, which leaves `.env` as it was. The backups then leave it out,
  nothing is copied off the device and the personal VM's install stops at its
  validate step.

**Keep the private half in two places, neither of them a host:** your password
manager, and paper or a USB stick kept outside the house. Nobody can make it
again, so losing it shuts every archive encrypted to it for good. Keep an older
one for as long as you keep anything encrypted to it.

On the Pi the private half is in the script's memory alone, which it reaches
through a pipe. No argument, environment or log holds it, and no file, unless a
Pi short of memory swaps the script's out to its disk before the key is given
back. A run stopped before that, by Enter, by Ctrl-C or by a closed terminal,
leaves `.env` as it was, and the pair is gone. The script cannot tell whether a
session is recorded or shared, which would keep what it shows, so run it in one
that is neither. tmux keeps in its memory on the Pi what you copy with its own
mouse or copy mode, so if you copy the key that way, run `tmux delete-buffer`
once it is stored.

`make validate` refuses an X25519 recipient, `age1` and 58 more, as an older
`age-keygen` prints ([../../docs/decisions.md](../../docs/decisions.md#backups-encrypted-to-post-quantum-age-alone-2026-12-07)).
`make age-key` says why, and replaces it only with what you give it or make
there. A VM installed already takes a new one from `make vm-env` here, piped
into its `make env-import`, then its `make reload` (its `docs/02-install.md`).

To replace a pair whose private half is lost, or was seen, empty
`BACKUP_AGE_RECIPIENT` in `.env` and run `make age-key`, then `make reload`, and
carry the new one to each VM the same way. What was encrypted to the old pair
still opens with its private half alone.

To open anything, give age the private half in a file, on a machine of your own
with age 1.3 or later:

```bash
(umask 077; mkdir -p ~/.age; cat >~/.age/estate.key)        # paste the key, then Enter and Ctrl-D
(umask 077; age -d -i ~/.age/estate.key -o .env env.age)    # a backup's .env
```

### A cold spare, and the time a lost Pi costs

The standby takes DNS when the Pi stops. Nothing takes the rest. Traefik,
Authentik, WireGuard, Squid, the DMZ's routing, Dozzle and Uptime Kuma stop
with it, and its storage is what fails first (the review's F6). A warm
standby for all of that, keepalived on 443 and 51820 and Authentik's
database replicated, is a large change for an uncommon failure, and is not
the plan. A cold spare is:

1. **A second Pi of the same model**, with a card or SSD of its own, Raspberry
   Pi OS Lite on it as in [Bring-up](#bring-up), your key in its
   `authorized_keys`, this repository cloned to `/opt/selfhost` and
   `make packages` run in `gateway/`, which installs Podman and the rest at
   their floors. Keep it off the LAN and powered down. Once a month, boot it on
   its own and run `sudo apt full-upgrade`, `git pull` and `make packages`, then
   shut it down. The last step moves each package to the floor the pull brought.
2. **What it needs from the live Pi is elsewhere already:** `.env`, from your
   password manager or the newest off-box copy's encrypted `.env`, and the
   newest generation, from that copy ([Copying it off the
   device](#copying-it-off-the-device)) or the live Pi's `BACKUP_DEST`.
3. **The switch,** with the live Pi shut down and its cable moved to the
   spare, which then takes `PI_LAN_IP` from the router's reservation for
   the old Pi's MAC address: update that reservation to the spare's first.

   ```bash
   cd /opt/selfhost/gateway
   install -m 600 /path/to/.env .env
   ./scripts/setup.sh --only preflight
   ./scripts/setup.sh --only validate
   ./scripts/setup.sh --only host      # networks, volumes, the OS baseline, the secret files
   sudo ./scripts/restore.sh --from /srv/backup/gateway/<generation>
   ./scripts/setup.sh --from stack     # every step after, schedule among them
   sudo make smoke
   ```

   Then the host steps a restore leaves to you, above: `dmz-setup.sh`,
   `bouncer-setup.sh`, `failover-setup.sh`, the standby's certificate and
   `make standby-sync`.

**Rehearse it once, and time it.** In a quiet hour, run step 3 for real and
write down how long from the old Pi's shutdown to `make smoke` passing on
the spare, with the date, in docs/records.md. Until that number exists the
restore is a belief: the review found it had never been timed. Moving back
is the same switch the other way, or the spare simply stays the gateway and
the old Pi becomes the spare.

### Copying it off the device

`BACKUP_DEST` is on the Pi, so the backups survive a bad upgrade but not the SD
card. Set both of these and `schedule.sh` installs `gateway-backup-push.timer`,
which encrypts each night's backup and copies it off at 03:45. The estate's
[docs/backups.md](../../docs/backups.md) counts this copy against the 3-2-1
rule and walks through a Backblaze B2 bucket, its lifecycle rules and a key for
each host:

```bash
# .env
BACKUP_AGE_RECIPIENT=age1pq1...                  # already there, by make age-key
BACKUP_OFFBOX_REMOTE=b2:house-backups/gateway    # a remote named in root's rclone.conf, and a path
```

```bash
sudo rclone config                        # as root: the timer runs as root, and make packages installed it
sudo ./scripts/schedule.sh                # installs the timer
make backup-push                          # send what is new now
make backup-verify                        # read the newest copy back
```

The push sends every backup made since the newest one it has sent, oldest first,
so a night whose upload failed goes with the next. The first push sends the
newest alone. One that finds a backup still running waits for it, up to an hour.

With the push, `schedule.sh` installs `gateway-offbox-verify.timer`, which reads
every byte of the newest copy back on the 1st and the 15th at about 10:20. It
fails unless the copy is the size and SHA-256 the push recorded in the
generation's `.pushed-offbox`. So an object that expired, was replaced or was
truncated shows then, not on the day it is needed, and so does a key that can no
longer read. It streams the copy through `sha256sum` and writes nothing
(`tools/offbox-verify.sh`, which each VM's timer runs too). It runs twice a
month, not once, so a copy that has gone bad shows within about a fortnight. It
cannot show that the copy decrypts, since no host keeps the private key.

**The key must not be able to delete.** `copyto` stops the push deleting
anything, but root on a compromised Pi reads the same `rclone.conf`, so what
keeps the off-box copies is the key's scope. On every run, after the upload or
on finding the newest generation already pushed, the push writes a probe of a
few bytes beside the backups. It names the probe `.gateway-delete-probe-<time>`
and tries to delete it for good. If it can, the unit fails, after the copy
itself has been made and recorded. The name is new each run because a hard
delete on B2 removes only the newest version, so under one name the first
night's probe would answer for every later key. A probe the key could not delete
stays, one a night. A lifecycle rule on that prefix, set with a credential other
than the Pi's, clears them. The key each provider needs:

- **Backblaze B2:** an application key restricted to the bucket, with
  `listBuckets`, `listFiles`, `readFiles` and `writeFiles` but none of
  `deleteFiles`, `writeBuckets` or the file-lock capabilities. `readFiles` is
  needed because rclone looks an object up with a HEAD on its download URL and
  treats any answer but 404 or 400 as an error (`backend/b2/b2.go`,
  `getMetaData`). The objects are encrypted to a key that is not on the Pi. Any
  key that can write can also *hide* a file, which keeps its versions, so set
  the bucket's lifecycle with the master key to keep hidden versions for longer
  than a compromise could go unnoticed. The probe exercises `deleteFiles` alone,
  so confirm the rest in the key's capability list: `writeBuckets` could set a
  lifecycle rule that deletes.
- **S3:** versioning on (or Object Lock in compliance mode) and this policy for
  the Pi's user and nothing else, with the bucket's name for `<bucket>`:

  ```json
  {
    "Version": "2012-10-17",
    "Statement": [
      {
        "Effect": "Allow",
        "Action": "s3:ListBucket",
        "Resource": "arn:aws:s3:::<bucket>"
      },
      {
        "Effect": "Allow",
        "Action": [
          "s3:PutObject",
          "s3:GetObject",
          "s3:GetObjectVersion",
          "s3:AbortMultipartUpload"
        ],
        "Resource": "arn:aws:s3:::<bucket>/*"
      },
      {
        "Effect": "Allow",
        "Action": "s3:PutObjectAcl",
        "Resource": "arn:aws:s3:::<bucket>/*",
        "Condition": {
          "StringEquals": { "s3:x-amz-acl": "bucket-owner-full-control" }
        }
      }
    ]
  }
  ```

  In particular it must not allow `s3:DeleteObject`, `s3:DeleteObjectVersion`,
  `s3:PutLifecycleConfiguration`, `s3:PutBucketVersioning` or
  `s3:BypassGovernanceRetention`.

  `GetObject` is there because rclone reads an object's head before it replaces
  it, and stops on any answer but 404 (`fs/operations/operations.go`,
  `copyFile`). `GetObjectVersion` is there because, in a versioned bucket,
  rclone reads each upload's head back by the version ID the upload returned
  (`backend/s3/s3.go`, `Update` and `headObject`), and for that AWS asks "the
  relevant read object (or version) permission". Refused, the upload lands and
  rclone reports it failed.

  `PutObjectAcl` is there, for one ACL alone, because rclone sends every upload
  with a canned ACL, `private` when none is set (`backend/s3/s3.go`, `NewFs`),
  and AWS lists `s3:PutObjectAcl` as "Required if you want to put the object
  access control list (ACL) when you make a PutObject request", and likewise for
  an upload in parts. The push sets `bucket-owner-full-control` (`--s3-acl`),
  the one ACL a bucket with ACLs disabled still takes, and AWS disables them on
  every new bucket by default. There, AWS says, "All S3 PUT requests must either
  specify the bucket-owner-full-control canned ACL or not specify an ACL, or
  these requests will fail." The condition lets the key set no other ACL, a
  public one included. Neither permission changes an object's bytes or removes a
  version, and the older versions `GetObjectVersion` reads are the same
  encrypted archives. Without the two, a SeaweedFS stand-in refused every upload
  (docs/records.md, under The copy off the Pi, against S3).

  `s3:CreateBucket` is not there, because the push passes
  `--s3-no-check-bucket`: without it rclone asks to create the bucket before its
  first write to it, and stops on the refusal (`backend/s3/s3.go`,
  `makeBucket`).

  `AbortMultipartUpload` is there because rclone sends a backup of 200 MiB or
  more in parts and, when that upload fails or is stopped with `SIGINT` or
  `SIGTERM`, abandons it with this call (`backend/s3/s3.go`, `uploadMultipart`,
  and `lib/atexit`). Refused, as it is when granted on `arn:aws:s3:::<bucket>`
  rather than its objects, it says so only at debug level, and the parts stay,
  billed and in no listing of the bucket's objects. The call cannot remove a
  stored object or version: it names an upload in progress by its ID, and AWS
  documents that after a successful complete "the parts no longer exist", and
  that in a versioned bucket "completing a multipart upload always creates a new
  version".

  The S3 API reference's list of what to deny "to block users or accounts from
  removing or deleting objects" is `s3:DeleteObject`, `s3:DeleteObjectVersion`
  and `s3:PutLifecycleConfiguration` (`PutBucketLifecycleConfiguration`).
  Lifecycle rules are set with another credential, one of them below. The probe
  asks for `DeleteObject` with no version, which is what rclone sends
  (`backend/s3/s3.go`, `Remove`). The deny on `DeleteObjectVersion` it does not
  exercise, so check that once by hand, with the Pi's credential:
  `aws s3api delete-object --bucket … --key <a probe> --version-id <its id>`
  must be refused. Take the ID from `aws s3api head-object` on the same key,
  which the policy allows. A SeaweedFS stand-in refused that call for this
  policy, and carried out the same request from its admin key (docs/records.md,
  under The copy off the Pi, against S3).

On S3, a push whose abort never arrives leaves its parts as well: one killed
outright, by a power cut, `SIGKILL` or a hang-up, as when the SSH session
running `make backup-push` drops, and one that failed because the uplink
did, whose abort fails with it. A lifecycle rule ends any upload still
incomplete a day after it began. systemd stops a timed push after two hours
(`TimeoutStartSec=2h` in `gateway-backup-push.service`), so a day leaves a
wide margin, and AWS documents that the rule "does not apply to objects, no
objects are deleted by this lifecycle action". As `lifecycle.json`:

```json
{
  "Rules": [
    {
      "ID": "abort-incomplete-multipart-uploads",
      "Filter": { "Prefix": "" },
      "Status": "Enabled",
      "AbortIncompleteMultipartUpload": { "DaysAfterInitiation": 1 }
    }
  ]
}
```

Set with the bucket owner's credential, never the Pi's:

```bash
aws s3api get-bucket-lifecycle-configuration --bucket <bucket> --query '{Rules: Rules}'
aws s3api get-bucket-lifecycle-configuration --bucket <bucket> \
  --query TransitionDefaultMinimumObjectSize --output text
aws s3api put-bucket-lifecycle-configuration --bucket <bucket> \
  --lifecycle-configuration file://lifecycle.json \
  --transition-default-minimum-object-size <what the second printed>
```

A put replaces the bucket's whole lifecycle configuration, and AWS's reference
says to include in it whatever is to be kept. So add any rules the first command
prints to the file's `Rules`, and pass back what the second prints with
`--transition-default-minimum-object-size`: the CLI takes that setting only as
its own option, and refuses it inside the file. Leave the option out if the
second printed `None`, or if both answered `NoSuchLifecycleConfiguration`, which
they do when the bucket has no rules. What S3 sets when a put leaves the option
out has not been verified. The policy and the rule are as AWS documents them.
Check another S3-compatible service against its own documentation. MinIO, for
one, refuses the rule (`internal/bucket/lifecycle/rule.go` at
`RELEASE.2025-07-23T15-54-02Z`) and itself removes uploads older than its
`stale_uploads_expiry`, a day by default.

A remote with no credential that can write without deleting (OneDrive, Google
Drive, Dropbox or a plain SFTP account) is not supported. On one, the push makes
the copy, then fails and alerts every night (docs/decisions.md, The off-box copy
is a unit of its own, and refuses to run unencrypted).

Name the remote in `rclone.conf`. An inline connection string
(`:s3,…:bucket`) or a `remote,key=value:` override carries the key into
rclone's command line, which any local account can read while it uploads, and
into the journal and syslog, so `make validate` and the push refuse both.

Four things about it are deliberate:

- **Its own unit, not a step inside `backup.sh`.** A failed push there would
  fail `gateway-backup.service`, and the alert would read
  "gateway-backup.service failed / newest backup: 0h old", a contradiction to
  untangle before you can act. It would also sit inside that script's `ERR`
  trap, which deletes the staging directory, so a network blip would throw away
  a good backup.
- **Encrypted, always.** A backup is entirely credentials: the wildcard's
  private key, every WireGuard peer key, the CrowdSec LAPI credentials and
  AdGuard's admin password hash. `backup-push.sh` refuses to run without
  `BACKUP_AGE_RECIPIENT`, and `make validate` fails a remote set without it,
  because that combination silently installs no timer at all.
- **`copyto`, never `sync`.** A sync makes the far side mirror this host, so a
  wrong Pi would erase the one copy meant to survive it. Nothing here ever
  deletes remotely. Retention off-box belongs to the provider's lifecycle
  rules or object versioning, set with a credential the Pi does not hold.
- **`BACKUP_DEST` is never the remote.** Pointing it at a mounted share means a
  link that drops mid-run leaves no local copy, and the drill has nothing to
  verify.

Each pushed generation records what went where in `.pushed-offbox` inside it,
so `ls -a` over the tree shows which ones made it off the device, and the
retention prune removes that record with its own generation rather than leaving
state behind. Getting one back:

```bash
# on a machine of your own, which holds the private half
rclone copyto b2:house-backups/gateway/20260101-030000.tar.age ./20260101-030000.tar.age
age -d -i ~/.age/estate.key 20260101-030000.tar.age | tar xf -
# on the Pi, with that directory copied there
sudo ./scripts/restore.sh --drill --from ./20260101-030000
```

`BACKUP_DEST` need not exist on a rebuilt Pi for that. The drill proves a
fetched backup restores, not who wrote it: age to a public recipient says
nothing about the sender, and `SHA256SUMS` travels inside the envelope. If the
Pi was compromised, restore a generation older than the compromise, listed
with `rclone lsl --b2-versions` or `--s3-versions` in case a newer object was
written over it. The drill and the restore treat everything a backup supplies
as data, so a forged one fails them rather than running anything.

## Keeping the pins honest

```bash
make check-tags
```

Every image in `stacks/` is looked up in its registry and compared with the pin.
Each VM's images belong to its own directory, whose own `make check-tags` covers
them. Deliberate holds are reported as held, with the reason, so a clean run
means "current or decided" rather than "nothing to see". It changes nothing on
its own: moving a pin is a decision, and its reason belongs in
[decisions.md](decisions.md).

A pin is a tag and a digest, `name:tag@sha256:…`, the digest of the index the
tag named when the pin was chosen, and `make validate` refuses an image
pulled without one. A tag that names another image now, rebuilt upstream
under the same name, is reported as rebuilt (`~>`), with both digests, and
as one row of the dashboard's Updates group rather than as a release.
Renovate proposes each move as a pull request
([renovate.json5](../../renovate.json5)): a release three days old, or
one marked as undated where its registry gives no date, as GHCR does not, and a
rebuilt digest in one weekly request. By hand,
`skopeo inspect --format '{{.Digest}}' docker://name:tag` gives the digest to
pin.

```bash
./scripts/check-tags.sh --min-age 3   # a release counts once its registry dates it 3 days old
./scripts/check-tags.sh --json        # the same as one JSON document, for the dashboard
```

With `--min-age DAYS`, a newer release counts only once its registry's date is
that many days old: Docker Hub's push, the image's creation on GHCR or the Go
module proxy's date. A younger one is reported as waiting (`~`) with its age. A
release that cannot be dated is reported as unverified (`?`). The admin
dashboard's Updates group runs this every six hours at three days, for this
checkout and each VM's directory beside it (below, and
[03-security.md](03-security.md), "The Updates group, from a summary as well").

It also catches a pin that never existed: `ubuntu/squid:6.10-24.04_beta` was <!-- not a pin -->
one, and would have failed at first pull. And it watches the one pin that is
not an image, the CrowdSec Traefik plugin's `PLUGIN_VERSION` in
`images/traefik/Dockerfile`, against `proxy.golang.org`, because a Go module
tag the image loop never sees is a hold that goes stale in silence.

**AdGuard and Unbound are pinned in two repositories.** The standby runs the
same tags, and a `stacks/dns.yaml` bump is half a change until
the standby's `compose.yaml` carries it too. The standby moves
first, then this Pi, in the same sitting, because every sync in between fails
on the version difference ([07-standby.md](07-standby.md) §9.4). `make pull`
fetches the standby sync's own image too, although `make up` never starts it.

**Before applying a CrowdSec bump, take a backup.** The first start of a new
agent version migrates its SQLite schema in place, and the first stream pull
afterwards re-sends every active decision to both bouncers (harmless, but
visible). `make backup && make up` leaves a pre-migration snapshot for
`make drill`. And a backup taken *after* an Authentik bump cannot be restored
into the older Authentik: upstream supports no downgrade, and `restore.sh`
refuses the attempt rather than replaying a dump that would leave the schema
ahead of the code.

**A Postgres major moves by `make up` or `make reload`.** Each runs
`pg-upgrade.sh` ahead of the stack: Authentik stops, the old cluster is dumped
by its own major and replayed into the new one beside it, every table's row
count is compared, and only then does the new cluster go where the image looks
([decisions.md](decisions.md), Postgres 19, carried between majors by
`pg-upgrade.sh`). `../tools/stack.sh . up` does not run it, and the new image
then refuses to start rather than make an empty database
([failure-modes.md](failure-modes.md), Backups and restores). The old cluster
and its dump stay as the way back until Authentik works on the new major:

```bash
make pg-upgrade DROP_OLD=1
```

## Post-install

1. **AdGuard**: nothing to do. The `adguard` step completed its setup wizard
   from the host, at AdGuard's own address on `gw_dns`, with the account `.env`
   names as `ADGUARD_USER` (`admin` unless you chose another) and the
   `ADGUARD_PASSWORD` the `env` step generated. Sign in with them at
   `https://dns.<domain>`. While the wizard was open, Traefik answered
   `https://dns.<domain>/control/install` with 418 to everyone, so no one else
   could complete it first. Once it is done, AdGuard refuses those addresses
   itself. The step also set what the gateway depends on. `make adguard` puts
   each setting back, and `make adguard CHECK=1` and `make smoke` say what
   differs:

   - **upstream DNS server `172.28.1.53:53`**, Unbound's fixed address on
     `gw_dns`. Not `unbound:53`: AdGuard resolves an upstream *name* through its
     bootstrap servers, Cloudflare's by default, never through its container's
     resolvers. No network here has a name service either (docs/decisions.md,
     AdGuard's upstream is Unbound by fixed address). The standby's Unbound has
     the same address, so the value is right there too when the sync copies it.
   - **`ratelimit` 1000 with `ratelimit_subnet_len_ipv4` 32**, so each device
     may ask 1000 queries a second. AdGuard's defaults give every device in a
     `/24` one shared budget of 20, which one browser's page load passes, and a
     query over it gets no answer (docs/decisions.md, AdGuard answers 1000
     queries a second from each device).
   - **`cache_ttl_min` 0**, the minimum-TTL override, with optimistic caching
     off. keepalived's Unbound probe is a TTL-0 record, and either setting
     would let AdGuard answer it from cache after Unbound had died.
   - **`use_private_ptr_resolvers` off**, so the household's private addresses
     are never looked up outside it (docs/decisions.md, The containers resolve
     through `1.1.1.1`, then `9.9.9.9`).
   - **The rewrite `*.<domain>` -> `<PI_LAN_IP>`**, and rewrites and filtering
     on.
   - **The household's look**: the liquid glass of the admin dashboard, light or
     dark as AdGuard's own setting is, served at the addresses of AdGuard's own
     stylesheets by `gw-adguard-theme`. When an update of AdGuard renames them,
     or that server stops, AdGuard looks as it ships until `make adguard` writes
     the theme under the new names (docs/decisions.md, AdGuard wears the
     household's liquid glass).

   The `filters` step then added the blocklists, as `make adguard-filters`
   does.

   If AdGuard refuses that account (`make adguard` says so, and `make smoke`
   reads 401), `.env` holds another than AdGuard does: a typo, or the account of
   an earlier install whose `gw_adguard_conf` volume this one kept, or one made
   in the wizard by hand before the `adguard` step existed. Correct `.env`
   rather than retrying, since AdGuard refuses this Pi for 15 minutes after five
   failed logins. A forgotten password is set anew in AdGuard's own file, which
   keeps each account as a name and a bcrypt hash (`users` in
   `AdGuardHome.yaml`, `internal/configmgr/web.go` at v1.0.3):

   ```bash
   sudo apt install apache2-utils      # for htpasswd
   htpasswd -nBC 10 <user>             # asks for the password, prints <user>:<hash>
   sudo systemctl stop gw-adguardhome  # the LAN has no DNS until the start below
   sudo nano /var/lib/containers/storage/volumes/gw_adguard_conf/_data/AdGuardHome.yaml   # under users: that name, and the hash as its password
   sudo systemctl start gw-adguardhome
   ```

   Then put the same account in `.env` and run `make adguard` and
   `make adguard-filters`. Run `sudo ./scripts/failover-setup.sh` with failover
   on, then `make smoke`.

   These are the Pi's settings to own. The standby sync copies them to the
   standby, together with the rewrite, the custom rules, the allowlists and the
   clients. `make smoke` checks each one. Change them here and never on the
   standby ([07-standby.md](07-standby.md) §5).

   The blocklist set lives in `config/static/adguard/filters.tsv`. The script is
   additive and idempotent: it adds what is missing, leaves what is already
   there, and does not re-enable a list you disabled in the UI, so the file is
   the default set rather than an enforced one. A list you *delete* in the UI
   is missing by URL and comes back the next time the script runs, so disable
   one rather than deleting it. The AdGuard DNS filter the wizard enables is one
   of the set, named at the same address, so it is found rather than added a
   second time. A copy at the list's source address, which the file named until
   October 2026, counts as the list too: the script adds nothing beside it, and
   disables it while the wizard's copy is enabled. With `ADGUARD_USER` and
   `ADGUARD_PASSWORD` in `.env`, `scripts/setup.sh` applies them for you on a
   rebuild. Without them the script prompts. None of these lists reaches the
   standby, which owns a lean set of its own.

   What AdGuard blocks beyond them is `ADGUARD_BLOCK` in `.env`. By default it
   names the topics `tiktok`, `dating`, `gambling`, `delivery` and
   `ps5_updates`, with `adult` the sixth, and 52 services on AdGuard's Blocked
   services page that the household does not use. Any other service or group
   there may join them, such as `roblox`. `tiktok`, `dating`, `gambling` and
   `adult` block their services in AdGuard's catalogue and add a list for the
   names the catalogue misses. `delivery`, the food delivery services, and
   `ps5_updates`, the PlayStation 5's system updates, refuse the names in their
   own files. Facebook, Reddit, X and Steam stay open unless named. Change the
   line and run `make reload`.
   The page's services follow the line, so a service ticked there is unticked
   at the next reload, while its schedule stays yours (docs/decisions.md, The
   household's blocked topics follow `.env`).

   The Meta Quest's system updates come from the CDN Facebook shares, so no
   topic can refuse them to the household. Reserve the headset's address on
   the router, set `QUEST_HOST` to it and run `make reload`. AdGuard then
   refuses that one address `fbcdn.net`, but for the two names under it that
   `config/static/adguard/quest.txt` keeps, through which the store's
   downloads come. Facebook's pictures, video and pages stop loading on the
   headset. The update host was last seen in 2021, so after the headset next
   looks for an update, search AdGuard's Query Log for its address to see what
   it was refused at that time (docs/decisions.md, The Quest is refused Meta's
   shared CDN).

   AdGuard holds its rules in memory: the first eighteen lists came to about 1.9
   million rules in 381 MiB, against 20 MiB empty, and the default topics add
   about 118,000 more. It builds a second engine beside the first at each
   refresh. HaGeZi's Threat Intelligence Feeds is nearly half of those rules on
   its own. Ten of the lists block malware, phishing, scams, badware,
   stalkerware, cryptominers and pop-ups, each chosen for what the lists before
   it miss (`filters.tsv` gives the counts). There are no browser
   filter lists, since AdGuard ignores their cosmetic rules. AdGuard keeps any
   other list it was given until it is deleted in Filters, DNS blocklists. On an
   8 GB Pi alongside Authentik that is comfortable. On 4 GB, comment out TIF
   first and watch the container's memory before adding it back.
2. **Router**: forward UDP `${WG_PORT}` to the Pi and nothing else, once
   `make wan` shows the router holds the WAN address itself, and
   advertise `${PI_LAN_IP}` as the *only* DNS server (`${DNS_VIP}` alone
   once failover is on), but only after step 1's `make smoke` shows AdGuard
   answering. Reserve the Pi's address, keep `${ADMIN_SUBNET}` out of the DHCP
   pool, and add a static route to the DMZ. With failover on, or planned, also
   reserve the standby's address and keep `${DNS_VIP}` and `${STANDBY_LAN_IP}`
   out of the pool. Full procedure, with the traps that silently disable the
   DMZ, in [05-router.md](05-router.md). A standby is optional. To add one, see
   [07-standby.md](07-standby.md) §8. If a television, a
   downstream Wi-Fi router or other consumer devices are attached, read
   [06-segments.md](06-segments.md) as well: it covers what LAN membership
   grants them and which controls are actually available. Appliances on a
   network of their own are built in [09-iot.md](09-iot.md).
3. **wg-easy**: `scripts/setup.sh` has already run `scripts/wg-easy-config.sh`.
   It empties wg-easy's hooks, as the firewall masquerades peers, and sets its
   routing table to `off`, so that no peer's Server Allowed IPs take the Pi's
   own traffic. It also sets the two things wg-easy cannot take from the
   environment: the interface's device (`${LAN_IF}`, where wg-easy's own default
   is `eth0`) and a peer keepalive of 25. Both must be in place **before the
   first peer is created**, since a peer copies the keepalive when it is made.
   They must also precede TOTP, because the script writes them through a login
   that TOTP refuses.

   wg-easy's Hooks tab runs arbitrary shell as root in the host network
   namespace, so this account can rewrite the firewall. Every `gw_edge`
   container reaches its login at `${PI_LAN_IP}:51821`. With TOTP on, the
   password alone no longer opens it. wg-easy does not limit how fast codes are
   tried, though, so a container that holds the password, as Dozzle and Vector
   can, is slowed rather than stopped (docs/decisions.md, wg-easy's admin
   account has its TOTP on). So **turn on TOTP** and **change the password**,
   both by `make wg-easy-totp`, which setup's `accounts` step offers on a
   terminal, through wg-easy's own API:

   1. It runs `scripts/wg-easy-config.sh` first, while a login still works, so
      wg-easy agrees with `.env` before TOTP closes that login.
   2. It signs in as `admin` with `WG_ADMIN_PASSWORD`, or asks for the account's
      password where that no longer opens it, and has wg-easy make a key. The
      key is shown once, as a QR code for an authenticator app and as text.
   3. It asks for a code from the app and checks it against the key before
      anything changes. Then it gives `admin` a new random password, shown once
      for your password manager, and has wg-easy confirm the code. Until
      wg-easy confirms one, TOTP is off. Run the command again then: it shows
      a new key, so remove the app's old entry, and asks for the password a
      run already showed, if one did.

   By hand, the same is **Enable Two Factor Authentication** and then
   **Password**, under **Account** in the menu under the account's name at
   `https://vpn.<domain>`. That is also where the password changes later, since
   wg-easy refuses the command's login once TOTP is on.

   Leave `WG_ADMIN_PASSWORD` in `.env` as it is. The copy in the container's
   environment, the one Dozzle and Vector can read, is then a dead password, and
   with TOTP on nothing here logs in with it. A new value in `.env` would put
   the live password back there at the next reload.

   Until it is done, `make smoke` and the daily run fail. They name TOTP
   while it is off, which needs the database: an unprivileged `make smoke`
   without a sudo that does not ask cannot read it, and skips that check. They
   also put the container's copy of the password, and `WG_ADMIN_PASSWORD` when
   it differs, to wg-easy's password login. They fail while either opens the
   account, or while wg-easy cannot be asked.

   `INIT_*` is applied once, so `make reload` is what keeps wg-easy to `.env`
   afterwards. wg-easy refuses Basic authentication for a TOTP account, so once
   TOTP is on a reload cannot write to it. While wg-easy's database agrees with
   `.env`, no login is needed. When a value differs, the reload names each one
   and where in the UI to set it. The daily `make smoke` reads the database and
   names every value that no longer matches `.env` ([Changing `.env` after the
   install](#changing-env-after-the-install)).
4. **Authentik** at `https://auth.<domain>`, from the LAN or over WireGuard:
   Authentik is not public. First run `make authentik-password` from a
   terminal, unless setup's `accounts` step did. It gives `akadmin` a new
   random password, shown once for your password manager, and
   `AUTHENTIK_BOOTSTRAP_PASSWORD` in `.env` a random value, so neither `.env`
   nor the worker's environment holds a password that opens `akadmin`
   (docs/decisions.md, akadmin's password is changed by command, shown once).
   Each run replaces the password the last one showed. Until it has run,
   `make smoke` and the daily run fail.
   Then sign in as `akadmin` with it. The first login makes the account enrol a
   passkey or TOTP, as every login must. Nothing else is clicked together:
   the blueprints in `config/static/authentik/blueprints/`, which the
   `authentik` step converges, already hold

   - `gateway-admins` (with `akadmin` in it), `jellyfin-users`,
     `jellyfin-admins` and `personal` (the couple's, with nobody in it).
   - a forward-auth provider and application for every route that carries
     forward auth, all served by the embedded outpost, which needs no access to
     Podman's API and is why the worker has none. Each `chain-admin` application
     is bound to `gateway-admins`, so a household member who can sign in still
     cannot open Sonarr, Proxmox or Dozzle. Each `chain-personal` application,
     the personal VM's `budget`, `wealth`, `subs`, `links`, `gym`, `inbox`,
     `circle`, `nutrition` and `places`, is bound to `personal` alone, so
     neither the household nor an administrator outside it reaches the couple's
     apps. `api.<domain>` on `chain-authenticated` admits anyone who can sign
     in. So do `mediahub.<domain>` and the apps VM's `search`, `pdf`, `tools`,
     `chef`, `paste`, `convert` and `watch`, on `chain-household`. At
     `mediahub.<domain>`, Homarr's own sign-in then decides who gets a board.
   - Jellyfin's OpenID client, `jellyfin`, whose secret is
     `JELLYFIN_OIDC_CLIENT_SECRET`, derived from `MEDIA_SSO_SEED` as Homarr's,
     qui's, Aurral's and Audiobookshelf's are: media/docs/02-install.md takes
     it from there.
   - Homarr's OpenID client, `homarr`, whose secret is
     `HOMARR_OIDC_CLIENT_SECRET`, bound to `jellyfin-users` and
     `gateway-admins`, the groups Homarr gives boards to: the media VM's
     docs/02-install.md takes it from there too.
   - qui's OpenID client, `qui`, whose secret is `QUI_OIDC_CLIENT_SECRET`,
     bound to `gateway-admins` alone and hidden from the library, where the
     qBittorrent tile opens qui at `qbit.<domain>`: the media VM's
     docs/02-install.md takes it from there as well.
   - Aurral's OpenID client, `aurral`, whose secret is
     `AURRAL_OIDC_CLIENT_SECRET`, bound to `jellyfin-users`, `jellyfin-admins`
     and `gateway-admins`, the last Aurral's administrators, for the music app
     at `music.<domain>`: the media VM's docs/02-install.md takes it from there.
   - Audiobookshelf's OpenID client, `audiobookshelf`, whose secret is
     `AUDIOBOOKSHELF_OIDC_CLIENT_SECRET`, bound to `jellyfin-users`,
     `jellyfin-admins` and `gateway-admins`, the last Audiobookshelf's
     administrators, for the audiobook app at `audiobooks.<domain>`: the
     media VM's docs/02-install.md takes it from there.
   - passkeys on the sign-in page: one enrolled as a second factor signs in
     alone from the username field's autofill, its device asking for its
     PIN or biometric (docs/03-security.md, Passkeys).
   - PurpleCoral in Authentik's place: its name, logo and icon, a reef of its
     corals behind every page a flow draws, the sign-in and join pages among
     them, in the liquid glass of the dashboards, light or dark as each
     visitor's system asks, and the user interface's library and settings in the
     same glass, each application with its icon (docs/03-security.md,
     Authentik's look). The admin interface stays as Authentik draws it, but for
     the logo and the name.
   - the personal VM's OpenID clients, `actual`, `ghostfolio`, `wallos`,
     `linkding`, `nametag`, `opengym`, `inbox_zero` and `dawarich`, each bound
     to `personal` alone, whose secrets are `ACTUAL_OIDC_CLIENT_SECRET` and its
     siblings, derived from `PERSONAL_SSO_SEED`, with the e-mail mapping
     `Personal email`, Wallos's `Wallos household account`, openGym's
     `openGym household` and Inbox Zero's `Inbox Zero address`: the personal
     VM's docs take them from there.
   - the invitation flow. `make invite FOR=<name>` prints a link that works once
     and expires after `DAYS`, seven unless given. Whoever opens it chooses a
     username and either a password or Apple, Google or GitHub, where `.env`
     sets them up ([Sign in with Apple, Google or
     GitHub](#sign-in-with-apple-google-or-github)). The username is lower-case
     letters, digits, `.`, `_` and `-`, unlike any existing one ignoring case.
     Authentik's password policy checks the password. The person then enrols a
     second factor and joins the groups the link names: `jellyfin-users`, unless
     `GROUPS` names others ([Groups by invitation](#groups-by-invitation)).
     Jellyfin knows the account as `sso-<username>`, so no chosen name can land
     on a local Jellyfin account. Give no local Jellyfin account a name that
     starts with `sso-`. Opening the link spends nothing: it is spent when the
     person sends their details, just before the account is written, so whoever
     finishes first gets the account. Revoke an unused one under Directory,
     Invitations. The account also passes forward auth on every route bound to
     no group, which `make invite` names: `api.<domain>`, `mediahub.<domain>`
     and the apps VM's seven. It never joins `personal`.

   The couple are given `personal` by hand, never by an invitation, since a
   link that granted it would open the finances to whoever held it: invite
   each partner like anyone else, then add both under Directory, Groups,
   `personal`, Add existing user. Add an administrator only if they are one
   of the couple. Administering the network is no reason to read the budget,
   and the admin dashboard's Actual Budget tile is refused to an
   administrator outside it by design. Then, once each partner's e-mail
   address is known to be theirs, open their account under Directory, Users
   and set `email_verified: true` in its attributes: the personal VM's
   clients pass that attribute on as the address's `email_verified`, which
   Authentik's own e-mail scope has sent as false for everyone since 2025.10,
   and Wallos signs nobody in without it. Never give `personal` a parent or
   a child, for the reason that follows.

   To make someone an administrator, add them to `gateway-admins` under
   Directory, Groups: the blueprint set that group's members once, when it
   created it, and never again. Add the person. Never make their group a child
   of it. That makes every member of the group an administrator, and
   `make smoke` names it for a household group. An administrator of Authentik
   itself, in `authentik Admins`, belongs in `gateway-admins` too: `make smoke`
   names any account outside it that can sign in as a superuser, and any
   superuser or member of `gateway-admins`, `jellyfin-admins` or `personal`
   with no second factor. Once you have one of your own, deactivate `akadmin`
   under Directory, Users. Never delete or rename it. Authentik's bootstrap
   blueprint makes `akadmin` again whenever no account has the name: a superuser
   with `AUTHENTIK_BOOTSTRAP_PASSWORD` and no device yet. Its events blueprint
   applies that one on any upgrade that changes it. Add recovery codes from the
   user's own settings, and keep `ak create_recovery_key 15 <administrator>` in
   mind for the day a device is lost (docs/03-security.md).

   `make smoke` compares what Authentik holds with the blueprints and names each
   difference. `./scripts/authentik-blueprints.sh` applies them again. A route
   added later needs its provider in `access.yaml` too, and `make validate`
   fails until it has one. An OpenID client made in the UI is named too, until
   it is deleted there or declared in `access.yaml`. Expression policies,
   property mappings, permission checks, prompts, blueprints, CAPTCHA stages and
   redirect stages cannot be changed in the admin interface at all: Traefik
   refuses each write, so they change in the blueprints alone
   (docs/03-security.md, Hardening, by Authentik's own guide).

   A device whose sign-ins keep failing is turned away for up to an hour, and an
   administrator lets it in sooner under **Customization > Reputation scores**.

   An install made from an older checkout keeps what Authentik holds. A variable
   the stacks have since come to require stops every render, which names it,
   until `.env` sets it as `.env.example` describes. Whatever was made by hand
   outside the blueprints stays until it is deleted, since an apply never
   deletes what no blueprint declares: a provider, application or outpost under
   **Applications**, and a flow under **Flows and Stages > Flows**. A flow made
   for an outpost, such as an LDAP bind flow, matters most: it runs in any
   browser at `https://auth.<domain>/if/flow/<slug>/` unless its Authentication
   setting requires an outpost, and signs in whoever passes its stages, second
   factor or not.
5. **Cloudflare token**: scoped to `Zone:DNS:Edit` and `Zone:Zone:Read` for
   `${DOMAIN}`'s zone only, the private one: the certificate is issued there,
   and nothing in the public zone needs one. DNS-01 needs no open port to issue
   a certificate, and it is the only challenge that obtains a wildcard.

   Two traps. Cloudflare's own **"Edit zone DNS" template is not sufficient**:
   it grants DNS write with no zone read, and lego resolves the zone with
   `GET /zones?name=`, which needs `Zone:Zone:Read`. And **never set
   `CF_API_EMAIL` or `CF_API_KEY`** alongside the token: lego reads the global
   key pair first and ignores the token silently.

6. **Public DNS records**: exactly one. Nothing in this repository creates it
   but the optional DDNS updater below, and the install completes without it,
   because DNS-01 only ever writes a `_acme-challenge` TXT record. Create an A
   record for `${WG_HOST}`, in the public zone, pointing at the WAN address and
   set to **DNS-only (grey cloud)**, or let the updater keep it. `make wan`
   finds the WAN address, says whether a forward on the router can reach the
   Pi through it and checks the record. Finding the address, carrier-grade and
   double NAT, the dashboard's steps and a first peer tested from outside are
   in [02-networking.md](02-networking.md#the-endpoint-from-away). `${DOMAIN}` is
   the private zone: give it **no** address records, and delete any `${DOMAIN}`
   or `*.${DOMAIN}` record it holds, because every name in it is answered by
   AdGuard alone, on the LAN and over WireGuard. The zone itself must still be
   on Cloudflare, since the certificate's DNS-01 challenge writes into it.
   `make smoke` fails if it resolves publicly.

   Proxying is Cloudflare's dashboard default, so the wrong setting is the one
   you land on by doing nothing. A proxied `${WG_HOST}` resolves, so every
   check at home passes, while peers dial an anycast address that does not
   listen: UDP cannot traverse the proxy.

   If the WAN address is not static the record goes stale at the next lease, and
   **every check inside the house still passes**. Only a peer away from home
   finds the tunnel gone. `make smoke` compares the record with the WAN address
   for that reason. The ER7206's own DDNS provider list does not include
   Cloudflare, so where the address is not static, the optional
   `gw-cloudflare-ddns` keeps the record (docs/decisions.md, `${WG_HOST}`'s A
   record is kept by a DDNS client with a token of its own). It needs a **second
   token**, never `CF_DNS_API_TOKEN`:

   - Create a custom API token with `Zone:DNS:Edit` and `Zone:Zone:Read`, its
     zone resources **the one zone that holds `${WG_HOST}`**, and nothing at
     account level. The updater finds that zone with the same `GET /zones?name=`
     lookup as lego (favonia/cloudflare-ddns's
     `internal/api/cloudflare_records.go` at the pinned release, `listZoneMeta`,
     observed against a stand-in for the API). Cloudflare's own API schema
     accepts only `Zone Zone Read` for it (cloudflare/api-schemas
     `openapi.json`, the `x-api-token-group` of `GET /zones`), whatever the
     updater's README says of the "Edit zone DNS" template. Not verified against
     Cloudflare itself. A client IP filter on the token cannot help: the address
     it would name is the one that moves.
   - Put it in `.env` as `CF_DDNS_API_TOKEN`, set `COMPOSE_PROFILES=ddns` and
     run `make reload`. The stack step starts `gw-cloudflare-ddns`, whose first
     cycle runs at once. `make validate` refuses a token equal to
     `CF_DNS_API_TOKEN`, either line without the other and any proxied setting.
   - It creates the record DNS-only when there is none, and corrects only its
     address after that: a record proxied by hand **stays proxied**, and the
     updater only logs that it differs. The vpn step of `make setup` and
     `make reload` sets it DNS-only again with the updater's token
     (`scripts/wg-record.py`). Cloudflare makes no A record beside a CNAME of
     the same name, so the step fails on one until you delete it. `make smoke`
     fails a proxied `${WG_HOST}`, a record that is not what the updater last
     set and an updater whose last cycle failed, a revoked token among them.

   Two tokens keep the blast radius apart only while `${DOMAIN}` and
   `${WG_HOST}` are two Cloudflare zones, as `.env.example` lays them out: a
   `${WG_HOST}` inside the zone that holds `${DOMAIN}` gives either token the
   other's records. To turn it off, empty both lines and `make reload`. The
   record stays as the updater last left it.

   **The certificate**: nothing to check by hand. Every router asks for the
   same `${DOMAIN}` and `*.${DOMAIN}` pair, so ACME issues one wildcard.
   `make smoke` reads `acme.json` and fails unless it holds that certificate
   alone, since one per hostname would publish the service map to Certificate
   Transparency. `make validate` fails a router without its `domains` block,
   which is how one would be ordered.
7. **The host bouncer**: nothing to check by hand. A bouncer that registered
   but does not ban looks like one that works until the day it matters, so
   `make smoke` bans an address no client holds for two minutes and checks
   that the kernel drops a datagram forged from it (docs/03-security.md,
   "Beyond HTTP: the host bouncer").
8. **Uptime Kuma** at `https://status.<domain>`, past Authentik, then its own
   login: `admin` and `UPTIME_KUMA_PASSWORD`. Nothing needs setting. Every
   monitor is already there, grouped. Add one in `config/templates/uptime-kuma`,
   not in the UI, then run `make reload`. One made in the UI is left alone, but
   it is in no backup and no check. Pausing one in the UI is kept. Leave Kuma's
   own two-factor off, because Authentik has already asked for a second factor
   and the monitors step cannot answer one.
9. **The admin dashboard** at `https://admin.<domain>`, past Authentik, with no
   login of its own: a tile for each admin tool with its live status, Dozzle's
   in its container tile, Uptime
   Kuma's tally of monitors up and down, a tile for every container with its
   state (select the state for its CPU, memory and traffic), and the Pi's CPU,
   memory, disk, temperature and uptime. Its Security group summarises
   CrowdSec: detections and AppSec blocks in the last day, what is in
   simulation, the bans in force and the community blocklist's size, then the
   scenarios and sources seen most and the newest alerts, from a summary
   the schedule step's `gateway-crowdsec-summary.timer` writes every two
   minutes. Its Hardware group gives the Pi's temperature at its highest and
   lowest in the last day beside the `HEALTH_TEMP_C` it alerts at, with the
   firmware's account of under-voltage and throttling, now and since boot,
   from a summary `gateway-hardware-summary.timer` writes every two minutes.
   Its Updates group names, for this Pi and each VM, the pins with a
   newer release at least three days old, from each directory's own
   `check-tags.sh`, which `gateway-updates-summary.timer` runs every six hours
   in this checkout and the VMs' directories beside it (or where `MEDIA_REPO`,
   `APPS_REPO` and `PERSONAL_REPO` in `.env` put them). A VM without one
   reads *Not checked*. Nothing needs setting. Add a tool's tile in
   `config/templates/homepage/services.yaml.tmpl` and `make reload`.
   `make validate` fails one whose link no route takes from the admin range, or
   whose status asks something other than that route's monitor, and a container
   the stacks run without its tile. It holds no credential, so it shows no
   tool's own figures but the summaries the host writes for it
   (docs/03-security.md).

### Outside the repository

Some settings live where nothing here can render or validate them. Set each
once, and recheck them after any router firmware update or Omada re-adoption.

| Where | What | Reference |
|---|---|---|
| Edge router | one forward, one advertised resolver, VLAN `${DMZ_VLAN_ID}` switched and never routed, the static route to the DMZ and the management lock-down | [05-router.md](05-router.md) §9's checklist and §10's re-checks |
| Access points | bridge mode with DHCP, DNS relay, UPnP and VPN off, plus a new passphrase whenever one is shared | [06-segments.md](06-segments.md) §3.2 |
| Proxmox host | the second factor for `root@pam` | [08-proxmox.md](08-proxmox.md) §7 |
| Cloudflare | `${WG_HOST}` DNS-only, no address records in `${DOMAIN}` and two scoped tokens. With the email aliases, a third token and the mailbox's link opened. With password recovery, a fourth token and each member's link opened while the account is on Workers Free | [Post-install](#post-install) steps 5 and 6, [Email aliases](#email-aliases) and [Password recovery by email](#password-recovery-by-email) |
| healthchecks.io | one check for the Pi and one for the standby | [Being told when the Pi goes quiet](#being-told-when-the-pi-goes-quiet) |
| Off-box storage | a key that can write but not delete, versioning and the rule for incomplete uploads | [Copying it off the device](#copying-it-off-the-device) |
| The standby, if failover is on | the Pi Zero 2 W built and checked | [07-standby.md](07-standby.md) §8 and §11 |

### Groups by invitation

An invitation names the groups its account joins:
`make invite FOR=<name> GROUPS=jellyfin-users,<another>`. Without `GROUPS`
it is `jellyfin-users` alone, which Jellyfin and Homarr admit. A link may
name only a group marked for it: in Authentik, under Directory, Groups, the
group's Attributes hold `gateway_invitable: true`. The blueprints mark
`jellyfin-users`, and a group made in Authentik is marked there by hand.

Never `personal`, `gateway-admins`, `jellyfin-admins` or a group beneath one of
them, and never a group whose members are superusers, whatever its mark says.
One policy of the flow's, `household-enrollment-invited`, refuses a link that
names any of these, or a group that is not marked or does not exist. It checks
as the link is opened, and again as the account is written, when it hands the
write the groups. `make invite` runs that same policy on the link as it makes it
and takes the link back if refused, saying which group and why. A group that
stops being one a link may name while someone is joining stops the join before
the account is written: make them another link.

An invitation made in Authentik's own pages, under Directory, Invitations,
names no groups and gives `jellyfin-users`, as every link did before
2026-12-03, unless its fixed data names them as `make invite` does:
`{"household_groups": ["jellyfin-users"]}`. Every account still enrols a
second factor before its first session, whatever its groups.

### Sign in with Apple, Google or GitHub

Any of the three, or none. With one set up, the invitation's page offers
**Continue with Apple**, **Continue with GitHub** or **Continue with Google**
above the username and password. Whoever joins that way signs in with it from
then on, from the sign-in page's button. The invitation still decides: without
one the page refuses, and an Apple, Google or GitHub account alone admits
nobody. Every sign-in still ends at the second factor. An account is found by
the provider's own identifier for the person, such as GitHub's number for the
account rather than its login, which its holder can change. It is never found by
a matching e-mail address, which would hand a member's account to whoever held
that address at the provider. `config/static/authentik/blueprints/sources.yaml`
declares all three from `.env`, and applies each only while all of its values
are set.

**Google**, in Google Cloud's console, in a project of the household's own,
under Google Auth Platform:

1. Branding: the app's name as the household knows it and your e-mail address.
   Audience: External, and published In production. Data Access: nothing beyond
   `openid`, `email` and `profile`, which Google does not review.
2. Clients: a client of the type Web application, whose one authorised
   redirect URI is `https://auth.<domain>/source/oauth/callback/google/`. It
   needs no JavaScript origin.
3. Its client ID goes in `GOOGLE_CLIENT_ID` and its secret in
   `GOOGLE_CLIENT_SECRET`.

**Apple** needs a membership of the Apple Developer Program. In Certificates,
Identifiers and Profiles:

1. Identifiers: an App ID with Sign in with Apple, if the team has none. It
   stands for no app: any bundle ID of reverse-DNS form will do.
2. Identifiers: a Services ID, such as `<your domain reversed>.auth`, with
   Sign in with Apple configured: its primary App ID the one above, and
   under Website URLs `auth.<domain>` and
   `https://auth.<domain>/source/oauth/callback/apple/`. Apple asks for no
   file on the gateway to register the domain.
3. Keys: a key with Sign in with Apple, for that App ID. Download its `.p8`
   file, which Apple offers once. Note the key's ID.
4. `APPLE_SERVICES_ID` is the Services ID's identifier and `APPLE_KEY_ID` the
   key's ID. `APPLE_TEAM_ID` is the team's ID, shown under Membership.
   `APPLE_PRIVATE_KEY` is the `.p8` file's lines between its BEGIN and END lines
   joined into one, as `.env` holds one line a value:
   `grep -v -- ----- AuthKey_<key ID>.p8 | tr -d '\n'` prints it.

**GitHub**, under the Settings of the account or an organisation, then Developer
settings, OAuth Apps, New OAuth App:

1. The application's name as the household knows it and its homepage,
   `https://auth.<domain>/`, which GitHub only shows. Its one authorization
   callback URL is `https://auth.<domain>/source/oauth/callback/github/`. Leave
   Enable Device Flow off.
2. Register it, then Generate a new client secret, which GitHub shows once.
3. Its Client ID goes in `GITHUB_CLIENT_ID` and the secret in
   `GITHUB_CLIENT_SECRET`.

An OAuth App, not a GitHub App: a GitHub App asks for permissions where
Authentik asks for scopes, and `make validate` refuses its client ID, which
begins `Iv`. GitHub asks the person once to let the app read their profile
and e-mail addresses (`read:user` and `user:email`), and Authentik proves to
GitHub that the answer is to the sign-in it started, by PKCE.

Then run `make reload`. `make validate` holds each value to the form its
provider gives it, and Apple's key to a P-256 private key, as every key for Sign
in with Apple is. It refuses a provider with some of its values set but not all,
which Authentik would otherwise leave off silently. The reload restarts the
worker with the values and applies `sources.yaml`. Authentik fetches a
provider's published configuration and signing keys from the worker as it saves
the source, and the worker is on `gw_edge` for that. So the apply needs Apple's
and Google's sites to answer. For GitHub it needs
`token.actions.githubusercontent.com`, the GitHub Actions keys that Authentik's
GitHub type names. Those keys would let a provider that names the source for
federation admit any workflow's token as a sign-in. No provider names it, and
`make smoke` names one that does. While a site does not answer, that apply fails
and says so. The next reload or `./scripts/authentik-blueprints.sh` tries it
again. `make invite` then says the page offers them. Each day, `make smoke`
names a provider that is on in Authentik but not in `.env`, or the reverse.

No provider needs to reach the gateway, so `auth.<domain>` stays on the LAN
and WireGuard. The person's browser carries the answer back: Google's and
GitHub's in the address it returns to, Apple's in a form it posts there.
Authentik then exchanges it for the person's identity itself, from the
server, which is on `gw_edge` as before.

Apple gives no name: it sends one only at the person's first sign-in to the
Services ID, in a part of its answer Authentik does not read. The e-mail address
it gives may be a relay at `privaterelay.appleid.com`, if the person chose to
hide theirs. GitHub gives its login, the profile's name where one is set and the
account's primary e-mail address. `user:email` reads that address even where the
profile hides it. So the page asks every new member for a username and a name,
whichever way they joined. It suggests GitHub's login in lower case, or else the
start of the address.

A member who joined by password can link any provider later, from their own
settings under Connected services, and then sign in either way. One who joined
by Apple, Google or GitHub has no password: their account's is empty, which
matches nothing. To stop offering a provider, empty its values and run
`make reload`. The reload switches it off and never deletes it, so each member's
link to it survives. Switching it on again restores their sign-in, as the
sandbox showed (docs/records.md, under Sign in with Apple, Google and GitHub).
While it is off, a member who joined by it signs in with a passkey, if their
second factor is one, which signs in alone. Before it goes, ask the others to
enrol a passkey, or to set a password under their settings' Change password, or
give them one under Directory, Users, Set password.

Each provider's sign-in has run only against a stand-in, in the sandbox. What
Apple's, Google's and GitHub's own sites have still to show is a known gap
(docs/gaps.md, item 50).

### Email aliases

An address at a domain of the household's for each service that asks for one,
every one forwarding to a single mailbox, and any that draws spam burnt without
touching the rest: a leak names the service it came from and costs one
address. Cloudflare Email Routing receives the mail and forwards it, so none of
it reaches the Pi, which keeps the routing to `.env` through
`../tools/email-aliases.py` (docs/decisions.md, Email aliases forward through
Cloudflare Email Routing). It forwards and never sends: a reply goes from the
mailbox's own address. Where the household needs to reply from an alias,
SimpleLogin does that as a paid service, outside this repository.

1. Choose the domain: a zone of its own on the Cloudflare account, such as
   `DOMAIN`'s or `WG_HOST`'s, that takes no mail elsewhere, since its MX records
   become Cloudflare's. Not a subdomain: Cloudflare's catch-all covers a zone's
   own domain alone, so an address made up on the spot there would be refused.
2. Make a custom API token in Cloudflare with `Zone:Zone:Read`,
   `Zone:Zone Settings:Edit` and `Zone:Email Routing Rules:Edit`, its zone
   resources that zone alone, and `Account:Email Routing Addresses:Edit` on its
   account. Never `CF_DNS_API_TOKEN` or `CF_DDNS_API_TOKEN`, which
   `make validate` refuses.
3. In `.env`, set `EMAIL_ALIAS_DOMAIN` to the domain, `EMAIL_FORWARD_TO` to the
   mailbox, `EMAIL_CATCH_ALL` to `forward`, `drop` or `reject` and
   `CF_EMAIL_API_TOKEN` to the token, then run `make email`, which `make reload`
   also runs as its last step. It turns Email Routing on, which adds
   Cloudflare's MX records, a DKIM record and an SPF record where the domain
   has none. An SPF record already there needs
   `include:_spf.mx.cloudflare.net` added by hand, and `make email` says so
   while it lacks it. It turns subaddressing on and adds the mailbox as a
   destination, and Cloudflare mails the mailbox a link.
4. Open the link, then run `make email` again. It sets the catch-all, and gives
   `SECURITY_CONTACT`'s address and `ACME_EMAIL`, where either is at the domain,
   an alias of its own, so a later catch-all of `drop` or `reject` never loses
   them.
5. Send a message to an alias from another account, and see it arrive. Nothing
   else proves the whole path.

The household sends nothing from the domain, so a DMARC record of
`v=DMARC1; p=reject` at `_dmarc.<domain>` stops anyone else sending as it.
Nothing here writes it, since the token cannot edit DNS records.

Then, from the Pi's checkout:

| Command | What it does |
|---|---|
| `make alias NAME=shop NOTE='the shop'` | `shop@<domain>` forwards to the mailbox, the note kept as the rule's name in Cloudflare. A burnt alias is put back. Without `NAME` the alias is ten random letters and digits, printed last |
| `make alias-burn NAME=shop` | its mail is dropped from now on, unseen, and its sender is told nothing, whatever the catch-all does. `NAME` may be the whole address |
| `make aliases` | every alias at the domain, what each does and its note, and what becomes of an address with none |
| `make email MOVE=1` | once a changed `EMAIL_FORWARD_TO` has opened its link, points every alias that still forwards to another mailbox at it |

`shop+anything@<domain>` reaches `shop`'s alias too, and is burnt with it. With
`EMAIL_CATCH_ALL=forward`, an address given out before `make alias` made it
still arrives, so `make alias` matters most for the addresses meant to last,
and `make alias-burn` is how a made-up one is stopped. It keeps a rule that
drops and never deletes one, since a deleted rule would hand the address back
to the catch-all. A domain holds at most 200 rules, burnt ones among them, and
`make smoke` notes from 180, when burnt ones that draw nothing can be deleted
in Cloudflare's dashboard.

`make smoke` fails an MX record at the domain that is not Cloudflare's, routing
off or misconfigured, a mailbox whose link was never opened, a catch-all that
differs from `EMAIL_CATCH_ALL` and a burnt or missing alias for the gateway's
own addresses. Its lines name no alias and no mailbox. Between its runs,
Uptime Kuma asks `1.1.1.1` for the domain's MX records every two minutes and
alerts when none is one of Cloudflare's hosts.

To turn the aliases off in `.env`, empty `EMAIL_ALIAS_DOMAIN`,
`EMAIL_FORWARD_TO` and `CF_EMAIL_API_TOKEN`. `make email` and `make smoke` then
leave Cloudflare alone, and it goes on forwarding as it was. To stop the mail
too, disable Email Routing on the domain in Cloudflare's dashboard, which
removes its records, then revoke the token. Password recovery, below, needs
them, so empty its keys first.

### Password recovery by email

A member who has forgotten their password follows **Forgot username or
password?** on the sign-in page, gives their username or address, and
Authentik mails a link to the account's own address through Cloudflare Email
Sending (docs/decisions.md, Password recovery by email through Cloudflare).
The link lasts 30 minutes and opens on the LAN or over WireGuard, as every page
here does. It opens on a page that asks to continue, then asks for the
account's second factor, then a new password. It logs nobody in: the member
then signs in with the new password. An account with no second factor is
turned away, so an administrator resets it under Directory, Users. It needs the
email aliases on.

1. Make a custom API token in Cloudflare with `Account:Email Sending:Edit` on
   the aliases' account and nothing else. Never one of the other three, which
   `make validate` refuses.
2. In `.env`, set `EMAIL_SEND_FROM` to an address at `EMAIL_ALIAS_DOMAIN`, such
   as `recovery` at it, and `CF_EMAIL_SEND_TOKEN` to the token, then run
   `make reload`. It writes the token's file, gives Authentik its mail settings
   and the flow, and runs `make email`. That turns Email Sending on for the
   domain, which adds the records that sign its mail, and a DMARC record where
   the domain has none. It turns off the copy Cloudflare would keep of each
   message, reset links among them, and gives `EMAIL_SEND_FROM` an alias that
   forwards to `EMAIL_FORWARD_TO`, so a reply reaches someone.
3. While the account is on Workers Free, Cloudflare sends only to addresses
   verified on it. `make email` adds each active member's address, as
   Authentik holds it, and Cloudflare mails each a link to confirm it. Each
   member opens theirs once, and `make smoke` counts any not yet opened,
   naming none. Run `make email` again whenever a member joins or changes
   their address. Workers Paid lifts the limit, and nothing here changes with
   it.
4. Run `make test-mail`, which sends Authentik's test message to
   `EMAIL_FORWARD_TO` the way a reset goes, and see it arrive.

`make smoke` has Authentik's worker log in to Cloudflare's relay with the
token's file and offer `EMAIL_SEND_FROM` as the sender, sending nothing, and
fails a refusal of either. It fails Email Sending turned off and the copies
kept.

To turn recovery off, empty `EMAIL_SEND_FROM` and `CF_EMAIL_SEND_TOKEN` and run
`make reload`, which deletes the flow and the sign-in page's link, then revoke
the token. Email Sending stays on until it is disabled in Cloudflare's
dashboard.
