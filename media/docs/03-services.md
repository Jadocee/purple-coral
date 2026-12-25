# Services

## Every service

| Service | Container | Port | Egress | Sees of DATA_ROOT |
|---|---|---|---|---|
| gluetun | `media-gluetun` | publishes the namespace's ports | the tunnel, and only it | none |
| qBittorrent | `media-qbittorrent` | 8080 | tunnel, bound to `wg0` | `torrents/` |
| SABnzbd | `media-sabnzbd` | 8085 | tunnel | `usenet/`, at `/data/usenet` |
| slskd | `media-slskd` | 5030 | tunnel | `soulseek/`, at `/data/soulseek` |
| Prowlarr | `media-prowlarr` | 9696 | tunnel | none |
| FlareSolverr | `media-flaresolverr` | 8191, loopback only | tunnel | none |
| Sonarr | `media-sonarr` | 8989 | tunnel | all of it but `transcode/`, at `/data` |
| Radarr | `media-radarr` | 7878 | tunnel | all of it but `transcode/`, at `/data` |
| Lidarr | `media-lidarr` | 8686 | tunnel | all of it but `transcode/`, at `/data` |
| Bookshelf | `media-bookshelf` | 8787 | tunnel | all of it but `transcode/`, at `/data` |
| Bazarr | `media-bazarr` | 6767 | tunnel | `media/` |
| autobrr | `media-autobrr` | 7474 | tunnel | none |
| Dispatcharr | `media-dispatcharr` | 9191 | tunnel | `recordings/`, at `/data/recordings` |
| Jellyfin | `media-jellyfin` | 8096 | internet only, and Authentik on the Pi's 443 | `media/`, read-only |
| Seerr | `media-seerr` | 5055 | internet only | none |
| Aurral | `media-aurral` | 3001 | internet only, and Authentik on the Pi's 443 | `media/aurral/`, `media/music/` read-only, `torrents/aurral/`, `usenet/complete/aurral/` and `soulseek/downloads/` |
| Audiobookshelf | `media-audiobookshelf` | 13378 | internet only, and Authentik on the Pi's 443 | `media/books/`, read-only |
| Profilarr | `media-profilarr` | 6868 | internet only | none |
| Tdarr | `media-tdarr` | 8265 | internet only | `media/` and `transcode/` |
| Jellystat | `media-jellystat` | 3000 | none | none |
| Homarr | `media-homarr` | 7575 | Authentik on the Pi's 443, nothing else | none |
| qui | `media-qui` | 7476 | Authentik on the Pi's 443, nothing else | `torrents/` |
| Dozzle's agent | `media-dozzle-agent` | 7007 | none | none |
| Ollama | `media-ollama` | 11434 | none | none |
| Unpackerr | `media-unpackerr` | none | none | `torrents/` |
| soularr | `media-soularr` | none | none | `soulseek/`, at `/data/soulseek` |
| Decluttarr | `media-decluttarr` | none | none | none |
| Janitorr | `media-janitorr` | none | none | all of it but `transcode/`, at `/data` |
| Jellystat's Postgres | `media-jellystat-db` | none | none, `media_db` only | none |
| Dispatcharr's Celery | `media-dispatcharr-celery` | none | tunnel | `recordings/`, at `/data/recordings` |
| Dispatcharr's Postgres | `media-dispatcharr-db` | 5432, loopback only | tunnel | none |
| Dispatcharr's Valkey | `media-dispatcharr-cache` | 6379, loopback only | tunnel | none |
| config-render | `media-config-render` | none | no network at all | none |
| the agent's socket proxy | `media-dozzle-socket-proxy` | none | no network at all | none |
| Ollama's pull | `media-ollama-pull`, while a pull runs | none | internet only | none |

"Tunnel" means gluetun's namespace. "Internet only" means `media_direct`:
anything public and DNS to `DNS_SERVERS`, but no other LAN address. "None"
means `media_ingress` or `media_apps`, from which nothing leaves the VM but
Homarr's and qui's sign-in, each from its fixed address to the Pi's 443.

## Reaching one service from another

Every service answers to its own name on `media_apps`, including the ones
inside gluetun's namespace, which gluetun carries as aliases, but six. Tdarr
is on `media_direct` alone, which nothing in the stack calls. Jellystat's
Postgres is on `media_db`, which only Jellystat reaches. Dozzle's agent and
Ollama are on `media_ingress` alone, which only the Pi calls. config-render
and the agent's socket proxy have no network. So `http://<service>:<port>` works from anywhere
in the stack, and is what every setting below uses unless noted. Never
`VM_MEDIA_HOST` and a published port: those are the Pi's way in, and the VM's
firewall drops a container's connection to one, which would otherwise reach
the app round the gateway's forward authentication (docs/04-security.md).

| From | To | Address |
|---|---|---|
| any \*arr | qBittorrent | `localhost:8080`: same namespace, no name lookup |
| Prowlarr | qBittorrent, for its search page's grabs | `localhost:8080`, in the category `manual`: set by `make downloads` |
| any \*arr, and Prowlarr | SABnzbd, for a Usenet release | `localhost:8085`, in the \*arr's category, Prowlarr's in `manual`: set by `make downloads` |
| soularr | Lidarr, slskd | `http://lidarr:8686`, `http://slskd:5030`, from its fixed `172.30.3.20`, the one address slskd takes its key from |
| Aurral | qBittorrent, Prowlarr, SABnzbd, slskd | `http://qbittorrent:8080`, `http://prowlarr:9696`, `http://sabnzbd:8085`, `http://slskd:5030`, slskd's key from Aurral's fixed `172.30.3.21` alone: set by `make aurral` |
| Aurral's Lidarr plugin | Lidarr | `http://lidarr:8686`, by `LIDARR_API_KEY`, its root folder `/data/media/music`: set by `make aurral` |
| Decluttarr | SABnzbd, with `usenet` on | `http://sabnzbd:8085`, rendered from `config/templates/decluttarr` |
| any \*arr | Jellyfin | `jellyfin:8096` |
| Prowlarr | an \*arr | `http://sonarr:8989`, and Prowlarr itself as `http://prowlarr:9696` |
| Prowlarr | FlareSolverr | `http://localhost:8191`: loopback is the only way in |
| Bazarr | Sonarr, Radarr | `localhost:8989`, `localhost:7878`: set by `make downloads` |
| autobrr | qBittorrent, Sonarr, Radarr | `localhost:8080`, `localhost:8989`, `localhost:7878`: same namespace |
| Profilarr | Sonarr, Radarr | `http://sonarr:8989`, `http://radarr:7878`: set by `make downloads` |
| Seerr | Jellyfin, Sonarr, Radarr | `jellyfin:8096`, `sonarr:8989`, `radarr:7878` |
| Jellystat | Jellyfin | `http://jellyfin:8096` |
| Jellyfin | Authentik, for sign-in | `https://auth.${DOMAIN}/application/o/jellyfin/`, through the Pi |
| Aurral | Authentik, for sign-in | `https://auth.${DOMAIN}/application/o/aurral/`, through the Pi, as Jellyfin does |
| Audiobookshelf | Authentik, for sign-in | `https://auth.${DOMAIN}/application/o/audiobookshelf/`, through the Pi, as Jellyfin does |
| Jellyfin | Dispatcharr's tuner and guide | `http://dispatcharr:9191` |
| Homarr | Sonarr, Radarr, Lidarr, Bookshelf, Prowlarr, qBittorrent, Bazarr, autobrr, Jellyfin, Seerr, Jellystat | `http://sonarr:8989`, `http://jellyfin:8096` and so on, each with its key from `.env`: set by `make dashboard` |
| Homarr | each app it shows, for its status dot | the path the app's own healthcheck asks, by name |
| Homarr | Authentik, for sign-in | `https://auth.${DOMAIN}/application/o/homarr/`, through the Pi: `extra_hosts` pins the name to `PI_LAN_IP` |
| qui | qBittorrent | `http://qbittorrent:8080`, with `QBITTORRENT_API_KEY`: set by `make downloads` |
| qui | Authentik, for sign-in | `https://auth.${DOMAIN}/application/o/qui/`, through the Pi: `extra_hosts` pins the name to `PI_LAN_IP` |
| Unpackerr, Decluttarr, Janitorr | everything | rendered for you from `config/templates/` |

The rendered configurations list only what their profiles enable: Decluttarr
warns about any client that does not answer, every cycle, so its list follows
`COMPOSE_PROFILES` rather than naming everything. Each one's download client
must be called `qBittorrent` in the \*arrs, which Decluttarr checks.

## Notes, service by service

**gluetun.** The WireGuard client and the namespace's firewall. DNS inside
the namespace goes to gluetun's own resolver on 127.0.0.1 and from there
over DNS over TLS through the tunnel. No network here has a name service, so
sibling names come from the hosts lines every member shares with gluetun,
each at its service's fixed address on `media_apps`. Its control server
listens on loopback only, and `config/static/gluetun/auth.toml` grants
nothing but the version route. `config/static/gluetun/post-rules.txt` keeps
Dispatcharr's internal servers and FlareSolverr off `media_apps`.

**Port forwarding.** Mullvad offers none. Everything still works, seeding
less. A provider with a static port (AirVPN): set `FIREWALL_VPN_INPUT_PORTS`
and `TORRENT_PORT` to it. qBittorrent takes it from its configuration file
only, so on a running stack `make reload` stops at its `seed` step until, with
qBittorrent stopped, `sudo ./scripts/seed.sh --converge` writes it there. A
provider with a dynamic one (ProtonVPN, PIA): set `VPN_PORT_FORWARDING=on`,
and gluetun hands each new port to qBittorrent through `qbittorrent-port.sh`
and qBittorrent's API key.

**qBittorrent 5.3.** Answers a login with 204 and no body, which Sonarr
4.0.20's client accepts (tested). Its API key (`QBITTORRENT_API_KEY`) opens
the API but not the web UI. It keeps its web UI's settings, the account and
key among them, in a `[WebUI]` section of their own, so an older release
started on its configuration starts without the account: going back is to
the archive from before the move. It keeps fifteen web sessions and drops
the least recently used, which the \*arrs and Decluttarr sign in again for.

**Downloads.** A request in Seerr, or a search in an \*arr, goes to
Prowlarr's indexers, which Prowlarr hands each \*arr as `<name> (Prowlarr)`.
The \*arr sends what it picks to qBittorrent in its category, signed in by
qBittorrent's API key, and qBittorrent files it under
`/data/torrents/<category>` by automatic torrent management, all of it
through gluetun's tunnel. The \*arr then imports it into its root folder in
`/data/media` by hardlink on the one filesystem. It removes the torrent once
qBittorrent stops it (seeding, below) and tells Jellyfin.
`config/static/downloads/downloads.yaml` declares the whole chain, including
Seerr's end of it, Profilarr's quality and Bazarr's subtitles.
`scripts/downloads.sh` holds it (docs/decisions.md). Prowlarr's own client
sends what its search page grabs to qBittorrent in `manual`, which no \*arr
imports.

**Where downloads come from** is `indexers:` in `downloads.yaml`, chosen by
reputation and each run on the pinned Prowlarr (docs/decisions.md): Nyaa,
its trusted uploads alone, Knaben, a search of the large public sites, 1337x
and EZTV among them, whose own pages Cloudflare keeps from Prowlarr, The
Pirate Bay, LimeTorrents and the Internet Archive. Each has a priority,
which orders releases that are otherwise equal, and each public index but
the archive asks at least three seeders of a release, which Prowlarr hands
the \*arrs, since nothing here seeds it back. YTS is left out: every profile
Profilarr syncs refuses its releases. Every \*arr holds each indexer that
carries its categories, one whose latest releases hold nothing for it
included. Prowlarr's definition files LimeTorrents' latest under Other, all
but a series', and what a search of it finds by category.

**An indexer whose site does not answer** stays in place, in Prowlarr and in
every \*arr, as does one whose site shows Prowlarr Cloudflare's page or
refuses the tunnel's address. Prowlarr leaves such a site alone, for a minute
after the first failure and a day at most after many, then asks it again by
itself at an \*arr's next search or RSS sync. So the indexer works once its
site does, with nothing to run. While Prowlarr leaves it alone,
`make downloads` names it last and `make smoke` notes it, and neither fails
for it. Between that and the next search neither knows of it, so the Test
button of Prowlarr's own page tells whether a site is back. What fails is what
can be mended here: an indexer that Prowlarr or an \*arr lacks or holds
otherwise than declared, one whose definition Prowlarr cannot read, and an
account or a setting its site refuses.

**What qBittorrent never downloads** is a file whose name matches
`excluded_files` in `downloads.yaml`: programs, scripts and shortcuts,
which no \*arr imports and which fakes on public indexers carry. It leaves
such a file unselected in every torrent. Decluttarr's bad-file job, once
`DECLUTTARR_TEST_RUN` is false, unselects every other file no \*arr
imports, and removes a torrent left with none or one its peers cannot
complete. With the `unpack` profile on, it keeps archives for Unpackerr.
It signs in by qBittorrent's API key, and as it starts, test mode or not,
turns on qBittorrent's Keep unselected files in ".unwanted" folder.

**The Internet Archive's releases** reach the \*arrs through the estate's
copy of Prowlarr's definition (`config/static/prowlarr`), which Prowlarr
reads from a directory mounted read-only. Each release's title ends with the
quality its item holds, `[WEBRip]` for a film or a series unless the title
names a source, `[FLAC]`, `[FLAC 24bit]` or `[MP3 VBR V2]` for music,
`[EPUB]`, `[MOBI]` or `[PDF]` for a book. A book's title leads with its
author. A book's or an album's search looks for the title in the archive's
titles and the author or artist among its creators. Each \*arr refuses a
release from it that holds `trailer` or `teaser`, by a release profile given
for that indexer alone.

**Seeding.** None, by the household's rule: `seeding: false` in
`downloads.yaml`, which `make validate` holds to a `QBITTORRENT_SEED_RATIO`
of 0. It also refuses a private indexer (since each requires seeding) and an
indexer's seed limit. `QBITTORRENT_SEED_RATIO=0` gives qBittorrent one share
limit, a ratio of 0, with the action Stop, matched as any, its default, so
each torrent stops the moment it completes. Its queue holds no completed
torrent either, so libtorrent pauses each as it completes, before the share
limit stops it. Sonarr and Radarr then find it complete and past its limit:
they import it by moving the file, a rename on the one filesystem, and, with
Remove Completed on as it is by default, remove the torrent and whatever is
left of it. A ratio of 1 would seed each torrent until it had uploaded its
own size. Empty seeds without limit. `make seeding` applies a change and
`make smoke` compares it daily. On a running install, the queue pauses
whatever was seeding at once and the share limit stops it within ten
seconds. The \*arrs then remove the torrents they grabbed, and the library
keeps its hardlinked copies.

- **No torrent seeds on.** With the ratio at 0, the check fails while a
  torrent seeds on: by a ratio limit of its own or its category's, such as
  the Seed Ratio an indexer hands it or an autobrr action's Ratio limit, by
  a share limit action of Enable super seeding, which keeps a torrent
  seeding once it reaches a limit, or by a time limit matched as all, which
  keeps it seeding until that time too. `make seeding` holds the global
  matching at any. It fails too while an enabled indexer in Prowlarr has a
  Seed Ratio, which the \*arrs would hand each of its torrents, or is
  private. With `seeding: true`, only a torrent not marked private fails,
  since anyone can join its swarm, and only a public indexer's Seed Ratio.
  A semi-private indexer's is noted then, and so is a private tracker's
  torrent that seeds on.
- **The queue holds no seed** while `seeding` is false. `make seeding` turns
  off every place a completed torrent could take in qBittorrent's queue,
  and counts slow torrents, so even a torrent whose own limits would seed
  it stays paused until the share limit stops it. With `seeding: true`, it
  gives the queue qBittorrent's default of three places back.
- **Private trackers**, only with `seeding: true`, count seeding against the
  account, and a torrent that stops as it completes is a hit-and-run. Give
  each private indexer a Seed Ratio in Prowlarr (Indexers, edit), and a Seed
  Time too to stop at whichever comes first. Prowlarr syncs both to the
  \*arrs, which hand them to qBittorrent with each torrent, and that torrent
  seeds to them. A Seed Time alone is not enough, since a blank ratio falls
  back to the global 0, and `make seeding` fails while an enabled private
  indexer has no Seed Ratio. While `seeding` is false, it fails an enabled
  private indexer outright.
- **autobrr** pushes straight to qBittorrent with the limits in each
  action's Limits. While `seeding` is false, `make seeding` fails an action
  that takes a private tracker's releases, and a qBittorrent action with a
  Ratio limit. With `seeding: true`, give every action for a private tracker
  a Ratio limit at least the Seed Ratio its indexer has in Prowlarr. A Ratio
  limit of 0, which autobrr's form calls no limit, sends none: the torrent
  takes its category's limit in qBittorrent, or the global 0, and stops as
  it completes. A Seed time limit stops the torrent too, at whichever comes
  first, and so does a time limit on its category: leave the action's at 0
  unless the indexer in Prowlarr has a Seed Time, and then make it no
  shorter, nor shorter than a longer Pack Seed Time. Prowlarr gives the Pack
  Seed Time only to Sonarr, for season packs, and Lidarr, for discographies,
  but nothing in an action says whether it takes packs, so the check holds
  every action to it, a film's too. With the `autobrr` profile on,
  `make seeding` reads autobrr's enabled filters through `AUTOBRR_API_KEY`,
  which the stack step makes in autobrr (docs/02-install.md, section 4,
  step 11), and fails an action that would stop a private tracker's
  torrent short of that Seed Ratio or Seed Time, by its own limits or its
  category's, or, for a tracker Prowlarr does not have, as it completes. A
  Category holding a template, such as `{{ .Indexer }}`, is judged by the
  lowest limit any category, or the global one, would give it. It finds the
  tracker in Prowlarr by its address, or for a Torznab feed read through
  Prowlarr, by the indexer number in the feed's URL. An action that hands
  the release to an \*arr instead is noted, not judged: Sonarr applies the
  Seed Ratio of its indexer named as the autobrr indexer's External
  Identifier, `<name> (Prowlarr)` for one synced from Prowlarr, and with no
  such indexer, none. Radarr and Lidarr were not read, and are presumed the
  same.
- **A force-started torrent** ignores every share limit and the queue. Keep
  the \*arrs' qBittorrent client at Initial State "Started". The check fails
  while one seeds.
- **The time limits stay off**, and are switched off again if set in
  qBittorrent's options. The \*arrs pass only what an indexer sets, and never
  the inactive-seeding limit, so a global time limit would cut a private
  tracker's seeding short whatever its indexer says.
- Uploading while a torrent downloads is how BitTorrent trades pieces, not
  seeding. It is capped through the working hours alone, since a cap at all
  hours would slow every download.

**Working hours.** On weekdays from 08:30 to 19:00, by `TZ`, qBittorrent
keeps to its alternative speed limits, so the work network's calls and
tunnels keep the line: 250 KiB/s up and 2500 KiB/s down, about 2 and
20 Mb/s. qBittorrent's own scheduler switches them on and off.
`make downloads` sets the hours from `working_hours` in `downloads.yaml`,
and the limits from `QBITTORRENT_WORK_UP_LIMIT` and
`QBITTORRENT_WORK_DOWN_LIMIT` in `.env`, in KiB/s as qBittorrent's options
show them. Outside the hours, its global limits hold, none by default.

- Size the limits from the line's measured speed, leaving the work network
  most of the upstream. One Mb/s is about 122 KiB/s.
- Empty a limit to leave that way uncapped: an empty
  `QBITTORRENT_WORK_DOWN_LIMIT` caps upload alone. Empty both to lift the
  cap and keep the hours.
- `days` is `every_day`, `weekdays`, `weekends` or one day's name, such as
  `friday`. Quote `from` and `to`, and keep `from` the earlier: the hours
  cannot span midnight.
- A switch of the limits by hand, in qBittorrent's page or qui, holds until
  the hours next begin or end. `make downloads` puts it back, and
  `make smoke` notes it.
- Deleting the block leaves the scheduler as it is. Turn the schedule off
  in qBittorrent's options too, under Speed.
- Only qBittorrent is capped. SABnzbd, slskd and the rest keep their own
  speeds.

**qui**, with the `qui` profile, is autobrr's web interface for qBittorrent
and the household's frontend for it: the gateway's `qbit.${DOMAIN}` answers
with qui while qui answers its health check, and with qBittorrent's own page
otherwise. It is quicker than qBittorrent's own on a long list, with saved
filters, bulk edits, automations and backups of the torrent list. It also
edits qBittorrent's preferences, RSS and speed limits.

It has one account, which its setup page would make for whoever opened it
first, so `scripts/qui-account.sh` makes it before qui first serves anyone,
as `QUI_USER` with `QUI_PASSWORD`, through qui's own `create-user` on a
one-off, and `make smoke` fails while the page is open. `make downloads`
signs in as it and gives qui its instance, `qui:` in
`config/static/downloads/downloads.yaml`: qBittorrent at
`http://qbittorrent:8080` by `QBITTORRENT_API_KEY`, with Local Filesystem
Access and the orphan scan's grace and auto-cleanup, which `make smoke` then
compares. qui keeps the key in its database, encrypted with
`QUI_SESSION_SECRET`.

With `QUI_SSO_CLIENT_SECRET` set, derived from `SSO_SEED` as the gateway's
`QUI_OIDC_CLIENT_SECRET` is, qui signs people in through Authentik's client
`qui`, which admits `gateway-admins` alone, and hides its password form:
every way in passes the gateway's forward auth first, which needs Authentik
anyway. The form only hides, so `make downloads` still signs in with the
password.

Its session secret reaches it as a file `host-prep.sh` writes from `.env`,
`/etc/selfhost-media/qui_session_secret`, root's and readable by the stack's
group, never through its environment, which inspect hands to whoever reads
Podman's API. On `media_ingress` and `media_apps` it has no way out but its
sign-in's, to Authentik from its fixed address, and the stack turns off what
it would fetch: its release check from api.autobrr.com, its self-update from
GitHub and each tracker's icon from the tracker's site. Its configuration
file is the repository's `config/static/qui/config.toml`, read-only, whose
allow list names nothing that can exist, so its External Programs start
nothing, by hand or from an automation. `make validate` holds all of it.

It sees qBittorrent's downloads, `torrents/`, at qBittorrent's own path,
`/data/torrents`, and nothing else of `DATA_ROOT`, so its Local Filesystem
Access works for the instance: orphan scan, hardlink cross-seeding, file
downloads and MediaInfo. Orphan scan lists the files under a torrent's save
path that no torrent names, older than its grace period, and deletes them
once you confirm the preview. Unpackerr's extracts are such files until their
\*arr imports them, so the declaration keeps its Auto-cleanup off, which
deletes without the preview, and its grace period at a day, where qui's own
is ten minutes. Whatever qui does to a torrent it does through
qBittorrent's API, and `make smoke` judges what it changes, a share limit or
a forced start, as it judges any other client's (seeding, above).

**SABnzbd** is every \*arr's Usenet client, with the `usenet` profile on.
The image gives it a host and no port, so it listens where `sabnzbd.ini`
says, and its default, 8080, is qBittorrent's in the namespace they share:
`seed.sh` writes the file before its first start, port 8085, its keys from
`.env`, `ARR_USER`'s login and the Pi as the one proxy whose
`X-Forwarded-For` it believes, and `make downloads` converges the rest
(`config/static/downloads/downloads.yaml`, `usenet:`). It downloads nothing
until `.env` names the household's news provider, `SABNZBD_SERVER_HOST`
with its port, account and connections, always over TLS with the
certificate checked strictly. A provider that does not answer is noted, since
SABnzbd asks it again by itself, while an account it refuses or a certificate
that is not trusted fails `make smoke`. A download holding a file whose
extension `excluded_files` names fails. A Usenet indexer needs an account, and
is declared with `usenet: true` (the file's own example). While its site does
not answer, Prowlarr holds it switched off, and `make downloads` switches it
on once it does.

**slskd** is the Soulseek client, with the `soulseek` profile on. Its
configuration is `config/templates/slskd/slskd.yml.tmpl`, rendered and
mounted read-only, so its web interface changes neither its settings nor
files on disk: a setting changes in the template, then `make reload`. It
shares nothing, by the household's rule, and some peers refuse a user who
shares nothing. No peer can reach its listener through the tunnel, which
forwards it no port, so it reaches only peers that accept connections, or
through Soulseek's server those that ask. Its account,
`SLSKD_SOULSEEK_USERNAME`, is made at its first login with the generated
`SLSKD_SOULSEEK_PASSWORD`. `make smoke` fails once Soulseek's server refuses
that account, and notes a server that does not answer, which slskd asks again
by itself.

**soularr** searches Soulseek through slskd every five minutes for the
albums Lidarr wants, a page of the wanted list at a time, fetches the files
of one audio type, files them in a folder named for the artist, album and
year, and has Lidarr import them. It takes the types Lidarr's profile for
music imports: `mp3 320`, then any MP3, under `Standard`. To fetch FLAC,
give Lidarr's root folder `Lossless` in `downloads.yaml` and soularr's
template `flac` together, which `make validate` holds together. Its web
interface, which would hand anyone its configuration and both keys, is off.
An album it could not import waits in
`/data/soulseek/downloads/failed_imports`.

**Aurral**, with the `aurral` profile, is the household's music app at
`music.${DOMAIN}`: discovery that gives a reason for each artist it
suggests, requests, playlists that fetch their own tracks, a player and a
Subsonic API at `/rest` for phone and desktop players. Its library is
`/data/media/aurral`, where it keeps what it downloads, and it plays
Lidarr's root, `/data/media/music`, in place, never writing it. The
`jellyfin` step adds Aurral's folder to the Jellyfin library that holds
Lidarr's, so Jellyfin plays both.

- **Its account.** Until its onboarding is done, Aurral makes an
  administrator of whoever completes it first, and its folder browser
  answers anyone. So `scripts/aurral.sh --onboard` completes it before
  Aurral first serves anyone, on a one-off that publishes no port: the
  account `AURRAL_ADMIN_USER` with `AURRAL_ADMIN_PASSWORD`, the library,
  Lidarr's root read-only and no sign-in skipped for the local network.
  `make up`, `make restart`, `make update` and the `stack` step run it. A
  database whose onboarding is done is left alone, its account and password
  with it. The gateway refuses `/api/onboarding` to everyone at
  `music.${DOMAIN}`, and `make smoke` fails while Aurral offers it.
- **Where it downloads from.** `make aurral`, and the `aurral` step, give it
  its sources through its API, by `AURRAL_API_KEY`: qBittorrent with
  `QBITTORRENT_USER`'s login in the category `aurral`, Prowlarr to search,
  SABnzbd in the category `aurral` with the `usenet` profile and slskd with
  the `soulseek` profile. With the `music` profile, its Lidarr plugin hands
  Lidarr an artist or album to grab and file, and Aurral plays it from
  Lidarr's root. Each source is tested through Aurral, as its own Test
  buttons do, and `make smoke` compares all of it daily. Aurral moves each
  finished download into its library, a copy and a delete across its mounts,
  and removes from a client only what it grabbed itself. Its yt-dlp source
  is off, so nothing comes from YouTube.
- **slskd's key for it**, `AURRAL_SLSKD_API_KEY`, is an administrator's,
  taken from Aurral's fixed address alone: slskd names its download folder
  to that role alone, and without it Aurral cannot find an album it fetched
  (docs/decisions.md). slskd not yet logged in to Soulseek, as at its first
  start, is a note in `make aurral` and `make smoke`, not a failure:
  Aurral's Soulseek downloads wait for it.
- **Sign-in** is through Authentik's client `aurral`, once
  `AURRAL_SSO_CLIENT_SECRET` holds the gateway's
  `AURRAL_OIDC_CLIENT_SECRET`, which the `env` step derives from `SSO_SEED`.
  The client admits `jellyfin-users`, `jellyfin-admins` and
  `gateway-admins`, and Aurral makes `gateway-admins` its administrators,
  reading the groups again at each sign-in. Signing out opens Authentik's
  page for the client, which offers to end the PurpleCoral session as well
  (docs/records.md, Aurral's sign-in through Authentik). Its password form
  stays, for `AURRAL_ADMIN_USER`, who can still sign in while Authentik is
  down. The
  route has no forward auth, as Jellyfin's has none, so Aurral's own apps
  and Subsonic players reach it with Aurral's credentials.
- **What it reaches.** The internet, from `media_direct`, for the artist and
  album data its discovery reads. Its covers come through caa.aurral.org, a
  cache its author runs in front of the Cover Art Archive, for the server and
  the browser alike, and from coverartarchive.org when that fails. Authentik on the Pi's 443, from its fixed
  `172.30.1.97`. The stack's services by name on `media_apps`. Not
  aurral.org's accounts, whose relay would reach Aurral past the gateway:
  `make aurral` turns them off. Its API answers a page from
  `music.${DOMAIN}` alone (`AURRAL_APP_ORIGIN`), not the hosted player at
  music.aurral.org. Its image is upstream's without cloudflared
  (images/aurral), so a share link opens no tunnel around the gateway, and
  `make smoke` fails while the program is there. Its Subsonic API answers
  429 to an address after ten wrong passwords in a quarter hour, as its
  sign-in does. Its folder browser opens nothing outside `/data`.
- **Jellyfin's play history** is not imported. Aurral reads it through
  Jellyfin's Playback Reporting plugin, and Jellyfin here runs no plugin but
  its two pinned ones (below), so Aurral learns the household's taste from
  its own plays.

**Audiobookshelf**, with the `audiobooks` profile, is the household's
audiobook and ebook app at `audiobooks.${DOMAIN}`, with phone apps that keep
each listener's place and download books to play offline. It reads
Bookshelf's root, `/data/media/books`, read-only, and its own watcher picks
up what Bookshelf files there.

- **Its account.** While it has none, Audiobookshelf's `/init` makes a root
  account for whoever asks. So `scripts/audiobookshelf.sh --init` makes it
  before Audiobookshelf first serves anyone, on a one-off that publishes no
  port: `AUDIOBOOKSHELF_ADMIN_USER` with `AUDIOBOOKSHELF_ADMIN_PASSWORD`.
  `make up`, `make restart`, `make update` and the `stack` step run it. A
  database that holds a root account is left alone, its password with it.
  The gateway refuses `/init` to everyone at `audiobooks.${DOMAIN}`, and
  `make smoke` fails while Audiobookshelf has no account.
- **Its library and its settings.** `make audiobooks`, and the `audiobooks`
  step, sign in as `AUDIOBOOKSHELF_ADMIN_USER` and make the library Books on
  `/data/media/books`, scanning it once, unless a library already holds
  that folder. They keep each book's cover and details under
  Audiobookshelf's own `/metadata`, never beside the book, and give it its
  sign-in. `make smoke` compares all of it daily.
- **Sign-in** is through Authentik's client `audiobookshelf`, once
  `AUDIOBOOKSHELF_SSO_CLIENT_SECRET` holds the gateway's
  `AUDIOBOOKSHELF_OIDC_CLIENT_SECRET`, which the `env` step derives from
  `SSO_SEED`. The client admits `jellyfin-users`, `jellyfin-admins` and
  `gateway-admins`, and its claim `audiobookshelf_role` makes
  `gateway-admins` Audiobookshelf's administrators and the media groups its
  users, read again at each sign-in. Each account it makes is named by the
  Authentik username with `sso-` before it, so `AUDIOBOOKSHELF_ADMIN_USER`
  may not begin `sso-`. The phone apps sign in through Authentik too,
  returning to the app by `audiobookshelf://oauth`. Its password form
  stays, for `AUDIOBOOKSHELF_ADMIN_USER`, who can still sign in while
  Authentik is down. An account Authentik made has no password, and the
  form refuses it. The route has no forward auth, as Jellyfin's has none, so
  the phone apps reach it with Audiobookshelf's own sessions.
- **Tokens in its addresses.** Its web client and phone apps put the
  session's token in the address of each cover, file and stream they fetch.
  On the Pi, the router `audiobookshelf-token` takes each request with a
  token in its query and writes no access log, so no token reaches the log
  or its copies.
- **What it reaches.** The internet, from `media_direct`, for covers and
  book details. Authentik on the Pi's 443, from its fixed `172.30.1.98`.
  Nothing on `media_apps`, so Homarr shows its tile without a status dot,
  and Uptime Kuma on the Pi watches it instead. Its image is upstream's with
  the web client built for the root of its host (images/audiobookshelf), so
  its root is read-only. `make validate` fails while its service sets any
  variable that loosens its requests or its sign-in: `ALLOW_CORS`,
  `ALLOW_IFRAME`, `EXP_PROXY_SUPPORT`, `DISABLE_SSRF_REQUEST_FILTER`,
  `SSRF_REQUEST_FILTER_WHITELIST`, `JWT_SECRET_KEY` or `USE_X_ACCEL`, or a
  `ROUTER_BASE_PATH` that is not empty.

**Bookshelf** is the maintained fork of Readarr, which upstream retired. It
still reports itself as Readarr, which is what Decluttarr and Unpackerr
expect.

**Seerr** is the project Overseerr and Jellyseerr merged into, and migrates a
Jellyseerr configuration directory in place. Its setup makes the first
Jellyfin administrator to sign in its owner, so the `firstrun` step completes
it as `JELLYFIN_ADMIN_USER`, which also gives Seerr a Jellyfin key of its own,
named Seerr. Each Jellyfin key named Seerr but the one Seerr's settings hold,
left by a Seerr reset and set up again, is removed by the same step.

**Jellystat** keeps one account, which its setup gives whoever asks first, so
the `firstrun` step makes it, `JELLYSTAT_USER` with `JELLYSTAT_PASSWORD`. It
then gives Jellystat Jellyfin at `http://jellyfin:8096` by a key of its own,
named Jellystat, and makes `JELLYSTAT_API_KEY` as the account, named `estate`,
for Homarr and Janitorr. Jellystat stores the hash its page sends, not the
password, so the step has Jellystat's own library make it, and the page takes
the password as typed.

**Dispatcharr** makes its first administrator for whoever opens its setup
first, so the `firstrun` step makes `DISPATCHARR_USER` with
`DISPATCHARR_PASSWORD`. One that exists is left alone, its password with it.
Dispatcharr takes three sign-ins a minute from one address, so a rerun that
finds the limit reached waits once for it.

Dispatcharr runs in upstream's modular mode, four containers in the
namespace: its web, its Celery workers from the same image, its own
Postgres, which `config/static/postgres/start.sh` sizes to the VM, and a
Valkey that keeps nothing on disk. Each server asks a password on the
namespace's loopback, and the post-rules keep both off `media_apps`.
`scripts/dispatcharr-db.sh` makes Postgres's directory, and on a VM that
ran the all-in-one image it first carries that image's database across, as
`make dispatcharr-db` explains (docs/decisions.md, Dispatcharr in modular
mode, its Postgres its own).

**Profilarr** is pinned at V1. V2 is published, and its own README calls it
a closed beta not ready for production. It manages Sonarr's and Radarr's
quality: `make downloads` gives it the login `ARR_USER` and clones
Dictionarry's database (`quality:` in `downloads.yaml`), then checks out its
`stable` branch, since the default branch is now V2's layout, which V1
cannot read. Where GitHub does not answer, it says so and clones it at its
next run. It then gives Profilarr Sonarr and Radarr, each synced daily
with the declared profiles (1080p Balanced, 1080p Efficient and 2160p
Balanced) and the custom formats they score. Each asks a score of 20000,
which only a release from a group the database ranks reaches, and scores
YTS's, YIFY's and a release naming no group at -999999, so the Internet
Archive's are refused under them: Radarr's own Any takes those. Nothing
pulls the database after the clone, so a newer one is the household's to
take, in Profilarr's UI. With a login of its own, not `ARR_USER`'s,
Profilarr is left as it is, and `make downloads` says so. It answers one
request at a time, so its pages wait while a sync or a revert runs
(docs/decisions.md, Profilarr answers one request at a time, and no idle
connection holds it).

**Tdarr** runs with its own authentication on (`auth`). Its internal node
presents `TDARR_API_KEY`, which the server is seeded with, or the server
refuses it. Its administrator is `admin`, which it makes at its first start
with `TDARR_ADMIN_PASSWORD` as the password, and it takes no registration.
The `firstrun` step moves an `admin` made before 3.12.00, whose password was
the key, onto `TDARR_ADMIN_PASSWORD`, and `make smoke` fails the key signing
in. It uses the FFmpeg its image carries, jellyfin-ffmpeg8 at 3.14.00: with
`ffmpegVersion` set, the container would download and install another from
GitHub at every start, as root. Its code editor, Monaco, which the plugin
and flow pages open, comes from Tdarr itself: the VM builds its image
(images/tdarr) with the release the page asks for, which upstream's would
fetch from jsDelivr. `make smoke` checks that the page asks Tdarr for it.
The `firstrun` step adds its libraries while it holds none
(docs/02-install.md, section 4, step 9).

**Bazarr** runs an image the VM builds as well (images/bazarr), which asks
GitHub for its announcements, four times a day, where upstream's asks jsDelivr
first. Its key, which it makes at its first start, is adopted into `.env` by
the `firstrun` step, and `make downloads` then gives it the login `ARR_USER`,
Sonarr and Radarr, a language profile of `subtitles:` in `downloads.yaml`,
English as shipped, which each new series and film is given, and the providers
named there, none of which needs an account.

**FlareSolverr** runs one too (images/flaresolverr): upstream's with
Debian's current packages over it, Chromium among them, and a browser that
checks certificates, where upstream's takes any. `make check-tags` names a
newer Chromium in Debian's security archive. Moving the Dockerfile's
`CHROMIUM_FLOOR` to it rebuilds the image.

**Janitorr** deletes media. Its policy is `config/templates/janitorr/`, in
this repository, where a change is versioned. It runs in dry-run mode until
`JANITORR_DRY_RUN=false`. It reads its rendered configuration, which holds the
keys it uses and its Jellyfin password, only as it starts. So it starts once
each key is in `.env`, and an `up` that changes the render restarts it
(docs/02-install.md, section 5).

**Invitations** are the gateway's, not a service here. Its `make invite`
prints a link that works once and expires. The person who opens it chooses a
username and a password, or Apple, Google or GitHub where the gateway offers
them, and enrols a second factor. They then hold an Authentik account in
`jellyfin-users`, unless the link names other groups. Jellyfin's sign-in
admits that group, and nothing else does. The link opens on the LAN or over
WireGuard only, since nothing here is public.

**Jellyfin's single sign-on** is the SSO plugin, installed and configured by
`scripts/jellyfin-sso.sh` (`make sso`, and the `sso` step of `make setup` and
`make reload`). It pins release 4.0.0.4 by SHA-256, points the plugin at
Authentik's `jellyfin` provider, maps `JELLYFIN_SSO_USER_GROUP` and
`JELLYFIN_SSO_ADMIN_GROUP` from the `groups` claim, and adds "Sign in with
Authentik" to the login page. The provider's settings are the script's: change
them in `.env`, not on the plugin's page, where a rewrite would undo them. A
rewrite carries the plugin's links from Authentik accounts to Jellyfin users
with it, because the plugin replaces a provider's configuration whole.
Browsers sign in through Authentik, and television and phone apps by Quick
Connect, approved from a signed-in browser. Seerr signs in through Jellyfin,
by the same Quick Connect (docs/records.md).

**Single-sign-on accounts** appear in Jellyfin as `sso-<username>`: the
Authentik username, prefixed. The gateway's Authentik adds the prefix to the
`preferred_username` it gives Jellyfin, and the plugin signs each person in as
the Jellyfin account of that name, ignoring case, making it at their first
sign-in. The prefix keeps a username chosen at an invitation from landing on
the local administrator or on any other local account. So no local account may
be named `sso-` anything, in upper or lower case: the person with the matching
Authentik username would sign in as it, and keep it. `make sso` and the smoke
test fail such an account by name. Rename or delete it. The accounts the
plugin makes refuse every password, an empty one included, so they sign in
through Authentik or Quick Connect only. Saving one on its user page in the
dashboard, a rename included, undoes that until `make sso` runs, and one made
since its last run then takes an empty password. `media-sso.timer` runs its
sealing every fifteen minutes, so nobody runs it after a first sign-in: run
`make sso` after a save (docs/04-security.md).

**Intro Skipper** is the other pinned plugin, installed by
`scripts/jellyfin-plugins.sh` (`make plugins`, and the `plugins` step of
`make setup` and `make reload`). It pins release 12.0.8.0, a build for
Jellyfin 12.4 and later in the 12 line, by SHA-256. It finds each episode's
intro, recap, preview and credits by their audio, which it fingerprints with
the Chromaprint in Jellyfin's FFmpeg, and by chapter names and black frames.

- **When it runs.** It analyses an episode as soon as it is added. Its
  *Detect and Analyze Media Segments* task, under Dashboard > Scheduled
  Tasks, catches up on the rest every night at midnight, two files at a
  time and at below-normal priority.
- **What viewers see.** It records what it finds as Jellyfin's own media
  segments, and since Jellyfin 10.10 it changes nothing in Jellyfin's web
  pages. Each device skips, or offers a skip button, as its **Settings >
  Playback > Media Segment Actions** say. The default is *Ask to Skip* for
  intros and credits. It is kept per device.
- **Leaving a library out.** Untick Intro Skipper under the library's
  **Media segment providers**.
- **Removing it.** `JELLYFIN_INTRO_SKIPPER=false`, then `make plugins`.

**No other plugin** may be in Jellyfin's plugins directory, one from
Jellyfin's catalogue included. `scripts/jellyfin-plugins.sh` fails anything
there but the two pinned plugins and what Jellyfin keeps there itself, in
`make plugins`, `make reload` and `make smoke` alike, and removes none of it
(docs/05-operations.md). The SSO plugin may be there only while
`JELLYFIN_SSO_CLIENT_SECRET` is set, since nothing holds it to its pin
otherwise.

**Homarr** is the household's dashboard at `mediahub.${DOMAIN}`, with the
`homarr` profile. What it shows, and to whom, is declared in
`config/static/homarr/dashboard.yaml` and converged by `scripts/homarr.sh`
through Homarr's own API. The file holds the groups, the apps with their
links and the integrations with their keys. It holds the two boards with who
may view each and whose home it is, as well as the search engine. It holds
every server setting too, at Homarr's default where the file says nothing,
and Homarr's background jobs, on at Homarr's own schedules. Homarr's
assistant, which Homarr seeds on and pointed at its own hosted model
provider, is held off.

`make dashboard` applies the file, as the `dashboard` step of `make setup`
and `make reload` does. `make smoke` runs `homarr.sh --check`, which names
every difference in all of that and changes nothing. Trusted certificates,
custom widgets, the assistant's other settings and uploaded images other
than the header image are not read. A change made in Homarr's own UI is
undone by the next reload: to change a board, edit the file and run
`make dashboard`. Positions are cells on a 12-column layout, and a 3-column
one for phones. `homarr.sh --expected` prints the file as it resolves with
this `.env`'s profiles, and refuses one it could not converge.
`make validate` runs it.

- **Who sees what.** Homarr takes each person's groups from Authentik at
  every sign-in. `jellyfin-users` view the media board: Jellyfin, Seerr, a
  calendar of what the \*arrs expect, Jellystat's count of the last 30 days'
  plays by kind and what the server costs to run. `gateway-admins` view it
  too, and land on the admin board. It shows the downloads in qBittorrent
  and SABnzbd, which they may pause, resume and remove, and Prowlarr's
  indexers, which they may test. It shows the calendar, what is missing, who
  is watching what in Jellyfin and what it added last. It shows everyone's
  requests in Seerr, which they may approve or decline, with their counts.
  It shows Bazarr's missing subtitles and autobrr's pushes, and links every
  admin app the profiles enable. Their group holds one permission, to act
  through every integration, and no group holds another, so nobody changes a
  board, an app or an integration from the UI. Requests are made in Seerr,
  as each person: Homarr asks Seerr with its administrator key, so whatever
  is requested, approved or declined through Homarr is done as Seerr's first
  user. Whoever may view a board may read everything Homarr can ask of each
  integration on it, through any widget, so Jellyfin and Seerr stay on the
  admin board: `make validate` refuses either on a board anyone else views.
- **The other VMs' apps.** Below the costs, the media board links the
  household's apps on the other two VMs. From the apps VM it links SearXNG,
  BentoPDF, IT-Tools, CyberChef, PrivateBin, ConvertX and
  changedetection.io. From the personal VM it links Actual, Ghostfolio,
  Wallos, linkding and Dawarich. `LINK_APPS` and `LINK_PERSONAL` in `.env`
  name each VM and the profiles it runs, and `make env-import` sets both from
  the Pi, empty while the Pi routes to no such VM. A tile shows while its VM
  and profile are named, and each opens through the Pi's route. A profile
  turned on or off on a VM afterwards reaches the board by `make env-import`
  and `make reload` here (docs/02-install.md, section 3). Homarr pings none of
  them, since it reaches no other VM by name. The personal VM's
  routes admit the `personal` group alone, so its tiles show to every
  viewer but open for that group alone. openGym, Inbox Zero, Nametag and
  openNutrition have no icon of their own in the set `images/homarr`
  fetches, and are not linked.
- **Keys made in each app.** The install puts each in `.env` before the
  `dashboard` step: `JELLYFIN_API_KEY` in the `jellyfin` step,
  `AUTOBRR_API_KEY` in the `stack` step and the rest in the `firstrun` step,
  which adopts `SEERR_API_KEY` and `BAZARR_API_KEY` from each app's settings
  and makes `JELLYSTAT_API_KEY` as Jellystat's account. While one is empty,
  its integration and the widgets on it wait: `make dashboard` leaves them out
  and names the command that makes the key, and `make validate` and
  `make smoke` say so too. Homarr tests Jellyfin with a call it answers to
  anyone, so `homarr.sh` also puts Jellyfin's stored key to a call that needs
  one: a key deleted in Jellyfin fails `make smoke`, and `make dashboard`
  stores `.env`'s again. Tdarr and gluetun are not read: Tdarr is on
  `media_direct` alone, and gluetun's control server answers on its own
  loopback.
- **What it costs.** Under the calendar, the media board shows what the
  server costs to run, in Australian dollars per month and per year. It
  counts electricity, from each device's average draw and the bill's tariff,
  as well as the subscriptions and the hardware, spread over the years it is
  expected to last. The figures are `costs:` in
  `config/static/homarr/dashboard.yaml` and `homarr.sh` works the table out
  from them, so a change is a figure there, `as_at` moved to the day, and
  `make dashboard`. A figure left `null` shows as a dash and is left out of
  every total, and `make validate` lists each one. Everyone who views the
  media board sees the table, outside users included.
- **Its look** is `config/static/homarr/custom.css`, Homarr's custom CSS,
  which `css:` in `dashboard.yaml` names: liquid glass, as the gateway's
  admin dashboard is. Each pane is translucent, blurred and saturated over a
  slow field of purplecoral's violet and coral with orchid, amber and aqua.
  Lit along its upper edge and lifted by a soft shadow, it rises a little
  under the pointer. Menus, the search and dialogs are glass sheets, today's
  date a lit pill, the costs' rows set in wells and the focus ring aqua.
  Scrollbars are thin, never hidden. Anyone whose system asks for less
  transparency gets opaque panes. More contrast gives firmer edges and text,
  and less motion a still field. Homarr puts it in every page, the sign-in
  page included, so everyone sees it. To change the look, edit the file and
  run `make dashboard`. `make validate` refuses a file Homarr would not keep
  whole (over 16,384 characters) or one holding `</`, which could end its
  `<style>` early. `make smoke` names a CSS changed in Homarr's settings by
  its length and the start of its SHA-256, which `sha256sum` prints for the
  file.
- **Its header** is the household's purplecoral banner, across the top of
  each board, as wide as its cards and with their corners. Its height
  follows the window's width, up to 208 pixels, and goes past that only
  where a slimmer strip would crop the brand. The image is
  `purplecoral-header.jpg` beside the declaration, which `header:` names.
  Homarr gives an image an address only when it is uploaded, so
  `make dashboard` uploads it as one of `homarr-converge`'s own images,
  named for its content, and ends the custom CSS with a rule naming that
  address. It removes the image it replaced once Homarr holds the CSS that
  has moved off it. The banner rule in `custom.css` draws it, and draws
  nothing without that rule. To change it, replace the file or name another
  PNG, JPEG, WebP, GIF or SVG of up to 32 MiB, then run `make dashboard`.
  Homarr cleans an SVG as it serves it, and keeps only the elements its
  sanitiser allows: `make validate` refuses a file Homarr would not take or
  a stylesheet that no longer draws it. It refuses an SVG holding an element
  Homarr removes, such as the `<use>` that Illustrator's symbols and Figma's
  image fills draw through. `make dashboard` and `make smoke` name an image
  missing from Homarr or one left over. They also name one whose address
  does not serve the file's bytes or, for an SVG, every element the file
  draws with.
- **Its own account.** `homarr-converge` is Homarr's only local account and
  its only administrator, and exists for the script. Homarr offers no sign-in
  with a password (`AUTH_PROVIDERS=oidc`), and the account's password is never
  kept: its key, `HOMARR_API_KEY`, is. The `stack` step makes both on a
  one-off Homarr that publishes nothing, whenever Homarr's database is
  missing or its onboarding is not finished, whatever `.env` holds, and so
  do `make up`, `make restart`, `make update`, `make dashboard` and
  `make restore`, so its onboarding is offered to no one else. Only
  `../tools/stack.sh . up` run by hand skips that. Who finished an
  onboarding is not read: a database someone finished on Homarr's own page
  is left as it is until `make dashboard` fails on it, naming the remedy.
- **Sign-in** is Authentik's, with its second factor. Signing out of Homarr
  ends its session and the gateway's for `mediahub.${DOMAIN}`, and shows
  Authentik's page, whose "Log out of authentik" ends Authentik's own. Until
  then, the next visit signs straight back in. Someone removed from a group
  keeps that group's boards until their next sign-in, at most 12 hours
  later.
- **What it reaches.** Each service it reads, by name on `media_apps`, and
  Authentik through the Pi. Nothing else: no update check, no analytics, no
  container API. Its icons come from Homarr itself, from the image this VM
  builds for it (images/homarr), never from jsDelivr. It looks each name up
  as the system does, `/etc/hosts` first, for each new connection: Homarr's
  own DNS cache, on unless `ENABLE_DNS_CACHING` is false, would ask DNS
  before `extra_hosts` and keep a service's old address for five minutes at
  least after a recreate, so the stack sets it false and `make validate`
  holds it there.

**Dozzle's agent**, with the `logs` profile, is how the gateway's Dozzle, at
`logs.${DOMAIN}`, shows this VM's containers beside the Pi's: their logs
from the journal (live and back to each container's start), their stats,
their health and the name of each environment variable, never its value
while the gateway's Dozzle keeps its shell off, which its `make validate`
holds. It answers the gateway on 7007, over mutual TLS with the pair the
gateway's `scripts/dozzle-pair.sh` made, copied into `.env` as
`DOZZLE_AGENT_CERT` and `DOZZLE_AGENT_KEY`, and reads Podman's API through
`dozzle-socket-proxy` alone, which refuses every write. So the gateway's
Dozzle can neither start, stop nor open a shell in anything here, whatever
its own switches say (docs/04-security.md). To turn it on, add `logs` to
`COMPOSE_PROFILES` here and to the gateway's `MEDIA_PROFILES`, then copy the
pair. Set the gateway's `DOZZLE_REMOTE_AGENTS` to
`VM_MEDIA_HOST:7007|media`, with the address written out, and run
`make reload` on both, this VM first.

**Ollama**, with the `ollama` profile, is the model Inbox Zero on the
personal VM reads mail with, on the NVIDIA card through Vulkan
(docs/decisions.md, Ollama on the card through Vulkan). The `ollama` step,
`scripts/ollama.sh` or `make ollama`, pulls the model the script pins, Qwen3
4B Instruct 2507, and refuses it unless its manifest is the pinned digest.
It makes `inbox-zero` of it, the name Inbox Zero asks for, with 16384 tokens
of context. Then `inbox-zero` answers once, the step proves the whole model
sat in the card's memory, and unloads it. `make smoke` checks the model, the
alias and an answer on the card daily, and changes nothing. `OLLAMA_MODEL`
and `OLLAMA_MODEL_DIGEST` in `.env` replace the model, together, and
`OLLAMA_NUM_CTX` the context.

The server that reads each mail is on `media_ingress` alone, with no way out
of the VM, and `OLLAMA_NO_CLOUD` keeps it from ollama.com's models and
search. A pull runs a second server, `media-ollama-pull`, on `media_direct`
over the same directory, gone once the pull ends. The personal VM reaches
the model at `https://ollama.${DOMAIN}/api`, through the gateway's
`chain-personal-vm`, which admits that VM's address alone: the model has no
login of its own, so no other LAN host or peer reaches it.

The model stays loaded for five minutes after its last answer, Ollama's
default, then leaves the card to Jellyfin. Ollama holds one model and
answers one request at a time, as a second of either takes as much of the
card again. The container's memory is capped at 2 GiB, far more than the
server and its runner need with the model on the card, so a model the card
cannot hold whole fails rather than running on the CPU in the VM's memory.
The models are left out of the backup, as the step pulls them again at their
digest. Within the Proxmox host's quiet hours, each mail Inbox Zero reads is
a request through the gateway, so the host stays up for 30 minutes after it
(the gateway's docs/08-proxmox.md, section 14).

An install made before Ollama gains it with `ollama` added to
`COMPOSE_PROFILES` here and to the gateway's `MEDIA_PROFILES`, then `make
reload` here, then on the Pi. On the personal VM,
`INBOX_ZERO_LLM_PROVIDER=ollama` in `.env`, with `INBOX_ZERO_LLM_MODEL`
empty, and `make reload` move Inbox Zero onto it (its docs/03-services.md).