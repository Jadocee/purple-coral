# AGENTS.md

Briefing for any LLM or engineer picking this project up. Read it before
changing anything. It records what exists and **why**, so that a decision
already argued through is not quietly reverted by a later change optimising
for something else. It follows the conventions of the media VM's
AGENTS.md, on whose stack this one is modelled, and of the gateway's,
which both serve.

---

## 1. The goal

The personal stack for one Proxmox VM on the LAN, behind the Raspberry Pi
that runs gateway/. The Pi terminates TLS, authenticates and routes. This VM
runs the couple's own apps: Actual Budget, Ghostfolio with its Postgres and
Valkey, Wallos, linkding and the household ledger's job, which keeps the two
partners' private budgets agreeing on who owes whom and keeps the rent book.
openGym, Inbox Zero, Nametag, openNutrition and Dawarich are installs of
their own, each behind a profile.

The gateway's design assumes two things about the VM that only the VM can
enforce: that it answers the Pi and nothing else, and that what runs on it,
a container the stack's account starts by hand included, reaches nothing at
home but the resolvers and, from the addresses it fixes, Authentik. Both are
enforced here: by table inet personal on the VM and table inet
personal_netns inside the network namespace of the account the stack runs
as, whose models `validate.sh` walks before they are loaded (section 3,
invariant 16), and by Proxmox's firewall around it. Everything here is the
household's finances, what the couple write down and where they have been,
so a third concern runs through what follows: each app's own way round
Authentik is shut, and the data leaves the VM only encrypted.

What has not been proven is in docs/gaps.md, first how far the install has
gone on the VM itself (section 7, item 41).

---

## 2. Architecture

```
Pi (PI_LAN_IP) ──► VM_PERSONAL_HOST:<port> ──► table inet personal, input
                                                 │ from @pi to a published port: accept
                                                 │ anything else from LAN_IF: drop
                                                 ▼ the account's relay, into its namespace,
                                                   where table inet personal_netns decides
                 ┌───────────────────────────────┴──────────────────────────┐
                 ▼                                                          ▼
 personal_direct, icc off                               personal_ingress, icc off
 linkding 172.29.1.11  wallos 172.29.1.12               actual 172.29.2.10
 ghostfolio 172.29.1.13  up-fetch, run only             nametag 172.29.2.16
 inbox-zero 172.29.1.14                                 opengym-api 172.29.2.17
                 │                                      dawarich 172.29.2.18
                 │                                      opengym
                 │                                                          │
                 ▼ the internet, DNS_SERVERS,                               ▼ .10, .16 to .18: the Pi's 443
   .11 to .13: the Pi's 443, for Authentik            .16: public tcp 465 and 587,
   .14: the Pi's 443, for Ollama                      and DNS_SERVERS, ✗ nothing else
   (no other address at home)

 personal_folio (internal): ghostfolio, ghostfolio-db, ghostfolio-cache.
 personal_apps (internal): actual, and the household job while it runs.
 personal_ingress: the bills' calendar too, from a dynamic address, with
   no egress at all.
 personal_gym (internal): opengym, and opengym-api at 172.29.6.10.
 personal_inbox (internal): inbox-zero, inbox-zero-db, inbox-zero-cache,
   inbox-zero-kv, inbox-zero-relay. inbox-zero and its relay are on
   personal_direct too, inbox-zero at 172.29.1.14 and the relay from a
   dynamic address: Gmail, Google's sign-in, a provider's model and
   Pub/Sub, pulled.
 personal_circle (internal): nametag, and nametag-db at 172.29.8.10.
 personal_nutrition (internal): opennutrition, the seed while it runs, and
   opennutrition-db at 172.29.9.10. opennutrition is on personal_direct
   too, from a dynamic address, for Open Food Facts and NIH, and on
   personal_gym at 172.29.6.11, which opens opengym-api's 3000 alone.
 personal_places (internal): dawarich, dawarich-db at 172.29.10.10 and
   dawarich-cache at 172.29.10.11.
 the account's own sockets: an ad hoc podman run, and the household job's
   build, through pasta, held by table inet personal's output chain to
   DNS_SERVERS, the Pi's 443 and the internet, and no other address at home.
```

| Network | Bridge | Subnet, dynamic range | Internal | ICC | Egress the firewall allows |
|---|---|---|---|---|---|
| `personal_direct` | `pers-direct` | 172.29.1.0/24, .128/25 | no | off | the internet, up-fetch's Up API among it, from a dynamic address while it runs, and DNS to `DNS_SERVERS`. The Pi's 443 from the fixed addresses of linkding, Wallos and Ghostfolio, for Authentik, and of Inbox Zero, for Ollama, alone, and no other address at home |
| `personal_ingress` | `pers-ingress` | 172.29.2.0/24, .128/25 | no | off | none, but the Pi's 443 from the fixed addresses of Actual, Nametag, openGym's server and Dawarich, and public tcp 465 and 587 and DNS to `DNS_SERVERS` from Nametag's: it exists so a container can publish a port, openGym's nginx's among them |
| `personal_apps` | `pers-apps` | 172.29.3.0/24, .128/25 | yes | on | none: Actual and the household job |
| `personal_folio` | `pers-folio` | 172.29.4.0/24, .128/25 | yes | on | none: Ghostfolio, its Postgres and its Valkey |
| `personal_gym` | `pers-gym` | 172.29.6.0/24, .128/25 | yes | on | none: openGym's nginx and its server, and openNutrition's fixed address to the server's 3000 alone, which nothing there may open |
| `personal_inbox` | `pers-inbox` | 172.29.7.0/24, .128/25 | yes | on | none: Inbox Zero, its Postgres, its Valkey, the bridge and the relay |
| `personal_circle` | `pers-circle` | 172.29.8.0/24, .128/25 | yes | on | none: Nametag and its Postgres |
| `personal_nutrition` | `pers-nutrition` | 172.29.9.0/24, .128/25 | yes | on | none: openNutrition, its seed and its Postgres |
| `personal_places` | `pers-places` | 172.29.10.0/24, .128/25 | yes | on | none: Dawarich, its Postgres with PostGIS and its Valkey |

The rows are `PERSONAL_NETWORKS` in `scripts/lib.sh`, the fixed addresses
`PERSONAL_FIXED` there, and the ports each app publishes on
`VM_PERSONAL_HOST`, host to container, are Actual's 5006:5006, Ghostfolio's
3333:3333, Wallos's 8282:80, linkding's 9090:9090, openGym's 8383:8080,
Inbox Zero's 8484:3000, Nametag's 8585:3000, openNutrition's 8686:3000, the
bills' calendar's 8787:8080 and Dawarich's 8888:3000.

---

## 3. Invariants: do not break these

1. **Every published port binds to `VM_PERSONAL_HOST`, written
   `${VM_PERSONAL_HOST:?...}:HOST:CONTAINER`**, and only the input chain
   decides who reaches it. `validate.sh` fails a port on any other address,
   in any other form (which the gateway's parity cannot read) or published
   twice, and a `VM_PERSONAL_HOST` that is not a private LAN host's address
   or that sits inside `ADMIN_SUBNET` or `PERSONAL_RANGE`.
2. **A published port is the account's relay, admitted in `input` from the
   Pi alone.** Each is the account's own listener on `VM_PERSONAL_HOST`,
   which relays it into its container inside the account's namespace, so
   the VM forwards nothing, and its forward chain drops everything. This is
   the rootless form of the gateway's invariant 11, and of the media VM's 2,
   where the port is DNAT'd and filtered in `forward`. A container that asks
   for a published port at the VM's own address meets the namespace's own
   copy of that address, which pasta gives it, where nothing listens, so it
   goes round no forward authentication. `validate.sh` walks both tables and
   fails any flow from `LAN_IF` that reaches a published port from any
   address but the Pi's, and any the VM would route.
3. **Networks are external, declared once** in `PERSONAL_NETWORKS` in
   `scripts/lib.sh`, with the bridge names the firewall template names.
   Every service declares its networks. The project's default network is an
   undeclared bridge, and is dropped. No network has a name service: each
   backend is found by a hosts line at its fixed address (invariant 6).
   `validate.sh` compares the list with the stacks, the templates and the
   networks the account's Podman holds, and `host-prep.sh` recreates one
   that differs while nothing is attached.
4. **Inter-container traffic is off on `personal_direct` and
   `personal_ingress`**: Podman has no option against it, so table inet
   personal_netns drops each bridge's traffic to itself, with `br_netfilter`
   loaded, which the namespace inherits. `validate.sh` ties the `icc` column
   to the namespace template's drops both ways. `smoke.sh` probes every
   neighbour's port, Wallos's unpublished 9000 included, from a dynamic
   address.
5. **Every exception in the firewall is keyed to a fixed address**, below
   its network's dynamic range, set by the service's `ipv4_address`,
   declared in `PERSONAL_FIXED` and written literally in the namespace's
   template. `validate.sh` ties the three together both ways, reading the
   template as nft lists it, holds the exception to the Pi's 443 to the apps
   that sign in through Authentik and Inbox Zero's model, and fails any
   accept towards the LAN, from a network other than `personal_direct`, that
   names no fixed source address. `smoke.sh` proves each from inside the
   container that holds it.
6. **No network has a name service, and the Pi is admitted before the
   relay.** Each network is made with no name service, so each container
   asks `DNS_SERVERS` itself, from its own address, where the namespace's
   table judges it, and finds its backend by a hosts line at the backend's
   fixed address. Podman's aardvark-dns would answer NXDOMAIN for every
   outside name on an internal network, and resolve the rest from the
   host's own namespace, where no table sees who asked, so every network
   could resolve. The account's relay takes each connection to a published
   port, so its container sees the relay's address, and only the VM's input
   chain sees the Pi. `smoke.sh` fails a dynamic address on
   `personal_ingress` that resolves.
7. **Each app's sign-in is pinned in its stack file**, never left to its UI
   or its defaults. `validate.sh` holds every pinned setting to its value
   (`PINS` in its invariants) and refuses `LD_SUPERUSER_*`. `smoke.sh` reads
   what each app does with them, daily: Actual bootstrapped with OpenID
   alone and no password in its account database, Ghostfolio's token sign-in
   off and its sign-up on for its sign-in through Authentik, Wallos with no
   password field and its one account keyed to the claim, no linkding
   account with a usable password, openGym offering Authentik alone, its
   server reaching the Pi's 443 and not the internet, openNutrition making
   an account by invite alone and answering openGym's origin alone, and
   Dawarich with no password field, its first-run page shut, its API
   refusing whoever holds no key and no administrator but the one `.env`
   names.
8. **Every database is dumped, never tarred.** `PERSONAL_DATABASES` in
   `scripts/lib.sh` names each server, and `EXCLUDES` in `scripts/backup.sh`
   leaves its data directory out of the archive. `validate.sh` ties the list
   to the stack both ways, to `EXCLUDES` and to each server's data directory
   at `CONFIG_ROOT/<service>`, and requires Postgres pinned at one tag, and
   Dawarich's image of it with PostGIS at the same major, read from the
   `image:` lines as the drill reads them. `backup.sh` fails a server that
   is not running while it has no profile or its profile is on.
9. **Every tree under `CONFIG_ROOT` has a declared owner**: `PUID:PGID` for
   `personal_dirs`, the image's own account for `PERSONAL_IMAGE_OWNED`
   (33:33 for linkding, 82:82 for Wallos's database and logos). Every bind
   mount under `CONFIG_ROOT` is one of them, written by a container that
   runs as its owner, and a restore puts each file's owner back as
   recorded, never with `chown -R`. `validate.sh` holds each service's `user:` to `RUNS_AS` and
   each mount to its tree. The drill fails an archive whose `OWNERS` does
   not match its snapshots.
10. **Actual's server, `@actual-app/api` and the household job's image move
    together**: the `actual-server` pin, `package.json`, `package-lock.json`
    and the `personal-household:<version>` tag are one version.
    `validate.sh` and `check-tags.sh` both fail them apart.
11. **`jobs` is run-only.** Its two services, the household job and Up's
    fetch, are never started by `up`: never in `COMPOSE_PROFILES`,
    `restart: "no"`, no ports. The job on internal networks alone, the
    fetch on `personal_direct` alone (invariant 18). `validate.sh` checks
    all four.
12. **`.env` is never committed and never archived in plaintext**, and holds
    plain `KEY=value` lines only. `load_env` parses it literally, never by
    sourcing it. Every archive carries it encrypted to
    `BACKUP_AGE_RECIPIENT`, which `validate.sh` requires. `backup.sh` fails
    a night it could not encrypt it, after writing the archive with the
    variable names alone.
13. **Never `nft flush ruleset`.** netavark's rules are in a table of its
    own, inside the account's namespace beside table inet personal_netns.
    `firewall.sh` replaces table inet personal and that one, and nothing
    else, and restores only the VM's on revert. Its drop-in stops
    `nftables.service` with a delete of this table alone. `validate.sh`
    reads the rendered file's statements as nft's scanner does and fails
    any but `table inet personal`, `delete table inet personal` and then the
    table, and fails any table nft makes of the file beside this one: a
    flush, or a delete of another table, leaves nothing nft lists.
14. **A check must be able to fail.** Every check in `validate.sh` and
    `smoke.sh` was made to fail on purpose (section 8). A check that cannot
    run says so and does not count as a pass.
15. **Proxmox's firewall around the VM drops by default both ways, ends each
    way in a drop of its own, and lists the internet it grants**, rendered
    from `.env` by `proxmox_firewall` in `scripts/lib.sh`, through
    `tools/vmfirewall.py`, and nowhere else. `validate.sh` walks it,
    at the ports the stacks publish and every port a rule names as well as a
    fixed set, from and to every address a rule names, at its edges and in
    its own family, IPv6 included, as well as a fixed few, a second time
    with both policies read as ACCEPT, and holds its internet to the
    complement of table inet personal's private set. `smoke.sh` fails while
    the host does not enforce it.
16. **Both tables keep their model, which `validate.sh` walks** from the
    rendered templates as nft lists them in a scratch namespace. There each
    is the only table its file makes (invariant 13), and every chain on a
    hook sees each new connection, as the kernel evaluates them. In table
    inet personal, the input chain drops by policy. It accepts nothing but
    replies, loopback, the listed ICMP, DHCP's answer, the Pi to the
    published ports and SSH on `LAN_IF` from `@ssh_from`, which holds the Pi
    and `ADMIN_SUBNET` alone. What is left is logged as it is dropped, but
    for broadcast and multicast. Nothing is routed. The output chain holds the
    account's UID to the Pi's 443, the internet and DNS through `@resolvers`
    (`DNS_SERVERS`), and nothing else at home. The table also passes, on
    `LAN_IF`, the few ICMPv6 types a LAN host needs to answer `smoke.sh`'s
    ping of `ff02::1` (the estate's docs/decisions.md, A VM's own firewall
    lets its IPv6 check fail). In table inet personal_netns,
    `personal_direct` reaches `DNS_SERVERS` and the internet, and the Pi's
    443 from the Authentik clients' addresses alone. `personal_ingress`
    reaches what its fixed addresses may alone, and the internal networks reach
    nothing out. Nothing reaches a neighbour on an outward network or
    crosses networks, and an undeclared bridge (Podman's `podman0` among
    them) passes nothing. Invariant 5 holds each exception's source.
    `firewall.sh --check` compares the loaded tables with whatever the
    templates say and `smoke.sh` cannot see the LAN's side from the VM, so
    without this an edit that let the LAN or SSH in would pass every check
    here and meet Proxmox's firewall alone.
17. **The household job changes no transaction but its own, and writes them
    only through the awaited `transactions-batch-update`.** Beside the model
    `make household` converges (the IOU account, given its name where it has
    another and never made beside itself, the `Shared` group and rules S, G
    and T, the accounts `.env` names, made empty, the `Joint` category, the
    joint budget's `Contributions` and a budget a partner lacks, made and
    handed to them), it adds, changes and deletes, in an IOU account, only
    rows whose import ID starts `mirror:`, dated on or after
    `HOUSEHOLD_SINCE`. In the budget a share comes from, it writes only the
    import IDs of a shared purchase's split lines, and the split rule S or G
    would have made of a whole purchase they never saw: on an account
    `HOUSEHOLD_<X>_ACCOUNTS` lists, dated on or after `HOUSEHOLD_SINCE`, in
    a `Shared` category without `#theirs` or tagged `#theirs`. Never a
    split, a split's line, a transfer, a starting balance, a zero amount or
    a row in the IOU account. Never the API's `updateTransaction` on a
    split, which lost a line's transfer until 26.11.0
    (actualbudget/actual#9104). Up's feed imports into the accounts
    `HOUSEHOLD_<X>_UP_ACCOUNTS` maps, and the joint budget's, through
    Actual's own import. That import gives a row typed by hand, or a
    transfer's far side, the matching transaction's ID. It also stamps those
    accounts' split lines and statement rows (invariant 18), gives a
    starting balance only to an account that holds nothing yet, and joins
    the two sides of a transfer where one came in before the other's account
    was fed, neither of them split, deleted or a transfer already. The rent
    book changes no transaction. In the budget `HOUSEHOLD_RENT_BUDGET`
    names, it keeps the one-time schedule `Rent due`, found by its name, and
    the two cards of the dashboard page `Rent`, each found by its first
    line. It leaves a repeating schedule of that name and every other card
    alone. The harness in `tools/household/test` holds each against
    actual-server 26.12.0, the rows it must leave alone among them (section
    5).
18. **Up's feed is split by what each half holds, and `validate.sh` holds
    the split.** `up-fetch` is an image of its own, built from
    `tools/up-fetch` and never pulled: the Rust binary alone, FROM scratch,
    run by the image's own entrypoint. It is on `personal_direct` alone,
    mounting `CONFIG_ROOT/household/feeds` at `/feeds` and nothing else, on
    a read-only root and given no `HOUSEHOLD_TOKEN`, `ACTUAL_SERVER_URL` or
    budget password. The job, also read-only, is given no Up token. An
    `up-fetch` that reached Actual or held its token would put both budgets
    one hop from the internet. A job holding an Up token would put that
    token one hop from Actual's compromise. The feed imports settled
    transactions alone, never one whose Up ID any account of the budget
    already holds, deleted or not, and stamps every split line in a fed
    account that an import could merge into, first, and every row a
    statement imported by hand left there without an ID before the cut-over.
    `tools/household/test/up.test.mjs` holds each.

---

## 4. Relationship to the gateway

The gateway points here, as it does to media/ and apps/, and compares what
it must agree with from its own `validate.sh` whenever this directory sits
beside it, as in a full clone (`PERSONAL_REPO`, default `../personal`, its
invariant 16).

The contract, all of it:

- `VM_PERSONAL_HOST`, `PI_LAN_IP`, `ADMIN_SUBNET` and `DOMAIN` mean the same
  thing in both `.env` files, and the gateway's `PERSONAL_PROFILES` is this
  `.env`'s `COMPOSE_PROFILES`, so its Uptime Kuma watches openGym only while
  `gym` is on, Inbox Zero while `inbox` is, Nametag while `circle` is,
  openNutrition while `nutrition` is and Dawarich while `places` is. The
  router reserves `VM_PERSONAL_HOST`, 192.168.0.23 in the examples, outside
  its DHCP pool (the gateway's docs/05-router.md).
- Each port the gateway routes to (5006, 3333, 8282, 9090, 8383, 8484, 8585,
  8686, 8787 and 8888) is published here on `VM_PERSONAL_HOST`, in short
  syntax. Its `personal.yaml.tmpl` has one router per service here, named
  for it: `actual` at `budget.${DOMAIN}`, `ghostfolio` at
  `wealth.${DOMAIN}`, `wallos` at `subs.${DOMAIN}`, `linkding` at
  `links.${DOMAIN}`, `opengym` at `gym.${DOMAIN}`, `inbox-zero` at
  `inbox.${DOMAIN}`, `nametag` at `circle.${DOMAIN}`, `opennutrition` at
  `nutrition.${DOMAIN}`, with `opennutrition-integration` beside it, and
  `dawarich` at `places.${DOMAIN}`, with `dawarich-key` beside it for the
  page that shows a phone's key. Its `personal-polled.yaml.tmpl` has `bills`
  at `bills.${DOMAIN}` and `dawarich-api` at `places.${DOMAIN}`, which
  devices ask in the background, so neither wakes a sleeping host. Each
  router's health check, and its Uptime Kuma monitor keyed by the same name,
  asks the path the service's healthcheck here asks, read from
  `http://127.0.0.1:<container port><path>`: `/health`, `/api/v1/health`,
  `/health.php`, `/health`, `/api/health`, `/api/health`, `/api/health`,
  `/api/v1/health`, `/health` and `/api/v1/ready`. The last is asked with
  `Host: places.${DOMAIN}` and `X-Forwarded-Proto: https`, without which
  Dawarich answers 403 or a redirect. Inbox Zero's webhooks and scheduled
  routes are refused there, 418, as only its relay here calls them, and so
  are Nametag's scheduled calls, which `scripts/circle.sh` makes on the VM,
  its billing and its own password sign-up and reset. Ghostfolio's sign-in
  by security token, its anonymous sign-up and the routes that issue a token
  are refused there too, so its sign-in through Authentik is the one way to
  an account. openNutrition's AI settings and its sign-in for another device
  are refused there as well, as `AI_PROVIDER=none` here holds only until one
  save of the first. So are Dawarich's first-run page, every change at
  `/api/v1/users/me`, where a key alone deletes an account, and any request
  with a key that `dawarich-api` does not name.
- Every route but `opennutrition-integration`, `bills` and `dawarich-api` is
  on `chain-personal`, chain-household's composition (security-headers,
  lan-only, compress, authentik), or, for Dawarich's pages,
  `chain-personal-map`, the same with a policy of what the page may load,
  and every application on either admits the group `personal` alone.
  `opennutrition-integration` serves openNutrition's pairing redeem and
  summary to openGym's web app on `chain-internal`, by their exact paths and
  methods, for the origin `INTEGRATION_ORIGINS` names here. `bills` serves
  the calendar's one secret path on `chain-internal`, as a phone's calendar
  passes no forward auth, and `bills-refused` answers the rest of its host
  with Traefik's 418. `dawarich-api` takes what a phone sends Dawarich and
  its app reads back on `chain-internal`, by path and method, each request
  with its member's key, for the same reason. Every chain's
  `security-headers` empties `CF-Connecting-IP`, which openNutrition's
  throttles would read first. Membership is given by hand in Authentik,
  never by an invitation, which lands in `jellyfin-users` or another group
  marked for invitations, and refuses `personal`. `personal` has no parent
  and no child. Administrators are not in it unless added like a partner.
  The gateway's `validate.sh` holds all of that (its invariant 14). A
  partner who administers the gateway is added by an everyday account, their
  `gateway-admins` account staying out (docs/02-install.md, section 2),
  which nothing checks.
- The OpenID clients are the gateway's: its `access.yaml` declares `actual`,
  `ghostfolio`, `wallos`, `linkding`, `nametag`, `opengym`, `inbox_zero` and
  `dawarich`, each confidential, `authorization_code` alone, with one strict
  redirect URI on its route (`/openid/callback`, `/api/auth/oidc/callback`,
  `/index.php`, `/oidc/callback/`, `/api/auth/callback/oidc`,
  `/api/oidc/callback`, `/api/auth/sso/callback/authentik` and
  `/users/auth/openid_connect/callback`) and the self-signed signing key,
  bound to `personal` alone. Each is declared whether its app's profile is
  on here or not. `<APP>_SSO_CLIENT_ID` here is fixed to the client's ID,
  and `<APP>_SSO_CLIENT_SECRET` here is its `<APP>_OIDC_CLIENT_SECRET`,
  which each side derives from the seed the two share, the gateway's
  `PERSONAL_SSO_SEED` and `SSO_SEED` here, with `../tools/sso-secret.py`, so
  only the seed is ever copied (docs/decisions.md). Each side's
  `make reload` derives the secrets its `.env` lacks and keeps one already
  set, and the gateway's gives each to its client. Each issuer is
  `https://auth.${DOMAIN}/application/o/<client ID>/`, trailing slash
  included, but Inbox Zero's, whose slug is `inbox-zero`. Their scopes are
  upstream's `openid` and `profile` and the gateway's `Personal email`,
  whose `email_verified` is the account's own attribute of that name, set by
  an administrator. Wallos's add `wallos`, whose `wallos_account` is
  `household` for every member of `personal`, and openGym's add `opengym`,
  whose `opengym_groups` is `personal` for every member, inherited
  membership included. The gateway's `validate.sh` compares the IDs, the
  secrets, the slugs, the issuers and each app's own address with this
  directory's stacks and `.env`. It compares each redirect URI, as the app's
  settings name it or as the app builds it, and the scopes where its
  settings name them. openGym's client returns to its web container, whose
  server signs in, so the comparison follows the web container to the one
  dependency that names a client. Actual's scopes, built in as
  `openid email profile`, are not read.
- Authentik is at `https://auth.${DOMAIN}`, on `chain-identity`, which
  admits `VM_PERSONAL_HOST` as a LAN address: each client's code exchange
  arrives from there, from its container's fixed address. The gateway
  requires a second factor on every Authentik login. This repository relies
  on it and does not repeat it.
- The gateway drops WireGuard peers' traffic to `VM_PERSONAL_HOST` on every
  port, SSH included, as to every private address, because from here a peer
  is indistinguishable from Traefik. A peer reaches the stack through
  Traefik alone.
- `DOMAIN` is the gateway's private zone, published nowhere. The gateway
  publishes nothing to the internet but WireGuard, so every URL in these
  docs works on the LAN or through the tunnel only.
- The Pi answers every LAN host on 80, and its Squid refuses every
  destination at home. `smoke.sh` proves Proxmox's firewall around this VM
  by the first, the Pi's 80 timing out for this VM alone, and that firewall
  grants the VM 3128 on the strength of the second.
- The gateway's recovery tools, Traefik's dashboard, AdGuard and wg-easy,
  answer the LAN with no second factor, and refuse `VM_PERSONAL_HOST` by its
  address: its `recovery-refused` answers 418 at `traefik.`, `dns.` and
  `vpn.${DOMAIN}`, which `smoke.sh` checks from here, and its firewall drops
  the VM from the Pi's SSH and wg-easy's API.
- Actual's sign-in returns through `/openid-cb?token=<session token>`, and
  Ghostfolio's paths name the portfolio's holdings, its sign-in having
  returned through `/<language>/auth/<token>` before 3.104.0, so neither
  router writes an access log. Nor do Inbox Zero's, whose paths name the
  senders and threads of the couple's mail, Nametag's, whose searches name
  the people the couple knows, openNutrition's, whose paths carry the
  diary's days and what the couple eats, or any of Dawarich's, whose
  addresses carry the days and places looked at and may carry a phone's key.
  Wallos's sign-out sends the ID token to Authentik's end-session endpoint
  as `id_token_hint`, which the gateway's Vector blanks in its off-box copy
  of the access log. Its local log and that log's archive keep it (the
  gateway's docs/decisions.md).

---

## 5. Decisions already made: do not silently revert

[docs/decisions.md](docs/decisions.md) holds each decision in force, one
section each, so a reference to section 5 reads there. Before changing a
component, search that page for its name and read every section that names
it. A change to behaviour a section describes updates that section in the
same commit.

---

## 6. Conventions

- **Comments** convey intent. No narration of what a line obviously does.
- **Australian English** in prose, and the estate's typography (the root
  AGENTS.md, section 5): no dash between clauses, a spaced hyphen
  included, no semicolon and no section sign, with "section N" spelled
  out.
  Docs refer to docs as plain paths, `docs/01-proxmox.md, section 6`.
- **Pins** are exact releases. `make check-tags` reports drift (across tag
  shapes too) and the household lockstep. Holds live in `HELD` in
  `check-tags.sh`, within a release line, beside the pin and in section 5.
  `validate.sh` refuses a tag that names less than a whole release (three
  version parts, or Postgres's two). It also refuses an image without
  `docker.io/` or `ghcr.io/` and a household job built `FROM` anything less.
- **Option names** are verified against the pinned release's source, not
  memory. Each section of docs/decisions.md names the file or the run it
  came from.
- **Secrets** come from `.env` only, never a stack file or template.
- **Optional services** are Compose profiles, never commented out, each
  service under one at most. A job that only ever runs is a profile in
  `RUN_ONLY_PROFILES`.
- **Every address, network and database is declared once**, in
  `scripts/lib.sh`, and the stacks, the firewall template, `backup.sh`,
  `restore.sh`, `host-prep.sh`, `validate.sh` and `smoke.sh` read it there.
- **A setting `validate.sh` pins** (`PINS`, `CAP_ADD`, `RUNS_AS`) changes
  there in the same commit as the stack file, with its reason in section 5.
- **Scripts**: `setup.sh` is the install order and the only place it exists.
  A script is a step, a unit `schedule.sh` installs or a make target, which
  `validate.sh` checks of every one but `lib.sh` and `render.sh`.

### Workflow for any change

```bash
make validate     # the gate
make up
make smoke
```

A change to a published port, a health path, a sign-in setting or a shared
value: run the gateway's `make validate` with this directory beside it as
well. A change under `tools/household` or `tools/up-fetch`, or a move of
Actual's pin: `cargo test` and `cargo build --release` in `tools/up-fetch`,
then `cd tools/household && npm ci && npm test` (docs/06-household.md,
section 9).

---

## 7. Known gaps

[docs/gaps.md](docs/gaps.md) holds the gaps still open, numbered, so a
reference to an item of section 7 reads there. Read them before changing
what they name.

---

## 8. What was run, and what it showed

[docs/records.md](docs/records.md) holds the latest run of each part that no
automated check repeats, so a reference to section 8 reads there.
