# Security

## What the gateway assumes, and where it is enforced

The gateway authenticates on the VM's behalf: `chain-admin` puts the \*arr UIs
behind the admin range and an Authentik session, `chain-internal-sameorigin`
gives Jellyfin to the LAN and WireGuard, framed by its own origin alone, and
`chain-household` gives them Homarr behind an Authentik session. Each means
something only if the VM cannot be reached around it, and the gateway's own
docs/03-security.md says so: "If `192.168.0.21:8080` answers anyone on the
LAN, the authentication is decorative." The Pi cannot enforce that: LAN
traffic to the VM never crosses it. This VM's firewall does, and this
directory declares it.

| Layer | Stops | Proven by |
|---|---|---|
| Proxmox's firewall around the VM, from `make proxmox-firewall` (docs/01-proxmox.md, section 6) | root on the VM, which can rewrite every layer below: anything sent into the LAN but `DNS_SERVERS`' 53 and the Pi's 443 and 3128, anything over IPv6, broadcast or multicast, a packet sent as another address or MAC, and every LAN host but the Pi, and `ADMIN_SUBNET`'s SSH and ping, reaching the VM at all | `validate.sh` walks the file over some 3,500 flows, at every port and protocol a rule names as well as a fixed set, from and to every address a rule names, each in its own family, IPv6 included. Smoke test: the Pi's 80, which it answers every LAN host, does not answer the VM while its 443 does, and no IPv6 neighbour answers |
| Ports bind to `VM_MEDIA_HOST` | publishing on an address the firewall does not guard | `validate.sh` fails any other binding |
| Forward chain: DNAT'd connections from `@pi` only | every LAN host but the Pi, at every published port, including ports added later | `validate.sh` reads the forward chain's shape: the Pi's accept, `@pi` being `PI_LAN_IP` alone, then the LAN's drop. So do the smoke test and the check below, from a LAN client |
| Forward chain: `iifname LAN_IF drop` | a LAN host routing to container addresses directly | `validate.sh` fails the drop missing or narrowed, and any accept ahead of it that could take a LAN packet. Nothing else from the LAN is forwarded |
| Forward chain: every other DNAT'd connection dropped, after the LAN's rules and before anything else accepts | a container on the VM opening a port at `VM_MEDIA_HOST`, which netavark forwards from its bridge to the app's, round the gateway's forward authentication. Proxmox never sees it, as it never leaves the VM | `firewall.sh` refuses to keep a ruleset without the drop below the Pi's accept. `validate.sh` fails it missing, narrowed to an interface or a connection state, ahead of the Pi's accept, or behind any accept but one of replies and the LAN's. Smoke test: a probe on each network with a way out, and on `podman0`, opens none of the published ports at the VM's own address. Every service reaches another by name (docs/03-services.md), never by a published port |
| Input chain: policy drop, SSH on `LAN_IF` from `@ssh_from` alone, ICMPv6 echo replies on `LAN_IF` ahead of the invalid drop, and a multicast querier's question there | every LAN host but the Pi and `ADMIN_SUBNET` reaching what listens on the VM itself, SSH among it. The smoke test's IPv6 check passing whatever Proxmox does (the estate's docs/decisions.md, A VM's own firewall lets its IPv6 check fail) | `validate.sh` reads the input chain: policy drop, nothing accepted but replies, loopback, the listed ICMP, the echo replies ahead of the first drop, the querier's question, DHCP's answer and that SSH rule, `@ssh_from` within the Pi and `ADMIN_SUBNET`. So does the check below, and Proxmox's firewall holds it as well |
| gluetun's namespace | the download side having any interface but gluetun's, a service moved out of it included | `validate.sh`: the members are the services `MEDIA_TUNNELLED` names. Smoke test: each running one shares gluetun's namespace |
| gluetun's firewall | traffic leaving the namespace outside the tunnel | smoke test: INPUT, OUTPUT, FORWARD policies DROP |
| Forward chain: `media-vpn` sends the tunnel's UDP only | a leak even with gluetun's firewall flushed | smoke test, with a probe beside gluetun on `media_vpn` |
| DNS through the tunnel | lookups leaving from the home address | smoke test: the namespace resolves via 127.0.0.1 |
| No outbound exception for the Pi | a resolver outside the tunnel | `validate.sh` refuses a resolver in `FIREWALL_OUTBOUND_SUBNETS` |
| `media_direct`: internet only | a compromised Jellyfin or Seerr reaching the NAS, the router, Proxmox | `validate.sh` reads that what it sends out of `LAN_IF` ends in a drop of every private address, with nothing accepted ahead of it but DNS to `DNS_SERVERS`, the internet and Jellyfin's, Aurral's and Audiobookshelf's 443 to the Pi. Smoke test: a probe cannot open the Pi's port 80, nor its 443 |
| No neighbours on `media_direct` or `media_ingress`: a drop of what passes within each, which `br_netfilter` hands the table and `host-prep.sh` loads at every boot | one compromised app there attacking the next, none of which it calls | `validate.sh` reads both drops. Smoke test: a probe on each opens neither Jellyfin nor Homarr |
| `podman0`, the bridge of Podman's own network: `DNS_SERVERS` and the internet, as `media_direct`, but no container | a container run by hand reaching the router, the NAS, Proxmox, the Pi or the stack's containers | `validate.sh` reads its drop of every private address, with nothing ahead of it but DNS to `DNS_SERVERS` and the internet, and its drop of all else it sends. Run with `podman0` stood in for in scratch namespaces, not on the VM (docs/records.md) |
| Authentik's five ways in: 443 on the Pi, from Jellyfin's, Aurral's and Audiobookshelf's fixed addresses on `media_direct` and Homarr's and qui's on `media_ingress` | any other container reaching Traefik. The exception drifting to a container Podman addressed, or outliving the service it was for | `validate.sh` ties each fixed address to the firewall, and each address in `172.30.0.0/16` that nft lists in it (as an address, a prefix or a range short of the whole `/16`, not a raw payload match) to a service. Tested with the neighbours refused |
| Jellyfin accounts come from Authentik, gated by group | a local Jellyfin account that skips the second factor, beyond the one administrator and Janitorr's. Another provider enabled in the plugin. A local `sso-` account an Authentik user would sign in as. An `sso-` account that takes a password, or a linked one an empty password. An Authentik user outside the groups | `jellyfin-sso.sh --check` in the smoke test. The round trip in docs/records.md |
| `media_ingress`, `media_apps`, `media_db` | egress from what needs none | `validate.sh` reads an unconditional drop of what each sends out of `LAN_IF`, with nothing ahead of it but Homarr's and qui's 443 to the Pi, each from its fixed address. Smoke test, one probe per network. On `media_ingress`, the Pi's 443 refused to any other address |
| `media_vpn`: the tunnel alone | a container beside gluetun, or gluetun itself, sending anything but the tunnel | `validate.sh` reads the drop of all it sends, with nothing ahead of it but UDP to a public address on `VPN_ENDPOINT_PORT`. Smoke test, the second kill switch's probe |
| Homarr signs in through Authentik alone | a password sign-in around the second factor, an invitation or a registration, an onboarding page left for anyone to claim, a permission granted in Homarr's UI | `validate.sh`: `AUTH_PROVIDERS=oidc`, `ENABLE_DOCKER=false` and `NO_EXTERNAL_CONNECTION=true`, with no `_FILE` variable to replace them. `homarr.sh --check` in the smoke test: the providers, the one local account, every group's and board's permissions |
| The Dozzle agent answers a hub holding the gateway's pair alone, from `/etc/selfhost-media/dozzle-pair/`, root's | anyone else on the Pi reading this VM's containers through 7007, with the pair built into every copy of Dozzle's image or one of their own | `validate.sh`: the pair a certificate and its key that authenticate each other both ways, not expired, bound from root's files with `create_host_path: false`, never from the environment. The gateway's `validate.sh` compares it with its own. Smoke test: the files' owner and modes, then the agent serving `.env`'s pair and refusing a client that holds none |
| The agent reaches Podman's API through `dozzle-socket-proxy` alone, whose policy refuses every write | a hub holding the pair starting, stopping, removing, updating or opening a shell in a container here, which the agent does as asked. Any file in any container, through archive or export | `validate.sh`: no other service mounts Podman's socket or a directory above it, the proxy has no network and no capability, and its policy is held line for line. Smoke test: each read the agent makes answers, and stop, exec, attach, delete, archive, export, pull, prune, images, disk usage, networks and volumes are refused |
| Homarr's Valkey in protected mode | another container reading or writing Homarr's caches and its sessions with the \*arrs | smoke test: `PING` from `media_apps` is not answered `PONG` |
| Undeclared bridges dropped | a container on a network nobody declared | `validate.sh` compares the three lists, and reads both drops, each naming exactly `LAN_IF` and the five bridges, with nothing ahead that would hand an undeclared bridge the LAN, or hand one or `podman0` anything new but the Pi's |
| The firewall's file replaces table inet media and nothing else | a second table acting where no check reads it. A `flush ruleset`, which Debian's own `nftables.conf` opens with, or a delete of netavark's table, which takes every published port and every container's way out with it | `validate.sh` reads the rendered file's statements as nft's scanner does, and the tables nft makes of it in a scratch namespace. A jump, a verdict map, a third chain or a named set of interfaces fails as well, since nothing reads them |
| Published ports translated by rootful Podman's netavark, which keeps the Pi's address, and the estate's Podman settings in a file of their own, `/etc/containers/containers.conf.d/50-selfhost.conf` | a connection arriving from a relay's address instead of the Pi's. The operator's other Podman settings lost | `host-prep.sh` writes that file whole and no other. Smoke test: no `rootlessport` runs, and table inet netavark names the ports at `VM_MEDIA_HOST` |
| Forms auth pinned from `.env` | "disabled for local addresses", which every request here satisfies | `validate.sh`. Smoke test: anonymous API calls get 401 |
| SABnzbd's login and port seeded before its first start, its key from `.env` and `X-Forwarded-For` believed from the Pi alone | a SABnzbd with no login, which counts every private address as local and shows its key to whoever opens its page, a container on `media_apps` among them, and one on 8080, qBittorrent's port in their namespace. A neighbour naming a new client with each guess at the password, which its sign-in's cooldown never meets | `seed.sh --check`, which notes a list other than the Pi's, `make downloads CHECK=1`. Smoke test: an anonymous queue is refused, the page asks for the login, the key opens the API |
| SABnzbd's news servers over TLS, `ssl_verify` 3, no script folder, refused extensions failing a download | the provider account's password over a connection to whoever answers, a category script run on what a stranger posted, a program delivered inside a release | `make downloads CHECK=1`: each setting compared, and the server tested with the password it holds |
| slskd's settings in a read-only rendered file, `remote_configuration` and `remote_file_management` off | anyone who reaches its page changing its settings, the commands its integrations run on every event among them, or deleting files | `validate.sh` reads the rendered file. `make downloads CHECK=1` reads what slskd runs with |
| slskd's login `ARR_USER`'s, soularr's API key readwrite, each key from its holder's fixed address alone | its default login (slskd and slskd) and a key any container could use. readwrite reads neither its options nor the server's state | `validate.sh`: the key's holder, role and address. Smoke test: anonymous 401, soularr's key from the VM 401, the login 200 |
| slskd shares nothing, and its Soulseek listener is refused on `media_apps` | seeding on Soulseek, against the household's rule, and a peer protocol open to every container beside it | `downloads.sh --expected` on the template, `--check` on what slskd runs with. Smoke test: 50300 from `media_apps` |
| soularr's web interface off, as `PUID` on a read-only root, on `media_apps` alone | its default page handing out `config.ini` (both keys in it) and replacing it with whatever is posted, all without a login | `validate.sh`. Smoke test: nothing answers on 8265 inside it |
| soularr fetches only the album's audio files of the type it chose | a shared folder's programs and scripts arriving with an album | `validate.sh`: `download_filtering` on, no extension allow list |
| slskd's key for Aurral an administrator's, from Aurral's fixed address alone, and not soularr's | a key any container could use, or one that revoked both at once. The role reads slskd's download folder, which Aurral needs, and adds a restart and a Soulseek login or logout. Its settings and disk stay out of reach, as for any key | `validate.sh`: the key's holder, role and address, and that it differs from soularr's |
| Aurral's onboarding completed by `aurral.sh --onboard` before Aurral first serves anyone, on a one-off that publishes no port, and refused by the gateway at `music.${DOMAIN}` | its onboarding making an administrator, with every source's key, of whoever completes it first, and its folder browser answering anyone until then | smoke test: Aurral answers that no onboarding is required. The gateway's `validate.sh` holds its refusal and its smoke test asks it |
| Aurral's image without cloudflared | a share link opening a Cloudflare tunnel to Aurral from the internet, past the gateway | the image's build fails while the program is there. Smoke test: none in the running container |
| Aurral's Subsonic API answers 429 after ten wrong passwords, tokens or API keys from an address in a quarter hour (images/aurral) | 20,000 guesses an hour at each account from one address, each answered 200, which neither its own limit nor CrowdSec counts | the image's build fails unless the patch finds Aurral's one call of the check. Smoke test: the running image holds the limit |
| Aurral's API answers `music.${DOMAIN}` alone, its folder browser opens `/data` alone, Lidarr's root and its plugin are read-only, `gateway-admins` alone administer it through Authentik, only the Pi may name the client and proxy sign-in is off | a page at music.aurral.org acting with a household member's session, `/config` and every key in it listed, Lidarr's files or the plugin's code rewritten, a forged address escaping its sign-in limit or a forged header signing someone in | `validate.sh` reads the service |
| Aurral's yt-dlp source, aurral.org's accounts and its local network bypass off | downloads from YouTube from the home address, a relay to Aurral past the gateway and everyone arriving through the Pi skipping its sign-in | `aurral.sh --check` in the smoke test |
| Audiobookshelf's root account made by `audiobookshelf.sh --init` on a one-off that publishes no port, before Audiobookshelf first serves anyone, with `/init` refused by the gateway at `audiobooks.${DOMAIN}` in any case | its `/init` making a root account for whoever asks first | smoke test: Audiobookshelf answers that it has an account. The gateway's `validate.sh` holds its refusal and its smoke test asks it |
| Audiobookshelf's root read-only, none of the variables that loosen it set, Bookshelf's root mounted read-only and its user, port and network the stack's | a podcast or cover address reaching the LAN, a page on any origin acting with a household member's session, its pages framed, its tokens signed with a key outside its database or the books rewritten | `validate.sh` reads the service |
| Audiobookshelf's sign-in through Authentik, with `gateway-admins` alone its administrators there, `AUDIOBOOKSHELF_ADMIN_USER` never beginning `sso-` and no existing account matched by name or email | a listener made an administrator, an Authentik user handed an account made here or a second account under the root's name | `audiobookshelf.sh --check` in the smoke test reads the settings, and `validate.sh` the name |
| A token in an Audiobookshelf address written to no access log | the token each cover, file and stream carries, which signs in as its account, kept in the Pi's log, its archive and Vector's archive there | the gateway's `validate.sh` routes each such request to `audiobookshelf-token`, which writes none |
| The provider's preshared key, where it gives one, from a root-owned file | a recording of today's tunnel read once Curve25519 falls to a quantum computer | `validate.sh`: the bind and no environment copy. Smoke test: the file is `.env`'s, root's and 0600, and a tunnel without one is noted |
| Lidarr's plugin folder an empty, read-only tmpfs | anything holding Lidarr's API key, Homarr, Unpackerr and Decluttarr among them, installing a plugin from GitHub that Lidarr would run, with the whole library writable, at its next start | `validate.sh` fails the tmpfs missing or writable |
| Tdarr's `auth` on, node key from `.env`, `admin` seeded with `TDARR_ADMIN_PASSWORD` and an older `admin` moved off the key by `firstrun.sh` | a first registration that makes whoever reaches Tdarr first its administrator, and everything holding the key signing in as `admin` | smoke test: its data API refuses anonymous calls, and `admin` with the key. `validate.sh` fails the password equal to the key |
| qui's account made by `qui-account.sh` before qui first serves anyone, through its own `create-user` on a one-off | its setup page making the one account for whoever opens it first: a container on `media_ingress` or `media_apps`, or anything on the Pi | smoke test: `/api/auth/check-setup` says none is required. Run with the page open, the script stopped qui and made the account, and setup was then refused |
| Seerr's setup, Jellystat's account and Dispatcharr's first administrator made by `firstrun.sh` from `.env`, straight after the `jellyfin` step | each setup handing its app to whoever opens it first: Seerr's owner holds its administrator key, and Jellystat's one account its Jellyfin key. Seerr sends each Jellyfin password typed at it to the address its first owner gave | smoke test: each app answers that its setup is done, and Seerr that it signs people in at this VM's Jellyfin. Run from empty, each was made as `.env` says, and a Seerr a stranger had claimed for a server of theirs was sent no password and failed (docs/records.md) |
| qui's configuration the repository's, read-only, whose External Programs allow list names only a path under `/dev/null` | anyone signed in to qui, or an automation, starting any program in its container, which runs whatever path its settings name while the list is empty | `validate.sh` reads the file, the mount and the command. Run, a program was refused as it was made and as it was started, and ran under the control's empty list |
| qui asks for nothing outside but Authentik, to sign people in: no release check, self-update, tracker icons or peer clients' logos, and a Host allowlist of `qbit.${DOMAIN}` and `VM_MEDIA_HOST`. Its one way out, the Pi's 443, is keyed to its fixed address on `media_ingress` | requests to api.autobrr.com, GitHub, raw.githubusercontent.com and each tracker's site. A page served under any other name, as a DNS rebinding needs | `validate.sh`. Run, another Host was answered 400, port or none, on `/health` as well |
| qui's session secret as root's file, `/etc/selfhost-media/qui_session_secret`, 0440 to the stack's group, which `host-prep.sh` writes from `.env` and qui reads through `QUI__SESSION_SECRET_FILE` | the key to every credential qui stores, qBittorrent's API key among them, read from its environment by whatever reads Podman's API, the gateway's Dozzle among them | `validate.sh` fails the secret in any container's environment and requires the read-only bind. Smoke test: the file root's, its group's and 0440, matching `.env`'s, older than the running qui and in no container's environment |
| Control server on loopback, with a role file | any container stopping the tunnel or reading its exit address | `validate.sh`: the address, the file's path (mounted read-only from `config/static/gluetun/auth.toml`), its one role (which grants the version alone) and no default role. Smoke test: `gluetun:8000` refused on `media_apps` |
| gluetun post-rules | FlareSolverr and Dispatcharr's Postgres, Valkey, uWSGI and Daphne, answering `media_apps` | smoke test, a probe per port, for each enabled profile |
| `cap_drop: ALL` on every service, plus what a run of its start showed it needs: six for the linuxserver images, five for Dispatcharr and Tdarr, four for Homarr and Profilarr, two for gluetun, none for Jellystat. `no-new-privileges` on all | raw sockets, on a shared bridge or in the namespace, a root process's reach over every file in its mounts, a swapped server list for the tunnel, and privilege gained after start | `validate.sh` holds each service to its set, gluetun's server list to its root-owned folder, and fails one without `no-new-privileges`. Each passed its health check under its set (docs/records.md, under capabilities) |
| Podman's AppArmor profile on every container, and that alone: `host-prep.sh` turns off Debian's profile for crun, which confines nothing and would stand beside it (`../docs/decisions.md`, Root's containers under Podman's AppArmor profile alone) | a mount, or a write to the kernel's settings under `/proc` and `/sys`, by whatever a compromised service still holds. Under the two profiles, a container's processes refused each other's signals, and a program running under one of the host's profiles as well | the health check, which the smoke test reads, fails a container with a process under any other label. `../tests/kernel.sh`, under Debian's own kernel (docs/records.md) |
| qBittorrent, Unpackerr and qui see `torrents/`. Jellyfin reads `media/` | the download side and the most exposed service damaging the library | `validate.sh` requires those mounts, and fails any other of `DATA_ROOT` on qBittorrent and Unpackerr, and one on Jellyfin that is writable or beyond `media/` |
| `CONFIG_ROOT` and each folder above an app's root's, group `PGID`, at 750, and both trees given their owners by file descriptor, never through a link | a container, `config-render` among them, or a process running as the stack's account putting a link where another service's folder is bound, so that service mounts any folder on the VM. `make reload` handing the link's target, `/etc` say, to that account | `validate.sh` fails a mount of one of those folders but `config-render`'s `rendered`, and of a folder whose parent the account owns. Smoke test: each of them root's at 750, and no app's folder a link. A link put in each tree as the account was passed by, with nothing changed through it (docs/records.md, under the config tree's owners) |
| `DATA_ROOT` root's at 2755, each folder in it that holds another root's and sticky at 3775, and each below those root's at 2775. Tdarr's `transcode/` hidden from every other service by `CONFIG_ROOT/.empty`, read-only | a container, or a process running as the stack's account, putting a link where another service's folder is bound. Tdarr's start then handing that account the folder the link names, `/etc` say, or any folder Tdarr mounts, through a link swapped in as it starts | `validate.sh` fails a mount of a folder `media_dirs` neither names nor holds, and a service but Tdarr seeing `transcode/`. Smoke test: each folder's owner and mode, and none a link. Run, a link put in the tree as the account was refused, and a race against Tdarr's start took `media` until `transcode/` was hidden (docs/records.md, under the data tree's owners) |
| Root reads and writes in an app's folder by file descriptor, never through a link: the keys the `env` and `firstrun` steps adopt, the files `seed.sh` compares with `.env`, Django's secret and the snapshots `restore.sh` puts back. A file is read only if it is a regular file of at most 64 MiB, and one is made only under a name that must not exist | a container putting a link or a FIFO where root reads or writes, so that root copies a host file into `.env`, a step hangs, or a host file is overwritten and its mode changed | Run, a link, a link in a folder's place, a FIFO and a link to `/dev/zero` were each refused with nothing read or changed through them, and plain files were read and made as before (docs/records.md, under root's reads and writes in the apps' folders). Each refusal stops its step, naming the path |
| Unpackerr's web server off, and no history on disk | an API on `media_apps` that reads and rewrites its configuration, the \*arrs' keys with it, and a new password in its log at every start | `validate.sh` reads both in the rendered configuration |
| Firewall compared live and at boot, not by file alone | a rule deleted from the running table reading as correct. A next boot that loads no table, or whose stop flushes netavark's | `firewall.sh --check`. Smoke test |
| Firewall values checked where they are applied | a port range, 53, a second Pi, a wide admin range or a Pi or resolver at an unspecified, loopback, link-local or reserved address, which `nft -c` accepts, reaching the ruleset through `make firewall`, which skips `validate.sh` | `firewall.sh` refuses them before it renders, `--check` included, by the rules `validate.sh` applies (`firewall_values` in `scripts/lib.sh`) |
| `.env` readable by its owner alone, mode 600 | every local account reading every secret in it, once a restore decrypted with a redirect, or a copy, has left it at the umask | `validate.sh` fails any other mode. The env step, which `make reload` runs before it, sets 600 again |

Every "smoke test" row was also run against a stand-in LAN and provider, and
each negative one was made to fail on purpose, but one: the probe of the
published ports from inside ran in a namespace standing for the VM, with
Docker's default bridge in `podman0`'s place. Each reading of the firewall's
shape by `validate.sh` above was made to fail by templates crafted against
it. docs/records.md holds what was run and what it showed.

## Why the apps keep their own logins

From the VM, the Pi is one address, and it stands for more than Traefik.
wg-easy masquerades every WireGuard peer to `PI_LAN_IP` before it reaches the
LAN, and Podman masquerades the Pi's containers. A peer that the gateway let
through could therefore open `http://192.168.0.22:8989` directly, and the VM
would see the same source as a request Traefik forwarded after Authentik
approved it.

So the forward-auth layer is not the only lock, and the admin apps keep
their own logins behind it: the gateway's peer drop closes the WireGuard
half, but every container on the Pi still arrives as `PI_LAN_IP`. The \*arrs
are fixed at Forms authentication, required for every address, by
environment variable. The setting cannot be relaxed in their UIs. Tdarr's
authentication is switched on the same way, with its internal node given the
API key it then needs.

With Forms required and no account, an \*arr's page admits no one, so
`downloads.sh` gives Prowlarr and each \*arr the login `ARR_USER` before
anyone opens them, and leaves alone one that exists. It does the same for
Profilarr, whose first visitor would otherwise make its one account. Bazarr
ships without a login, and with none hands its API key to anyone who opens it:
`downloads.sh` gives it the same login once the `firstrun` step has adopted
that key, and `make smoke` fails until it is done.

qBittorrent, Seerr, Jellyfin, Jellystat, autobrr, Dispatcharr, qui, Aurral
and Audiobookshelf have logins of their own, each made from `.env`.
autobrr's, qui's, Aurral's and Audiobookshelf's are made before any of the
four serves anyone, SABnzbd's is seeded
before its first start and slskd's comes from its rendered file. Jellyfin's
administrator is made as Jellyfin first starts. Seerr's owner and
Jellystat's and Dispatcharr's first accounts are made by the `firstrun`
step, which follows the `jellyfin` step, since Seerr's setup signs in as
Jellyfin's administrator and Jellystat's needs Jellyfin's key. Between the
`stack` step and it, minutes on a first install, each of those setups
answers whoever reaches it first. For Seerr that is anyone on the LAN or
WireGuard, through `chain-internal`, and for Jellystat and Dispatcharr
someone on an administrator's address signed in to Authentik, through
`chain-admin`, as well as any container that reaches them. `make smoke`
fails a setup still open. A Seerr claimed in those minutes for a Jellyfin
that is not this VM's is sent no password, and the step and `make smoke` both
fail it (docs/05-operations.md). Homarr signs its users in through Authentik
itself, as qui, Aurral and Audiobookshelf do once their clients' secrets
are derived here.
The gateway closes the gap from its side as well, by refusing WireGuard
peers everything on `VM_MEDIA_HOST`, SSH included, as on every other address
at home, so they reach the stack through Traefik and nothing else.

## Jellyfin's single sign-on

Jellyfin is the one app whose users are the household, on televisions as well
as browsers, and forward auth reaches browsers only. So it takes the
Authentik login itself, by the SSO plugin, and the gateway's Authentik
requires a second factor on every login.

- **The plugin is pinned by hash.** `jellyfin-sso.sh` downloads release
  4.0.0.4 and refuses it unless its SHA-256 matches the one recorded in the
  script. The plugin runs inside Jellyfin and decides who gets in, so a
  release that changed under the same tag must not load. Every run,
  `make smoke`'s included, hashes the assemblies in place as well, so one
  replaced or added after the install fails the check, and `make sso`
  installs the pinned build again. Jellyfin loads a plugin from every
  directory in its plugins directory, so `make smoke` also fails anything
  there but this plugin, Intro Skipper and what Jellyfin keeps itself, and
  leaves it in place.
- **Groups decide.** Members of `JELLYFIN_SSO_USER_GROUP` get an account, of
  `JELLYFIN_SSO_ADMIN_GROUP` an administrator's. Anyone else Authentik
  authenticates is refused, and no account is made. The groups come from the
  `groups` claim of Authentik's `profile` scope.
- **Accounts made this way refuse every password**, an empty one included, so
  they sign in through Authentik or not at all. Each names the plugin as its
  authentication provider, which Jellyfin does not have. The plugin means to
  set that, and a random password, itself, but on 10.11.11 and 12.2 both are
  lost as the account is made, and Jellyfin's own login then accepted it with
  an empty password. `jellyfin-sso.sh` therefore sets the plugin's default
  provider to the same name, which the plugin saves at every sign-in, and
  fails any `sso-` account without it (docs/decisions.md). Saving such an
  account on its user page in Jellyfin's dashboard, to rename it or change
  anything else there, writes Jellyfin's default provider back, and Jellyfin
  then takes the account's stored password until `make sso` or its next
  sign-in through Authentik. `make smoke` fails it every day meanwhile, under
  a new name too, because its link to Authentik stays. The plugin makes each
  account with no password at all, so `make sso` gives every linked account
  without one a random password, which signs out its devices once, and a save
  then leaves a password nobody knows. Jellyfin's API does not say which
  accounts have one, so `make sso` reads that from Jellyfin's database, and
  `make smoke` fails when it cannot. An account made since the last run has
  none yet, and saved, it takes an empty password, so `media-sso.timer` runs
  the same sealing every fifteen minutes (`jellyfin-sso.sh --seal`), and an
  account is without one for fifteen minutes at most. Run `make sso` after
  saving an account, rather than wait. A television or phone app signs in by
  Quick Connect: it shows a code, which its owner approves from a browser
  session Authentik opened.
- **One local administrator stays.** `JELLYFIN_ADMIN_USER`, which the
  `jellyfin` step makes in Jellyfin's first-run wizard, keeps its password,
  for the day Authentik is down: devices already signed in keep playing, but
  no new sign-in works until it is back. Make no other local accounts: someone
  new joins through the gateway's `make invite`, as an Authentik account that
  enrols a second factor first. `make smoke` fails a second local account, one
  that is not an administrator and one without a password. Janitorr's,
  `JANITORR_JELLYFIN_USER`, may be the second. The `jellyfin` step makes it
  hidden, able to delete media and refused downloads, sharing, live TV and
  control of other sessions. Its playback is off as well, which Jellyfin's
  apps honour and its stream endpoints do not, so its generated password, in
  `.env` and Janitorr's rendered configuration, guards the library as any
  account's does. Add no other provider on the plugin's page either: it would
  sign people in without Authentik, and `make smoke` fails it. Never name a
  local account `sso-` anything: single sign-on would sign the Authentik user
  of that name in as it, and `make smoke` fails one. Nor link the
  administrator to Authentik on the plugin's `/SSOViews/linking` page. Its
  next sign-in through Authentik marks it as the plugin's, so Jellyfin refuses
  its password, and sets its administrator right from that Authentik
  identity's groups, as at every sign-in, so it is no longer an administrator
  unless the identity is in `JELLYFIN_SSO_ADMIN_GROUP`. The API key gives both
  back (docs/05-operations.md, "Restoring the local administrator").
- **Jellyfin talks to Authentik directly.** The browser only carries the
  redirect. The code is exchanged server to server. Jellyfin's fixed
  `172.30.1.96` may therefore reach the Pi's 443, and no other container on
  `media_direct` can. Through Traefik that makes Jellyfin one more LAN
  client: it reaches `chain-internal` routes, which every LAN device already
  reaches, and nothing on `chain-admin`, whose range does not hold
  `VM_MEDIA_HOST`.

## Homarr's sign-in

Homarr is behind forward auth like the admin apps, and signs its users in
through Authentik itself as well, because it shows each person what their
groups allow and so has to know who they are.

- **Authentik alone.** `AUTH_PROVIDERS=oidc` leaves Homarr no password
  sign-in, and with it no invitation and no registration: Homarr refuses all
  three without its `credentials` provider
  (`packages/api/src/router/invite/checks.ts` at v2.17.1). `validate.sh`
  fails any other value, and a `_FILE` variable that would replace it as
  Homarr starts.
- **No board playground.** `validate.sh` fails `ENABLE_BOARD_DEBUG` set on,
  the switch that once served `/debug/board`, a page that replayed a board
  snapshot outside Homarr's session guard. The pinned release has neither the
  page nor the switch, and the check stays should a release bring them back.
- **No assistant.** Homarr seeds its assistant at every start that finds
  none, on and asking Homarr's own hosted model provider at `homarr.dev`,
  whatever `NO_EXTERNAL_CONNECTION` says, and offers every signed-in user a
  chat that would send it what they can read. Homarr has no way out to it
  from this VM, but the chat would be offered all the same. `homarr.sh`
  turns it off, and `make smoke` fails it on.
- **One local account, the script's.** `homarr-converge` is made on a
  one-off Homarr with `credentials` on, before the service starts on a
  database without it, as `homarr.sh` reads the database itself. The one-off
  publishes nothing, so for its minute only the VM and the containers on its
  two networks reach it. It is removed before the service starts. Its
  password is generated, used once to make the key and never stored. The
  key, `HOMARR_API_KEY`, is an administrator's credential that never meets
  Authentik: it is kept in `.env`, and reaches Homarr from anything that
  reaches port 7575, the VM and the Pi. Emptied, the next `make dashboard`
  resets the account's password through Homarr's own CLI and makes a new
  key, and the old one stops working.
- **Groups decide, boards hold the permissions.** Homarr takes each person's
  groups from the `groups` claim at every sign-in. `jellyfin-users` and
  `gateway-admins` may view the boards made for them, and `gateway-admins`
  hold the one permission any group holds: to act through every
  integration (`integration-interact-all`). A member removed from a group
  keeps its boards until their next sign-in, within the 12-hour session.
  An API key would outlast that, and Homarr's MCP endpoints make one from
  any session that consents on Homarr's page, so the gateway refuses them,
  and any request carrying a key, at `mediahub.${DOMAIN}`.
- **Homarr talks to Authentik directly** to exchange the sign-in's code, as
  Jellyfin does. Its fixed `172.30.2.75` may reach the Pi's 443, as qui's
  `172.30.2.76` may for qui's own sign-in, and no other container on
  `media_ingress` may. Each is one more LAN client through Traefik.
- **No custom widget.** A custom widget's HTTP source may ask any address
  Homarr can reach (#7120), as an integration's can. Only Homarr's `admin`
  permission makes one. Here only `credentials-admin` holds it, the group of
  the script's account alone, and the declaration makes none.
- **No grant on an integration.** `homarr.sh` grants nothing on any
  integration and refuses a declaration that would. Homarr up to v2.6.0
  counted a group's grant on an integration as everyone's, which let a
  household member pause every torrent through Homarr's API and a caller with
  no session read the download list. Since #7243 a grant counts for its
  group's members alone, as a run showed (docs/records.md), and the global
  permission of `gateway-admins`, which counts only for its members, is all
  the split needs. `homarr.sh` also refuses that permission for any other
  group, and a widget on qBittorrent, Prowlarr, Jellyfin or Seerr on a board
  anyone else views: whoever may view a board may query each integration on it
  through every widget Homarr has for its kind
  (`integration-query-permissions.ts`), so Jellyfin's would show every media
  user what everyone watches, and Seerr's everyone's requests. No group may
  send a request of its own through an integration's key
  (`integration.request`), which needs full access, held by `homarr-converge`
  alone.

## Dozzle's agent

With the `logs` profile, the gateway's Dozzle shows this VM's containers
through Dozzle's own agent, `media-dozzle-agent`, which serves it their list,
logs, stats, events and inspect on 7007. Three things keep that a window and
not a door.

**The pair.** The agent and the gateway's Dozzle authenticate each other with
one certificate pair: each presents it and trusts its certificate alone. The
gateway's `scripts/dozzle-pair.sh` makes it, and `.env` holds a copy as
`DOZZLE_AGENT_CERT` and `DOZZLE_AGENT_KEY`. `host-prep.sh` writes it out as
root's files in `/etc/selfhost-media/dozzle-pair/`, the key 0600, which the
agent binds read-only. Without both files Podman refuses to start the agent,
as it refuses any bind whose source is missing, which matters: Dozzle would
otherwise present the pair built into every copy of its image, which anyone
holds. A client without a certificate is refused with
"certificate required", and one with another pair with "unknown ca".

**The proxy.** With its own switches unset, the agent does whatever a hub
holding the pair asks of it: start, stop, remove, update, exec, attach and
prune. This one sets `DOZZLE_ENABLE_ACTIONS` and `DOZZLE_ENABLE_SHELL`
false, which `validate.sh` holds, and never sees Podman's socket either.
`dozzle-socket-proxy`, with no network and no capability, answers it on a
Unix socket only the two of them mount, under
`config/static/socket-proxy/dozzle-agent.cfg`. It serves the container list
and each container's json, logs and stats, as well as the event stream and
the API's ping, version and info. Everything else it answers 403. A hub with
actions and the shell turned on, holding the pair, was refused a stop, a
restart, a remove and an update here, and the container kept running. The
agent's own log names each such request, with the address of the hub that
made it, and here the proxy's refusal.

**The network.** The agent is on `media_ingress`, whose traffic out of the VM
the firewall drops, and 7007, like every published port, admits the Pi alone.
A hub sends its agents its notification rules and its Dozzle Cloud link. From
here the link reaches nothing, and a webhook, which Dozzle sends to any
private address, reaches only Homarr, Jellystat and qui beside it on
`media_ingress`, whose ports the Pi reaches already.

What it costs: inspect carries each container's environment, so every value
`.env` gives a container through it (the \*arrs' keys, qBittorrent's
password, the databases' passwords) travels to the gateway's Dozzle and sits
in its memory. Dozzle shows the names of those variables and never their
values while its shell is off, which the gateway's `validate.sh` holds, since
it asks no one to sign in and so gives every caller the shell's role. Whoever
runs code as that Dozzle, or as root on the Pi, could read them. Refusing
inspect instead left the agent logging an error on every container event and
showing no health, ports or mounts. The VPN's private key does not travel:
`host-prep.sh` writes it to `/etc/selfhost-media/wireguard_private_key`,
root's and 0600, which gluetun reads before its environment, so inspect shows
only that path. `validate.sh` fails the key in any container's environment,
and `make smoke` checks the file against `.env` and the running gluetun
against the file. Nor does qui's session secret, which `host-prep.sh` writes
to `/etc/selfhost-media/qui_session_secret` the same way, readable by the
stack's group, since qui runs as it.

It also widens who reads this VM's logs: whoever reaches the gateway's
Dozzle reads every container's logs here as it reads the Pi's, and can push
a notification rule the agent runs. The gateway keeps Dozzle on a network
only Traefik and its Uptime Kuma share, drops the Pi's own traffic to it,
and lets its own bridge reach the VMs' 7007 and 2375 and no internet, so
that is the gateway's administrators past `chain-admin`, its Kuma and root
on the Pi, and no Dozzle Cloud (the gateway's docs/03-security.md, "Dozzle's
network"). And one pair serves every agent the gateway dials, so the `.env`
of any VM running one, or root there, reads this VM's containers as well.
The gateway's docs/decisions.md decides both.

## Checking it from the LAN

The VM cannot test its own forward chain: it is the destination, and its own
connections are never forwarded. From any LAN machine that is not the Pi:

```bash
nc -vz -w3 192.168.0.22 8096    # Jellyfin: must time out
nc -vz -w3 192.168.0.22 8989    # Sonarr: must time out
nc -vz -w3 192.168.0.22 7575    # Homarr: must time out
nc -vz -w3 192.168.0.22 7007    # Dozzle's agent, with logs on: must time out
nc -vz -w3 192.168.0.22 22      # SSH: times out unless this machine is in ADMIN_SUBNET
ping -c2 -W2 192.168.0.22       # times out unless this machine is in ADMIN_SUBNET: Proxmox's firewall
curl -sI https://media.${DOMAIN} # through the Pi: 200 or 302
```

From a WireGuard peer all six must time out, SSH and ping included, and
`https://sonarr.${DOMAIN}` must answer 403, or, from a peer inside the
gateway's `WG_ADMIN_SUBNET`, ask for Authentik.

## What remains

- **Inside the namespace, loopback is shared.** Every member can reach every
  other member's loopback services: Dispatcharr's Valkey and Postgres,
  FlareSolverr's unauthenticated browser, qBittorrent's API. Splitting them
  means one gluetun per trust group, at the cost of a tunnel each. Recorded,
  not taken.
- **The gateway's Dozzle holds this VM's environment.** With `logs` on, the
  agent sends every container's environment to it, values included, as
  inspect returns them (section "Dozzle's agent" above). Recorded, not
  taken: refusing inspect breaks the agent's view of every container.
- **The namespace is only as trustworthy as gluetun.** gluetun holds
  `NET_ADMIN`. The VM's second kill switch is what keeps a compromised gluetun
  from leaking, and it cannot stop one from misrouting the tunnel itself.
- **Direct egress is anything public.** A compromised Jellyfin cannot reach
  the LAN, and can still reach the internet on any port. With root on the VM
  it would meet Proxmox's firewall, which holds it to the same. Restricting
  `media_direct` to 443 would break metadata providers and live TV sources
  that use other ports. A container run by hand on `podman0` has the same
  reach.
- **Through the Pi's 443 the VM is one more LAN client**, Proxmox's firewall
  or not: Traefik admits it to every route a LAN device reaches, each behind
  its own login or Authentik. The gateway's recovery tools are the exception:
  Traefik's dashboard, which has no login, and AdGuard and wg-easy, which ask
  for no second factor, refuse this VM by its address with a 418, which
  `make smoke` checks.
- **Proxmox's firewall is copied by hand.** Nothing on the VM may write to the
  host, so the host's file can lag `.env`. `make smoke` fails a lag that moves
  the Pi, the resolvers or the VM's address. A changed `ADMIN_SUBNET` shows as
  SSH refused.
- **Homarr answers its neighbours around nginx.** Its Next.js server on 3000
  and its websocket server on 3001 answer every container on `media_ingress`
  and `media_apps` directly, and its Valkey on 6379 relies on protected mode
  to refuse them. Those containers, gluetun's namespace among them, meet no
  forward auth on the way: they reach what Homarr answers with no session,
  which shows no board, since none is public, but lists apps and
  integrations by ID (docs/decisions.md).
- **qui can delete downloads.** With Local file access on, its orphan
  scan deletes what no torrent names under a torrent's save path, older than
  its grace period, once you confirm its preview. Its Auto-cleanup deletes
  the same without asking. An extract Unpackerr made, waiting for its \*arr,
  is such a file. Neither reaches the library, which qui does not mount.
- **Aurral's administrators read every source's key.** Aurral answers its
  administrator's settings with qBittorrent's password and the keys of
  Prowlarr, SABnzbd and slskd, as stored. Its administrators are
  `gateway-admins`, through Authentik, and `AURRAL_ADMIN_USER`.
- **Aurral signs people in itself.** Its route has no forward auth, as
  Jellyfin's has none, so its pages, sign-in and Subsonic API answer the LAN
  and every WireGuard peer behind Aurral's own login alone.
- **Aurral's key for slskd can restart it** or log it out of Soulseek, since
  slskd grants those with the download folder Aurral needs.
- **Audiobookshelf signs people in itself.** Its route has no forward auth,
  as Jellyfin's has none, so its pages, sign-in and API answer the LAN and
  every WireGuard peer behind Audiobookshelf's own login alone.
- **Audiobookshelf's password form shares one limit.** Once ten passwords
  fail in ten minutes, it refuses every password for the rest of that time,
  whoever typed them (server/utils/rateLimiterFactory.js at v3.0.1). Anyone
  on the LAN or WireGuard can so keep `AUDIOBOOKSHELF_ADMIN_USER` out of the
  form, and `make audiobooks` with it. Sign-in through Authentik is not
  counted.
- **Audiobookshelf's tokens outlast signing out.** A session's token is
  good for an hour and its refresh token for 30 days, and the phone apps
  hold both. Signing out ends the session and its refresh token, but a token
  already issued works until its hour is up (server/auth/TokenManager.js at
  v3.0.1). Turning an account off in Audiobookshelf, or removing it, ends
  both at once.
- **Images come from their publishers.** Every tag is exact, and a pin is
  moved by a decision (`make check-tags` reports drift). A publisher that
  re-pushes a tag is trusted to have pushed what it says.
