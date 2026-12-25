# personal/

The personal stack for the Proxmox VM behind [gateway/](../gateway): the
couple's own apps (Actual Budget, with a household ledger between two private
budgets, Ghostfolio, Wallos, linkding and, optionally, openGym, Inbox Zero,
Nametag, openNutrition and Dawarich) reached through the gateway on the Pi,
and by the two of them alone. The gateway publishes nothing to the internet:
from outside the house, the stack is reached over WireGuard, under the private
`${DOMAIN}`. Every page passes Authentik's forward authentication, bound to
the gateway's group `personal`, with a second factor. Actual, Ghostfolio,
Wallos, linkding, openGym, Nametag, Inbox Zero and Dawarich then sign each
partner in through Authentik themselves, by OpenID clients the gateway
declares, and openNutrition by accounts of its own, the second made by the
first's invite.

The gateway authenticates, terminates TLS and routes. This directory runs
what it routes to, and enforces on the VM the two things the gateway's design
assumes but cannot enforce from the Pi: that the VM answers the Pi alone, and
that the apps holding the household's finances reach nothing at home but the
resolvers and, from fixed addresses, Authentik.

## The couple's ledger

Each of you keeps a private budget in Actual, and both budgets agree on who
owes whom. Put a shared purchase in a category under `Shared`, at the import
or days later: within fifteen minutes your share stays there, the rest is
owed to you in `IOU <partner>`, and the household job copies it, negated,
into the other's budget. With Alice's share of shared purchases at 60%,
Alice pays Coles 150.00 for groceries and Bob's phone bill, 45.00, tagged
`#theirs`, and Bob pays Sushi Train 85.00 for dinner. Then `make settle`
says:

```
Alice's budget: Bob owes Alice 54.00
Bob's budget: Bob owes Alice 54.00
OK    IOU Bob and IOU Alice agree
```

Bob's transfer of 54.00 with the reference they agreed, `IOU SETTLE`, takes
both accounts back to 0.00. The privacy has limits: the job reads both
budgets whole, and Actual's owner, the first account to sign in to it, can
open every budget on the server. [docs/06-household.md](docs/06-household.md)
opens with the habits, "For the two of you". Its section 3, Privacy, makes a
third account Actual's owner, so that neither of you is.

## What runs

| Service | Profile | Reaches the internet | Route on the gateway |
|---|---|---|---|
| Actual Budget | core | none: Authentik on the Pi, for sign-in | `budget.${DOMAIN}`, chain-personal |
| Ghostfolio | core | direct: the internet, and Authentik on the Pi for sign-in | `wealth.${DOMAIN}`, chain-personal |
| Ghostfolio's Postgres and Valkey | core | none | none |
| Wallos | core | direct: the internet, and Authentik on the Pi for sign-in | `subs.${DOMAIN}`, chain-personal |
| linkding | core | direct: the internet, and Authentik on the Pi for sign-in | `links.${DOMAIN}`, chain-personal |
| openGym, a workout and body-weight tracker | `gym` | none | `gym.${DOMAIN}`, chain-personal |
| openGym's server | `gym` | none: Authentik on the Pi, for sign-in | none |
| Inbox Zero, an assistant for each partner's Gmail | `inbox` | direct: Gmail, Google's sign-in and a provider's model, or Ollama on the media VM through the Pi | `inbox.${DOMAIN}`, chain-personal |
| Inbox Zero's Postgres, Valkey and the bridge to it | `inbox` | none | none |
| Inbox Zero's relay of Gmail's notifications | `inbox` | direct: Google's Pub/Sub, pulled, so nothing reaches the VM | none |
| Nametag, the people in your lives and the dates worth remembering | `circle` | its mail alone, SMTP submission on 465 and 587 and the DNS to find the server, and Authentik on the Pi for sign-in | `circle.${DOMAIN}`, chain-personal |
| Nametag's Postgres | `circle` | none | none |
| openNutrition, a food diary with targets, supplements and weigh-ins | `nutrition` | direct: Open Food Facts and NIH, and openGym's server alone on `personal_gym` | `nutrition.${DOMAIN}`, chain-personal, and its pairing and summary for openGym's web app on chain-internal |
| openNutrition's Postgres | `nutrition` | none | none |
| Dawarich, a map and a diary of where each of you has been | `places` | none: Authentik on the Pi, for sign-in. The browser asks the internet for the map's tiles | `places.${DOMAIN}`, its pages behind chain-personal's sign-in, and what a phone sends with its key on chain-internal |
| Dawarich's Postgres with PostGIS, and its Valkey | `places` | none | none |
| openNutrition's food data load | `jobs`, run only | none: its Postgres alone | none |
| The household job | `jobs`, run only | none: Actual alone, by name on `personal_apps` | none |
| The bills' calendar, the job's image serving the dates it wrote | `bills` | none | `bills.${DOMAIN}`, its one secret path, chain-internal |
| Up's fetch, for the household job | `jobs`, run only | direct: Up's API with each fed partner's token, and nothing of Actual's | none |

`COMPOSE_PROFILES` in `.env` chooses the optional ones. `make up` renders a
unit for each service it enables, as Compose would have chosen them
(`../tools/quadlet.py`), and stops and removes the units of the rest.
`.env.example` ships `gym`, `circle`, `nutrition` and `places`. `jobs` is
never listed there: its two services are one-shots that `make household`,
`make mirror`, `make feeds`, `make rent`, `make bills`,
`personal-household.timer`, `personal-rent.timer` and `personal-bills.timer`
run once each, a container removed when it ends (`../tools/podman.sh`,
`stack_run`), and `make validate` refuses it in `COMPOSE_PROFILES`.

## How it fits together

```mermaid
flowchart LR
  PI(["Traefik on the Pi<br/>PI_LAN_IP"]) -->|"published ports<br/>on VM_PERSONAL_HOST"| FW
  LAN(["any other LAN host"]) -.->|"dropped"| FW

  subgraph VM["the personal VM"]
    direction LR
    FW["table inet personal<br/>input chain:<br/>from @pi to a published port,<br/>or dropped, then the account's relay"]
    DIRECT["personal_direct, icc off<br/>linkding, wallos, ghostfolio,<br/>inbox-zero, inbox-zero-relay,<br/>opennutrition, up-fetch, run only"]
    INGRESS["personal_ingress, icc off<br/>actual, opengym,<br/>opengym-api, nametag,<br/>dawarich"]
    FOLIO["personal_folio, internal<br/>ghostfolio-db, ghostfolio-cache"]
    APPS["personal_apps, internal<br/>household, run only"]
    GYM["personal_gym, internal<br/>opengym, opengym-api"]
    INBOX["personal_inbox, internal<br/>inbox-zero, inbox-zero-db,<br/>inbox-zero-cache, inbox-zero-kv,<br/>inbox-zero-relay"]
    CIRCLE["personal_circle, internal<br/>nametag, nametag-db"]
    NUTRITION["personal_nutrition, internal<br/>opennutrition, opennutrition-db,<br/>the seed, run only"]
    PLACES["personal_places, internal<br/>dawarich, dawarich-db,<br/>dawarich-cache"]

    FW --> DIRECT
    FW --> INGRESS
    DIRECT -.-|"ghostfolio"| FOLIO
    INGRESS -.-|"actual"| APPS
    INGRESS -.-|"opengym,<br/>opengym-api"| GYM
    DIRECT -.-|"inbox-zero,<br/>inbox-zero-relay"| INBOX
    INGRESS -.-|"nametag"| CIRCLE
    DIRECT -.-|"opennutrition"| NUTRITION
    INGRESS -.-|"dawarich"| PLACES
    DIRECT -.-|"opennutrition's fixed address:<br/>opengym-api's 3000 alone"| GYM
  end

  DIRECT -->|"internet only,<br/>DNS to DNS_SERVERS"| NET(["the internet"])
  DIRECT -.->|"their fixed addresses alone:<br/>the Pi's 443, for Authentik"| PI
  INGRESS -.->|"the fixed addresses of actual,<br/>opengym-api, nametag and dawarich:<br/>the Pi's 443, for Authentik"| PI
  INGRESS -.->|"nametag's fixed address:<br/>tcp 465 and 587, and DNS_SERVERS"| NET
```

Three properties carry the design, each enforced twice:

- **Only the Pi reaches the stack.** Every port binds to `VM_PERSONAL_HOST`,
  and the forward chain accepts a DNAT'd connection from the LAN only from
  `PI_LAN_IP`. There is no port list to maintain, and `make validate` reads
  the rendered firewall's shape, so an edit that would let another LAN host,
  or SSH from the whole LAN, in fails before it loads. Proxmox's firewall
  around the VM admits the Pi alone as well, with `ADMIN_SUBNET`'s SSH and
  ping, at the VM's network device, where root on the VM cannot rewrite it. A
  container on the VM that opens a port at the VM's own address would reach
  the app round the gateway's sign-in, and Proxmox never sees it, since it
  never leaves the VM: the forward chain drops every DNAT'd connection that
  is not the Pi's, and `make smoke` probes it from each network.
  Everything else on the Pi arrives as `PI_LAN_IP` too (every WireGuard
  peer and every container there), so each app keeps a sign-in of its own
  behind the gateway's.
- **What holds the finances reaches nothing at home.** Nine declared networks
  with pinned bridge names give three egress classes: internet only, none and
  internal. The apps that fetch from the internet and Inbox Zero's relay are
  internet only, openNutrition among them. Actual, Nametag, openGym's two
  containers and Dawarich have none. The databases, the caches, the household
  job and Inbox Zero's bridge are internal. The exceptions are keyed to fixed
  addresses no other container can take: the eight apps that sign in through
  Authentik may each open the Pi's 443, openGym from its server and Inbox Zero
  for its model as well, Nametag may reach SMTP submission and DNS, and
  openNutrition may open openGym's server's port and nothing else beside it. A
  bridge Podman makes for an undeclared network is dropped both ways, and what
  the stack's account starts outside them, a container run by hand and the
  household job's build, leaves as its own sockets, which the VM's output
  chain holds to the resolvers, the Pi's 443 and the internet, no other
  address at home. Proxmox holds the VM itself to the internet, `DNS_SERVERS`
  and the Pi's 443 and 3128, and `make smoke` proves it does.
- **No container reaches its neighbour on the two outward networks.** Podman
  has no option against it, so table inet personal_netns, inside the network
  namespace of the account the stack runs as, drops each of their bridges'
  traffic to itself. Wallos's php-fpm answers FastCGI on 9000 to anything
  beside it, which is code execution for whoever sends it. Nothing beside it
  can.

Three more carry what the couple meet:

- **Sign-in is Authentik's, and the couple's alone.** Every page's
  application, and each of the eight OpenID clients, admits the gateway's
  group `personal`, given by hand and never by an invitation, so a household
  account reaches none of it. Each app's way round Authentik is shut in its
  stack file and checked daily by `make smoke`: Actual knows OpenID alone from
  its first start, Ghostfolio makes an account only at a sign-in through
  Authentik, the gateway refusing its other ways in, Wallos refuses a posted
  password, no linkding account has a usable one, openGym makes a profile only
  at a sign-in through Authentik, Nametag has no password sign-in and makes an
  account only for an address Authentik vouches for, and Inbox Zero does the
  same, keeping Google's sign-in, behind the same forward authentication and
  its own list of addresses, for a sign-in through Authentik that fails.
  Dawarich takes no password, and its first-run page, which makes whoever
  opens it the administrator, is shut before it first listens. openNutrition,
  which has no OpenID sign-in, makes an account only by its admin's invite,
  and the gateway refuses its AI settings and its phone apps' sign-in. The
  install makes Wallos's one account for the two of you, keyed to a claim the
  gateway's client gives both partners alike, and each Ghostfolio account
  takes `CURRENCY`.
- **One ledger, two private budgets.** Each partner keeps a budget of their
  own in Actual. In each, an `IOU <partner>` account holds what the other
  owes, fed by rules that split every shared purchase and settle every bank
  transfer between you. Every fifteen minutes the household job splits, as
  the rules would, each purchase categorised or tagged `#theirs` after its
  import, since Actual runs no rule on an edit and an Australian statement
  arrives uncategorised. It then copies each partner's shares into the
  other's budget and checks that the two accounts agree. Categorising later
  is enough. `make settle` says who owes whom. For a partner who banks with
  Up, its feed brings their settled transactions in first, with no statement
  to download, through a fetch that holds no way into Actual.
  docs/06-household.md is the whole of it.
- **The finances leave the VM only encrypted.** Every night `backup.sh`
  archives the budgets, the portfolio, the address book, the places and the
  rest, each database through its own engine, with `.env` encrypted to an age
  recipient `make validate` requires. Every week the drill proves the newest
  archive restores, every database and dump in it read to its end. With
  `BACKUP_OFFBOX_REMOTE` set, each archive is encrypted whole and copied off
  the VM by a key that the push proves cannot delete. Left empty, every
  archive stays on this host, and `make validate` and `make smoke` say so on
  every run.

docs/04-security.md tabulates every layer, what it stops and how to prove it.

## Quick start

docs/02-install.md opens with what only you can decide or supply: read it
first. Install the gateway's side next: its blueprints declare the OpenID
clients and the group `personal`, and its setup makes `PERSONAL_SSO_SEED` and
derives each client's secret from it, as `make reload` there does on a gateway
already running. `make setup` here asks for that seed once, as `SSO_SEED`, and
derives the same secrets (docs/02-install.md, section 2). Then, on a Debian 13
VM prepared as docs/01-proxmox.md describes, as an operator who can sudo. The
packages step installs Podman, and the stacks run rootless as the account
`personal` ([docs/podman.md](../docs/podman.md)):

```bash
sudo mkdir -p /opt/selfhost && sudo chown "$USER": /opt/selfhost
git clone --filter=blob:none --sparse https://github.com/Jadocee/purple-coral.git /opt/selfhost
git -C /opt/selfhost sparse-checkout set personal tools   # this VM's directory, and the scripts hosts share
cd /opt/selfhost/personal
cp .env.example .env && chmod 600 .env && $EDITOR .env
make setup
```

`make setup` runs `scripts/setup.sh`: preflight, secrets, validation, host
preparation, the firewall (which reverts after 120 seconds unless you type
`keep`), the stack, the household check, the timers and the first backup, in
that order. `./scripts/setup.sh --list` shows the steps and `--from STEP`
resumes. A service that does not come up stops nothing, and the last lines
say what tries it again. `sudo make smoke` then proves the result. Follow
docs/02-install.md for each app's first run, which decides who owns each
one, and docs/06-household.md for the ledger.

## Day to day

```bash
make validate         # the gate: .env, rendering, both firewalls, the stacks, invariants
make up               # start what COMPOSE_PROFILES enables
make reload           # apply a changed .env: secrets, host, firewall, containers, timers
make update           # pull the pinned images, archive the data and recreate what changed
make smoke            # prove it works and does not leak
make household        # build the household job and give both budgets its model
make household-check  # report where either budget differs from the model
make mirror           # copy each partner's shares across once, now (DRY_RUN=1 changes nothing)
make feeds            # fetch and import Up's feed once, now (DRY_RUN=1 imports nothing)
make settle           # who owes whom, from both budgets
make rent             # where rent stands, kept in Actual (DRY_RUN=1 changes nothing there)
make bills            # the bills scheduled in Actual, those late and the accounts short
make bills-calendar   # the bills' calendar's address, to subscribe to on each phone
make places           # turn Dawarich on (OFF=1 turns it off, ADMIN=<address> names its administrator)
make backup           # CONFIG_ROOT now, and nightly on a timer
make backup-push      # copy each new archive off the VM, encrypted
make drill            # prove the newest backup restores, touching nothing
make check-tags       # report pins that have moved upstream
```

## Repository layout

```
compose.yaml              includes stacks/*.yaml
stacks/
  budget.yaml             Actual, the household job, and Up's fetch for it
  wealth.yaml             Ghostfolio, its Postgres and its Valkey
  subscriptions.yaml      Wallos
  bookmarks.yaml          linkding
  gym.yaml                openGym: its web container and its server
  inbox.yaml              Inbox Zero, its Postgres and Valkey, the bridge to that Valkey and Gmail's relay
  circle.yaml             Nametag and its Postgres
  nutrition.yaml          openNutrition, its Postgres and the load of its food data
  places.yaml             Dawarich, its Postgres with PostGIS and its Valkey
config/
  static/household/       the Shared group's categories, read by the household job
  templates/nftables/     table inet personal, rendered by scripts/render.sh from .env
tools/household/          the household ledger's job and its tests: Node, with @actual-app/api pinned to the server
tools/up-fetch/           Up's feed, up-fetch: Rust on Up's client, the binary alone in its image
tools/inbox-zero/         Inbox Zero's image, its settings written in at build, with its bridge and relay
tools/wallos/             Wallos's image, its logo search asking GitHub, not jsDelivr
scripts/                  setup.sh owns the install order, and each script says what it does
docs/
  01-proxmox.md           the VM: its settings, storage, backups, rebuilding it and Proxmox's firewall
  02-install.md           installing, and each app's first run
  03-services.md          every service, and how they reach each other
  04-security.md          the layers, what each stops and how to prove it
  05-operations.md        updates, backups, the copy off the VM, recovery and failure modes
  06-household.md         the household ledger: model, setup, habits, pitfalls, alerts and upgrades
  decisions.md            each decision in force, why it stands and what a naive change would break
  gaps.md                 the gaps still open
  records.md              the latest run of each part no automated check repeats
  plans/receipts-ocr.md   proposed, not built: receipts read on the phone and fed to the ledger
  plans/bank-feeds.md     proposed, not built: CommBank and ANZ by open banking or file
AGENTS.md                 the briefing: what the VM is and what must hold
```

## Relationship to the gateway

The gateway's routes are in the gateway's
`config/templates/traefik/dynamic/personal.yaml.tmpl`, each on
`chain-personal` but openNutrition's for openGym's web app, on
`chain-internal`, and Dawarich's map, on `chain-personal-map`, the same with a
policy of what the page may load. What a device asks with nobody waiting is in
`personal-polled.yaml.tmpl` beside it, on `chain-internal`, and wakes nothing:
the bills' calendar's one secret path and what a phone sends Dawarich. Its
Authentik side (the group `personal`, a forward-auth application per route and
the eight OpenID clients) is in its
`config/static/authentik/blueprints/access.yaml`. Its `make validate` compares
the ports those routes use, its monitors' health paths, the clients' IDs,
secrets and issuers, the redirect and scopes each app names in its settings
(Wallos's redirect, and Ghostfolio's, Wallos's and linkding's scopes, Actual's
built-in `openid email profile` and Nametag's `openid profile email` are not
read) and the shared values with this directory, beside it in a full clone
(`PERSONAL_REPO`, by default `../personal`). The two share four values,
spelled identically in both `.env` files: `VM_PERSONAL_HOST`, `PI_LAN_IP`,
`ADMIN_SUBNET` and `DOMAIN`, the gateway's private zone, under which every app
and Authentik are found. The gateway keeps a copy of `COMPOSE_PROFILES` as
`PERSONAL_PROFILES`, and each client's secret is its
`<APP>_OIDC_CLIENT_SECRET`, derived here as `<APP>_SSO_CLIENT_SECRET` from
`SSO_SEED`, the gateway's `PERSONAL_SSO_SEED`. AGENTS.md section 4 lists the
whole contract.
