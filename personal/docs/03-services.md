# Services

## Every service

| Service | Container | Port | Egress | Runs as | Keeps, under CONFIG_ROOT |
|---|---|---|---|---|---|
| Actual Budget | `personal-actual` | 5006 | Authentik on the Pi's 443 from `172.29.2.10`, and nothing else | `PUID:PGID` | `actual/` |
| Ghostfolio | `personal-ghostfolio` | 3333 | internet only, and Authentik on the Pi's 443 from `172.29.1.13` | `PUID:PGID` | none |
| Ghostfolio's Postgres | `personal-ghostfolio-db` | none | none, `personal_folio` only | `PUID:PGID` | `ghostfolio-db/` |
| Ghostfolio's Valkey | `personal-ghostfolio-cache` | none | none, `personal_folio` only | `PUID:PGID` | nothing: it keeps no file |
| Wallos | `personal-wallos` | 8282, its nginx's 80 | internet only, and Authentik on the Pi's 443 from `172.29.1.12` | root at start. PHP as 82 | `wallos/db/`, `wallos/logos/` |
| linkding | `personal-linkding` | 9090 | internet only, and Authentik on the Pi's 443 from `172.29.1.11` | root at start. Its servers as 33 | `linkding/` |
| openGym | `personal-opengym` | 8383, its nginx's 8080 | none: `personal_ingress`, and its server on `personal_gym` | `PUID:PGID` | nothing: it keeps no file |
| openGym's server | `personal-opengym-api` | none | Authentik alone, on the Pi's 443 from `172.29.2.17`. Its web container on `personal_gym` | `PUID:PGID` | `opengym/` |
| Inbox Zero | `personal-inbox-zero` | 8484, its server's 3000 | internet only: Gmail's API, Google's sign-in and a provider's model, and Authentik's and Ollama's routes on the Pi's 443 from `172.29.1.14`. Its database and the bridge on `personal_inbox` | `PUID:PGID` | nothing: its database holds it all |
| Inbox Zero's Postgres | `personal-inbox-zero-db` | none | none, `personal_inbox` only | `PUID:PGID` | `inbox-zero-db/` |
| Inbox Zero's Valkey | `personal-inbox-zero-cache` | none | none, `personal_inbox` only | `PUID:PGID` | nothing: it keeps no file |
| Inbox Zero's bridge to its Valkey | `personal-inbox-zero-kv` | none | none, `personal_inbox` only | `PUID:PGID` | nothing |
| Inbox Zero's relay | `personal-inbox-zero-relay` | none | internet only: Google's token endpoint and Pub/Sub. Inbox Zero on `personal_inbox` | `PUID:PGID` | nothing |
| Nametag | `personal-nametag` | 8585, its server's 3000 | its mail and Authentik alone, from `172.29.2.16`: 465 and 587 on the internet, DNS and the Pi's 443. Its Postgres on `personal_circle` | `PUID:PGID` | `nametag/photos/` |
| Nametag's Postgres | `personal-nametag-db` | none | none, `personal_circle` only | `PUID:PGID` | `nametag-db/` |
| openNutrition | `personal-opennutrition` | 8686, its server's 3000 | internet only: Open Food Facts and NIH's supplement labels. openGym's server on `personal_gym`, from `172.29.6.11`, and its Postgres on `personal_nutrition` | `PUID:PGID` | `opennutrition/uploads/` |
| openNutrition's Postgres | `personal-opennutrition-db` | none | none, `personal_nutrition` only | `PUID:PGID` | `opennutrition-db/` |
| Dawarich | `personal-dawarich` | 8888, its server's 3000 | Authentik alone, on the Pi's 443 from `172.29.2.18`. Its Postgres and its Valkey on `personal_places` | `PUID:PGID` | `dawarich/storage/`, and `dawarich/tmp/` in no archive |
| Dawarich's Postgres with PostGIS | `personal-dawarich-db` | none | none, `personal_places` only | `PUID:PGID` | `dawarich-db/` |
| Dawarich's Valkey | `personal-dawarich-cache` | none | none, `personal_places` only | `PUID:PGID` | `dawarich-cache/`, the queue of jobs it had at its last stop or save, in no archive |
| openNutrition's food data load | `personal-opennutrition-seed`, while it runs | none | none: its Postgres alone, on `personal_nutrition` | `PUID:PGID` | nothing |
| The household job | `personal-household-run-<id>`, while it runs | none | none: Actual alone, on `personal_apps` | `PUID:PGID` | `household/` |
| Up's fetch | `personal-up-fetch-run-<id>`, while it runs | none | internet only: `api.up.com.au` | `PUID:PGID` | `household/feeds/` |
| The bills' calendar | `personal-bills` | 8787, its server's 8080 | none: `personal_ingress`, which it answers on and leaves by nothing | `PUID:PGID` | nothing: it reads `household/calendar/`, read only |

Every port is published on `VM_PERSONAL_HOST`, which the firewall opens to
the Pi alone. Wallos's server listens on 80 inside its container, published
as 8282. "Internet only" means `personal_direct`: anything public, DNS to
`DNS_SERVERS`, the Pi's 443 from the three fixed addresses, and no other
address at home. "None" means `personal_ingress`, where nothing leaves but
from the fixed addresses named, or an internal network, from which nothing
leaves at all. `PUID:PGID` is the stack's account, `personal`, 2000:2000 by
default. 33 is the images' www-data. AGENTS.md section 5 says why each runs
as it does. No service here leaves as the account's own sockets outside the
declared networks: those carry a container run by hand, for troubleshooting,
and the household job's and Up's fetch's builds, through pasta, and the VM's
output chain holds them to `DNS_SERVERS` on 53, the Pi's 443 and the
internet, and nothing else at home.

## Reaching one service from another

No app reaches another app but openNutrition, which reads openGym's server
for each partner who links the two: each reaches its own database or cache
by name on an internal network of its own, and Authentik through the Pi.

| From | To | Address |
|---|---|---|
| Ghostfolio | its Postgres | `ghostfolio-db:5432`, in `DATABASE_URL`, with `GHOSTFOLIO_DB_PASSWORD` |
| Ghostfolio | its Valkey | `ghostfolio-cache:6379`, with `GHOSTFOLIO_REDIS_PASSWORD` |
| openGym | its server | `http://opengym-api:3000`, everything under `/api/`, on `personal_gym` |
| Inbox Zero | its Postgres | `inbox-zero-db:5432`, in `DATABASE_URL`, with `INBOX_ZERO_DB_PASSWORD` |
| Inbox Zero | its bridge, then Valkey | `http://inbox-zero-kv:8079` with `INBOX_ZERO_KV_TOKEN`, which asks `inbox-zero-cache:6379` with `INBOX_ZERO_CACHE_PASSWORD` |
| Inbox Zero | itself, for the work it queues | `http://127.0.0.1:3000`, with `INBOX_ZERO_INTERNAL_API_KEY` |
| Inbox Zero's relay | Google | `https://oauth2.googleapis.com/token`, with an assertion its key signs, then `https://pubsub.googleapis.com/v1/<subscription>:pull` and `:acknowledge` |
| Inbox Zero's relay | Inbox Zero | `http://inbox-zero:3000/api/google/webhook?token=<INBOX_ZERO_PUBSUB_TOKEN>`, and the scheduled routes with `INBOX_ZERO_CRON_SECRET` |
| Inbox Zero | Authentik, its sign-in | `https://auth.${DOMAIN}/application/o/`, through the Pi, for the token and the user's details by the client `inbox_zero`, while `INBOX_ZERO_SSO_CLIENT_SECRET` is set |
| Inbox Zero | Ollama on the media VM, the model it reads mail with | `https://ollama.${DOMAIN}/api`, through the Pi, for the model `inbox-zero`, with no key, while `INBOX_ZERO_LLM_PROVIDER` is `ollama` |
| Nametag | its Postgres | `nametag-db:5432`, in `DATABASE_URL`, with `NAMETAG_DB_PASSWORD` |
| openNutrition | its Postgres | `opennutrition-db:5432`, in `DATABASE_URL`, with `OPENNUTRITION_DB_PASSWORD` |
| openNutrition | openGym's server, for each linked partner's training | `http://172.29.6.10:3000`, its `OPENGYM_URL`, from `172.29.6.11` on `personal_gym`, with the openGym session that partner's pairing gave it |
| openNutrition | Open Food Facts | each barcode lookup, its user agent naming `OPENNUTRITION_CONTACT`, found through `DNS_SERVERS` |
| Dawarich | its Postgres | `dawarich-db:5432`, with `DAWARICH_DB_PASSWORD` |
| Dawarich | its Valkey | `dawarich-cache:6379`, in `REDIS_URL`, with `DAWARICH_CACHE_PASSWORD` |
| Dawarich | Authentik, for sign-in | `https://auth.${DOMAIN}/application/o/dawarich/.well-known/openid-configuration`, through the Pi, at each sign-in, then `/application/o/token/`, `/userinfo/` and the keys at `/application/o/dawarich/jwks/` |
| A partner's phone | Dawarich | `https://places.${DOMAIN}/api/v1/`, through the Pi with no sign-in, each request with that partner's key |
| Dawarich's pages, in a partner's browser | the authors' map server | `https://tyles.dwri.xyz` for the tiles and `https://protomaps.github.io` for the lettering, from the browser and never from the VM |
| openGym's web app, in a partner's browser | openNutrition | `https://nutrition.${DOMAIN}/api/v1/integration/summary` through the Pi, with the token that partner's pairing gave it, which reads nothing else |
| Nametag | itself, for its two daily calls | `http://127.0.0.1:3000/api/cron/send-reminders` and `/purge-deleted`, with `NAMETAG_CRON_SECRET`, asked inside its container by `personal-circle.timer` |
| The household job | Actual | `http://actual:5006`, with `HOUSEHOLD_TOKEN`: neither Traefik nor Authentik is in the way |
| Up's fetch | Up's API | `https://api.up.com.au/api/v1`, with each fed partner's `HOUSEHOLD_<X>_UP_TOKEN`, found through `DNS_SERVERS` |
| Actual | Authentik, for sign-in | `https://auth.${DOMAIN}/application/o/actual/.well-known/openid-configuration`, through the Pi |
| Ghostfolio | Authentik, for sign-in | `https://auth.${DOMAIN}/application/o/token/` and `/userinfo/`. Its issuer is `https://auth.${DOMAIN}/application/o/ghostfolio/` |
| Wallos | Authentik, for sign-in | `/application/o/token/` and `/userinfo/`. Signing out, `/application/o/wallos/end-session/` |
| linkding | Authentik, for sign-in | `/application/o/token/` and `/userinfo/`, and its keys at `/application/o/linkding/jwks/` |
| Nametag | Authentik, for sign-in | `https://auth.${DOMAIN}/application/o/nametag/.well-known/openid-configuration`, through the Pi, then `/application/o/token/` and `/userinfo/` |
| Nametag | its mail server | `NAMETAG_MAIL_HOST` on `NAMETAG_MAIL_PORT`, found through `DNS_SERVERS` |
| openGym's server | Authentik, for sign-in | `https://auth.${DOMAIN}/application/o/opengym/.well-known/openid-configuration`, through the Pi, then `/application/o/token/`, the keys at `/application/o/opengym/jwks/` and `/userinfo/` |

Each app that signs in through Authentik has `auth.${DOMAIN}` pinned to
`PI_LAN_IP` by `extra_hosts`, so its server-side requests go to the Pi
whatever answers DNS, and reach it only from the fixed address the
firewall's exception names. The browser is sent to
`/application/o/authorize/`. Only the code exchange, the user's details and
the keys are asked for from the server. Inbox Zero has `ollama.${DOMAIN}`
pinned the same way, and reaches the Pi from `172.29.1.14` alone.

## Notes, service by service

**Actual Budget.** The budgets, in `CONFIG_ROOT/actual`: `server-files/`
holds `account.sqlite`, its accounts, sessions and who may open which
budget, and `user-files/` each budget's database and its snapshots. Sign-in
is OpenID alone, from its first start (AGENTS.md section 5): the first
account to sign in owns the server and can open every budget on it. Anyone
else Authentik admits is made an ordinary user at their first sign-in, and
sees the budgets shared with them. Sessions never expire, which the
household job's token relies on. Signing out of the interface ends that one
session on the server, as `/account/logout` ends any whose token it is
given, and disabling a user in Actual's **User Directory** ends all of
theirs. Nothing else short of deleting the user or switching the login
method does (read in `account-db`, `app-account` and
`services/user-service.ts` at 26.12.0, and the upgrade's run in
docs/records.md). Each user can also make an API key under **Security** in
the settings, for budgets they can open: a script holding it lists,
downloads and syncs those budgets alone, and reaches a bank only through a
connection set up for them, which no budget here has. Actual keeps only its
SHA-256, drops it once its user can open none of them or the login method is
switched, and refuses it while its user is disabled. A key is made only from
a session, and every request from off this VM still crosses the Pi's forward
auth, so it is no way round Authentik (`app-api-keys.ts`,
`services/user-service.ts` and `validate-budget-session.ts` at 26.12.0, read
and run). It listens on `ACTUAL_HOSTNAME`, `0.0.0.0`: before 26.12.0 its
default, `::`, made it log that it listened and exit on a kernel without
IPv6. Its healthcheck asks `/health` for `UP`. Actual offers bank sync
through providers on the internet, which its network does not reach, and
none serves an Australian bank: statements are imported as files, OFX or QFX
where the bank offers them (docs/06-household.md, section 4). Its interface
asks GitHub, from each browser rather than the server, for the newest
release and, from 26.10.0, for a news feed every six hours. Unticking
*Display a notification when updates are available* and *Show in-app
notifications* under Settings, in each browser, stops both (read in the
26.10.0 web bundle, not run).

**Ghostfolio.** The portfolio, its prices fetched from Yahoo Finance and
CoinGecko on `personal_direct`. ASX holdings are Yahoo's, with the `.AX`
suffix. Everything it keeps is in its Postgres. It signs in through
Authentik with all three endpoints given, so it discovers nothing and starts
whether or not the Pi answers. Its issuer carries the trailing slash
Authentik's ID tokens carry, which it compares exactly. Accounts are keyed
on Authentik's `sub`. The security-token sign-in is hidden (not removed),
and the gateway refuses its route and the routes that issue a token, so
through the Pi a token signs nobody in and none is made. Sign-up stays on:
Ghostfolio makes an account at a first sign-in through Authentik only while
it is, and the gateway refuses the anonymous sign-up beside it, so Authentik
is the one way to an account. `scripts/wealth.sh`, in setup's `stack` step
and every five minutes from `personal-wealth.timer`, keeps sign-up on,
`CURRENCY` among the currencies Ghostfolio follows, and each new account,
and the first account Ghostfolio makes in it, in `CURRENCY`
(docs/decisions.md). Its sessions last 180 days. Prisma migrates its
database at every start, without asking Prisma's update server
(`CHECKPOINT_DISABLE`). It runs with an init process, as upstream's own
Compose file runs it, and has a minute to stop, as upstream asks: from
3.79.0 it lets open requests and running jobs finish on the stop signal.
Statistics and subscriptions are off: on, they poll third parties and put
the hosted service's paywall in front.

**Ghostfolio's Postgres and Valkey.** Postgres 19 keeps its data under a
versioned directory below `CONFIG_ROOT/ghostfolio-db`, so a later major can
sit beside it. The backup dumps it with `pg_dump`, and never copies those
files. It is held at 19 (docs/05-operations.md, Updating). Valkey holds
Ghostfolio's cache and job queues and writes no file, so a restart starts it
empty. It asks every client for its password, which reaches it through its
environment rather than a command line any local account could read.

**Wallos.** The subscriptions, one account the two of you share: the
gateway's client gives both partners the same `wallos_account` claim, and
Wallos keys its account on that claim rather than on either person.
`scripts/wallos.sh`, in setup's `stack` step, registers that account in
`CURRENCY`, with a random password kept nowhere, which its profile page
shows as managed by Authentik, and keys it to the claim before anyone can
reach Wallos (AGENTS.md section 5). Its database is
`CONFIG_ROOT/wallos/db/wallos.db`, its uploaded logos `wallos/logos`. Its
start must run as root: it renumbers www-data to `PUID:PGID`, chowns its web
root and starts nginx, php-fpm and cron. Every sign-in setting is in
`stacks/subscriptions.yaml`, which its admin page then shows as managed and
cannot change. A posted password is refused, from 5.8.2. Its guard against
server-side requests to private addresses lets `auth.${DOMAIN}`, the Pi,
alone through. Its logo search asks GitHub for selfh.st's icons and
dashboard-icons, and each picture comes from there, not from jsDelivr: the
VM builds its image (tools/wallos) with that one file changed, and
`make smoke` checks it. php-fpm listens on 9000 inside the container and is
never published. Nothing beside Wallos on `personal_direct` can reach it.
Its nginx listens on `[::]:80` for both families, or, from 5.10.2, on IPv4
alone when the VM's kernel has no IPv6. Exchange rates and logo searches
come from the internet, as does, at each start and every six hours, its
check for a newer release at api.github.com, which its admin and about pages
show (`checkforupdates.php` at 6.2.0). Its iCal feed and its API, which take
a key in the URL, are refused by forward auth. From 6.0.0 the API also signs
in by password, which it refuses as the page does, and signs the phone app
in through the browser, which forward auth leaves to the couple. Never
switch on **Disable Login** in its admin page: it signs every visitor in as
the shared account.

**linkding.** The bookmarks: `CONFIG_ROOT/linkding` holds its SQLite
databases (in WAL mode), its favicons, previews and secret key. Its
bootstrap runs as root, migrates and hands the tree to www-data (33), as
which uWSGI and its task worker run. It reads no `PUID`, so the tree is
33's. It fetches each bookmark's page for its title, description, preview
and icon, which is why it is on `personal_direct`. Sign-in is Authentik's:
accounts are made at a first sign-in with no password, named after the
Authentik username, and found again by e-mail address. It asks for
`openid email profile`, its own default, written in its stack file so the
gateway's `make validate` holds the client to it. Its hidden form still
takes a password, so no account may have one, and none is made from `.env`.
A superuser, if wanted, is promoted through Django's shell
(docs/02-install.md, section 4). Its browser extension, its phone apps and
its feeds send an API token, which forward auth refuses.

**openGym.** The workouts and body weight of each of you, one profile each,
with the `gym` profile: routines, logged sets, cardio, progress and photos
or short videos of exercises you add. Two containers: nginx, serving the app
and passing `/api/` to its server, which keeps everything as JSON files in
`CONFIG_ROOT/opengym`, each written to a temporary name, flushed and
renamed, so the backup's tar never reads one half-written. `secret` there
signs every session: lose it, and everyone signs in again. Each partner
signs in through Authentik by the gateway's client `opengym`: the server
makes the code exchange from its fixed address, `172.29.2.17` on
`personal_ingress`, and keys each profile on Authentik's issuer and `sub`.
It makes a profile at a first sign-in only for whom the claim
`opengym_groups` places in `personal`, and links none by address
(`OIDC_EMAIL_LINKING`). A passkey or a password sign-up is refused
(`OIDC_ONLY`), and so is a passkey sign-in to any profile but an
administrator's. There is no guest mode. Nobody administers it unless
`OPENGYM_ADMIN_UIDS` names them, and an administrator sees each profile's
counts, storage and roles and can disable an account, but sees no one's
workouts (`ADMIN_DATA_VIEW`). The AI Coach, which would send workouts to a
model's provider, is off for good (`COACH_DISABLED`). The server reaches
Authentik and nothing else outside the VM, so its pushes, the rest timer's
end and the workout-day reminder, cannot be delivered: leave notifications
off in openGym's Settings, since each one it tries fails and is logged. The
app in your browser also asks GitHub for openGym's releases, and Hevy's API
when you import from it. Those leave from your device, not the VM.

**Inbox Zero.** Each partner's Gmail, sorted by rules written in plain
words, labelled and archived, with replies drafted and questions about the
mail answered, by the model `.env` names. By default that is `inbox-zero`,
Qwen3 4B on the media VM's card, which Ollama there answers through the
gateway for this VM alone, so the mail never leaves the house (the media
VM's docs/03-services.md), and `make inbox` asks for no key and no model's
name. One account each, made at the first sign-in through Authentik from the
address it vouches for, and only for an address `INBOX_ZERO_ALLOWED_EMAILS`
lists. A mailbox is then connected by Google's consent on the page that
follows, and Google's own sign-in stays for a sign-in through Authentik that
fails. Built here over upstream's 2.30.0 with its pages' settings written in
for `https://inbox.${DOMAIN}`, the redirects of `/login` and `/` to the
household's sign-in page and the helper that writes the gateway's client
into its database at each start (`tools/inbox-zero`), and run as the stack's
account on a read-only root, with no capability, after every migration has
applied. Every feature the household uses is on without a subscription, as
upstream means a self-hosted one to be, and the rest are off, so none asks
for an account, an app or a service nobody made. Some features are off in
the image: the rule action that posts mail to a webhook, digests (which only
Resend sends), the connectors to Notion and the like, meeting briefs, the
bulk cleaner and the model settings, the model being `.env`'s for both of
you. The build writes each of upstream's eleven page settings into its pages
and its server alike, so the container's environment cannot turn one back
on. Off in the stack, which Inbox Zero reads at run time: booking links,
filing attachments to Drive, follow-up reminders, contacts, the external
API, the upgrade prompts, the referral line in sent mail, upstream's page
asking for an organisation to sign in through, the app-review demo and the
model on the command line. `make validate` fails a stack that sets one of
the eleven or leaves out one of the ten, and the build fails on a page
setting it does not decide, as a new release's would be. The gateway refuses
the routes of every feature that is off (gateway/docs/decisions.md). Its
health at `/api/health` asks its database when the request carries
`x-health-api-key`, and answers 200 regardless without it, which is what the
gateway's monitor asks. docs/02-install.md, section 7, sets it up, and
`make inbox OFF=1` turns it off.

**Inbox Zero's Postgres and Valkey.** As Ghostfolio's: Postgres 19 as the
stack's account, its data in `CONFIG_ROOT/inbox-zero-db`, dumped nightly
and never archived as files. Valkey holds caches, locks and counters, each
a copy of the database or gone within hours, so it keeps no file and every
client gives its password.

**Inbox Zero's bridge.** `tools/inbox-zero/kv.mjs` on Inbox Zero's own
image: Inbox Zero speaks to Redis only through Upstash's client, over HTTP,
and the bridge answers that protocol from Valkey, for `INBOX_ZERO_KV_TOKEN`
alone. It refuses the commands that would stall the one connection it holds
to Valkey, or reach Valkey's administration. Its health asks Valkey.

**Inbox Zero's relay.** `tools/inbox-zero/relay.mjs` on the same image: it
pulls Gmail's notifications from the household's Pub/Sub subscription as its
service account. It posts each to Inbox Zero's webhook with
`INBOX_ZERO_PUBSUB_TOKEN` and acknowledges each Inbox Zero took. One it
refused comes back. It makes the scheduled calls with
`INBOX_ZERO_CRON_SECRET`: the scheduled actions every five minutes, the
draft and reasoning clean-ups daily and each mailbox's watch every six
hours, which Gmail ends after seven days. Its state is `/tmp/relay.status`
in its container, and its health is that Google answered a pull within five
minutes.

**Nametag.** The people in each partner's life: who each is, how they know
one another, the groups they belong to, the dates worth remembering and a
reminder before each, by mail. Upstream's 0.70.0 image, run as the stack's
account on a read-only root with no capability, its entrypoint migrating the
database and seeding the relationship types at each start, after which its
health at `/api/health` answers 200 only while the database does. Sign-in is
Authentik's alone, by the client `nametag`: with password sign-in off no
password provider is registered, so a password posted to its sign-in is
refused, and its page hides its password form once its script has asked
which ways in are on. Its password sign-up, reset and verification refuse.
Each partner's first sign-in makes their account, keyed on their address,
and Nametag refuses one whose `email_verified` is not `true`, which the
gateway's client sends only for an address an administrator has vouched for
(AGENTS.md section 4). Each account keeps its own people: neither of you
sees the other's. Geocoding is off, so no address goes to OpenStreetMap,
whose server the firewall would drop. Its photos are in
`CONFIG_ROOT/nametag/photos`, the one state outside its database. Mail is
optional: while `NAMETAG_MAIL_HOST` is empty nothing is sent, and each
reminder waits, unsent and not lost. On 587 it insists on STARTTLS. Each
partner can also point it at a server of their own, for CardDAV, a webhook,
ntfy, a browser's push service or a photo by its URL, private addresses
included, as upstream means a self-hosted install to
(`lib/net/url-validation.ts` at 0.70.0). Here none of those works: the
firewall holds Nametag to the Pi's 443, where every route but Authentik's
asks for a session it does not hold, and to public 465 and 587, so set each
reminder to mail. `personal-circle.timer`, daily at 07:45 in `TZ`, makes its
two scheduled calls inside its container, the reminders, then the purge of
what has been in its trash for 30 days, so `NAMETAG_CRON_SECRET` reaches no
command line and the gateway refuses `/api/cron/` to everyone. The gateway
also refuses its billing, its native apps' sign-in and the password routes,
and keeps no access log of it (gateway/docs/decisions.md).
docs/02-install.md, section 8, sets it up, and `make circle OFF=1` turns it
off.

**Nametag's Postgres.** As Ghostfolio's: Postgres 19 as the stack's account,
at its fixed address on `personal_circle`, which reaches nothing, its data
in `CONFIG_ROOT/nametag-db`, dumped nightly and never archived as files.

**openNutrition.** Each partner's diary of what they eat: meals by barcode,
search or a saved recipe, daily targets, supplements and body weight.
Upstream's 0.3.3 image, a Next.js server run as the stack's account on a
read-only root with no capability, which applies its migrations at each
start (`AUTO_MIGRATE`), after which `/api/v1/health` answers 200 only while
its database does. It has no OpenID sign-in, so the gateway's forward auth
holds it to `personal`, and behind that it keeps accounts of its own, each
with an address and a password. The first made is its admin, and with
`REGISTRATION_OPEN=false` every other needs an invite the admin makes, which
works once within seven days. Its session cookie, `on_session`, is `Secure`,
`HttpOnly` and `SameSite=Lax`, and lasts 30 days, renewed while used. Its AI
features are off (`AI_PROVIDER=none`), and the gateway refuses
`/api/v1/admin/ai`, where an admin's settings would outrank that, and
`/api/v1/auth/device-code`, its phone apps' sign-in, which forward auth
would stop anyway. USDA's online lookups need a key and are off. Open Food
Facts' and NIH's are on, through `personal_direct`, which reaches the
internet and not the Pi. The food data it ships, USDA's Foundation Foods and
14 NIH supplement labels, is loaded once by `scripts/nutrition.sh --seed`,
from the `stack` step, in a one-off container of upstream's tools image, and
its `import_runs` table records the load. Meal photos are in
`CONFIG_ROOT/opennutrition/uploads`, the one state outside its database.

It and openGym reach each other two ways, each for a partner who links them.
openGym's web app reads openNutrition's summary from the browser,
cross-origin, so the gateway serves those two paths on `chain-internal`,
without forward auth, and openNutrition answers them for
`INTEGRATION_ORIGINS`, openGym's address, alone, and only with a token a
pairing gave, which reads the summary and nothing else. The other way,
openNutrition's server reads openGym's at its fixed address on
`personal_gym`, where the firewall opens openGym's server's port to it and
nothing of it to openGym. It holds a whole openGym session for each partner
who pairs, in plain text in its `opengym_links` table, which
docs/04-security.md weighs. Its rate limits key on the client's address,
`CF-Connecting-IP` first, which the gateway empties on every request, as
Traefik writes `X-Forwarded-For` itself (gateway/docs/decisions.md). The
gateway keeps no access log of it. docs/02-install.md, section 9, sets it
up, and `make nutrition OFF=1` turns it off.

**openNutrition's Postgres.** As Ghostfolio's: Postgres 19 as the stack's
account, at its fixed address on `personal_nutrition`, which reaches
nothing, its data in `CONFIG_ROOT/opennutrition-db`, dumped nightly and
never archived as files. openNutrition's migrations add the `pg_trgm`
extension, for its food search.

**Dawarich.** Where each partner has been: a map of every day, the trips,
and the countries and distances of each month, from the positions their
phones send. Upstream's 1.26.1 image, a Rails server run as the stack's
account on a read-only root with no capability, its pages and its jobs in
the one process, one job at a time. Its entrypoint migrates the database at
every start, forward and never back, after which `/api/v1/ready` answers 200
only while its database and its cache do. It answers to `places.${DOMAIN}`
alone and only as if by HTTPS, so its own healthcheck, the gateway's and the
smoke test's send both headers. Sign-in is Authentik's alone, by the client
`dawarich`: each partner's first sign-in makes their account, keyed on their
Authentik identity, and password sign-in and sign-up are off in its settings
and in the switch its cache keeps, which each start sets. Its `/setup` makes
whoever opens it first the administrator until a mark in its database says
that is done, so its command makes the mark before its server listens. Its
administrator is the account `DAWARICH_ADMIN_EMAIL` names, or nobody
(`scripts/places.sh`). Files imported and exported, and each route video,
are in `CONFIG_ROOT/dawarich/storage`, the one state outside its database.
`CONFIG_ROOT/dawarich/tmp` holds its compiled code and what it stages, in no
archive. At 1 GiB it ends itself, and its jobs run again (docs/decisions.md,
"Dawarich alone has a memory limit").

It reaches Authentik and nothing else, so it looks up no address: a position
sent to a lookup service would tell it everywhere the two of you go. It
names the countries from the borders its database holds, the search box of
its map finds nothing, and what is typed there goes to its own log. A poster
drawn by the server fails too, as it asks for tiles itself. A phone's
requests carry a key and no sign-in, so the gateway passes them on a route
of their own, by path and method, and keeps no access log of any of its
routes (the gateway's docs/decisions.md). docs/02-install.md, section 10,
sets it up, and `make places OFF=1` turns it off.

**Dawarich's Postgres.** Postgres 19 as the others here, in PostGIS's own
image of it, which brings PostGIS 3.7, <!-- not a pin --> as the stack's
account at its fixed address on `personal_places`, which reaches nothing,
its data in `CONFIG_ROOT/dawarich-db`, dumped nightly and never archived as
files. A newer build of the image brings a newer PostGIS library and leaves
the functions in the database as they were, so `scripts/places.sh --settle`,
in the `stack` step, updates them, and the smoke test compares the two.

**Dawarich's Valkey.** Its cache and its queue of jobs. The one Valkey here
that writes to disk, as an import cut by a stop would otherwise be lost
while Dawarich calls it completed: it saves as it stops, and once an hour
while anything has changed. It is in no archive, so a restored database
starts with an empty one.

**The household job.** Not a service that runs: `scripts/household.sh`, its
`make` targets, `personal-household.timer` and `personal-rent.timer` run it
once, a container of the `jobs` profile's service removed when it ends
(`stack_run`, ../tools/podman.sh), once Actual is healthy. It reads and
writes both partners' budgets, and the joint budget, with the session of its
own account in Actual, `actual-bot`, an ordinary user given access to each,
which `make household` makes (docs/06-household.md, section 3).
`CONFIG_ROOT/household` keeps its copy of each budget, which the backup
leaves out, its lock and the rent book's `rent.json`. docs/06-household.md
is the whole of it.

**Up's fetch.** A Rust binary alone in an image of its own, built from
`tools/up-fetch` by `make household` and run by `scripts/household.sh`
before the job, for `make feeds` and every mirror run while
`HOUSEHOLD_UP=true`. On `personal_direct`, as the stack's account,
read-only, with no capability, it reads each fed partner's settled Up
transactions with their own token and writes them to
`CONFIG_ROOT/household/feeds`, its only mount, which the job imports and
empties and the backup leaves out. It holds nothing of Actual's, and the job
no Up token. docs/06-household.md, section 11, is the whole of it.
