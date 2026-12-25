# Security

## What the gateway assumes, and where it is enforced

The gateway authenticates on the VM's behalf: `chain-personal` admits every
LAN device and WireGuard peer, and passes a request on only with an
Authentik session, second factor and all, for an account in the group
`personal`. That means something only if the VM cannot be reached around it,
and the gateway's own docs/03-security.md makes it the first condition: a VM
must not be directly reachable, or "the authentication is decorative". The
Pi cannot enforce that: LAN traffic to the VM never crosses it. This
repository does.

| Layer | Stops | Proven by |
|---|---|---|
| Proxmox's firewall around the VM, from `make proxmox-firewall` (docs/01-proxmox.md, section 6) | root on the VM, which can rewrite every layer below: anything sent into the LAN but `DNS_SERVERS`' 53 and the Pi's 443 and 3128, anything over IPv6, broadcast or multicast, a packet sent as another address or MAC, and every LAN host but the Pi, and `ADMIN_SUBNET`'s SSH and ping, reaching the VM at all | `validate.sh` walks the file over some 4,200 flows, at every published port, every port a rule names and every address one names, IPv6 included. Smoke test: the Pi's 80, which it answers every LAN host, does not answer the VM while its 443 does, no IPv6 neighbour answers, and `VM_PERSONAL_HOST` is no DHCP lease |
| Ports bind to `VM_PERSONAL_HOST`, in short syntax | publishing on an address the firewall does not guard. A port the gateway's parity cannot read | `validate.sh` fails any other binding or form, and a port published twice |
| Input chain: the published ports from `@pi` only, where the account's relay listens | every LAN host but the Pi, at every published port, a port added later included | `validate.sh` walks both tables, the VM's and the namespace's: the Pi's accept (`@pi` being `PI_LAN_IP` alone) and nothing else from the LAN. Under Docker, in the stand-in house, the Pi opened all five ports and a television and an admin machine none (AGENTS.md section 8). The check below tests it too, from a LAN client |
| Forward chain: nothing forwarded at all | a LAN host routing to container addresses, which are the account's namespace's alone | `validate.sh` walks it. Under Docker the chain's drop of `LAN_IF` held it, whose counter took every other LAN host's attempt in the stand-in house |
| Input chain: policy drop, SSH on `LAN_IF` from `@ssh_from` alone, ICMPv6 echo replies on `LAN_IF` ahead of the invalid drop, and a multicast querier's question there | every LAN host but the Pi and `ADMIN_SUBNET` reaching what listens on the VM itself, SSH among it. The smoke test's IPv6 check passing whatever Proxmox does (the estate's docs/decisions.md, A VM's own firewall lets its IPv6 check fail) | `validate.sh` reads the input chain: policy drop, nothing accepted but replies, loopback, the listed ICMP, the echo replies ahead of the first drop, the querier's question, DHCP's answer, that SSH rule and the Pi's to the published ports, `@ssh_from` within the Pi and `ADMIN_SUBNET`, no jump, and no chain on a hook the walk does not model. So does the check below, and Proxmox's firewall holds it as well |
| A published port is no way between containers | a container on the VM opening a port at `VM_PERSONAL_HOST`, round the gateway's forward authentication, which pasta answers inside the namespace with its own copy of that address, where nothing listens, and which the VM's output chain refuses the account besides | Smoke test: a probe on each network opens none of the published ports at the VM's own address. Under Docker the forward chain's drop of every other DNAT'd connection held it, which in the stand-in house, inserted by hand, closed every probe that had opened one (AGENTS.md section 8) |
| Forward auth bound to `personal`, on the gateway | every LAN device, WireGuard peer and household account that is not one of the couple | the gateway's `validate.sh` (its invariant 14), with this directory beside it |
| Each app's own sign-in, pinned in its stack file | a way round Authentik in the app itself: a password, a token, a sign-up, a header | `validate.sh` holds every pinned setting (`PINS`) and refuses `LD_SUPERUSER_*`. The smoke test reads each app, below |
| Actual knows OpenID alone | a password bootstrap by whoever reaches a server that started without Authentik. A password beside OpenID | smoke test: `/account/needs-bootstrap` reports OpenID alone and multi-user, and the account database's `auth` table holds `openid` and nothing else |
| Ghostfolio: OpenID, its token sign-in hidden, and its anonymous sign-up and the routes that issue a token refused at the gateway, so a first sign-in through Authentik is the one way to an account | an account made, or a sign-in by security token, round Authentik | smoke test: `/api/v1/info` grants `enableAuthOidc` and `createUserAccount`, and not `enableAuthToken`, and no account holds a security token. The gateway's smoke test probes each refused route |
| Wallos: one account, made by the stack step and keyed to the claim both partners carry, no password, no account made at sign-in | a posted password, an account for anyone Authentik admits, the shared account registered by whoever reaches Wallos first, and Disable Login | `validate.sh` pins each setting. Smoke test: the sign-in page has no password field and links Authentik, the API's sign-in refuses a password, a stranger is asked to sign in, not let in, and Wallos holds one account, keyed to `wallos_account: household`. The claim's sign-in was run against a stand-in identity provider (AGENTS.md section 8) |
| linkding: no account with a usable password. No header sign-in | the hidden form's posted password, round Authentik. A username header anything on the Pi could send | smoke test: counts the accounts with a usable password, as uWSGI's account, and fails any. `validate.sh` holds `LD_ENABLE_AUTH_PROXY` off |
| openGym: OpenID alone, for the group `personal`, and a passkey bound to `gym.${DOMAIN}` for an administrator's profile alone. No password, no guest mode, no other sign-up without an administrator's code, nobody made admin by being first, no admin view of workouts, the AI Coach off | a profile made round Authentik, by a passkey, a password or whoever reaches the route, a profile taken over by an address that matches, workouts held in one browser, out of the backup, an admin who sees both profiles' workouts, and workouts sent to a model's provider | `validate.sh` pins `OIDC_ONLY`, `INVITE_ONLY`, `OIDC_ALLOWED_GROUPS`, `OIDC_EMAIL_LINKING`, `RP_ID`, `ORIGIN`, `ALLOW_GUEST`, `ADMIN_DATA_VIEW` and `COACH_DISABLED`, and fails `FIRST_USER_ADMIN` and `PASSWORD_LOGIN`. Smoke test: `/api/config` offers Authentik alone, with no guest mode and no other sign-up without a code, and `/api/oidc/start` sends the browser to the client `opengym` |
| Nametag: OpenID alone (no password sign-in, sign-up or reset) for an address Authentik vouches for. The scheduled calls run by their secret alone | an account made round Authentik, by a password or by an address nobody vouched for. Reminders sent, or the trash emptied, by whoever calls the cron routes | `validate.sh` pins each setting (`PINS`) and holds Nametag to `personal_ingress` and `personal_circle`, its database to the second alone. Smoke test: `/api/auth/providers` offers `oidc` alone, a password sign-up answers 403 and a scheduled call without the secret 401. The gateway refuses `/api/cron/`, `/api/dev/`, the native apps' sign-in and the password routes with a 418, which its own smoke test probes |
| openGym's server on `personal_gym`, and on `personal_ingress` at a fixed address for its sign-in, publishing nothing | anything but its web container reaching it, or choosing the address its throttle and activity log read. Both profiles' workouts and body weight leaving the VM | `validate.sh` holds the server to those two networks and no port, and nginx to `personal_ingress` and `personal_gym`. The firewall drops all `personal_gym` sends out, and lets the server's fixed address reach the Pi's 443 and nothing else. Smoke test: a probe on `personal_gym` reaches nothing, and the server reaches the Pi's 443 and not the internet |
| openNutrition: forward auth, then accounts of its own, by invite alone after its first. Its AI off, and its AI settings and phone sign-in refused at the gateway | an account made by anyone who passes Authentik. The couple's meals sent to an AI provider by an admin's setting. A phone app's token outliving forward auth | `validate.sh` pins `REGISTRATION_OPEN`, `LOGIN_REQUIRED` and `AI_PROVIDER`, and refuses an AI provider's key. The gateway's `validate.sh` holds the refusals. Smoke test: sign-up asks for an invite |
| openNutrition's fixed address on `personal_gym`: openGym's server's port and nothing else, and nothing of it from openGym | openNutrition reaching openGym's web container or anything else there. openGym's server reaching openNutrition | `validate.sh`'s walk of the namespace's firewall. Smoke test: probes both ways, and that openNutrition reaches the internet and not the Pi |
| openNutrition's two routes for openGym's web app, without forward auth: its summary, and the redeeming of a pairing code | a page on another origin reading a partner's summary. A pairing code guessed, or the guesses' limit reset by a forged address | the gateway's `validate.sh` holds the route to those two paths and methods, and the gateway empties `CF-Connecting-IP`. Smoke test: a wrong code is refused with openGym's origin allowed, and another origin is allowed nothing |
| Dawarich: OpenID alone, no password and no sign-up on its pages or its API. Its first-run page shut by its own command before its server listens, and refused at the gateway | an account made round Authentik. The first visitor of a new or restored database made its administrator | `validate.sh` pins each setting and reads the command. Smoke test: the sign-in page links Authentik and has no password field, sign-up leads away, the API refuses a password sign-in and a sign-up, `/setup` leads to the sign-in, every account is Authentik's and nobody is administrator but the one `.env` names |
| Dawarich's phones: a key instead of a sign-in, on a route of the gateway's for a list of paths and methods, on the LAN and the tunnel alone | a phone's key deleting an account or a point, reading what only the pages need, or reaching any log. A request with no key reaching the app past the sign-in | the gateway's `validate.sh` holds the list, and its smoke test probes the refusals. Smoke test: the API asks for a key |
| Dawarich and its two backends: Authentik and nothing else, at a fixed address, and `personal_places`, which reaches nothing | where the couple have been sent anywhere by a leaked key, an address lookup or a taken-over app | `validate.sh` refuses the setting of any lookup service, reporter or mail server, and holds the three to their networks. Smoke test: Dawarich reaches the Pi's 443 and not the internet, and its cache answers `PING` with `NOAUTH` |
| `personal_direct`: internet only | a compromised Wallos, linkding or Ghostfolio reaching the router, the NAS, Proxmox or the Pi | `validate.sh` reads that what it sends out of `LAN_IF` ends in a drop of every private address, with nothing accepted ahead of it but DNS to `DNS_SERVERS`, the internet and the Authentik clients' 443. Smoke test: a dynamic address reaches the internet and `DNS_SERVERS`, and not the Pi's 443, 3128 or 80 |
| Up's feed in two containers, by what each holds | Up's fetch, which reaches the internet, reaching Actual or holding its token. The household job, which holds it, holding an Up token | `validate.sh`: up-fetch is its own image, the binary alone FROM scratch, built here and never pulled, running the image's own entrypoint, on `personal_direct` alone and mounting `household/feeds` alone. It is given no `HOUSEHOLD_TOKEN`, Actual URL or budget password. The job is given no Up token, and both run on read-only roots. Each made to fail on purpose (AGENTS.md section 8) |
| `personal_ingress` and the internal networks: no way out | egress from what needs none | `validate.sh` reads an unconditional drop of what each sends out of `LAN_IF`, with nothing ahead of it but the fixed addresses' exceptions. Smoke test, one probe per network: no internet, no DNS, no Pi |
| The account's own sockets, which a container run by hand as the account and a step of the household job's or Up's fetch's build leave through pasta: `DNS_SERVERS`, the Pi's 443 and the internet | a container run by hand, or a step of either build, reaching the router, the NAS or Proxmox | `validate.sh`'s walk of the output chain, by the account's UID. Root's Podman runs nothing here, and the forward chain gives its `podman0` no way out. Under Docker, `docker0` was held to `DNS_SERVERS` and the internet, run with it simulated in scratch namespaces (AGENTS.md section 8) |
| The Pi's 443, from the Authentik clients' fixed addresses alone | any other container reaching Traefik. The exception drifting to a container Podman addressed, or outliving the service it was for | `validate.sh` ties each fixed address to the firewall both ways, reading the rules as nft lists them, and the exception to exactly the Authentik clients. Smoke test: each client fetches its own discovery document from inside, Actual's address reaches no internet, and a dynamic address is refused the Pi's 443 |
| Nametag's mail, from its fixed address: public 465 and 587, and DNS | the mail exception widening to the web, or to home, or to every container on `personal_ingress` | `validate.sh` refuses another port, in `.env` or in the firewall's exception, or a mail server written as a private address, and fails any accept towards the LAN from a network but `personal_direct` that names no fixed source. Smoke test: from inside Nametag, a name resolves and the trace host does not open, and with a mail server set the mail server does |
| Inter-container traffic dropped on `personal_direct` and `personal_ingress`, inside the account's namespace | a neighbour reaching Wallos's php-fpm on 9000, or any other app's port, across the bridge, which Podman has no option against | `validate.sh` ties the `icc` column to the namespace template's drops both ways. Smoke test: a probe on each opens none of its neighbours' ports, each of which answers the account's namespace itself |
| Databases and caches on internal networks, publishing nothing. Each Valkey's password | another app, or the LAN, reaching a database | `validate.sh` refuses a database or cache on a network that is not internal, or publishing. Smoke test: each answers its own network alone, and each Valkey answers `PING` with `NOAUTH` |
| Undeclared bridges dropped | a container on a network nobody declared | `validate.sh` compares the stacks, `PERSONAL_NETWORKS` and the template, which must name every declared bridge and no other, and its walk of both tables finds that a bridge nobody declared sends and receives nothing. Smoke test probes every declared network |
| `cap_drop: ALL`, `no-new-privileges`, an account per service, read-only roots | privilege gained after start, raw sockets on a shared bridge and a container writing as another's account | `validate.sh` holds `cap_add` to Wallos's six and linkding's five, `user:` to each service's account and every mount to its tree. Read in each running container's `/proc` (AGENTS.md section 8) |
| Each published port the account's relay alone, and every container's resolvers `DNS_SERVERS`, with no network a name service | another listener taking a port the Pi is admitted to. A container resolving through a resolver of Podman's, past the firewall | `host-prep.sh` writes the account's Podman settings whole, and makes every network with no name service. Smoke test: every published port is held by the account's relay, and a dynamic address on `personal_ingress` resolves nothing |
| Firewall compared live and at boot, not by file alone | a rule deleted from the running table reading as correct. A next boot that loads no table, or whose stop flushes the whole ruleset. A file that loads a table beside this one, or flushes or deletes netavark's | `firewall.sh --check` and the smoke test. `validate.sh` reads the file's statements, and lists the tables nft makes of it |
| Firewall values checked where they are applied | a second Pi, a wide admin range or a Pi or resolver at an unspecified, loopback, link-local or reserved address or inside the containers' range. `make firewall`, which skips `validate.sh`, would carry it into the ruleset | `firewall.sh` and `proxmox-firewall.sh` refuse them before they render (`firewall_values` in `scripts/lib.sh`) |
| `.env` and the archives encrypted, the copy off the VM by a key that cannot delete | the sign-in secrets and the finances in the clear on the disk or a provider's. Root on a compromised VM deleting the copies | `validate.sh` requires `BACKUP_AGE_RECIPIENT` and checks its checksum. `backup.sh` fails a night it could not encrypt `.env`, writing the archive with the variable names alone. `backup-push.sh` fails a key that deletes its probe |
| `.env` readable by its owner alone, mode 600 | every local account reading every secret in it, once a restore decrypted with a redirect, or a copy, has left it at the umask | `validate.sh` fails any other mode. The env step, which `make reload` runs before it, sets 600 again |

Every check `validate.sh` and `smoke.sh` make in this table was made to fail
on purpose (AGENTS.md section 3, invariant 14), but for `make smoke`'s
checks of Ghostfolio's and Wallos's sign-ins, set up on 2026-12-04, which
have not run against the apps signing in through Authentik (docs/gaps.md,
item 3). docs/records.md records what was run, against what, and what it
showed.

## Why the apps keep their own sign-ins

From the VM, the Pi is one address, and it stands for more than Traefik.
wg-easy masquerades every WireGuard peer to `PI_LAN_IP` before it reaches
the LAN, and Podman masquerades the Pi's containers. A request that reached
`http://192.168.0.23:5006` directly from either would arrive from the same
source as one Traefik forwarded after Authentik approved it.

So forward authentication is not the only lock, and each app keeps a sign-in
of its own behind it: Actual, Ghostfolio, Wallos, linkding, Nametag,
openGym, Dawarich and Inbox Zero through Authentik again, by their own
OpenID clients, Inbox Zero for the addresses `INBOX_ZERO_ALLOWED_EMAILS`
lists and by Google's sign-in where that fails, and openNutrition by
accounts and passwords of its own. None trusts a header naming the user,
which anything on the Pi could send: linkding's header sign-in and Actual's
are off, and `validate.sh` holds them off. And the gateway closes the gap
from its side as well, by dropping WireGuard peers to every address at home,
`VM_PERSONAL_HOST` and its SSH included, so peers reach the stack through
Traefik and nothing else.

## Sign-in through Authentik

- **The couple alone.** Every route's forward-auth application, and each of
  the OpenID clients, admits the gateway's group `personal` and no other. An
  account joins it by hand in Authentik, never through an invitation, whose
  accounts land in `jellyfin-users` or another group marked for invitations,
  and which refuses `personal` whatever its mark, so a household member, or
  whoever holds a leaked invitation, reaches none of this. The gateway's
  administrators are not in it unless they are one of the couple, and then
  by an everyday account, never their `gateway-admins` one
  (docs/02-install.md, section 2). The household job's `actual-bot` has no
  Authentik account to put in it: `make household` makes it in Actual alone,
  and the gateway keeps its name by an account no one can sign in as
  (docs/06-household.md, section 3).
- **A second factor at every sign-in**, which the gateway's Authentik
  requires of every login. This VM relies on it and does not repeat it.
  openGym's administrator may also sign in by passkey, still behind forward
  auth, which asked for the second factor.
- **Each client is the gateway's.** Its blueprint declares the ID, the
  scopes and the one redirect URI each may return to, matched exactly. Each
  side derives the secret from the seed the two share, the gateway's
  `PERSONAL_SSO_SEED` and `SSO_SEED` here, so no secret is copied
  (docs/02-install.md, section 2). The gateway's `make validate` compares
  the IDs, the secrets, the issuers and each app's own address with this
  directory. It also compares each return address, as the app's settings
  name it or as the app builds it, and the scopes where the settings name
  them (Ghostfolio's, Wallos's, linkding's, openGym's and Inbox Zero's).
  Actual's scopes (built in as `openid email profile`) and Nametag's
  (`openid profile email`) are not read. Each app exchanges one code per
  sign-in from its server, then keeps its own session.
- **Addresses are vouched for by hand.** The clients' e-mail scope sends
  `email_verified` as the account's own attribute of that name, which an
  administrator sets once the address is known to be the partner's.
  Authentik's own scope sends `false` for everyone. Nametag makes or finds
  an account only for a verified address. Wallos finds its shared account by
  the claim the stack step keyed it to, and would link it to an address only
  were that verified. linkding finds an account by address alone, so a
  household account that typed a partner's address at enrolment is kept out
  by the binding to `personal`, and could not be vouched for anyway. Inbox
  Zero's client sends the address in a claim of its own, `inbox_zero_email`,
  only once it is vouched for, since Inbox Zero does not read
  `email_verified`: without the claim it refuses the sign-in.
- **What each app leaves open is shut, or behind forward auth.** Actual
  bootstraps a password when its first start cannot reach Authentik: it is
  given OpenID alone, and `make smoke` fails one that is not so.
  Ghostfolio's sign-up stays on, since its sign-in through Authentik makes
  each account only while it is, and its first account is its administrator.
  The gateway refuses the rest of its sign-up (below). Wallos's first
  registration is its account, which the stack step makes itself
  (`scripts/wallos.sh`). openGym makes nobody admin by being first, and
  Dawarich's command shuts its first-run page before its server listens.
  Until each is done, forward auth keeps every other LAN device and
  household account from getting there first.
- **No access log for the budget or the portfolio.** Actual's sign-in
  returns through `/openid-cb?token=<session token>`, and its sessions never
  expire. Ghostfolio's paths name the portfolio's holdings, and its sign-in
  returned through `/<language>/auth/<token>`, valid 180 days, before
  3.104.0, which returns a login code of five minutes in the fragment, one
  no browser sends. Neither router on the Pi writes an access log, so
  neither the token nor the holdings reach the gateway's log, its archive or
  the copy off the Pi (the gateway's docs/decisions.md).

## Checking it from the LAN

The VM cannot test its own forward chain: it is the destination, and its own
connections are never forwarded. From any LAN machine that is not the Pi:

```bash
nc -vz -w3 192.168.0.23 5006    # Actual: must time out
nc -vz -w3 192.168.0.23 3333    # Ghostfolio: must time out
nc -vz -w3 192.168.0.23 8282    # Wallos: must time out
nc -vz -w3 192.168.0.23 9090    # linkding: must time out
nc -vz -w3 192.168.0.23 8383    # openGym: must time out
nc -vz -w3 192.168.0.23 8484    # Inbox Zero: must time out
nc -vz -w3 192.168.0.23 8585    # Nametag: must time out
nc -vz -w3 192.168.0.23 8686    # openNutrition: must time out
nc -vz -w3 192.168.0.23 8888    # Dawarich: must time out
nc -vz -w3 192.168.0.23 22      # SSH: times out unless this machine is in ADMIN_SUBNET
ping -c2 -W2 192.168.0.23       # times out unless this machine is in ADMIN_SUBNET: Proxmox's firewall
curl -sI https://budget.${DOMAIN} # through the Pi: 302, on the way to Authentik's sign-in
```

From a WireGuard peer all of them must time out, SSH and ping included.
`https://budget.${DOMAIN}` must ask for Authentik, then refuse an account
outside `personal`.

## What remains

- **Direct egress is anything public.** A compromised Wallos, linkding or
  Ghostfolio cannot reach the LAN, and can still reach the internet on any
  port. With root on the VM it would meet Proxmox's firewall, which holds it
  to the same. Narrowing `personal_direct` to 443 would break the sources
  each fetches from. A container run by hand as the account, or a step of
  the household job's or Up's fetch's build, has the same reach, and the
  Pi's 443 besides.
- **Through the Pi's 443, the Authentik clients are LAN clients.** From
  their fixed addresses, Traefik admits them to every route a LAN device
  reaches, each behind Authentik or a sign-in of its own. The gateway's
  recovery tools are the exception: Traefik's dashboard, which has no login,
  and AdGuard and wg-easy, which ask for no second factor, refuse this VM by
  its address with a 418, which `make smoke` checks.
- **Nametag goes where a partner points it, as far as the firewall lets
  it.** A signed-in partner can give it any server, private addresses
  included, for CardDAV, a webhook, ntfy, a browser's push service or a
  photo's URL, and it asks that server from the VM. Upstream refuses private
  addresses only in its hosted service. Here the firewall is the limit: the
  Pi's 443, where every route but Authentik's asks for a session Nametag
  does not hold, and public 465 and 587. So none of those features works,
  and none reaches the LAN. Putting Nametag on `personal_direct` would make
  them work and give a taken-over server the internet.
- **openNutrition holds an openGym session for each partner who pairs
  them.** Pairing openNutrition to openGym gives its server a whole openGym
  session for that partner, not a token that reads alone: openGym renews it
  while it is used, and openNutrition keeps it in plain text in its
  database, so in every archive too. openNutrition only reads with it, but
  a taken-over openNutrition could write that partner's openGym data.
  Disconnecting openGym in openNutrition deletes its copy, but not the
  copies in archives already taken, and openGym honours the session for up
  to 90 days after its last renewal: sign out everywhere in openGym as well,
  which ends it. A partner who does not pair them gives it nothing.
- **openNutrition's accounts are its own.** Behind forward auth, each
  partner signs in with a password openNutrition keeps, which Authentik's
  policies and second factor do not reach. Its admin makes the invites and
  sees the server's settings, and the gateway refuses the AI settings among
  them.
- **A phone's key opens one partner's whole history in Dawarich.** A phone
  posts from the background and can follow no sign-in, so the gateway passes
  what carries a key, 64 hexadecimal characters that Dawarich makes, from
  the LAN and the tunnel alone, on a list of paths that add positions and
  read them back. No path on it deletes anything. The key is on the phone,
  in Dawarich's database in plain text and so in every archive. Taking
  someone out of `personal` ends their sign-in and not their key: **Generate
  new API key** in their own account ends it, and so does Dawarich's
  administrator under **Settings, Users**. Uninstalling an app or deleting
  it from a lost phone ends nothing.
- **Dawarich's administrator can open the other's account.** The one account
  `DAWARICH_ADMIN_EMAIL` names, or none as shipped, sees every member's key,
  and with it everywhere they have been. So can whoever runs the VM, who can
  read the database, and whoever can decrypt an archive.
- **A position says more than a place.** It can carry the phone's battery
  level and the name of the Wi-Fi network it was on, and Dawarich keeps
  both. The browser that draws the map asks the authors' server for its
  tiles, so that server learns the house's address on the internet and which
  parts of the map are looked at (docs/02-install.md, section 10).
- **openGym sends no notifications.** Its server reaches nothing outside the
  VM but Authentik, on the Pi's 443, so the rest timer's alerts and the
  workout-day reminders it would push to each browser's push service fail
  where they are made. Putting it on `personal_direct` would deliver them,
  encrypted to each browser, and give a taken-over server a way to send both
  profiles' workouts anywhere public.
- **Ghostfolio's token sign-in and anonymous sign-up still work, on the
  VM.** Hidden or left on, not removed. The gateway refuses their routes
  with a 418 ahead of Ghostfolio's, and nothing else reaches Ghostfolio's
  port. So through the Pi a token signs nobody in, and nobody makes an
  account but by signing in through Authentik. A route made around the
  gateway would let anyone make an account, and sign in with its token,
  round Authentik. None is made by default. Make none: `make smoke` fails
  one.
- **Up's fetch reaches the internet with the Up tokens.** Taken over, it
  could send the fed partners' Up transactions anywhere, though never their
  budgets, which it cannot reach. A token moves no money, but besides
  reading it can change a transaction's category and tags in Up, and Up's
  webhooks. The fetch sends GET requests alone. Revoke one in the Up app
  (docs/06-household.md, section 11).
- **The household job and Actual's owner read both budgets.** The job
  downloads both whole to copy shares between them, and an administrator can
  open every budget on the server. End-to-end encryption would keep them
  out, at the price of its passwords in `.env` (docs/06-household.md,
  section 3).
- **Inbox Zero hands the mail it reads to its model.** With `ollama`, the
  default, that is the media VM's, and the mail stays in the house: the
  gateway's route to it admits this VM alone, and Ollama there reaches
  nothing outside the media VM. With a provider on the internet, every mail
  a rule or the assistant considers goes to the provider `.env` names, with
  what looks like a credential or a card number masked by default. A mail is
  also an instruction the model may follow: a sender can write one meant for
  the assistant. What it could do with that is what Inbox Zero does, labels,
  archives, drafts, and a reply or a forward where a rule says so, never
  post the mail to an address on the internet, which is off at build. Read
  each rule the assistant proposes before saving it.
- **Inbox Zero holds a grant to each mailbox.** Google's `gmail.modify`
  reads, labels, archives and sends, never deletes outright, and its refresh
  token is encrypted in the database with `INBOX_ZERO_EMAIL_ENCRYPT_SECRET`,
  which the backup's copy of `.env` carries too. Revoke it at
  myaccount.google.com, under third-party connections, and the mailbox is
  out of reach. The relay's key pulls notifications for every mailbox and
  holds no grant to any: a notification names a mailbox and a history
  number, never mail.
- **A non-browser client has no way in.** linkding's extension and apps,
  Wallos's iCal feed, Nametag's and openNutrition's phone apps and every
  app's API from outside a browser meet Authentik's sign-in page, and the
  gateway refuses Nametag's native sign-in and openNutrition's device
  sign-in outright, whose tokens would outlive the session that made them.
  Dawarich's phones are the one exception, above: a tracker that could not
  reach its server would record nothing.
- **Every archive stays on the host** until `BACKUP_OFFBOX_REMOTE` is set,
  which `make validate` and `make smoke` say on every run.
- **Proxmox's firewall is copied by hand.** Nothing on the VM may write to
  the host, so the host's file can lag `.env`. `make smoke` fails a lag that
  moves the Pi, the resolvers or the VM's address. A changed `ADMIN_SUBNET`
  shows as SSH refused.
- **Images come from their publishers.** Every tag is exact, and a pin is
  moved by a decision (`make check-tags` reports drift). A publisher that
  re-pushes a tag is trusted to have pushed what it says.
