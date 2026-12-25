# Installing

## 1. The VM

A Debian 13 VM built as docs/01-proxmox.md describes, holding `VM_MEDIA_HOST`
on `LAN_IF`, with `DATA_ROOT`'s filesystem mounted.

Nothing more is installed by hand. `setup.sh`'s first step, `packages`,
installs every package the VM runs outside its containers, as
`../tools/host-packages.txt` lists them and the estate's
[docs/facts.md](../../docs/facts.md) shows them: Podman with netavark,
aardvark-dns, crun, conmon and catatonit, then nftables, Python with PyYAML,
curl, sudo, the guest agent, age, rclone and the rest. All but age are
Debian's own, each at least the release the list names and newer as
unattended-upgrades brings it, and age is built from its source at the
list's pin. `make reload` runs the step again, so a floor raised in the
repository reaches the VM at its next reload, and `make smoke` fails a
package below its floor. A VM on any release but Debian 13 (trixie) is
refused, as is one with Docker's engine.

The operator, the account that runs `setup.sh` and owns `.env`, needs sudo:
the stacks run under root's Podman, as systemd units, and each step that
touches them asks for root itself.

## 2. The gateway side

On the Pi, set the gateway's `VM_MEDIA_HOST` to this VM's address and its
`MEDIA_PROFILES` to a copy of `COMPOSE_PROFILES` here, then run `make reload`
there. The gateway ships its VMs' addresses empty, and while this one is empty
it routes nothing here and watches none of it (the gateway's
docs/08-proxmox.md, section 13). Once it is set, `media`, `qbit`, `prowlarr`,
`sonarr` and `radarr` are routed to `VM_MEDIA_HOST`, and AdGuard's
`*.${DOMAIN}` rewrite already sends every name to the Pi. AdGuard also
answers this VM, and no other device, `api.mullvad.net`, which the
household's lists refuse and the `vpn` step asks (the gateway's
docs/decisions.md, The media VM resolves the names its own scripts call).
The optional services have routes of their own in the gateway's
`config/templates/traefik/dynamic/media.yaml.tmpl`, and a route whose
service is not running answers 502. `DOMAIN` is the gateway's private zone:
none of these names resolve off the LAN or the tunnel, and none is
published. From outside the house, connect WireGuard first.

Check that the shared values agree. `VM_MEDIA_HOST`, `PI_LAN_IP`,
`ADMIN_SUBNET` and `DOMAIN` carry the same names in both directories' `.env`
and must hold the same values. `COMPOSE_PROFILES` here must equal
`MEDIA_PROFILES` there. With this directory beside the gateway's, the
gateway's `make validate` compares all of them and fails on a difference. It
also compares the ports and each monitor's service, profile and health path.
It holds Jellyfin's, Homarr's, qui's, Aurral's and Audiobookshelf's client
IDs and secrets to the ones the gateway declares, and Jellyfin's groups to
those its application admits.

Authentik already holds Jellyfin's side. The gateway's blueprints declare its
OpenID client, `jellyfin`, and the groups `jellyfin-users` and
`jellyfin-admins`, and the gateway's setup derived the client's secret,
`JELLYFIN_OIDC_CLIENT_SECRET`, from the seed below. Nothing is created in
Authentik by hand.

Authentik holds Homarr's side too, for the `homarr` profile. The OpenID client
`homarr` admits `jellyfin-users` and `gateway-admins`, and its secret,
`HOMARR_OIDC_CLIENT_SECRET`, comes from the same seed. The route
`mediahub.${DOMAIN}` is on `chain-household`, which every LAN device and
WireGuard peer reaches through Authentik.

The `logs` profile runs Dozzle's agent, through which the gateway's Dozzle
reads this VM's logs. The gateway's setup made the pair the two authenticate
each other with, as `DOZZLE_AGENT_CERT` and `DOZZLE_AGENT_KEY`, and its
`make dozzle-pair` makes one for a `.env` that holds none. `make env-import`
(section 3) brings both lines here. On the gateway, set
`DOZZLE_REMOTE_AGENTS` to this VM's address and port 7007, for example
`192.168.0.22:7007|media`, and add `logs` to its `MEDIA_PROFILES`. Its
`make validate` then compares the pair, the agent's release and its monitor,
and its `make smoke` asks the agent whether it accepts the pair.

Authentik holds qui's side as well, for the `qui` profile. Its OpenID client,
`qui`, admits `gateway-admins` alone, as every admin route's application does,
and its secret, `QUI_OIDC_CLIENT_SECRET`, comes from the same seed.
qBittorrent's route, `qbit.${DOMAIN}` on `chain-admin`, answers with qui
while qui answers its health check, and with qBittorrent's own page
otherwise.

Authentik holds Aurral's side too, for the `aurral` profile. Its OpenID
client, `aurral`, admits `jellyfin-users`, `jellyfin-admins` and
`gateway-admins`, and its secret, `AURRAL_OIDC_CLIENT_SECRET`, comes from
the same seed. Aurral's route, `music.${DOMAIN}` on `chain-internal`, has no
forward auth, as Jellyfin's has none, and refuses Aurral's onboarding to
everyone.

Authentik holds Audiobookshelf's side as well, for the `audiobooks` profile.
Its OpenID client, `audiobookshelf`, admits `jellyfin-users`,
`jellyfin-admins` and `gateway-admins`, and its secret,
`AUDIOBOOKSHELF_OIDC_CLIENT_SECRET`, comes from the same seed.
Audiobookshelf's route, `audiobooks.${DOMAIN}` on `chain-internal`, has no
forward auth, as Jellyfin's has none, and refuses Audiobookshelf's `/init`
to everyone.

**The seed is the one value the five share.** The gateway's setup made
`MEDIA_SSO_SEED` and derived each client's secret from it. `make env-import`
(section 3) brings it here as `SSO_SEED`, with `JELLYFIN_SSO_CLIENT_SECRET`,
`HOMARR_SSO_CLIENT_SECRET`, `QUI_SSO_CLIENT_SECRET`,
`AURRAL_SSO_CLIENT_SECRET` and `AUDIOBOOKSHELF_SSO_CLIENT_SECRET` as the
gateway holds them. Without it, the `env`
step derives each from the seed, the same values, and asks for the seed on a
terminal while `.env` lacks it (`../tools/sso-secret.py`). A
secret already set is kept, so an install from before the seed keeps the ones
copied by hand. With the seed empty, Jellyfin, qui, Aurral and
Audiobookshelf keep their own logins, and Homarr has none.

## 3. Configure and install

```bash
sudo mkdir -p /opt/selfhost && sudo chown "$USER": /opt/selfhost
git clone --filter=blob:none --sparse https://github.com/Jadocee/purple-coral.git /opt/selfhost
git -C /opt/selfhost sparse-checkout set media tools   # this VM's directory, and the scripts hosts share
```

Then, from the admin machine, which reaches both over SSH, bring the Pi's
values into this VM's `.env`:

```bash
ssh <you>@<the Pi> 'cd /opt/selfhost/gateway && make vm-env VM=media' |
  ssh <you>@<this VM> 'cd /opt/selfhost/media && make env-import'
```

`make env-import` makes `.env` from `.env.example` at mode 600, fills each
value this VM shares with the Pi and names each key it set, never a value
(`../tools/vm-env.py`). Run it again whenever one changes on the Pi, then
`make reload` here. A value empty on the Pi, such as `VM_MEDIA_HOST`
until it is set there, stays as `.env.example` gives it. Before the Pi is
installed, `cp .env.example .env && chmod 600 .env` stands in for it, and
those values are filled by hand.

```bash
cd /opt/selfhost/media
$EDITOR .env
```

Fill in the paths and the VPN section, and anything the Pi left as the
example gives it. Where `ADMIN_SSH_KEYS` is still empty, put your public key
in it as your `.pub` file holds it, ML-
DSA-44 with Ed25519, Ed25519, ECDSA or RSA of 3072 bits or more. The `host`
step adds it to your `authorized_keys`, then holds SSH to the estate's
policy, which admits keys alone (the gateway's docs/03-security.md, SSH on
every host). Without a key there, password logins stay on and `make smoke`
fails. Leave the secrets empty: the `env` step generates each one. With
Mullvad, leave `WIREGUARD_PRIVATE_KEY` and `WIREGUARD_ADDRESSES` empty too:
the `vpn` step asks for the account number and registers this VM as one of
the account's devices. With another provider, take both from its WireGuard
configuration generator. With no NVIDIA card passed through, take `ollama`
out of `COMPOSE_PROFILES` (docs/01-proxmox.md, section 3).

```bash
make setup
```

| Step | Runs as | What it does |
|---|---|---|
| `packages` | root | every package the VM runs outside its containers, Podman's among them, at or above its floor in `../tools/host-packages.txt`. It refuses a release other than Debian 13 (trixie) and a VM that still has Docker's engine, and runs again at each `make reload` |
| `preflight` | you | the tools, and that `LAN_IF` really holds `VM_MEDIA_HOST`, then `/dev/net/tun` |
| `env` | you | generates every empty secret, or adopts the one an app already holds: an \*arr's, qBittorrent's or SABnzbd's from its configuration. It derives each sign-in secret that is empty from `SSO_SEED` (section 2), asking for the seed on a terminal while `.env` holds none. It never replaces one bound to existing state |
| `vpn` | you | with `VPN_SERVICE_PROVIDER=mullvad` and no `WIREGUARD_PRIVATE_KEY`, a key made here by openssl, its public half registered through Mullvad's API as one of the account's devices, and the key with the device's IPv4 address written to `.env`. It asks for the account number on a terminal, or reads `MULLVAD_ACCOUNT` from the environment, and keeps it nowhere. A key already in `.env` is left alone. Then it fails a `SERVER_COUNTRIES` or `SERVER_CITIES` where Mullvad has no WireGuard relay, or none of its own while `OWNED_ONLY` is on, and a `WIREGUARD_ENDPOINT_PORT` its relays do not answer on, and notes when Mullvad's lists do not load. While AdGuard answers Mullvad's API with `0.0.0.0`, it says that the gateway's `VM_MEDIA_HOST` is not set to this VM (section 2). Once the account has changed, `./scripts/mullvad.sh --replace` registers a new key on it, writes it over the old and removes the old key's device where that account lists it, and `make reload` gives gluetun the new key. The gateway's `make proxmox-vm` runs it when the operator says the account has changed |
| `validate` | you | `scripts/validate.sh --install`, the same gate as `make validate`, printing only what fails |
| `storage` | root | the library disk, `MEDIA_DISK`, by default the one `proxmox-vm.sh --data-disk` attached: a blank disk partitioned and formatted, one already holding a filesystem labelled `media` taken as it is, and anything else refused untouched. Both are mounted by label from `/etc/fstab`, media at `DATA_ROOT` and backup at `BACKUP_DEST`'s parent. With no such disk it says so, and both stay on the VM's own disk (docs/01-proxmox.md, section 2) |
| `gpu` | root | the card passed through, `GPU`, found and written to `.env` when empty: for NVIDIA's, Debian's 550 driver built by DKMS, nouveau kept off it, NVIDIA's container toolkit at `../tools/host-packages.txt`'s pin and its `nvidia-cdi-refresh`, which writes the card's spec for Podman at each boot. For Intel's or AMD's, the firmware and the render node. Then the card's file in `COMPOSE_FILE`, or none with no card (docs/01-proxmox.md, section 3) |
| `host` | root | the account, the trees, Podman's settings and API socket, AppArmor's empty profile for crun turned off, the five networks and the secret files containers read: gluetun's key and its server list's folder, qui's session secret with `qui` on and the Dozzle agent's pair with `logs` on. Then the OS baseline, `../tools/host-baseline.sh`: unattended-upgrades for Debian's security suite and point updates, rebooting at `HOST_REBOOT_TIME` when they need it, sudo-rs as sudo once it reads the policy cleanly (`../tools/sudo-rs.sh`), su for the group `sudo` alone, the kernel's settings in `../tools/kernel-hardening.conf`, the journal kept on the disk and SSH, installed if missing and held to the estate's keys-only policy once an account that can sudo holds a key, which it asks for on a terminal |
| `firewall` | root | applies `table inet media`, then waits for you to type `keep` |
| `seed` | root | qBittorrent's account, key, binding and static forwarded port. Jellyfin's known proxy. With `usenet` on, SABnzbd's port and keys |
| `stack` | root | pulls the pinned images, and pulls or builds those made here. Before autobrr, Homarr or qui first serves anyone, it makes their accounts and Homarr's key, and it completes Aurral's onboarding before Aurral serves and makes Audiobookshelf's account before Audiobookshelf serves (steps 7, 10, 11, 13 and 14 below). Then it brings the units up, Janitorr's only once every key it reads is in `.env` (step 12 below), waits for every container and makes `AUTOBRR_API_KEY` as autobrr's account (step 11 below). The wait says every 30 seconds what it still waits for. A service that does not come up, or whose image cannot be had, is named, with the last lines it has logged, and costs itself alone ([docs/podman.md](../../docs/podman.md#running-and-restarting)) |
| `jellyfin` | root | Jellyfin's first run (step 4 below): on a Jellyfin whose wizard is not complete, the administrator, the metadata's country and language and the libraries Movies, Shows and Music. Then `JELLYFIN_API_KEY`, made as the administrator where `.env` holds none, Jellyfin refuses it or the step has just completed the wizard, and with `janitorr` on, Janitorr's own Jellyfin account (step 12 below) |
| `firstrun` | root | Seerr's setup and Jellystat's and Dispatcharr's first accounts, which would otherwise go to whoever opened each app first, and Tdarr's libraries (steps 6, 9 and 11 below). Then `SEERR_API_KEY`, `BAZARR_API_KEY` and `JELLYSTAT_API_KEY`, each adopted or made where `.env` holds none or the app refuses it, and Janitorr, started once every key it reads is in `.env` (step 12 below) |
| `downloads` | you | the download side from `config/static/downloads/downloads.yaml` (step 1 below): the login of Prowlarr and each \*arr that has none, qBittorrent's categories and working hours, each \*arr's root folder, client and release profiles, then Prowlarr's applications and FlareSolverr proxy, each tested as it is saved, and its indexers, each in place whatever its site answers. Each \*arr's Jellyfin connection follows once `JELLYFIN_API_KEY` exists (step 3 below). With their profiles on, it wires Profilarr, Seerr once its setup is done (step 6 below), Bazarr (step 8 below), qui (step 10 below), SABnzbd and slskd as well |
| `seeding` | you | sets qBittorrent's share limit through its API from `QBITTORRENT_SEED_RATIO`, by default 0, so each torrent stops as it completes, and while `seeding` is false, a queue that holds no completed torrent. It then fails what would break that, in qBittorrent's torrents, Prowlarr's indexers and, with `autobrr` on once `AUTOBRR_API_KEY` exists (step 11 below), autobrr's actions (docs/03-services.md, seeding) |
| `aurral` | root | with the `aurral` profile on, Aurral's sources through its API by `AURRAL_API_KEY`: qBittorrent and SABnzbd in the category `aurral`, Prowlarr, slskd and its Lidarr plugin, as their profiles allow, each tested through Aurral. Then yt-dlp's source, aurral.org's accounts and the local network bypass off (step 13 below) |
| `audiobooks` | root | with the `audiobooks` profile on, the library Books on Bookshelf's `/data/media/books`, scanned once as it is made, Audiobookshelf's sign-in through Authentik once `AUDIOBOOKSHELF_SSO_CLIENT_SECRET` is in `.env` and each book's cover and details kept in Audiobookshelf's own folder rather than beside the book (step 14 below) |
| `sso` | root | Jellyfin's sign-in through Authentik (step 5 below). It says it is skipping until `.env` holds the provider's client. Configured, it waits up to fifteen minutes (`SSO_WAIT`, in seconds) for the gateway's Authentik to answer, saying what stands in the way |
| `plugins` | root | Intro Skipper, Jellyfin's other pinned plugin: installed from its release only if it matches its pinned SHA-256, with Jellyfin restarted once, then read back from Jellyfin's API once `JELLYFIN_API_KEY` exists. `JELLYFIN_INTRO_SKIPPER=false` removes it. It fails anything in Jellyfin's plugins directory that is neither a pinned plugin nor Jellyfin's own, and removes none of it. It runs after `sso`, which installs the SSO plugin and replaces its previous version once its pin moves |
| `dashboard` | root | Homarr's groups, boards, permissions and integrations from `config/static/homarr/dashboard.yaml` (step 7 below). It says it is skipping with the `homarr` profile off. It waits up to `SSO_WAIT`, as `sso` does, for Authentik to answer Homarr |
| `transcode` | root | with `compose.gpu-nvidia.yaml`, proves every codec `JELLYFIN_HW_DECODE` and `JELLYFIN_HW_ENCODE` name on the card, inside Jellyfin's container, then sets Jellyfin to transcode on it once `JELLYFIN_API_KEY` exists (step 4 below). Without the NVIDIA file it says so and does nothing |
| `ollama` | root | with the `ollama` profile on, pulls the pinned model for the personal VM's Inbox Zero, 2.5 GB, saying each half minute how much has come. Then it makes `inbox-zero` of it and proves it answers on the card. With the profile off it says so and does nothing |
| `schedule` | root | the heal, backup, drill, smoke and health timers, once configured the off-box push and its check, and with Jellyfin's sign-in through Authentik on, `media-sso.timer` (step 5 below) |
| `backup` | root | the first archive, which `make smoke` and its daily timer look for. The timer's first is that night |

At the `firewall` step, open a second SSH session before typing `keep`: if the
new session cannot connect, let the 120 seconds run out and the previous table
comes back.

Then write Proxmox's firewall round the VM, as docs/01-proxmox.md section 6
says: `make proxmox-firewall` here prints the file. `make smoke` fails until it
is in force. The Pi's `make proxmox-vm` has done it already.

A step that fails stops the run, which exits 1 and names the command that
resumes from it, or the Pi's `make proxmox-vm` where that ran it. There are two
exceptions. The `stack` step fails for a service that does not come up or an
image that cannot be had, and the rest of the stack serves without it. It serves
without the steps from `jellyfin` to `ollama` as well, and most of those rest on
something outside the VM, such as Authentik, GitHub or a registry. So each says
why it failed, and the run goes on without it to the timers and the first
archive. Such a run exits 3, its bar short of full, and its last lines name each
step it went on without and what tries it again, such as `make sso`. `sudo make
smoke` fails until that step passes.

## 4. First run, app by app

The order below avoids doing anything twice. Every URL is the gateway's route,
from a machine in `ADMIN_SUBNET` or on WireGuard. Each admin route asks for an
Authentik session first and then for the app's own login.

1. **The download side** is wired by the `downloads` step from
   `config/static/downloads/downloads.yaml`, and `make downloads` puts it back
   whenever an app's UI has changed it (docs/03-services.md, downloads).
   Prowlarr and each \*arr get the login `ARR_USER` with `ARR_PASSWORD`: with
   Forms required and no account, their pages admit no one. qBittorrent gets
   the file names it never downloads and the categories `tv`, `movies`,
   `music` and `books`, each saving to `/data/torrents/<category>`, as well as
   `manual` for what Prowlarr's search page grabs. Each \*arr gets its root
   folder in `/data/media` and qBittorrent as its client, by qBittorrent's API
   key, in its own category. Prowlarr gets an application for each \*arr, its
   own qBittorrent client and the declared indexers, with the priorities and
   minimum seeders it hands every \*arr, as well as its FlareSolverr proxy
   with the `flaresolverr` profile on. With the `profilarr` profile on,
   Profilarr gets the login `ARR_USER` too, and syncs the declared quality
   profiles into Sonarr and Radarr daily (docs/03-services.md, Profilarr).
   Sign in at each \*arr's and Prowlarr's route as `ARR_USER`.
   `https://qbit.${DOMAIN}` answers with qui while qui runs (step 10 below),
   and otherwise with qBittorrent's own page, where you sign in as
   `QBITTORRENT_USER`. Leave qBittorrent's Seeding Limits, Torrent Queueing,
   alternative rate limits and their schedule alone: the `seeding` and
   `downloads` steps set them, and the next `make reload` would put them
   back (docs/03-services.md, seeding and working hours).
2. **Where downloads come from** is the household's choice, and what may
   lawfully be fetched stays the household's to judge. The file ships five
   public indexers chosen by reputation, so the chain can be tried from the
   first install (docs/03-services.md, where downloads come from). Among them
   is the Internet Archive, a library of films, television, music and books
   mostly in the public domain, which Prowlarr searches through the estate's
   own copy of its definition (docs/03-services.md, the Internet Archive's
   releases). One whose site does not answer is in place all the same, and
   Prowlarr asks it again by itself. Add another under `indexers:` by its
   Prowlarr definition's name, with any account in `.env` as `${NAME}`, then
   run `make downloads`. Nothing here seeds, by the household's rule
   (`seeding: false`), so `make validate` refuses a private tracker, where
   every download would be a hit-and-run. Joining one takes `seeding: true`,
   `private: true` and a `seed_ratio` or `seed_time` for it. Usenet, with the
   `usenet` profile on, needs the household's news provider in `.env`
   (`SABNZBD_SERVER_HOST` and its account) and an indexer with an account,
   declared with `usenet: true` as the file's own example shows. Soulseek,
   with the `soulseek` profile on, needs nothing: the `env` step makes slskd's
   account, and soularr searches for each album Lidarr wants once an artist is
   added there.
3. **Jellyfin in each \*arr** needs nothing by hand: the `jellyfin` step
   puts `JELLYFIN_API_KEY` in `.env` before the `downloads` step, which
   connects Jellyfin to Sonarr, Radarr and Lidarr, each tested against it, so
   a new import appears without a library scan.
4. **Jellyfin** at `https://media.${DOMAIN}` needs nothing by hand on a first
   install. Its wizard answers anyone until it is complete, so the `jellyfin`
   step, or `make jellyfin`, completes it as Jellyfin first starts. The one
   local administrator is `JELLYFIN_ADMIN_USER`, `admin` where empty, with
   `JELLYFIN_ADMIN_PASSWORD`, generated where empty, and the metadata follows
   `JELLYFIN_METADATA_COUNTRY` and `JELLYFIN_METADATA_LANGUAGE`. The step adds
   the libraries Movies, Shows and Music at `/data/media/movies`,
   `/data/media/tv` and `/data/media/music`, then makes `JELLYFIN_API_KEY` as
   the administrator. Keep that password in the password manager: the
   administrator is the way in while Authentik is down (docs/03-services.md).
   A Jellyfin whose wizard was completed by hand keeps its account, settings
   and libraries, and needs its administrator's name and password in `.env`
   only for a new key. The Pi is already a known proxy. With an Intel or AMD
   GPU, set Dashboard, Playback, Transcoding to VAAPI or QSV, with the device
   `/dev/dri/renderD128`. The `sso`, `plugins` and `transcode` steps use the
   key, as do each \*arr's connection, Janitorr and Homarr's widget. With the
   NVIDIA card, leave that page to the `transcode` step: it proves each codec
   in `.env` on the card and sets the page to match (docs/01-proxmox.md,
   section 3). Intro Skipper, from the `plugins` step,
   needs nothing here: it analyses each episode in the background, and by
   default every device then offers to skip intros and credits
   (docs/03-services.md).
5. **Single sign-on** follows from `SSO_SEED` (section 2): the `env` step
   derives `JELLYFIN_SSO_CLIENT_SECRET` from it, and the `sso` step, or
   `make sso`, installs the pinned plugin and restarts Jellyfin once. It then
   configures the provider, puts "Sign in with Authentik" on the login page,
   checks that Quick Connect is on and proves that Jellyfin can read
   Authentik's discovery document. While the gateway is still coming up, it
   waits for that for up to fifteen minutes, and says each minute what it is
   waiting on: a name that does not resolve, nothing listening, a certificate
   not yet issued, Authentik starting or Authentik without the `jellyfin`
   application the gateway's blueprints declare. A 403 refusal or a wrong
   issuer ends the wait at once, since waiting cannot fix either.

   People join by invitation: on the Pi, `make invite FOR=<name>` prints a
   link that works once and expires. Whoever opens it chooses a username and a
   password, or Apple, Google or GitHub where the gateway offers them, then
   enrols a passkey or TOTP. They land in `jellyfin-users` unless the link
   names other groups (the gateway's docs/01-install.md). To make someone a
   Jellyfin administrator as well, add them to `jellyfin-admins` in Authentik,
   under Directory, Groups. Sign in with the button: Authentik asks for the
   password, or hands over to the provider, then asks for the second factor.
   On a television or phone app, choose Quick Connect: the app shows a code.
   Approve it from the browser, in your user menu, Quick Connect. Someone in
   neither group is refused, the gateway's own `akadmin` included. The plugin
   makes each account with no password, and `media-sso.timer` gives it a
   random one within fifteen minutes of its first sign-in, as `make sso` does
   at once (docs/04-security.md).
6. **Seerr** (`requests`) at `https://requests.${DOMAIN}` needs nothing by
   hand. Its setup answers anyone on the LAN until it is done, so the
   `firstrun` step, or `make firstrun`, completes it straight after the
   `jellyfin` step (docs/04-security.md). It signs in to Jellyfin at
   `http://jellyfin:8096` as the local administrator, `JELLYFIN_ADMIN_USER`
   with `JELLYFIN_ADMIN_PASSWORD`, which makes that account Seerr's owner. It
   enables each film and series library Jellyfin holds, Movies and Shows, and
   adopts Seerr's key into `SEERR_API_KEY`. The `downloads` step then adds
   Radarr and Sonarr to Seerr with their root folders and the quality profile
   `downloads.yaml` names under `requests:`, 1080p Balanced as shipped, which
   Profilarr syncs. It then turns Seerr's local sign-in off, so the household
   signs in with Jellyfin by Quick Connect and every account still comes from
   Authentik. A Seerr set up by hand at this VM's Jellyfin keeps its owner and
   settings. One that names another Jellyfin fails the step, which sends it no
   password, as whoever set that would be sent each one typed at Seerr
   (docs/05-operations.md).
7. **Homarr** (`homarr`): add `homarr` to `COMPOSE_PROFILES`, then run
   `make reload`. The `env` step derives `HOMARR_SSO_CLIENT_SECRET` from
   `SSO_SEED` and makes `HOMARR_SECRET_ENCRYPTION_KEY`. The `firewall` step
   loads Homarr's exception (the Pi's 443 for Authentik) and waits for `keep`.
   The `stack` step makes Homarr's only local account, `homarr-converge`, and
   its key, `HOMARR_API_KEY`, on a one-off that publishes nothing, before
   Homarr serves anyone from its database. The `dashboard` step declares the
   rest. On the Pi, add `homarr` to the gateway's `MEDIA_PROFILES` and run
   `make reload` there, so Uptime Kuma watches it. Then open
   `https://mediahub.${DOMAIN}` from any LAN device or WireGuard peer.
   Authentik asks for the password and the second factor, and Homarr opens on
   the media board for `jellyfin-users` and on the admin board for
   `gateway-admins`. Authentik refuses anyone in neither group. Each board
   opens under the household's banner, the image beside the declaration that
   `header:` names. Nothing is set in Homarr's own UI: edit
   `config/static/homarr/dashboard.yaml`, or `custom.css` beside it for the
   look, then run `make dashboard` (docs/03-services.md, Homarr). Its `costs:`
   ship as `null`, so the media board's cost summary shows dashes until the
   household's figures are in. Its widgets for Jellyfin, Seerr, Jellystat,
   Bazarr and autobrr read the keys the install puts in `.env`.
8. **Bazarr** (`subtitles`) needs nothing by hand: the `firstrun` step adopts
   its key from its settings into `BAZARR_API_KEY`, and the `downloads` step
   then gives it the login `ARR_USER` and connects Sonarr and Radarr. It also
   sets the languages and providers `downloads.yaml` names, with a language
   profile for each new series and film. Bazarr ships with no login, and with
   none hands its key to anyone who opens it, which `make smoke` fails. Sign
   in at `https://bazarr.${DOMAIN}` as `ARR_USER`.
9. **Tdarr** (`tdarr`): the `firstrun` step adds the libraries Movies and
   Shows at `/data/media/movies` and `/data/media/tv`, with the transcode
   cache at `/temp`, while Tdarr holds none. Each takes the settings Tdarr's
   own page gives a new library, which neither scan nor watch it, so nothing
   is transcoded until a library is scanned, and then by the plugins Tdarr
   starts every library with. Choose each library's plugins or flow before its
   first scan. Sign in at `https://tdarr.${DOMAIN}` as `admin`, with
   `TDARR_ADMIN_PASSWORD` from `.env` as the password: Tdarr makes that
   account at its first start, and registers no one. An `admin` made before
   3.12.00 signed in with `TDARR_API_KEY`, and the step gives it
   `TDARR_ADMIN_PASSWORD` in the key's place. One whose password was changed
   in Tdarr is left as it is. The key keeps its access to the API, which the
   internal node, the `firstrun` step and `make smoke` use, and no longer
   signs in as `admin`.
10. **qui** (`qui`), qBittorrent's frontend at `https://qbit.${DOMAIN}`, needs
    nothing by hand. With `qui` in `COMPOSE_PROFILES`, as shipped, the `env`
    step makes `QUI_SESSION_SECRET` and `QUI_PASSWORD`. The `stack` step makes
    qui's one account, `QUI_USER`, on a one-off that publishes nothing, before
    qui first serves anyone: its setup page would make it for whoever opened
    it first. The `downloads` step then gives qui its instance: qBittorrent at
    `http://qbittorrent:8080` by `QBITTORRENT_API_KEY`, with Local Filesystem
    Access, since qui sees `/data/torrents` as qBittorrent does. Its Orphan
    Scan's grace is 1440 minutes with Auto-cleanup off, so an extract
    Unpackerr made is imported before a scan lists it (docs/03-services.md).
    With `SSO_SEED` in `.env`, the `env` step derives `QUI_SSO_CLIENT_SECRET`
    too, and qui signs administrators in through Authentik, with its password
    form hidden. Without it, sign in with `QUI_USER` and `QUI_PASSWORD`. A
    password changed in qui stays, and `make downloads` then leaves qui's
    instance as it is, saying so. On the Pi, `qui` in the gateway's
    `MEDIA_PROFILES` has Uptime Kuma watch it.
11. **The rest**, if enabled, needs nothing by hand either. Jellystat at
    `https://stats.${DOMAIN}` and Dispatcharr at `https://iptv.${DOMAIN}`
    would each give their first account to whoever opened them first, so the
    `firstrun` step makes both. Jellystat's is `JELLYSTAT_USER` with
    `JELLYSTAT_PASSWORD`, given Jellyfin at `http://jellyfin:8096` by a key of
    its own, and `JELLYSTAT_API_KEY` is made as that account. Dispatcharr's
    administrator is `DISPATCHARR_USER` with `DISPATCHARR_PASSWORD`. A
    password changed in either app stays, and belongs in `.env` too:
    `make firstrun` signs in with it. autobrr answers at its route with its
    one account, `AUTOBRR_USER` with `AUTOBRR_PASSWORD`, which the `stack`
    step makes before autobrr first serves anyone, as its onboarding would
    make it for whoever opened it first. The step then makes `AUTOBRR_API_KEY`
    as that account, named `estate`, with `filters:read`, `indexers:read`,
    `feeds:read` and `releases:read` and no more, and replaces one autobrr
    refuses or that lacks a scope. `make seeding` reads each action's seeding
    limits with it and fails without it (docs/03-services.md, seeding), and
    Homarr's widget reads autobrr's filters and release statistics. A password
    changed in autobrr stays, and belongs in `.env` too, or the next key
    cannot be made. Profilarr signs in as `ARR_USER`. docs/03-services.md
    lists every address one app is given for another, always a name and never
    `VM_MEDIA_HOST`, whose ports the VM's firewall keeps from every container.
12. **Janitorr** (`janitorr`) needs only its profile: add `janitorr` to
    `COMPOSE_PROFILES` and run `make reload`. The `env` step names its
    Jellyfin account `JANITORR_JELLYFIN_USER`, `janitorr` where empty, with a
    generated `JANITORR_JELLYFIN_PASSWORD`, and the `jellyfin` step makes the
    account, which may read and delete media and nothing more
    (docs/04-security.md). Janitorr reads `JELLYFIN_API_KEY`, and
    `SEERR_API_KEY` and `JELLYSTAT_API_KEY` with those profiles on, so the
    `stack` step holds it back until each is in `.env`, and the `firstrun`
    step then starts it. It starts in dry-run mode: read its log for a week
    before setting `JANITORR_DRY_RUN=false`.
13. **Aurral** (`aurral`), the household's music app at
    `https://music.${DOMAIN}`, needs nothing by hand. Add `aurral` to
    `COMPOSE_PROFILES` and run `make reload`. The `env` step makes
    `AURRAL_API_KEY`, `AURRAL_ADMIN_PASSWORD` and, for slskd,
    `AURRAL_SLSKD_API_KEY`, with `AURRAL_ADMIN_USER` `admin` and
    `AURRAL_SSO_CLIENT_ID` `aurral` where empty. The `stack` step completes
    Aurral's onboarding on a one-off that publishes nothing, before Aurral
    first serves anyone, as `AURRAL_ADMIN_USER`, since it would make an
    administrator of whoever completed it first. The `jellyfin` step adds
    Aurral's library, `/data/media/aurral`, to Jellyfin's Music library, and
    the `aurral` step gives Aurral its sources (docs/03-services.md). With
    `SSO_SEED` in `.env`, the `env` step derives `AURRAL_SSO_CLIENT_SECRET`,
    and the household signs in through Authentik: `gateway-admins` as
    Aurral's administrators, the media groups as listeners. Without it, sign
    in as `AURRAL_ADMIN_USER` with `AURRAL_ADMIN_PASSWORD`, which also works
    while Authentik is down. A password changed in Aurral stays. On the Pi,
    `aurral` in the gateway's `MEDIA_PROFILES` has Uptime Kuma watch it.
14. **Audiobookshelf** (`audiobooks`), the household's audiobook and ebook
    app at `https://audiobooks.${DOMAIN}`, needs nothing by hand. The
    profile is on in `.env.example`'s `COMPOSE_PROFILES`: on an older
    `.env`, add `audiobooks` and run `make reload`. The `env` step makes
    `AUDIOBOOKSHELF_ADMIN_PASSWORD`, with `AUDIOBOOKSHELF_ADMIN_USER`
    `admin` and `AUDIOBOOKSHELF_SSO_CLIENT_ID` `audiobookshelf` where empty.
    The `stack` step makes Audiobookshelf's root account,
    `AUDIOBOOKSHELF_ADMIN_USER`, on a one-off that publishes nothing,
    before Audiobookshelf first serves anyone, since it would make one for
    whoever asked first. The `audiobooks` step gives it the library Books,
    Bookshelf's `/data/media/books` read-only (docs/03-services.md). With
    `SSO_SEED` in `.env`, the `env` step derives
    `AUDIOBOOKSHELF_SSO_CLIENT_SECRET`, and the household signs in through
    Authentik, in the browser and in Audiobookshelf's phone apps:
    `gateway-admins` as its administrators, the media groups as listeners.
    Without it, sign in as `AUDIOBOOKSHELF_ADMIN_USER` with
    `AUDIOBOOKSHELF_ADMIN_PASSWORD`, which also works while Authentik is
    down. The `audiobooks` step signs in with that password, so one changed
    in Audiobookshelf goes in `.env` as well. On the Pi, `audiobooks` in the
    gateway's `MEDIA_PROFILES` has Uptime Kuma watch it.

Then run `make smoke`. From a LAN machine that is not the Pi, make the one
check the VM cannot make of itself (docs/04-security.md):

```bash
nc -vz -w3 192.168.0.22 8989     # must time out: only the Pi reaches the stack
```

## 5. Changing things later

Edit `.env`, then run `make reload`. It runs every step but `preflight` and
`backup`, in the install's order, and ends as the install does. It applies the
firewall only when what it would load differs from what is loaded or from what
the next boot would load, and restarts each unit the change touched. A change
to Podman's settings, which a new `DNS_SERVERS` makes, restarts every unit: a
container keeps the DNS servers it started with.

After a `git pull` that raises a floor in `../tools/host-packages.txt`,
`make reload` upgrades the package in its first step. Podman runs no daemon,
so a move of its packages leaves the containers running.

Every `up` that starts Unpackerr, Decluttarr, Janitorr, slskd or soularr
renders their configurations again, so switching a profile on or off updates
Decluttarr's and Unpackerr's lists with it, and a key or password changed in
`.env` reaches each that reads it. A reader whose configuration changed since
it started is restarted, and one whose configuration did not keeps running. A
profile switched off has its units stopped and removed by the stack step of
`make reload` or `make setup`, and by `make up`.
