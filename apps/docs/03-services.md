# Services

## Every service

| Service | Container | Port (host:container) | Egress | Keeps in CONFIG_ROOT |
|---|---|---|---|---|
| SearXNG | `apps-searxng` | 8080:8080 | the web, DNS through `DNS_SERVERS` | none |
| BentoPDF | `apps-bentopdf` | 8081:8080 | none | none |
| IT-Tools | `apps-it-tools` | 8082:8080 | none | none |
| CyberChef | `apps-cyberchef` | 8083:8080 | none | none |
| PrivateBin | `apps-privatebin` | 8084:8080 | none | `privatebin/`: the pastes, encrypted |
| ConvertX | `apps-convertx` | 8085:3000 | none | `convertx/`: its accounts and jobs, and a day's uploads and results |
| changedetection.io | `apps-changedetection` | 8086:5000 | the web, DNS through `DNS_SERVERS` | `changedetection/`: the watches and each one's history |
| the Omada controller | `apps-omada` | 8043, 8044, 29810/udp and 29811 to 29817, each to itself | the web, DNS through `DNS_SERVERS` | `omada/data`: its MongoDB and its own backups. `omada/logs`: its logs |

Every port is published on `VM_APPS_HOST` alone, and answers the Pi alone,
but the Omada controller's: each of those answers `OMADA_DEVICES` as well,
and 8043 the Pi too.
"The web" means `apps_direct`: TCP 80 and 443 and UDP 443 to any public
address, DNS to `DNS_SERVERS`, and nothing at home. "None" means
`apps_ingress`, from which nothing leaves the VM. Each service runs
read-only, with every capability dropped, as `977:977` (SearXNG), `101:101`
(the three static tools) or `PUID:PGID` (the four with state), so
`CONFIG_ROOT` has one owner.

## Reaching one service from another

None does, and none can. No service here calls another, so there is no shared
network to call one on: both networks are made with inter-container
communication off, and the firewall drops what passes within each bridge and
between the two, a published port included, which a container would reach
as the Pi does. A setting in any of these apps that names another one's
address will not connect.

## What each browser fetches

The VM fetches nothing for BentoPDF, IT-Tools or CyberChef: they are static
sites, and every tool runs in the browser. A PDF, a recipe's input or a
password to hash never leaves it. What the browser fetches for them from
elsewhere is its own, over the household's own connection, and AdGuard on
the Pi blocking any of these hosts breaks the feature that needs it:

| App | Host | What for |
|---|---|---|
| IT-Tools | `ipinfo.io`, ipify | its IP address tools, when used |
| IT-Tools | `huggingface.co` | the models its translator, background remover and formula OCR run, when used |
| IT-Tools | `latest.currency-api.pages.dev` | its currency converter's rates, from the dataset's Cloudflare copy |
| CyberChef | whatever an operation names | only the operations that make a request, such as HTTP request, when run |

None of them sends a browser to jsDelivr. BentoPDF is built on this VM over
upstream's image with every file its tools would load from there (the
PyMuPDF, Ghostscript and CoherentPDF engines, Tesseract and its English
data, and the editor's PDFium and Noto fonts), each npm's own package
checked against a hash, served by its own nginx under `/npm/`. Its
Content-Security-Policy no longer admits jsDelivr, so a browser would refuse
anything that still asked it (images/bentopdf/Dockerfile). The Noto fonts
its OCR and editors write text in, one for each script, are in the image
too, served under `/gh/`. Upstream's image asks `rawcdn.githack.com` for
them, and the policy no longer admits githack either. Its PDF editor's
stylesheet names Google's fonts in an @import every browser ignores, so
nothing asks Google for them: the import is dropped, and the policy admits
no host but the site's own. Its OCR reads English alone: another language
asks this VM for data it does not have, and fails. IT-Tools reads two files
from `config/static/it-tools` as each browser opens it. They take the
currency rates from the same dataset's Cloudflare copy and OCR languages
from this VM, where only the image's English and Simplified Chinese are, so
another language fails likewise. They also hide the Short URL expander, the
one tool that sends what it fetches through a public CORS proxy,
`cors.outils-libre.org`. My IP's country data comes from IT-Tools' own image
(images/it-tools), a dated copy of the data upstream's would fetch from
jsDelivr.

Nor does a server here ask it for anything. SearXNG is built on this VM as
well (images/searxng), with its tracker remover's rules asked of GitHub,
where ClearURLs publishes them, then of ClearURLs' own two hosts, where
upstream's asks jsDelivr's copy first at each start. Its three icon engines,
devicons, lucide and selfhst icons, whose data jsDelivr serves, are removed
in `settings.yml`, so no browser can turn them on. changedetection.io is
built here too (images/changedetection), and serves its diff page's two
scripts, html2canvas and piexifjs, itself. BentoPDF's service worker keeps
its files under a name of its own, so a browser that used BentoPDF before
drops what it kept from upstream's image.

BentoPDF's digital signature tools fetch a certificate's issuers, and its
timestamp tool sends a PDF's hash to a timestamping authority, through a
CORS proxy, and the image is built with none: upstream's own,
`bentopdf-cors-proxy.bentopdf.workers.dev`, is used on bentopdf.com alone.
Fetched directly instead, neither an issuer's host nor an authority is one
the page's own Content-Security-Policy allows, so here a signature whose
certificate chain must be fetched fails, as does every timestamp, and
neither request leaves the browser. Read in the image's code at 2.8.12, not
tried in a browser.

## Notes, service by service

**SearXNG** asks the search engines on each query and shows the results.
`config/static/searxng/settings.yml` is merged over the pinned release's own
settings, so it holds only what differs, and what the rest of the stack
relies on, spelled out:

- The limiter is off, and no Valkey runs. It exists to keep bots off a public
  instance. Only signed-in household members reach this one, and on, it
  would answer the gateway's health checks and anything but a browser with
  429.
- Searches go by GET, so a search survives a lapsed Authentik session: the
  outpost sends the browser through its sign-in and back to the URL it asked
  for. The image proxy is on: SearXNG fetches each thumbnail itself, so no
  member's browser shows an image host its address. Both are locked against
  each browser's Preferences.
- Autocomplete and the favicon resolver are off: the first would send each
  query to a third party as it is typed, the second every result's domain.
  A member may turn autocomplete on for their own browser in Preferences.
- No DOI resolver is chosen, where upstream's default is oadoi.org: a paper
  among the results links to its own site, not through a resolver that
  would learn each paper a member opens. A member may choose one in
  Preferences for their own browser.
- Safe search is 0, none. Each browser may change it, or add `safesearch` to
  the lock to make it the household's.
- The onion engines, `ahmia` and `torch`, are removed: they answer through
  Tor alone, which this VM does not run.
- Its key, `SEARXNG_SECRET`, signs the image proxy's links. It comes from
  `.env`, and the file holds no secret.
- Its contact, `SEARXNG_CONTACT_URL`, also from `.env`, is the address
  Wikimedia's User-Agent policy asks for: Wikipedia and Wikidata are sent
  it, and every other engine that names itself SearXNG's name and version
  alone, since `outgoing.useragent_suffix` is a single space. Without it
  SearXNG loads neither engine, nor OpenStreetMap's.

Every member's preferences live in a cookie of that browser's, and SearXNG
logs no query. The gateway's `searxng` router writes no access log. The
engines see the home's address, as a search from any device at home would.
SearXNG reaches the engines on 80 and 443, and HTTP/3 where an engine asks
for it, falling back to TCP. At home it reaches the resolvers' 53 alone,
which is what keeps its image proxy, which follows whatever a result names,
off the router's LAN address, the NAS and Proxmox. The router's public
address is public to the firewall, and its admin interface answering
`ADMIN_SUBNET` alone is what refuses the VM there (docs/04-security.md).
`make smoke` sends one search a day, to Wikipedia alone, and reads its page
for its structure.

Thumbnails come through SearXNG, but a member's browser still fetches some
things from elsewhere itself. Clicking "show map" loads map tiles from
`tile.openstreetmap.org`, which receives the `https://search.${DOMAIN}`
origin as its referrer. Clicking "show video" or "show media" loads the
provider's own player, `youtube-nocookie.com`, `player.vimeo.com`,
Dailymotion, SoundCloud and the like. A Music results page fetches its
Wikimedia Commons audio from `upload.wikimedia.org` as soon as it shows,
with no click. AdGuard blocking those hosts breaks only those features.

**BentoPDF** is its self-hosted build: every PDF tool, and none of
bentopdf.com's own pages. Its Office conversions, Word, Excel, PowerPoint and
ODF to PDF, run LibreOffice in the browser and need it cross-origin
isolated. The image asks for that itself, and the first such conversion
downloads some 77 MB, cached for a year after. Safari is reported not to
support the kind of isolation it asks for, so those conversions likely fail
there. Every other tool works. It installs a service worker, so after an
update a browser may show the old version until it reloads.

**IT-Tools** is the maintained fork, sharevb's. Its visual subnet calculator
shows a page of its own in a frame, which the gateway allows on two of
this VM's routes alone, IT-Tools' and the Omada controller's. They send
`X-Frame-Options: SAMEORIGIN`, where the others send `DENY`.

**CyberChef** is GCHQ's own image, the only one it publishes.

**PrivateBin** (`paste`) keeps pastes as files in `CONFIG_ROOT/privatebin`,
each encrypted in the browser before it is sent: the key is the part of the
link after `#`, which no browser sends, so the files and their backups are
ciphertext to anyone who reads them. Its configuration is
`config/static/privatebin/conf.php`:

- Its ten-second limit between pastes is kept per member, by the address
  Traefik writes into `X-Forwarded-For`. Every request reaches the VM from
  the Pi, so by the connection's address the whole household would share
  one limit.
- Comments carry no identicon, which PrivateBin derives from that address
  and a salt every backup holds.

If PrivateBin cannot read the file it says nothing and runs on its defaults,
so `make validate` fails the file unreadable by other accounts and
`make smoke` fails it unread. A paste's reader must be signed in to the
gateway as well.

**ConvertX** (`convert`) converts files on the server: documents through
LibreOffice and pandoc, images through ImageMagick, Inkscape and others,
ebooks through calibre, audio and video through ffmpeg. It asks no sign-in
after the gateway's: each browser is given an identity of its own for a day,
and reaches its own files alone. Its one account, `.env`'s, is made the
moment it first serves so that no visitor takes it, and there is no
registration after it (docs/decisions.md). One file of a job converts at a
time, and every LibreOffice conversion, whichever job or member it is for,
waits for the one before it to finish: all of them share one LibreOffice
profile, on which a second running at once fails its file.
`config/static/convertx/soffice`, mounted ahead of the image's own on its
`PATH`, takes them in turn, and ends one still running after 15 minutes
(docs/decisions.md). Uploads and results are deleted after a day, and are in
no backup. Video is slow on the VM's two cores: a one-minute 1080p clip to
WebM took over nine minutes in a test. Give the VM 3 GiB, and a ballooning
minimum of 2 GiB, before turning it on (docs/01-proxmox.md, section 2).

**changedetection.io** (`watch`) fetches each watched page on its schedule
and notifies on a change. It fetches plainly, without a browser, so a page
that builds itself in JavaScript shows nothing. A Playwright browser beside
it would be a Chromium on the network with a way out, and is not run. It
reaches only TCP 80 and 443 and UDP 443 on public addresses, so a watch on
another port, or on anything at home, fails. It refuses a `file://` URL, and
a private or reserved address, itself as well, at the address a watch names,
at each redirect and in the answer each connection's own lookup gives. The
firewall holds even so, should a release check less. It checks each HTTPS
page's certificate against the CA bundle its image carries, which upstream's
image does not, so a page served under a certificate the bundle does not
trust for the site's name is refused, and the watch says why
(docs/decisions.md). A change it reports is a prompt to look at the site
itself, not proof of what the site says. It never reports its version, its
install or its watch count to changedetection.io, and hides the referrer on
links out of it. Notification URLs often carry a credential of wherever they
notify, and are in every archive. Its password is `.env`'s, which it asks
for from its first start, and its Settings can neither change nor remove it
(docs/decisions.md). Its API takes its key (**Settings > API**) while the
access token check there is ticked, as it is on a new datastore.
`make smoke` fails it unticked. A stop or restart during a check ends five
seconds after the signal, and the check runs again when next due
(docs/decisions.md).

**The Omada controller** (`omada`) manages the household's Omada EAP723 and
Omada switch from one place: their SSIDs, VLANs, port profiles and firmware,
with their settings in its own backups. The router stays standalone (the
gateway's docs/decisions.md, An Omada controller for the access point and
the switch). Its interface is `omada.${DOMAIN}`, on
`chain-admin-sameorigin`: the administrators alone, through the gateway's
sign-in and then the controller's own, framed by its own origin for its
report export. Its devices reach it on their own ports, from `OMADA_DEVICES`
alone, and it reaches the web for their firmware.

Turning it on, once, in this order:

1. Give the VM 2 GiB more memory and 2 GiB more minimum
   (docs/01-proxmox.md, section 2).
2. Have the router reserve the EAP723's and the switch's addresses, and
   set them in `.env` as `OMADA_DEVICES`. Add `omada` to
   `COMPOSE_PROFILES`, and the same to the gateway's `APPS_PROFILES`. Run
   `make reload` here and on the Pi, then write Proxmox's firewall afresh
   (docs/01-proxmox.md, section 6).
3. Open `https://omada.${DOMAIN}/` and finish its wizard: a name, the
   country and time zone, and an administrator with a long random password
   kept in the password manager. Leave its cloud access off, with no
   TP-Link ID. TP-Link documents no interface for the wizard, so it is not
   automated, and `make smoke` fails until it is finished.
4. In its settings:
   - **Controller Hostname/IP**: `VM_APPS_HOST`. In its container it sees
     its bridge's address alone, which no device reaches, and it tells each
     device it adopts which address to call back.
   - **Backup Schedule**: on, daily, keeping at least a week. It writes to
     `CONFIG_ROOT/omada/data/autobackup`, which `backup.sh` archives in
     place of the live database. While it has written nothing, each
     archive holds all but the controller, and `backup.sh` and `make smoke`
     fail. Setup's own archive passes, as the wizard comes after it.
   - **Cloud Access**: off. TP-Link's cloud would be a second way in,
     secured by someone else.
   - The site's **Device Account**: a long random name and password of its
     own, kept in the password manager. The controller sets it on each
     device it adopts, in place of the device's own.
5. Set the site's networks, port profiles and SSIDs before adopting
   anything: the gateway's docs/09-iot.md, section 6, and
   docs/10-work-devices.md, section 5. Never create a network for the
   DMZ's VLAN.
6. Adopt each device. Its ports are the account's relay on `VM_APPS_HOST`,
   which takes unicast alone, so a device's discovery broadcast never
   reaches the controller. On each device's own interface, while it is
   still standalone, set the controller's address (TP-Link's Inform URL)
   to `VM_APPS_HOST`. It then shows as pending under the controller's
   devices: adopt it there. Unplug the IoT access point and the work docks
   from the switch first, and plug them back in once their ports hold
   their profiles: adoption puts every port on the profile `All`, which
   carries the LAN untagged.

Adopted devices keep their settings and carry traffic while the controller
is down. It is needed to change them, and to see them. Its logs are in
`CONFIG_ROOT/omada/logs`, `server.log` the controller's and `mongod.log`
its database's.

To restore it, from a backup of this VM or its own: with the stack down,
move `CONFIG_ROOT/omada/data` aside, keeping its `autobackup`. Start it,
finish its wizard, and restore the newest file from `autobackup` at
**Settings > Maintenance > Backup & Restore**. Restore into the release
that wrote the file, before moving the pin, so the database is never asked
to step back. Its live database is left out of `backup.sh`'s archives: it
is written while the controller runs, and a copy taken then may not open.
