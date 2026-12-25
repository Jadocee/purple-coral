# 5. Decisions already made: do not silently revert

Each section is a decision in force on the personal VM: what it is, why it
stands and what a naive change would break. The estate's own decisions are
in [../../docs/decisions.md](../../docs/decisions.md), the gateway's in [its
docs/decisions.md](../../gateway/docs/decisions.md), and the media VM's, on
which this stack is modelled, in [its
docs/decisions.md](../../media/docs/decisions.md).

A change to behaviour a section describes updates that section in the same
commit. A decision that is reversed is replaced, with the reason, so the
page holds only what is in force. Section numbers are AGENTS.md's: section 5
is this page, section 7 docs/gaps.md and section 8 docs/records.md.

## The VM

### A VM, not an LXC container or the Proxmox host (2026-10-09)

The stack runs in a VM of its own on the Proxmox host.

**Why.** The VM's kernel owns its nftables tables and its containers, so
neither can touch the hypervisor or another guest, and "an ordinary LAN host
that answers the Pi" is literally true.

**What a naive change would break.** Containers in an LXC share the host's
kernel and nftables. On the host itself, a firewall mistake reaches every
guest.

### A VM and a directory of its own, not a profile of media/ or apps/ (2026-10-09)

The couple's apps have a VM of their own, with their own firewall, their own
group at the gateway and their own backups.

**Why.** The couple's finances are a trust domain of their own. Their
backups need a required recipient and their own copy off the VM. On the
media VM they would share a kernel and a container engine with every \*arr
and download client. On the apps VM they would share them with tools the
whole household reaches.

**What a naive change would break.** On a shared VM, a compromise of the
most exposed app is root next to the budgets. One backup policy for both
would either encrypt the media VM's or leave the finances' optional.

### Proxmox's firewall around the VM (2026-10-09)

`make proxmox-firewall` prints the VM's firewall, and the operator writes it
to `/etc/pve/firewall/<vmid>.fw` on the host by hand. In, it admits SSH and
ping from the Pi and `ADMIN_SUBNET`. Out, it admits the public IPv4
internet, as listed ranges, `DNS_SERVERS`' 53 and the Pi's 443 and 3128. It
allows no IPv6, no DHCP and no address or MAC but the VM's own. Both
policies drop, and each way ends in a drop of its own.

**Why.** It is the media VM's decision, kept whole: `proxmox_firewall` in
`scripts/lib.sh` prints byte for byte what the media VM's prints for the
same values. Root on the VM can rewrite table inet personal and the
account's namespace. Proxmox enforces this firewall at the VM's network
device, out of the VM's reach, so a compromised Wallos or linkding that
escapes its container lands with about a DMZ host's reach.

pve-firewall skips a rule it cannot parse and reads an unparsable
`policy_out` as ACCEPT (the media VM's docs/decisions.md), so the internet
is listed and each way ends in a drop. Nothing here writes the file to the
host: a VM that could write the host's configuration could unwrite it.

**What a naive change would break.** A drop of the private ranges ahead of
an accept-all hands the LAN back the moment Proxmox skips the drop.
`policy_out: ACCEPT` passes IPv6 link-local to every device in the house.
DHCP on lets a root VM starve the router's pool. A value typed on the host
rather than printed from `.env` drifts unseen.

### The VM's network device carries VLAN tag 1 (2026-10-09)

The VM's network device on `vmbr0` is tagged 1.

**Why.** On the gateway's VLAN-aware `vmbr0` a device with no tag is a trunk
for VLANs 2 to 4094 as well, and Proxmox's firewall checks a tagged frame's
source MAC alone. Root on the VM could then open a sub-interface on the
DMZ's VLAN. The media VM's docs/decisions.md has the derivation, and the
gateway's docs/08-proxmox.md, section 5, requires the tag of every guest
outside the DMZ.

**What a naive change would break.** Clearing the tag hands a compromised VM
the DMZ's VLAN, past both Proxmox's firewall and the Pi. The host's `bridge
-c vlan show` is the only check (docs/01-proxmox.md, section 6).

### 3 GiB, ballooning down to 2 GiB (2026-10-11)

The VM has 3 GiB of memory and a ballooning floor of 2 GiB, sized for the
host as it is: a desktop with a Ryzen 5 2600 and 16 GB of memory, holding
every guest and Proxmox itself.

**Why.** The three LAN VMs alone once asked for 14 GiB, and Proxmox for
about 2 GiB more, with the DMZ's VMs still to come. That is more than 16 GB
holds. The media VM's 6 GiB cannot shrink once started, since its
passed-through card pins it, so the VMs that can give memory back do. This
one measured 0.9 to 1.1 GiB idle with its first nine containers
(docs/records.md). 3 GiB leaves the household job, the backup and the
databases' page cache their room, and the 2 GiB floor keeps them clear of
the balloon. Inbox Zero adds about 0.6 GiB idle, openNutrition about 0.12
GiB and Dawarich 0.3 to 0.4 GiB, or 1.1 GiB at the most it was driven to
(docs/01-proxmox.md, section 1).

The gateway's docs/08-proxmox.md, section 10, has the whole budget. 32 GB in
the host, the cheapest change in it, gives this VM 4 GiB.

**What a naive change would break.** A fixed 4 GiB beside a pinned media VM
leaves the host short as soon as the DMZ's VMs run, and Proxmox then starts
no further guest. A floor below 2 GiB lets the balloon squeeze the databases
until the kernel kills one, as the VM has no swap, at the moment the host
is busiest.

## Access and the firewall

### The Pi alone reaches the published ports (2026-11-27)

The input chain admits `PI_LAN_IP` to `VM_PERSONAL_HOST` on the ports the
stacks publish, where the account's relay listens, and nothing else reaches
them. The ports are read from the stacks (`published_ports` in
`scripts/lib.sh`), so a port published later is admitted at the next `make
reload` and refused until then. No published port is a way between
containers.

**Why.** Rootless, each published port is the account's own listener on
`VM_PERSONAL_HOST`, `rootlessport`, which relays it into the container, so a
connection to it is the VM's input and never forwarded. Admitting the Pi
alone is what makes the gateway's forward authentication a gate rather than
a detour.

A container asking for a port at `VM_PERSONAL_HOST` meets the namespace's
own copy of that address, which pasta gives it, where nothing listens. The
VM's output chain also refuses the account every address at home but the
resolvers and the Pi's 443. The household job reaches Actual by its fixed
address on `personal_apps`, so nothing here needs a published port from
inside.

**What a naive change would break.** Admitting any source but the Pi lets a
LAN device past the gateway's forward authentication. A port list kept by
hand drifts, refusing the Pi a port published later. Exempting the account's
sockets from the output chain lets a container reach another app at home
round Authentik.

### One list of networks, three egress classes (2026-12-25)

The networks are declared once, in `PERSONAL_NETWORKS` in `scripts/lib.sh`.
`personal_direct` reaches the internet. `personal_ingress` publishes ports
and reaches only its exceptions. The internal networks reach nothing out
(AGENTS.md section 2).

**Why.** Each container gets the least that works. Ghostfolio fetches quotes
and exchange rates. Wallos fetches rates, logos and its newest release's
number. linkding fetches each bookmark's page. Inbox Zero and its relay
reach Gmail, Google's sign-in, the model and Pub/Sub. openNutrition looks up
barcodes at Open Food Facts and supplements at NIH. So these six sit on
`personal_direct`. Actual, Nametag, Dawarich and openGym's nginx need
nothing from the internet but sign-in and mail, or nothing at all, so they
sit on `personal_ingress`, which exists so a container can publish a port.
The databases, the caches, the household job, openGym's server and Inbox
Zero's bridge sit on internal networks, one per app, so no app reaches
another's data. openGym's server is on `personal_ingress` too, at a fixed
address, for its sign-in alone. openNutrition is on `personal_gym` too, at a
fixed address, from which the firewall opens openGym's server's port and
nothing else, for the partners who link the two.

**What a naive change would break.** One network gives every container the
egress of the most demanding one, and every database every app.

### No neighbour on `personal_direct` or `personal_ingress` (2026-11-27)

Table inet personal_netns, inside the account's namespace, drops each
outward bridge's traffic to itself, with `br_netfilter` loaded. Each unit
with a network applies the table as its container starts. The internal
networks leave traffic between their containers open.

**Why.** Nothing on the two outward networks needs its neighbour: each talks
to the Pi, the internet or its own internal network. Wallos's php-fpm
listens on 9000 on every interface inside its container, and FastCGI there
runs whatever it is sent. With neighbours open, a compromised linkding or
Ghostfolio is one hop from it. Podman has no option against it on one
network, so the namespace's drop is the lock. Each internal network joins an
app to its own database, or Actual to the job, so it stays open.

**What a naive change would break.** The drop gone, or `br_netfilter`
unloaded, puts php-fpm in reach of every app beside it. The drop on an
internal network cuts an app off from its own database.

### The account's own sockets held to the resolvers, the Pi's 443 and the internet (2026-11-27)

What the account starts outside the declared networks, an ad hoc `podman
run` or the household job's or Up's fetch's build, leaves through pasta as
its own sockets.
The VM's output chain holds the account's UID to DNS to `DNS_SERVERS`, the
Pi's 443 and the public internet, never another address at home.

**Why.** Both want the resolvers and the internet, nothing at home: the
build's `npm ci` fetches the lock file's packages from npm's registry.
Rootless, every container's traffic out of the account's namespace is the
account's own sockets, the stack's included. So the hold on the account's
UID is what the stack's networks need together: the resolvers, the Pi's 443
for the Authentik clients and the internet. The namespace's table narrows
each network further. An ad hoc run, on no network of the stack's, has the
whole of it. Root's Podman runs nothing here, and the forward chain gives
its `podman0` no way out. `validate.sh` walks the output chain (AGENTS.md
section 3, invariant 16). The household build has not run through it on the
VM (docs/gaps.md, item 5).

**What a naive change would break.** Exempting the account's own sockets
from the output chain hands a container started by hand every host in the
house. Holding the account to less breaks the Authentik clients' sign-in,
`make household`'s build or every troubleshooting container.

### Fixed addresses below each network's dynamic range, each exception keyed to one (2026-12-25)

Every exception in the namespace's table names a fixed source address. Each
is set by the service's `ipv4_address`, below its network's dynamic range,
and declared in `PERSONAL_FIXED`. Actual's `172.29.2.10`, openGym's server's
`.17`, Dawarich's `.18` and linkding's, Wallos's, Ghostfolio's and Inbox
Zero's `172.29.1.11` to `.14` reach the Pi's 443. Nametag's `172.29.2.16`
reaches the Pi's 443, and SMTP submission and DNS.

**Why.** An exception must not fall to another container, and `--ip-range`
keeps Podman's own assignments in the upper half. `validate.sh` ties each
fixed address to the template, as a whole address, and each address in
`172.29.0.0/16` that nft lists in the loaded rules to a service that fixes
it. The exception to the Pi's 443 must name every Authentik client's address
and no other. An accept towards the LAN from any network but
`personal_direct` must name its source, since an exception with none is
every container's there. Nametag's mail, unkeyed, would let all of
`personal_ingress` send to any public address on 465 and 587, and `smoke.sh`
could not see it.

**What a naive change would break.** A fixed address inside the range can be
handed to the first container that starts. An exception left behind by a
service that is gone passes to the next one fixed at its address. A source
key dropped in an edit hands the exception to the whole network.

### Nametag's address may ask `DNS_SERVERS` (2026-12-04)

No network here has a name service. Each container's resolvers are
`DNS_SERVERS`, from the account's Podman settings, and the namespace's table
admits a lookup on `personal_ingress` from Nametag's address alone.

**Why.** A lookup leaves from the container's own address and crosses the
namespace's table, so the table can tell who asked. Nametag's mail must find
its server by name. Every other dynamic address on `personal_ingress`
resolves nothing, which `smoke.sh` checks.

**What a naive change would break.** Dropping the exception breaks every
mail Nametag sends by name. A network given a name service, aardvark-dns,
would ask for every container from one place, where the namespace's table
cannot tell which asked (the estate's docs/podman.md).

### The account's Podman settings are the estate's own file (2026-11-27)

`host-prep.sh` writes `containers.conf` in the account's home whole, and
only when it differs.

**Why.** The account is the estate's, made for the stack, so its settings
hold nothing of the operator's to keep: the resolvers, `ping_group_range`
and the unprivileged port floor in each container, the journal for logs with
no event in it for each health check run (the estate's docs/decisions.md)
and netavark's nftables driver (AGENTS.md section 3, invariant 6). A registry
mirror, which an operator keeps under Docker Hub's pull limit, sits in
`registries.conf.d`, which nothing here writes. Written only when it
differs, the file restarts nothing on a run that changes nothing.

**What a naive change would break.** Writing the estate's keys into a file
the operator edits loses one side's settings at the next run. Rewriting the
file on every run restarts every unit at every `up`.

### `172.29.0.0/16`, and bridges named `pers-` (2026-10-09)

The networks take their subnets from `172.29.0.0/16`, and each bridge is
named `pers-` and its network's last word, such as `pers-direct`.

**Why.** One VM's kernel holds the range, so it may repeat another VM's. It
is kept apart from the media VM's `172.30.0.0/16` so that an address in a
log or a rule says which VM it is. A LAN address inside it would be routed
to a bridge, so `firewall_values` and `validate.sh` refuse one. Bridge names
are pinned because the firewall matches by interface name, and the kernel's
limit is 15 characters: `personal-ingress` would be 16.

**What a naive change would break.** A name the engine makes up, such as
Podman's `podmanN`, can change whenever a network is recreated, and the
firewall drops it as undeclared.

## Sign-in

### Forward auth bound to `personal` in front of every app, never header authentication (2026-10-09)

Every route to this VM is behind the gateway's forward authentication, bound
to the group `personal`, and each app's own sign-in sits behind it. No app
trusts a header naming the user.

**Why.** Every request reaches the VM from `PI_LAN_IP`: Traefik's, every
WireGuard peer's and every container's on the Pi. A header naming the user
is therefore anyone's to send, so linkding's `LD_ENABLE_AUTH_PROXY` and
Actual's `header` method stay off, and `validate.sh` holds them so.

Forward auth stays in front because what each app leaves open to a first
visitor is then reached only through it: Actual's password bootstrap when
its first start could not reach Authentik, Ghostfolio's anonymous sign-up
and token sign-in, Wallos's first registration until the stack step makes
it, Inbox Zero's sign-up and Nametag's. Behind it, Actual, Ghostfolio,
Wallos, linkding, Nametag, openGym and Inbox Zero sign in through their own
OpenID clients, so each partner is a person of their own in the app, but for
Wallos's one shared account. Inbox Zero keeps Google's sign-in for one
through Authentik that fails.

The binding to `personal`, given by hand, is the gateway's (its
docs/decisions.md), so an invitation's account reaches none of it.

**What a naive change would break.** Dropping forward auth opens each
first-visitor hole to every LAN device. Header authentication makes anything
on the Pi any user. Binding to `jellyfin-users` hands the finances to every
invitee.

### Actual knows OpenID alone from its first start (2026-10-09)

Actual's stack sets `ACTUAL_LOGIN_METHOD=openid`,
`ACTUAL_ALLOWED_LOGIN_METHODS=openid`, `ACTUAL_OPENID_ENFORCE=true`,
`ACTUAL_USER_CREATION_MODE=login`, `ACTUAL_TOKEN_EXPIRATION=never` and
`ACTUAL_TRUSTED_PROXIES` to the Pi.

**Why.** With these present at its first start, actual-server bootstraps
OpenID and no password exists. When discovery fails at that start, it serves
anyway with `/account/bootstrap` open, and whoever posts a password first
becomes its administrator. That password then signs in whatever the allowed
methods say, since the login method falls back to the one in its database,
and its sessions outlive a later switch to OpenID. So `smoke.sh` fails
`needs-bootstrap` unless it reports OpenID alone, and fails any section in
the account database's `auth` table but `openid`, read through the server's
own library as its own account.

The first account to sign in owns the server. With `login`, everyone else
Authentik admits is made an ordinary user at their first sign-in, the
binding to `personal` being the gate. A session never expires, which the
household job's token needs: that is the default, written down.
`X-Forwarded-For` is believed from the Pi alone, narrower than the RFC 1918
default. The URL its healthcheck asks is written into the stack rather than
left in the image's `health-check.js`, so the gateway's parity can read the
path.

**What a naive change would break.** A password method left allowed, or a
first start without Authentik, hands the server to whoever comes first.
`manual` creation makes the owner create the partner's account by its exact
username first. An expiry ends the household job's session on its schedule.

### Starting Actual afresh removes `.migrate` with `account.sqlite` (2026-10-16)

To start Actual afresh, the remedy removes both `account.sqlite` and
`.migrate` under `CONFIG_ROOT/actual` (docs/02-install.md, section 4).
`smoke.sh` names an account database with no tables.

**Why.** actual-server records the migrations it has applied in
`/data/.migrate`, and only those migrations make `account.sqlite`'s tables.
At start it opens the file whatever it holds. With the database removed
alone, it ran no migration, made an empty file and answered
`/account/needs-bootstrap` and every sign-in with 500 while `/health` said
UP. With both removed it bootstrapped OpenID as a first start does. No
budget exists at that point. With budgets, the step exports them first.

**What a naive change would break.** The database removed alone leaves
Actual healthy to its healthcheck and unusable to everyone, with no sign-in
and no bootstrap.

### Actual's OpenID client secret through the environment (2026-10-10)

Actual reads its client secret from `ACTUAL_OPENID_CLIENT_SECRET`, never
from a file named by `ACTUAL_OPENID_CLIENT_SECRET_FILE`.

**Why.** A file would keep the secret out of `podman inspect` and the
process's environment, but only root and the container's own account can
read either, and both can read the secret already. `.env` holds it on the
VM, and Actual writes it in plain text into the `auth` section of
`account.sqlite` at every start that reaches Authentik (`bootstrapOpenId` in
`account-db`), in `CONFIG_ROOT/actual`, which its own account owns. A file
would add a mount, an owner and a mode to get right and a restore to carry,
as the one secret of the stack not passed by the environment, and keep it
from no one.

**What a naive change would break.** Actual reads the file, trimmed, ahead
of the variable (`load-config`), so a stale file set beside it silently
replaces `.env`'s secret.

### Each sign-in secret is derived from `SSO_SEED`, the gateway's `PERSONAL_SSO_SEED` (2026-12-04)

The `env` step derives each empty `<APP>_SSO_CLIENT_SECRET`, Actual's,
Ghostfolio's, Wallos's, linkding's, Nametag's and openGym's, from `SSO_SEED`
(`../tools/sso-secret.py`), and asks for the seed on a terminal, without
echo, while `.env` holds none and a secret is empty. A secret already set is
kept. `validate.sh` fails a secret that is empty while the seed is too, and
notes one the seed does not derive.

**Why.** The gateway derives its copy of each client's secret from the same
seed, as its decisions page says, so the seed is the one value copied to
this VM, once, however many clients it serves, and a client added later
needs nothing more copied. Keeping a secret already set lets an install from
before the seed go on with the ones copied by hand, and `validate.sh` notes
each the seed would not derive. Every app here signs in through Authentik
alone, so a secret missing leaves its app with no sign-in, which is why
`validate.sh` fails it, where the media VM's, whose apps keep logins of
their own, lets it pass. Without a terminal the step goes on, so an
unattended reload does not stop there. The seed reaches `.env` through the
environment, never a command line.

**What a naive change would break.** Deriving over a secret already set
breaks every sign-in through that client wherever the gateway kept one
copied by hand. A seed asked for with echo, or passed as an argument, shows
the key to every client's secret on the screen or in the process list.

### Ghostfolio in CURRENCY, its accounts made through Authentik alone (2026-12-04)

`ENABLE_FEATURE_AUTH_OIDC` is on, with the issuer and all three endpoints
given, and `OIDC_SCOPE` is `openid` alone. `ENABLE_FEATURE_AUTH_TOKEN` is
false. User Signup stays on, and the gateway's `ghostfolio-refused` router
answers 418 for `/api/v1/auth/anonymous`, the anonymous sign-up
(`POST /api/v1/user`) and the two routes that issue an account a new
security token. `scripts/wealth.sh`, run by the stack step and every five
minutes by `personal-wealth.timer`, turns sign-up back on where it is off,
adds `CURRENCY` to the currencies Ghostfolio gathers, and gives `CURRENCY`
to each account whose settings name no base currency, with that account's
first account of its own while that is still empty.

**Why.** Given the issuer alone, Ghostfolio asks for discovery at start and
stops when the Pi does not answer (`auth.module`). With the endpoints given
it comes up healthy either way. `OIDC_ISSUER` is still set, slash and all,
since passport-openidconnect refuses an ID token whose `iss` differs
(`lib/strategy.js`). Accounts are keyed on `sub`, never matched by e-mail.

Ghostfolio makes an account at a first OpenID sign-in only while sign-up is
on (`validateOAuthLogin` in `auth.service.ts`), and the same switch opens
its anonymous sign-up, which hands out a security token.
`ENABLE_FEATURE_AUTH_TOKEN=false` only hides the sign-in by that token:
`POST /api/v1/auth/anonymous` still takes one, and the app has no setting
that closes it. Refused at the gateway, those routes leave the sign-in
through Authentik as the one way to an account, so sign-up can stay on and
no one has to remember to switch it off once both partners have signed in.
Unset, as on a fresh install, sign-up reads as on, so the script writes it
only where it is off. Ghostfolio keeps its settings in memory for a minute
(`PropertyService`), so sign-up turned back on takes effect within one. The
first account is `ADMIN`, so the partner meant to administer signs in first
(docs/02-install.md, section 4). `smoke.sh` fails sign-up off, the token
sign-in shown, and any account holding a token. Statistics and subscriptions
stay off: on, they poll third parties and put the hosted service's paywall
in front.

Ghostfolio makes every account in US dollars, with a first account of its
own in them (`createUser` in `user.service.ts`). The timer gives each new
account `CURRENCY` within five minutes of its first sign-in, and moves that
first account only while it is the user's only one, with no activity and no
balance, so nothing recorded in dollars is relabelled. A base currency a
partner has chosen is left alone. Ghostfolio reads its currencies at start,
so adding one restarts it, once. Each change is a row in its database, made
in one transaction and only where it differs.

**What a naive change would break.** Sign-up switched off makes a partner's
first sign-in through Authentik end with no account. Lifting the gateway's
refusal lets anyone past forward auth make an account by the anonymous
sign-up, or sign in by a token round Authentik. Moving an account that holds
activity relabels dollars as `CURRENCY`. The issuer alone stops Ghostfolio
at any start the Pi misses.

### One Wallos account for the couple, by a constant claim (2026-12-04)

Wallos sets `OIDC_USER_IDENTIFIER=wallos_account`,
`OIDC_SCOPES=openid email profile wallos`, `OIDC_AUTO_CREATE_USER=false`,
`OIDC_REQUIRE_EMAIL_VERIFIED=true`, `OIDC_DISABLE_PASSWORD_LOGIN=true` and
`SSRF_ALLOWLIST=auth.${DOMAIN}`. `scripts/wallos.sh`, run by the stack step,
registers its one account, `household`, in `CURRENCY` with a random password
kept nowhere, marks that password as managed by the identity provider, and
keys the account to the claim `wallos_account: household`.

**Why.** The couple keep one list of subscriptions. The gateway's `wallos`
scope gives every member of `personal` the same `wallos_account: household`,
and Wallos finds an account by the claim `OIDC_USER_IDENTIFIER` names
(`includes/oidc/handle_oidc_callback.php`). Keyed at install, the account
takes both partners' first sign-ins at once, with no address to match.
Wallos registers its first account through `registration.php` while it holds
none, so the stack step registers it there, from inside the container, as a
browser would, and Wallos's own code makes every row an account needs. The
password is never used: since 5.8.2 Wallos refuses a posted password on the
server (GHSA-vhv8-cw23-59xm), where 5.8.1 only hid the form. Marked as
Wallos marks an account its own sign-in makes (`local_password_set`), the
profile page says so, where it would otherwise ask for the current password,
which nobody holds. An account that exists is left as it is, but for the
key, which goes to the first account alone and only while no account holds
it. The script ends with an error while none or more than one holds it, and
names any account no sign-in reaches.

The endpoints are explicit, so Wallos does not fetch discovery at every load
of its sign-in page. Its guard against server-side requests to private
addresses lets `auth.${DOMAIN}`, which is the Pi, alone through. The admin
page's Disable Login signs everyone in as account 1, so `smoke.sh` fails it
on, and fails any count but one account, keyed.

**What a naive change would break.** Auto-creation gives anyone Authentik
admits an account of their own. Keying on `sub` splits the couple into two
accounts. `email_verified` off lets a sign-in the claim does not find link
to an account by an address no one vouched for, as Wallos falls back to the
address. A release before 5.8.2 takes a posted password. Leaving the
registration to the first visit hands the shared account to whoever reaches
Wallos first.

### No linkding account has a usable password (2026-10-09)

linkding makes no superuser from `.env`, and runs with
`LD_DISABLE_LOGIN_FORM=True` and `LD_ENABLE_AUTH_PROXY=False`.

**Why.** `LD_DISABLE_LOGIN_FORM` only hides the form
(`bookmarks/views/auth.py`): a direct `POST /login/` with a self-chosen CSRF
cookie signed a password superuser in. Accounts linkding makes through
OpenID have unusable passwords, so the control is that no account has one.
`validate.sh` refuses `LD_SUPERUSER_NAME` and `LD_SUPERUSER_PASSWORD`, and
`smoke.sh` counts accounts with a usable password, as uWSGI's own account,
and fails any. linkding finds an existing account by e-mail address alone,
which no setting changes, so the binding to `personal` is what keeps out a
household account that typed a partner's address.

**What a naive change would break.** A superuser from `.env`, or one made
with `createsuperuser`, signs in by a posted form round Authentik and its
second factor.

### The gateway's local log keeps Wallos's ID token at sign-out, accepted (2026-11-30)

At sign-out Wallos hands Authentik the partner's ID token as `id_token_hint`
in the end-session URL, on the gateway's `authentik` router. That router's
local access log keeps it, and the copy shipped off the Pi blanks it.

**Why.** CrowdSec reads that router's log for the sign-in page, so the
router keeps its log. The token signs no one in, to Wallos or anywhere. It
carries the partner's name, address and groups. The local log is root's on
the Pi, which holds Authentik's database with the same. Leaving the claims
out of Wallos's ID token would want Wallos to read them from userinfo, which
has not been tried.

**What a naive change would break.** Turning off the `authentik` router's
log blinds CrowdSec to the sign-in page.

## The apps

### Ghostfolio under `init`, with a minute to stop (2026-10-10)

Ghostfolio runs with `init: true` and `stop_grace_period: 1m`, as upstream's
own Compose file runs it.

**Why.** tini as PID 1 reaps whatever the entrypoint's npx leaves and hands
the stop signal on. Ghostfolio stops on `SIGTERM` itself, letting open
requests and the queue's running jobs finish (`main.ts`), and a minute is
what upstream asks for that. Its database is migrated forward by Prisma at
each new release, so a move reads every release's notes and the diff between
the two tags first.

**What a naive change would break.** Dropping `stop_grace_period` cuts a
running job at Podman's ten seconds. A pin moved back meets a database
Prisma migrated forward, and the archive from before the move is the way
back (docs/05-operations.md).

### Ghostfolio's MCP server off, and its other experimental features left off (2026-11-13)

`ENABLE_FEATURE_MCP` and `ENABLE_FEATURE_MCP_OAUTH` are written down as
false, and `validate.sh` holds them. `ENABLE_FEATURE_SECURITY_HEADERS` and
`REDIS_TLS` are left unset, which is off. Ghostfolio's healthcheck asks
`/api/v1/health`, not `/api/v1/health/liveness`.

**Why.** Both MCP flags are off by default, but upstream means to turn MCP
on once it leaves experimental (`configuration.service.ts`). On, `/mcp`
takes an access a member grants, of type `MCP`, as a bearer key to that
member's portfolio for as long as the access stands
(`mcp-authorization.middleware.ts`), and its OAuth flag serves discovery
documents naming Ghostfolio as an authorisation server of its own
(`oauth-metadata.controller.ts`). The gateway's chain sets the security
headers. With subscriptions off, *Ghostfolio AI*'s import of a file into
activities is refused, 403, and nothing is sent to OpenRouter.
`/api/v1/health` answers 200 only while the database and the cache answer,
where the liveness path answers without the database.

**What a naive change would break.** A release that turns MCP on by default
would open a lasting key to a portfolio that never meets Authentik. A
healthcheck on the liveness path reads healthy with the database gone.

### Wallos rebuilt here without jsDelivr (2026-11-03)

`personal-wallos` is built from `tools/wallos` over upstream's
`docker.io/bellamy/wallos` at the same tag, its logo search asking GitHub.

**Why.** Upstream's logo search fetches the indexes of selfh.st's icons and
of dashboard-icons from jsDelivr, gives each result's picture as a jsDelivr
address for the searching browser to show, and fetches the one chosen from
there (`endpoints/logos/icon_search.php`). Nothing else of Wallos names
jsDelivr. The image is upstream's with both collections asked of GitHub's
raw host, each from its main branch, the same files jsDelivr serves. It also
takes jsDelivr out of the hosts `includes/http_client.php` lets past
Wallos's own address checks while a proxy is set. It fetches nothing to
build. Wallos's logo and payment searches, which fetch from a third party on
the caller's behalf, answer 401 to anyone signed out, over HTTPS alone and
three redirects at most.

**What a naive change would break.** Pulling upstream's image again sends
both the server and the couple's browsers to jsDelivr at each search.
`validate.sh` holds the tag to the Dockerfile's, `pull_policy` to never, the
context to `tools/wallos` and the Dockerfile to no `ADD`.

### Wallos's health path is its image's own, `/health.php` (2026-10-09)

Wallos's healthcheck asks `/health.php`, the path its own image's
`HEALTHCHECK` asks.

**Why.** The gateway's health check and monitor ask what each service's own
healthcheck asks, so the stack names the image's own path, which its
maintainers keep answering. The container port, 80, is written in the
healthcheck URL, so the gateway's parity reads the path.

**What a naive change would break.** A path of the stack's own choosing
would prove only what that path does, and the gateway's check and monitor
would follow it.

### openGym, its server reaching Authentik alone (2026-12-04)

openGym (`gym`), the couple's workout and body-weight tracker at
`gym.${DOMAIN}`, runs as its two images from GHCR, pinned by tag and digest.
nginx publishes 8383 from `personal_ingress` and passes `/api/` to its
server on `personal_gym`. The server publishes nothing and keeps every
profile as JSON files in `CONFIG_ROOT/opengym`. It sits on `personal_gym`
and, from a fixed address (`172.29.2.17`), on `personal_ingress`, where the
firewall lets it reach the Pi's 443 alone, for its sign-in. Both run as
`PUID:PGID` on read-only roots.

**Why.** Passkeys need the server and the app on one origin, which the web
container's nginx makes (`web/nginx.conf.template`). The server's sign-in
reads Authentik's discovery and exchanges each code there, with
`auth.${DOMAIN}` pinned to the Pi, so it needs the Pi's 443 and nothing
else. It would also send Web Push, carrying the rest timer's end and the
workout-day reminder to each browser's push service. The workouts were kept
off the internet instead: each push fails where it is made and is logged,
and only a 404, 410 or 403 from a push service drops a subscription, so none
is dropped. The Hevy import and the update check run in the browser
(`frontend/src/lib/import-hevy.js`, the web image's
Content-Security-Policy). Each file is written to a temporary name, flushed
and renamed (`api/durable.js`), so the backup's tar reads it whole. The
server's image is root's only so the Coach's jobs can drop to an account of
their own (`api/coach/adapters/spawn.js`), and nginx-unprivileged writes
only `/tmp` and the configuration its entrypoint renders into `conf.d`, each
a tmpfs.

**What a naive change would break.** On `personal_direct`, the reminders and
the rest timer's alert would arrive, and a taken-over server could send both
profiles' workouts anywhere public. Without the fixed address its sign-in
fails at the firewall, and nobody can sign in. Beside another app, or
publishing its port, the server answers more than its nginx, which
overwrites the address its throttle and activity log read.

### openGym signs in through Authentik alone, by passkey only to an administrator's profile (2026-12-04)

openGym signs in by the gateway's OpenID client `opengym`, with
`OIDC_ONLY=1`, `INVITE_ONLY=1`, `OIDC_ALLOWED_GROUPS=personal` read from the
claim `opengym_groups`, and `OIDC_EMAIL_LINKING=0`. Its passkeys stay bound
to `gym.${DOMAIN}` (`RP_ID` and `ORIGIN`). It has no password sign-in
(`PASSWORD_LOGIN` never set), no guest mode (`ALLOW_GUEST=0`) and its AI
Coach off for good (`COACH_DISABLED=1`). `FIRST_USER_ADMIN` is never set,
and `ADMIN_UIDS` comes from `OPENGYM_ADMIN_UIDS`, empty by default.
`validate.sh` pins each, and fails `PASSWORD_LOGIN` or `FIRST_USER_ADMIN`
set.

**Why.** Each partner's profile is made at their first sign-in through
Authentik, with its second factor, so nothing waits for whoever reaches the
route first. Until 2026-12-04 openGym signed in by passkey alone, and its
sign-up stayed open until a value was set by hand once both profiles
existed. `OIDC_ONLY` refuses every passkey or password sign-up, and a
passkey or password sign-in to any profile but an administrator's, so an
outage at Authentik never locks out the profile that can mend things
(`oidcOnlyRefused` in `api/server.js`). With `INVITE_ONLY` on, any other
sign-up needs a code only an administrator makes, while a sign-in through
Authentik makes a profile for anyone the claim places in `personal`.
Upstream's `groups` claim lists only the groups a user is in directly, so
the gateway's scope `opengym` sends `opengym_groups`, counting `personal` as
a binding does, inherited groups too. Linking by address stays off, since a
profile made by passkey before chose its address unverified.

With `FIRST_USER_ADMIN` off and `ADMIN_UIDS` empty, no profile is an
administrator. An administrator sees each profile's counts, storage and
roles, makes invite codes, disables accounts and signs in by passkey, so the
couple name one only when they need it (docs/05-operations.md). A password
would add a way in whose throttle counts every client as the Pi. A guest's
workouts stay in one browser, out of the backup's reach. The Coach would
send workouts to a model's provider, and the switch outranks the admin
dashboard's (`api/coach/config.js`).

**What a naive change would break.** `OIDC_ONLY` off reopens a passkey
sign-up to anything past forward auth. `OIDC_ALLOWED_GROUPS` emptied with
`INVITE_ONLY` off lets every Authentik account make a profile. Linking by
address hands a profile to whoever signs in with the address a passkey
sign-up chose. A wrong `RP_ID` or `ORIGIN` fails an administrator's passkey.
`FIRST_USER_ADMIN` makes whoever signed in first an administrator.

### openGym's tokens, MCP, trainers and admin data view off (2026-11-16)

`API_TOKENS`, `MCP`, `TRAINERS` and `ADMIN_DATA_VIEW` are set to 0, and
`validate.sh` holds each. `INTEGRATIONS` names nothing, so the server's
webhooks are off (`api/integrations/index.js`).

**Why.** Scoped API tokens are on unless turned off: each is a bearer key to
a member's workouts that outlives the session that made it and Authentik's,
and nothing here needs one. `MCP` would serve OAuth sign-in and discovery
for an AI assistant's connector, and `TRAINERS` would let trainer and gym
accounts read and change what a member shares. `ADMIN_DATA_VIEW` would show
an admin every profile's workouts and body weight (`api/server.js`). The
watch relay pairs a watch through the server by a code
(`api/watch-relay.js`), which the gateway's forward auth keeps from every
client without an Authentik session, so it cannot work here and opens
nothing.

**What a naive change would break.** Tokens left on hand out keys that
survive the end of every session. An admin data view on shows one partner
the other's body weight.

### openGym's server under `init` (2026-12-08)

openGym's server runs with `init: true`.

**Why.** Node as the first process ignores `SIGTERM`, and the server sets
no handler for it, so every stop waited out Podman's ten seconds for
`SIGKILL`: 10.4 seconds, against 0.4 with an init, in the run of
2026-12-08 (docs/records.md). Each of its files is written whole or not at
all (`api/durable.js`), so a prompt stop loses nothing.

**What a naive change would break.** Without it each stop, restart and
upgrade of the stack waits ten seconds more for nothing.

### Ten apps considered and left out (2026-10-09)

Mealie, Vaultwarden, Paperless-ngx, Radicale, Spliit, Immich, a notes app,
Grocy, Homebox and Firefly III were left out, weighed from their
documentation and not run.

- **Vaultwarden.** Every Bitwarden client, extension and app calls its API
  directly and cannot pass forward auth. It would need a route without
  Authentik and its own login facing every LAN device, the most exposed app
  on the VM. It belongs somewhere of its own if wanted.
- **Paperless-ngx.** Redis, Postgres and OCR take some 0.6 to 1 GB of memory
  on a 3 GiB VM, and forward auth refuses its mobile apps.
- **Mealie, Grocy and Homebox.** Their audience is the household, not the
  couple, so they belong behind `chain-household` on apps/ if anywhere.
  Mealie's seeded administrator also keeps a password sign-in that
  `ALLOW_PASSWORD_LOGIN=false` does not close.
- **Radicale.** DAV clients cannot pass forward auth, so it needs a route
  without Authentik, and it has no OpenID. Nametag keeps the couple's
  contacts behind forward auth.
- **Spliit.** It has no accounts at all, so forward auth would be its only
  gate, and every shared purchase would be entered twice, beside Actual. It
  remains the ledger's alternative for a partner who will not use Actual
  (docs/06-household.md, section 10).
- **Immich.** Its documented minimum is 6 GB of memory and two cores, for
  its server, its machine learning and its Postgres with vector search. A
  photo library wants the HDD this VM has none of, and its phone app, which
  does the uploading, is an API client forward auth refuses.
- **A notes app.** None was asked for. Joplin's and Trilium's apps sync
  through APIs forward auth refuses. Memos, used in a browser, would fit
  behind it if one is wanted.
- **Firefly III.** It is a second ledger beside Actual, every transaction
  entered in both, and it signs in by its own password or by a `REMOTE_USER`
  header it takes on trust, which this stack never accepts.

**What a naive change would break.** Adding one without its own route
decision either breaks its clients behind forward auth or opens a login page
to the whole LAN.

## The household ledger

### Two private budgets, an IOU account in each, three rules and a mirror (2026-10-09)

Each partner keeps a budget of their own in Actual, with an account `IOU
<partner>`. Rule S splits a purchase in a `Shared` category by
`HOUSEHOLD_SPLIT`, its far leg a transfer into the IOU account. Rule G sends
a `#theirs` purchase across whole. Rule T turns a bank transfer between the
partners into a settlement. The household job copies each partner's shares
into the other's IOU account, negated, and checks that the two accounts sum
to zero (docs/06-household.md, section 1).

**Why.** Each partner keeps their spending private and their budget their
own, and neither types the other's purchases. A pooled budget gives up the
privacy, and the same budgets without code mean typing every share twice.
Spliit and SplitPro mean entering each shared purchase a second time in
another app, and SplitPro's bank import is Plaid, which has no Australian
bank. IHateMoney is in maintenance mode, behind a shared password. No
existing project mirrors Actual to Actual (GitHub searched on 2026-10-09).
docs/06-household.md, section 10, keeps the alternatives, and each can
replace the mirror later without losing anything.

**What a naive change would break.** A pooled budget shows each partner the
other's personal spending. Dropping the mirror without a habit to replace it
leaves each IOU account one-sided.

### The mirror's own guards (2026-10-09)

The mirror writes only rows whose import ID starts `mirror:`, in the IOU
account, on or after `HOUSEHOLD_SINCE`, through the awaited
`transactions-batch-update`. Elsewhere it writes only split lines' import
IDs and the splits the next section describes (AGENTS.md section 3,
invariant 17). Copies are found again by the share's leg ID alone, and filed
in the receiving budget's `Shared` category of the share's category name
before any other of that name. A settlement one side holds and the other has
not matched is pending for 14 days, matched at the opposite amount within 7,
the closest dates first, judged until 21 days old and read from 28 days
back. Converge recognises the rules by what they do.

**Why.** The batch the interface uses is awaited, where the API's
`updateTransaction` on a split's lines lost the transfer until 26.11.0 and
answered before its write until 26.12.0 (actualbudget/actual#9104). The
batch runs no rules on a copy and never merges one into a hand-typed row, as
`importTransactions` would. Encrypting a budget or resetting its sync
changes its sync ID, which would otherwise duplicate every copy. Actual
keeps a category's name unique only within its group, and a share comes from
the payer's `Shared` group, so its copy belongs in the receiver's.

Each partner imports their own statement at their own pace, so a strict zero
would fail every fifteen minutes between the two imports, and any difference
no settlement explains still fails at once. The two banks may date one
transfer up to a week apart, so settlements are read a week further back
than any is judged. Read from the first day judged alone, a transfer dated
two days apart lost its older side first and failed as unmatched with both
accounts at 0. The same amount settled every week lies within a week of the
one before, and paired in another order leaves the oldest over, a failure
each week until the other bank's file comes. One never matched and older
than 21 days is left to the balances, where it still fails as a difference.
Rule T also tests the account, so a row in the IOU account cannot become a
transfer to itself.

Actual's rules carry no name, so S, G and T are known by their conditions
and actions, and converge refuses to create S or G beside another rule that
splits into a transfer (docs/06-household.md, pitfall P1). A T changed past
recognising, a condition deleted or its stage moved, is not taken for T,
since a household's own second settlement rule looks the same and would be
rewritten. It is named instead, as a note beside T or as a failure with
none, where a T made beside it would leave the changed one making every
transaction on those accounts a settlement. Each of these guards made the
harness fail when broken on purpose (docs/records.md).

**What a naive change would break.** Writing through `updateTransaction`
corrupts splits. Keying copies by sync ID duplicates every one at the next
encryption. A flat map of names files a copy in whichever group sorts last.
A strict zero alerts between every two imports. A read window no wider than
the judged one fails a settlement the two banks dated apart. Matching rules
by ID loses them at the next restore of either budget. A second T beside a
changed one hides it.

### An IOU account is given its name, never made again beside itself (2026-12-25)

An IOU account under another name, renamed in Actual or left behind by a
partner renamed in `.env`, is found by rule G, which sends shares to it, or
in a budget with no rule G by its rows whose import ID starts `mirror:`.
`make household` renames it. While an account made in its name stands beside
it, `make household`, the mirror and `make settle` refuse that budget and
name both. Rules S, G and T left by a deleted IOU account are pointed at the
one made in its place.

**Why.** A share stays in the account it was sent to, whatever that account
is called. Looked for by name alone, a renamed one was missing, and `make
household`, the remedy every page gives, made an empty one. The mirror read
no share there and deleted every copy from the other budget, so both agreed
on a wrong figure. A deleted account leaves its rules, each naming a payee
that is gone and still splitting what it matches: with S and G made again
beside them, a purchase of 85.00 came out as lines of 0.00 and 51.00. The
harness reproduced both.

**What a naive change would break.** Making an account wherever the name is
missing brings both back.

### Each mirror run first splits the shared purchases the rules never saw (2026-10-10)

Before it reads the shares, each run splits, as rule S or G would, every
whole purchase on `HOUSEHOLD_<X>_ACCOUNTS`, dated on or after
`HOUSEHOLD_SINCE`, that is in a `Shared` category without `#theirs` (S) or
carries the tag `#theirs` in any case (G). It never touches a split, a
split's line, a transfer, a starting balance, a zero amount or a row in the
IOU account (`split.js`).

**Why.** Actual runs rules only on a transaction being created or imported.
The web interface asks for `rules-run` only for a row with a temporary
ID, the phone's editor the same, and the engine's `batchUpdateTransactions`
runs none. An Australian bank's OFX or CSV arrives uncategorised, so a
purchase categorised or tagged `#theirs` afterwards stayed whole, with no
share and no copy, while the zero-sum check still agreed. The harness
reproduced that before the fix.

The job's tag ends at anything but a letter, a digit, `_` or `-`, where rule
G's `hasTags` wants a space, a `#` or the end. S leaves out every purchase
whose notes hold `#theirs`, so one tagged `#theirs.` or `(#theirs)` is taken
by neither rule, and would be left whole for good if the job matched it as G
does. No rule takes it, so nothing splits it twice.

Line 1 is `Math.round(amount * share / 100)`, or 0 for `#theirs`, in the
purchase's category. Line 2 is the rest, with the IOU account's transfer
payee and the note `<partner>'s share`, at the sort orders 0 and -1 a rule's
split carries. Each line has the import ID `<the purchase's import ID or
ID>#1` or `#2` from the start (actualbudget/actual#4805). The purchase keeps
its payee, as a split made in the interface does. It writes through the
awaited `transactions-batch-update`, so Actual makes the transfer's other
end. `--dry-run` writes nothing, counts the splits and adds their shares to
the copies and the agreement check. `mirror` therefore needs
`HOUSEHOLD_SPLIT` and `HOUSEHOLD_<X>_ACCOUNTS` as well (`NEEDS` in
`config.js`), and fails naming a listed account or a `Shared` group it
cannot find.

**What a naive change would break.** Reverted, nothing categorised or tagged
after its import is shared, which with Australian statements is most of it,
and nothing alerts: the two IOU accounts still agree over the missing
shares.

### The mirror's open ends stay as docs/06-household.md gives them (2026-11-30)

The payees the mirror makes in the partner's budget are left in place. Its
14 and 7 days stay constants beside the code that uses them (`GRACE_DAYS`
and `MATCH_DAYS` in `mirror.js`).

**Why.** A payee it made may still name a transaction the partner kept. A
setting would be one more value to keep right. The cut-over agreement, the
lock's exit 75, the payee kept on a split and Run Rules as the manual split
are documented in docs/06-household.md.

**What a naive change would break.** Removing the payees it made can strip
them from transactions the partner kept.

### `actual-bot` is made by `make household`, its name kept in Authentik by a deactivated account (2026-12-01)

`scripts/household.sh` writes the job's account, `actual-bot`, into Actual's
account database as the OpenID sign-in would: an enabled ordinary user and a
session that never expires, whose token it generates into `.env`. It does so
only once Actual has its owner. The gateway's `access.yaml` holds the name
`actual-bot` by a deactivated Authentik account.

**Why.** Actual checks a token against its own `sessions` and `users` alone
(`validate-user.ts`), so no sign-in is needed, and nobody keeps a password
and a second factor for a sign-in made once. The first named user to sign in
becomes Actual's owner (`accounts/openid.ts`), and a bot made first would
take that from the household. The stack's account writes the database it
owns, and root writes `.env` alone. Actual signs in whoever Authentik names
`actual-bot` as the job, and the invitation flow refuses a username already
held (`stages/prompt/stage.py`). A token `.env` already holds is kept while
it is the bot's. The job's access is taken away by disabling the bot in
Actual's User Directory, which `make household` reports and never undoes.

**What a naive change would break.** Without the kept name, a guest may
enrol as `actual-bot` and, once in `personal`, open both budgets as the job.
A bot made before the owner's first sign-in takes Actual's ownership.

### A budget the job makes is handed to its partner in SQL (2026-12-01)

The job makes a budget as Actual's interface does (`create-budget`, then
`upload-budget`), and `scripts/household.sh`, as the run ends, writes the
budget's owner and the job's access in one transaction, what
`updateFileOwner` and `addUserAccess` write. The joint budget is opened to
the other partner the same way. A budget is made only for a partner whose
account `HOUSEHOLD_<X>_USER` names and who has signed in.

**Why.** Actual's routes count a file's owner as having access
(`countUserAccess`), so the job can neither add its own access to a file it
owns (400, `user-already-have-access`) nor keep any after a transfer of
ownership.

**What a naive change would break.** Through Actual's routes alone, the job
loses its access at the handover. Kept by the job, a partner's own budget is
not theirs to share or to take the job's access from.

### Up's feed: settled transactions alone, each once, in two containers (2026-10-27)

`up-fetch` on `personal_direct` reads each partner's Up transactions with
their personal access token and writes them to files, and the job on
`personal_apps` imports them. Only settled transactions are imported, each
once, dated by the day paid in `TZ`, with Up's categories as tags
(`HOUSEHOLD_UP_TAGS`), never as the household's categories
(docs/06-household.md, section 11).

**Why.** Up's token gives each partner their own transactions with no
download, which no other Australian bank offers a household. The fetch needs
the internet and the Up tokens, and the job needs Actual and its token.
Neither needs the other's, so each runs with half and they meet in files the
job reads as strictly as `up-fetch` reads Up (AGENTS.md section 3, invariant
18). Actual's import keeps a matched row's amount and date
(`reconcileTransactions`), so a hold would keep its first amount after
settling at another, and a shared purchase's lines would no longer add up
(pitfall P3).

Meeting a row already there, the import fills in what the row lacks, and a
split purchase always lacks a category. So a row whose Up ID the budget
holds, deleted or not, is never imported again, read with `splits: 'all'`
since ActualQL's default leaves a split's parent out.

The ID is looked for in the whole budget, as an Up transaction is in one
account alone. Where the account the map names holds none and another holds
this Up account's, the feed refuses and names both, and `make household`
makes no account a map names while the feed has filled one that no map does.
Otherwise an account renamed in Actual would be made again, empty, and given
every transaction a second time, and what a rule files in `Shared` would be
charged to the other partner twice, with both budgets agreeing.

Each side of a transfer between fed accounts carries the other's transfer
payee, so the first makes the second and Actual's import matches it. Where
one side came in before the other account was fed, that would make it a
second time. So the new side comes in as a row of its own, and the two,
paired by amount and time, are joined as the interface's Make transfer joins
two rows. The stored side is not given the payee before the import instead:
Actual would make its other side at once, beside one typed or imported by
hand in the account fed since.

Split lines are stamped before each import (pitfall P5). So are the rows a
CSV statement imported by hand leaves in the week before the cut-over, by
the imported payee a typed row lacks: nothing of Up's is imported from
before it, so a purchase matched to one would vanish into another. A typed
row is still matched.

A fetch that fails fails the run, and the import and the mirror go on with
what earlier fetches brought. Up out of reach is a note for two hours. Up
calls its API beta, so every field the feed uses is checked, and a change
fails the run naming the field's path. Mapped to budget categories, Up's
would choose `Shared` ones too, and with them the splits.

**What a naive change would break.** Importing held transactions leaves a
hold's amount after it settles and breaks a shared purchase's split.
`up-fetch` given Actual's token, network or the budgets' directory puts both
budgets one hop from the internet. Re-importing what is there rewrites every
split purchase every 15 minutes and refills what the household emptied.
Looking for an ID only in the account it is imported into doubles a renamed
account's rows, and a row someone moved. Giving a side the other account's
payee while its other side is stored doubles that side. Dropping the stamps
lets a new purchase vanish into a split's line, or into the last statement.

### Up's fetch is Rust, alone in its image, on a client of its own (2026-12-21)

`up-fetch` is a Rust binary built from `tools/up-fetch` into an image of its
own: the binary alone, `FROM scratch`, tagged with the Rust release it
builds with. It reads Up through `up-banking`, a crate in the up-banking-rs
repository, named by its commit in `Cargo.toml` and by its checksum in
`Cargo.lock`. The job's image carries no fetcher. The import stays in Node,
since `@actual-app/api` is Actual's own budget engine, in JavaScript.

**Why.**

- The fetch is the half that holds the Up tokens on the internet, so what
  runs beside them is the fetcher alone: no shell, no package manager, no
  Node and none of the job's code or the packages beneath its API. The job's
  image carried all of them. The fetch's image is some 5 MB.
- Nothing in Up's client is the household's, so it is a crate of its own,
  tested in its own repository, which other code can read Up through.
- Rust builds one static binary that needs no runtime in its image, and its
  compiler refuses a field used as the wrong type, which Node meets on a run.
- The Rust fetch says what the Node one said, so the household's end-to-end
  tests run against it as they ran against Node, but for two messages whose
  semicolons the estate's typography refuses. It also refuses a token
  holding a character no token has and a `TZ` that names no zone, before
  anything connects. A redirect is a failure naming its status, where Node
  took it for Up out of reach and tried again. Each file is flushed to disk
  before it is renamed, as Node's were not.

**What a naive change would break.** Running `up-fetch` from the job's
image again puts the job's code and every package beneath its API beside
the Up tokens. A base with a shell, or a certificate store, gives a fetch
that was compromised tools it has no use for: the client trusts the Web
PKI's roots it was compiled with. Naming `up-banking` by a branch rather
than a commit lets a `cargo update` change what the fetch runs with no
change here to read. A build without `--locked` resolves crates the lock
does not name.

### 2Up: a joint budget of its own, fed once (2026-12-01)

A 2Up account is fed into a budget of its own, owned by one partner and open
to the other and the job (docs/06-household.md, section 12).

**Why.** A joint account is neither partner's. Fed into both budgets its
purchases count twice, and fed into one, the other's contributions vanish
into it. A budget of its own holds each purchase once, who made it in its
notes, and each partner's money moved in as income under their name in
`Contributions`. In each partner's own budget the money they moved in is
spending, in `Joint`'s category, as docs/06-household.md, section 4, asks of
a joint account kept by hand. It takes no part in the IOU ledger. It is read
with either partner's token, A's first, so one revoked holds it up for
nobody.

Whose money came in is told by the account it left, which only its owner's
token lists, and the job imports a transaction once. So the feed keeps what
each token last listed, and one that has listed nothing yet holds 2Up back
while Up does not answer it.

**What a naive change would break.** Split into both budgets, each joint
purchase would carry a ratio imposed on spending the two already share by
what each puts in. Fed into one partner's budget, the joint account becomes
theirs. Told by the tokens that answered in one run alone, what the other
partner moved in stays without a name or a category for good.

### An account the feed fills starts where Up's balance did (2026-12-01)

While an account holds nothing and a feed file reaches back to the cut-over,
the job gives it a `Starting Balance` row the day before, Up's settled
balance less what the feed brings since. An account with rows is its owner's
to settle.

**Why.** An account `make household` makes is empty, and one the feed fills
from its cut-over would otherwise differ from Up by everything before it,
which the balance check would name at every run.

**What a naive change would break.** Each starting balance would be typed by
hand. One worked out without a file that reaches the cut-over counts what
the feed never read.

### The rent book: counted from the last statement, kept in Actual, told once (2026-12-22)

The job works out where rent stands from the landlord's last statement
(its date and balance in `.env`) and the payments made since
(docs/06-household.md, section 13). A payment is money out of the budget
rent is paid from that carries the landlord's reference in its imported
payee or notes, and never a transfer, a refund, a deleted row or the
mirror's row. One carrying both references is the longer's. Rent is charged
a week ahead and a payment pays the oldest first, so the balance alone says
how far rent is paid, a day part paid counting as paid. In that budget the
job keeps:

- one schedule, `Rent due`, once, on the first day not paid for, moved
  when that day moves. A repeating schedule of that name is refused as the
  household's own
- the dashboard page `Rent`, with two markdown cards, each known by its
  first line and written whole. Any other card there is left alone.

It changes no transaction. It writes the day's notices to
`CONFIG_ROOT/household/rent.json`, each body twice, without amounts and
with them, and `scripts/notices.py`, which `scripts/rent.sh` runs as root,
sends each once, by its key, from a file written that day alone, to
`HOUSEHOLD_ALERT_URL`, or `ALERT_URL` while it is empty. It sends the body with amounts and an account's name to
a URL under `DOMAIN`, the Pi's own ntfy, and the plain one to any other,
unless `HOUSEHOLD_RENT_ALERT_AMOUNTS` says always or never. The query bounds
a payment's date with an object for each operator, as
`[{ $gte: from }, { $lte: today }]`.

**Why.**

- The statement is the landlord's own reckoning. Counted from it, nothing
  before it needs to be right in Actual, and a payment missed or mistyped
  is put right by the next one. A day part paid counts as the statement
  counts it, so the book's "paid to" is the landlord's.
- Payments come on varied days and at varied amounts. A repeating schedule
  would show a payment made early as missed, or move on with nothing paid.
  One dated the first day not paid for is the day that matters, and
  Actual's own statuses then say it: upcoming in the week before, due on
  the day, missed after it and paid once a payment is linked (`getStatus`,
  `@actual-app/core` 26.12.0).
- No report of Actual's counts rent in days paid. The job works it out and
  writes the answer as markdown, which a card shows as it is.
- The job is on `personal_apps`, which reaches nothing out, and is given no
  `ALERT_URL`. Root's script sends from the file instead, so the job stays
  off the internet. A key per notice makes a daily run say each thing once:
  a reminder once for each day due and a payment once. While rent is behind,
  that is said once a day.
- A notice is worth most when it says what is owed, and the household's
  own ntfy keeps that in the house (the gateway's docs/decisions.md, Alerts
  go to the Pi's own ntfy). Another service's URL, such as ntfy.sh, is a
  third party, which by default never learns it. Until 2026-12-22 every
  alert went to ntfy.sh, so no notice carried an amount by default. The
  sender chooses, as it alone knows where it sends, so the job stays off
  the network and needs no URL.
- ActualQL reads one operator from a field's object and drops the rest
  without a word (`compileConditions`, `@actual-app/core` 26.12.0). Both
  bounds in one object let a payment typed ahead of its day become the
  last payment, the one the schedule takes its account from. The job's
  test found it.

**What a naive change would break.** A repeating schedule marks a payment
made early as a miss. Taking over a repeating schedule of the household's
destroys their own. A page rewritten whole deletes the household's cards.
Sending from the job puts it one hop from the internet. Amounts sent to
any URL by default hand the household's arrears to a third party, and none
to any leaves the household's own ntfy saying less than it may. Both bounds
in one object show a payment typed ahead as the last one made.

### The bills: Actual's own schedules, told once and served as a calendar by address (2026-12-22)

The job reads every schedule of the budgets `HOUSEHOLD_BILLS_BUDGETS` names
(docs/06-household.md, section 14) and changes nothing in Actual. A bill is
a schedule that pays money out, to a payee that is not one of the budget's
own open accounts. Its dates are Actual's own (`getScheduleDates`), and it
is paid once a payment linked to it is dated on or after its next date, or
two days before where its date is approximate and Actual does not post it.
Each morning the job writes `CONFIG_ROOT/household/bills.json`, the day's
notices with each body twice as rent's are, and `calendar/bills.ics`, a
year of bills as all-day events, each known by its schedule's ID and its
day. `scripts/notices.py`, which `scripts/bills.sh` runs as root, sends the
notices as it sends rent's. An account is told of as short when what it
holds today, less what is due out of it by a day and plus what is due into
it before that day, falls below nothing, unless `HOUSEHOLD_BILLS_CREDIT`
names it. The service `bills` serves the calendar from the job's own image
on `personal_ingress`, at a path of 64 hexadecimal characters the setup
generates, compared in constant time. The gateway routes that path alone,
on `chain-internal`, writing no access log, from a file of routes that wake
nothing (the gateway's docs/decisions.md, A route devices poll wakes
nothing).

**Why.**

- Actual already holds each bill's dates, amount and account, and links an
  imported payment to its schedule. Read from there, nothing is kept twice,
  and the job's "paid" is the one Actual's own Schedules page shows.
- Only what Actual knows is counted. Money due in on the day a debit is
  taken may land after it, so it counts only from the day before. A credit
  card's limit is not in Actual, so its bills cannot be held against it.
- A bill is told of `HOUSEHOLD_BILLS_REMIND` days ahead, the day before and
  on the day, each under a key of its own, as rent's reminders are: told of
  days ahead alone, it is forgotten by its day.
- A schedule that repeats on a day some months lack is told of, not given a
  date there: its dates stay the ones Actual shows, and Actual's own last
  day of the month falls in every one.
- A late bill is told of once, and only within a month of its date: a first
  run would otherwise tell of every schedule long forgotten.
- A phone's calendar subscribes by address. iOS's subscribed calendars and
  ICSx⁵ send no cookie and follow no sign-in, so forward auth would end
  every refresh, and the outpost must never read an `Authorization` header
  (the gateway's validate.sh). So the address is the credential, as every
  calendar shared by address is: 256 bits, on the LAN and the VPN alone, in
  no log.
- A UID kept from run to run makes a phone update an event in place, and
  one that changed would leave each old event beside its replacement.
- The server is the job's image with Node's standard library, so the house
  gains no image and no dependency, and on `personal_ingress` it reaches
  nothing.
- One sender for rent's and the bills' notices is one to test
  (`../tests/notices.sh`).

**What a naive change would break.** Forward auth on the route ends every
phone's refresh. The route among the guests' routes keeps the Proxmox host
up through its quiet hours, and `wake` on it wakes the host at each
overnight refresh. A rule wider than the one path hands the household more
of the VM than the calendar. An access log keeps the address, and without
the refusal beside the route a mistyped one is logged in full. Money due in
counted on its own day hides a shortfall on that day. A UID that changes
duplicates every event on every phone. A late bill told of without bound
floods the phones on the first run.

### The household job runs as a one-off of its service alone, never starting Actual (2026-11-27)

The job runs as `PUID`, on `personal_apps` alone, through `stack_run`
(`tools/podman.sh`), which runs the one service. `household.sh` first checks
that `personal-actual` is running and healthy, reading its state before its
health, and fails naming the state.

**Why.** Started with its dependencies, a run would start Actual or recreate
it whenever `.env` changed. A timer would then restart the budget server
every fifteen minutes. A stopped container keeps the last health it had,
hence the state first. A session token is checked against Actual's own
database alone, so the job needs neither Traefik nor Authentik, nor any way
out of the VM.

**What a naive change would break.** A run that starts or recreates Actual
takes the budgets down under whoever is using them.

### No end-to-end encryption on the two budgets by default (2026-10-09)

The budgets are not end-to-end encrypted unless their owner turns it on.
`HOUSEHOLD_A_E2E_PASSWORD` and `HOUSEHOLD_B_E2E_PASSWORD` are there for an
owner who accepts the trade (docs/06-household.md, section 3).

**Why.** The job downloads both budgets whole to copy shares between them,
so with encryption on it needs each budget's password in `.env`, on this VM,
which is most of what the encryption protects against here. Actual's owner,
an administrator, can open every budget on the server either way. The disk,
the encrypted archives and the binding to `personal` do that work instead.
With encryption turned on, the job found the budget by name and moved its
copies over.

**What a naive change would break.** Encryption with the passwords in `.env`
adds a key to steal beside the data it opens, and without them the mirror
stops.

### The household job's API is the server's exact version (2026-10-09)

`@actual-app/api` is pinned in `package.json` and `package-lock.json` at the
server's version, and the image is tagged `personal-household:<server
version>`, built here from Node 26 on Alpine. `check-tags.sh` checks the
lockstep and holds Node at 26.

**Why.** The API runs Actual's budget engine itself, and one release apart
it can refuse the server's migrations or its sync messages. The lock file
pins every package beneath it with its integrity hash, and `npm ci` installs
exactly that. A package beneath the API moves only within the range the
package above it declares, as `npm update` moves it, and only once the
harness passes.

`better-sqlite3` 13 carries its prebuilt binary for musl in its own package,
so the image carries no compiler. `tools/household/.npmrc` runs no package's
install script, since npm would otherwise run node-gyp over its
`binding.gyp`, which needs a Python the image lacks. Node 26 is an LTS line,
and the API and `better-sqlite3` ask for 22 or later. An odd Node line is
never taken. `setup.sh`'s stack step builds the image every run, since the
tag names the server and not the job's code. A cached build that nothing
changed takes seconds.

**What a naive change would break.** A server pin moved alone leaves the job
one release apart. An image built only when missing runs code older than the
checkout. Without `.npmrc` the build fails on the VM. A pin moved back meets
the job's copies of the budgets migrated by the newer release, which the
older API refuses until they are removed, and from 26.12.0 an older server
refuses the server's own database too, until its migrations are undone
(docs/06-household.md, section 9).

### Actual's API keys left on, the job kept on its session (2026-12-02)

Actual's API keys, new at 26.12.0, are left as Actual ships them, and the
household job stays on its session token.

**Why.** Each user can make a key under **Security** in Actual's settings
for budgets they can open, and a script holding it lists, downloads and
syncs those budgets alone, reaching a bank only through a connection set up
for them, which no budget here has. Actual stores its SHA-256 alone, drops
it once its user can open none of its budgets or the login method switches,
and refuses it while that user is disabled (`app-api-keys.ts`,
`services/user-service.ts` and `validate-budget-session.ts`). A key is made
only from a signed-in session, and every request from off the VM still
crosses the Pi's forward auth, so it is no way round Authentik, and Actual
has no setting that turns keys off. The job makes the budgets and hands them
over, which a key cannot.

**What a naive change would break.** The job moved onto a key could not make
or hand over a budget, and a key kept beside its token is a second secret to
the same budgets.

### The household job lets pass the sync messages it does not know (2026-11-30)

The job silences the warning the API prints for a sync message it does not
know.

**Why.** Actual defers a message for a table or column it does not know, so
a newer client's change passes the job by, with a warning in the API's
console. Only Actual's desktop app, newer than the server, could send one,
and the couple use the web interface, served at the server's version.
Unsilencing that console would print its every other line too.

**What a naive change would break.** A desktop app newer than the server
sends changes the job does not mirror, without a word.

### The household harness bounds its server's start and always removes the server (2026-10-16)

The harness aborts each request of its server's start after ten seconds by
an ordinary timer, keeps the server's name before it waits for it, gives
`api.shutdown` a minute and stops its servers in `after`. A handler for
SIGINT and SIGTERM, set before `before` and kept until it is done, removes
the server and the work directory and then ends the process by that signal.
Errors writing to stdout and stderr are ignored.

**Why.** One run was cancelled whole, node:test reporting that the event
loop had drained with `before` pending, and its server was left running:
`after` knew a server only once `startServer` returned, and a shutdown that
never settled would have kept it from stopping one at all. What never
settled was not found (docs/gaps.md, item 37). `AbortSignal.timeout` would
not have helped, since its timer does not hold the loop open. node --test
handles Ctrl-C and SIGTERM and its test files neither, so without the
handler the file's process ended where it stood. The handler must be in
place before `before`, which node:test starts while the file is still
loading. It must not be `once`, because node --test answers the signal by
sending the file SIGTERM, and it exits at once, so the file's next report to
it fails on a closed pipe and, unheeded, ends the process before the handler
runs.

**What a naive change would break.** With `api.shutdown` unbounded again, a
run that hangs or drains leaves its server running. `AbortSignal.timeout` in
the timer's place lets the loop drain under the wait. The handler moved
below `before` or without the stream handlers, and Ctrl-C leaves the server
running now and then. Made `once`, and a SIGTERM to the run, as `timeout` or
`kill` sends, leaves it.

## Inbox Zero

### Inbox Zero on this VM, under the profile `inbox` (2026-12-01)

Inbox Zero runs on this VM under the profile `inbox`, behind forward auth
bound to `personal`, and makes an account only for an address
`INBOX_ZERO_ALLOWED_EMAILS` lists.

**Why.** It reads, sorts and drafts the couple's mail, which belongs with
the rest of what is theirs alone, not with the household's apps. It is
optional, as it needs a Google project of the household's own. How each of
you signs in is the next decision.

**What a naive change would break.** A profile on by default would fail
`make validate` on every install without a Google project. An Authentik
client in place of forward auth leaves the app's first visitor to Google
alone.

### Inbox Zero signs in through Authentik, and Gmail is connected after (2026-12-15)

Inbox Zero signs each partner in through the gateway's OpenID client
`inbox_zero`, and its next page asks for the Gmail to connect, by Google's
own consent. The container writes the client into Inbox Zero's database
before its server starts (`tools/inbox-zero/sso.mjs`), from the five
`ESTATE_SSO_` values the stack gives it, and links each account that exists
already to its address. `/login`, and `/` without a session, lead to the
household's page, `/estate/sign-in.html`, which starts the sign-in at once
and goes on to **Connect your mailbox**. It waits out Better Auth's limit of
three starts in ten seconds from one address, which a quick reload meets,
rather than show an error. The client's claim `inbox_zero_email` carries the
address, in lower case, only where an administrator has set
`email_verified: true`, and Inbox Zero takes it as the account's subject and
its address alike. Google's own sign-in stays, behind the same forward auth,
for a sign-in through Authentik that fails.

**Why.** Each partner signed in twice before: Authentik at the gateway, then
Google at Inbox Zero, whose consent also granted the mailbox. Now the first
is the only sign-in, as for Nametag and openGym, and connecting Gmail is one
step that says what it grants. Upstream's single sign-on, Better Auth's SSO
plugin at 1.6.10, is always registered but offers no button: its page asks
for an address and an organisation and calls `/api/sso/`, which the gateway
refuses, since it would let anyone signed in register a provider. Its
sign-in, `/api/auth/sign-in/sso`, takes a provider's ID alone, so a page of
the household's own starts it, and a provider row with every endpoint
written in needs neither that registration nor discovery, which Better Auth
refuses for an origin outside its trusted ones. The plugin links a sign-in
to an account found by address only for a provider it trusts, and Inbox Zero
trusts Google and Apple alone, with no column to mark another, so the start
links each account itself, and one made by Google's sign-in before keeps its
mailboxes and rules. Better Auth does not check a provider's
`email_verified` here, so the claim stands in for `email`: without it the
sign-in is refused (`missing_user_info`), and an address nobody vouched for
makes no account. Keyed on the address, an address changed in Authentik
signs in as a new account, and connecting the same Gmail there moves the old
account's mailbox into it, as upstream merges a mailbox linked to another of
its accounts. The redirects are written into `routes-manifest.json`, which
Next.js reads at every request, as the image has no middleware of its own to
carry them.

**What a naive change would break.** `SSO_LOGIN_ENABLED` on links upstream's
organisation page, whose calls the gateway refuses. The client keyed on
Authentik's `sub` leaves every account Google's sign-in made unlinked, and
its first sign-in through Authentik refused as `account not linked`.
Authentik's `email` claim mapped in its place admits an address nobody
vouched for. The `/login` redirect without its exception for `error` sends a
failed sign-in back to Authentik, where it fails again, and Google's way in
is out of reach.

### Inbox Zero is an install of its own (2026-12-02)

`make inbox` turns Inbox Zero on, asking for each value `.env` lacks, and
`make inbox OFF=1` turns it off, keeping its database and its values.
`setup.sh` generates its secrets, and `personal_dirs` names its directory,
only while `inbox` is in `COMPOSE_PROFILES`.

**Why.** It was asked for as an option, and an install that never runs it
should make no keys for it. `make validate` judges the stack with every
profile on, so what is off is still checked, but wants the values and the
shared secrets only while it is on. `scripts/inbox.sh` asks on the terminal,
a secret without echo, takes the Pub/Sub file `make inbox-google` writes,
judges each value before `.env` holds it and writes it through the
environment, never an argument. It adds the profile and reloads only once
nothing lacks, and with no terminal it refuses and names what lacks. The
gateway keeps the route and its Authentik application, as for Nametag and
openGym, and watches it only while `PERSONAL_PROFILES` names `inbox`.

**What a naive change would break.** Generating its secrets at every install
makes keys for an app the household may never run. Writing a value as an
argument puts it in `/proc` for every local account. Taking the profile off
by deleting its directory loses every mailbox's history.

### Gmail's notifications pulled by the estate's relay, never pushed to a public webhook (2026-12-01)

A Pub/Sub pull subscription holds Gmail's notifications, and
`inbox-zero-relay` pulls them as a service account that may pull from that
subscription and nothing else. It posts each to `/api/google/webhook` on
`personal_inbox` with its verification token, and acknowledges it once
taken. One refused stays and comes back, for seven days. The relay also
makes the scheduled calls upstream's hosted service makes, with the cron
secret: the scheduled actions every five minutes, each mailbox's watch every
six hours and the two daily clean-ups.

**Why.** Upstream has Pub/Sub push each notification to the webhook, which
must then be reachable from the internet, and nothing here is public but
WireGuard. Gmail ends a mailbox's watch after seven days unless it is
renewed. Outlook is declined: Microsoft Graph's notifications must reach a
public URL, and it offers no pull.

**What a naive change would break.** A push subscription, a tunnel or an
opened port puts the webhook, and the app behind it, on the internet.
Without the relay, no new mail is ever processed, and each mailbox's watch
lapses in a week.

### Inbox Zero's image built here (2026-12-01)

`personal-inbox-zero` is upstream's image with its pages' settings written
in for the household's origin (`tools/inbox-zero/Dockerfile`). The VM builds
it, in about a minute, once per release.

**Why.** Upstream rewrites a placeholder for each `NEXT_PUBLIC_` setting at
every start, in place, as root. Built here once, with `ORIGIN` from
`DOMAIN`, the app runs as the stack's account on a read-only root and
changes nothing in the image, and only the 2.8 MB of pages the rewrite
touched form a layer of their own. The rewrite reaches the server's code as
well as the pages', where the eleven settings sit as one object written into
the server's chunks, so the container's environment changes none of them.
Every one of the eleven is decided in the Dockerfile, the build fails on a
twelfth it does not decide, as a new release's would be, and `make validate`
fails a stack that sets one. A build argument naming the domain is never
published from CI for the fixtures (`../tools/images.sh`).

**What a naive change would break.** Upstream's image as it is needs a
writable root, or a copy of its 205 MB of pages at every start, and root.
Setting one of the eleven in the stack changes nothing and reads as though
it did. A release with a new placeholder, built without reading what it
switches, would ship it at upstream's default.

### Inbox Zero's Redis through the estate's bridge to Valkey (2026-12-01)

Inbox Zero reaches Valkey through the estate's bridge,
`tools/inbox-zero/kv.mjs`, not upstream's `serverless-redis-http`.

**Why.** Inbox Zero reaches Redis only through `@upstash/redis`, which
speaks HTTP, and without it linking a mailbox fails at its lock. Upstream's
Compose file puts hiett/serverless-redis-http in between, whose newest
release, 0.0.10 of May 2024, runs Erlang/OTP 24, out of support. The bridge
answers the same protocol in about 200 lines on the image's own Node and
ioredis, refuses every request without its token, and refuses the commands
that would stall the connection it shares or reach Valkey's administration.
It was proven with the real client (docs/records.md).

**What a naive change would break.** A second image pinned at an unsupported
runtime. A bridge that passes `CONFIG`, `SUBSCRIBE` or `BLPOP` lets one
request wedge or reconfigure every other.

### Inbox Zero pinned at its newest numbered release (2026-12-01)

Inbox Zero is pinned at 2.30.0, though upstream's `latest` has moved on.

**Why.** Since 2.30.0, of 2026-05-18, upstream publishes images by commit
and as `latest` alone, and `latest` of 2026-12-01 carries 334 migrations to
2.30.0's 213. The estate pins releases (AGENTS.md section 6), and a commit's
tag is no release. `make check-tags` reports 2.30.0 current while nothing
numbered is newer (docs/gaps.md, item 44).

**What a naive change would break.** Pinning `latest` moves the schema under
the household at each pull. A commit's tag has no notes and nothing to say
it was meant for anyone to run.

### Inbox Zero's work queued in its own server, with no BullMQ worker (2026-12-01)

`QUEUE_BACKEND` is unset, which is `internal`: the server posts each job to
itself at `INTERNAL_API_URL`, 127.0.0.1, with its internal key.

**Why.** The queues upstream's worker serves carry the digests, the
summaries and the messaging channels' automations, none of which run here,
so a worker and its Valkey would idle. Webhooks are processed in the server
either way.

**What a naive change would break.** `INTERNAL_API_URL` left to
`NEXT_PUBLIC_BASE_URL` sends each job through the gateway, whose forward
auth answers it. BullMQ needs a Redis the server reaches itself, and
upstream's worker.

### What Inbox Zero may do with the mail, chosen for the couple (2026-12-01)

The rule action that posts mail to a webhook is off at build. Each new
mailbox masks what looks like a credential or a card number before the model
reads it (`SENSITIVE_DATA_POLICY_DEFAULT=REDACT`), which either partner may
change. Digests are off. The model is a provider on the internet, one of
five the stack wires. No telemetry service is set, and `make validate` fails
one.

**Why.** A rule, or the assistant persuaded by a mail it read, could
otherwise send mail to any address on the internet. Only Resend's service
sends digests. A model on the LAN is out of the firewall's reach.

**What a naive change would break.** A webhook action on hands the assistant
a way out for the mail it reads. A model on the LAN needs a firewall
exception this VM does not make.

### The Inbox Zero features the household does not use are off (2026-12-02)

In the image, as build values, these are off: connectors to Notion and the
like, meeting briefs, the bulk cleaner and the model settings, so the model
is `.env`'s for both and nobody stores a key of their own. In the stack,
which the server reads at run time, these are off: booking links, filing
attachments to Drive, follow-up reminders, contacts, the external API, the
upgrade prompts, the referral line in sent mail, upstream's page asking for
an organisation to sign in through, the app-review demo and the model on the
command line. The gateway refuses each one's routes
(gateway/docs/decisions.md), and `make validate` holds the stack to the ten.

**Why.** Each asks for an account, an app or a service nobody here made, or
opens a door nothing uses. Each connector needs its provider's OAuth app,
and meeting briefs need a scheduled call the relay does not make.

**What a naive change would break.** Turning one on in the stack alone
leaves its routes refused at the gateway, and one in the image's list needs
a build, both by design: a feature comes back by a decision, not by a
setting.

### Inbox Zero serves only once every migration has applied (2026-12-01)

The image's command runs the migrations and then the server, so a failure
stops the container, and `make smoke` compares the migrations applied with
those the image carries.

**Why.** Upstream's start goes on to the server when the migrations fail,
which would serve a schema older than its code.

**What a naive change would break.** A server answering on a half-migrated
database writes what the next release cannot read.

### Inbox Zero reads mail with the media VM's model by default (2026-12-15)

`INBOX_ZERO_LLM_PROVIDER` is `ollama` by default, and Inbox Zero asks the
media VM's Ollama for `inbox-zero` at `https://ollama.${DOMAIN}/api`, with
no key. It asks from its fixed address on `personal_direct`, `172.29.1.14`,
the one address the firewall lets through to the Pi's 443 for it, and
`ollama.${DOMAIN}` is pinned to the Pi as `auth.${DOMAIN}` is for the
sign-in clients. A provider on the internet stays one value away, with its
key.

**Why.** The mail is the couple's most private data, and a provider on the
internet reads every mail a rule or the assistant considers. The media VM's
card idles most of the day, and the model on it, Qwen3 4B, calls Inbox
Zero's tools and fits beside Jellyfin's transcodes (the media VM's
docs/decisions.md, Ollama on the card through Vulkan). It costs nothing per
mail. The route is the gateway's, on `chain-personal-vm`, so no new path
crosses the LAN: this VM already reaches the Pi's 443, and the media VM
answers the Pi alone. The price is the model's size: a provider's largest
model sorts and drafts better than a 4B one, which is the operator's choice
to make in `.env`.

**What a naive change would break.** `OLLAMA_BASE_URL` at the media VM's own
address meets two firewalls that refuse it, this VM's, which keeps every
container from the LAN, and the media VM's, which answers the Pi alone. A
model named in `INBOX_ZERO_LLM_MODEL` with `ollama` asks Ollama for one it
has not pulled, which `make validate` fails. Inbox Zero's address on
`personal_direct` left dynamic would hand the exception to whichever
container got `.14` next.

## Nametag

### Nametag on this VM, under the profile `circle` (2026-12-02)

Nametag runs under the profile `circle`, shipped on, at `circle.${DOMAIN}`
behind forward auth bound to `personal`, with its Postgres 19 beside it on
`personal_circle`. Its image is upstream's, `ghcr.io/mattogodoy/nametag`, by
tag and digest. It runs as the stack's account on a read-only root with no
capability, `init` reaping what its entrypoint leaves. The entrypoint
migrates the database and seeds the relationship types at each start. It
sits on `personal_ingress` from a fixed address (`172.29.2.16`) for its
sign-in and its mail, and on the internal `personal_circle` with its
database alone.

**Why.** It keeps the people in each partner's life, how they know one
another, their groups, the dates worth remembering and a reminder before
each. Redis is optional for a self-hosted install, holding its sign-in
throttle's counters for more than one instance (`lib/redis.ts`), so none is
run, and one instance keeps them in memory. Traefik on the Pi is its one
proxy and replaces `X-Forwarded-For`, so `TRUSTED_PROXY_COUNT=1` with that
header makes its sign-in throttle count each client, not the Pi
(`lib/net/client-ip.ts`). Each account keeps its own people, so neither
partner sees the other's.

**What a naive change would break.** On `personal_direct`, a taken-over
server would have the internet with both partners' people. Without the fixed
address its sign-in and its mail fail at the firewall.

### Nametag signs in through Authentik alone (2026-12-02)

Nametag signs in by the gateway's OpenID client `nametag`, with
`DISABLE_PASSWORD_LOGIN` and `DISABLE_REGISTRATION` true.

**Why.** With OpenID configured and password sign-in off, no password
provider is registered: `/api/auth/providers` lists `oidc` alone and a
password posted through NextAuth's own sign-in is refused. The sign-in page
hides its password form once its script reads
`/api/auth/available-providers`. Its password sign-up, reset and
verification refuse. Whatever registration's switch says, each partner's
first sign-in makes their account, keyed on their address, or links an
account that address already holds. It refuses a sign-in whose
`email_verified` is not `true` (`handleOAuthSignIn` in `lib/auth.ts`), which
the gateway's `Personal email` scope sends only for an address an
administrator vouched for, and the client admits `personal` alone. Its
sessions are its own, signed with `NAMETAG_AUTH_SECRET` and kept 30 days.
Another value signs both partners out and loses nothing else.

**What a naive change would break.** Password sign-in on makes Nametag's own
form a way round Authentik and its second factor. A scope that sends `true`
for every address hands an account to whoever enrols with it and is put in
`personal`.

### The gateway refuses Nametag's scheduled and service routes, and the VM makes the scheduled calls (2026-12-02)

The gateway's `nametag-refused` router answers 418, ahead of Nametag's
route, for its scheduled calls, its maintenance call, its billing, its
native apps' sign-in and its password routes. `personal-circle.timer`, daily
at 07:45 in `TZ`, makes two of the four scheduled calls inside the
container: the reminders, and the purge of what has been in the trash for 30
days (`scripts/circle.sh`).

**Why.** `/api/cron/` and `/api/dev/clear-rate-limits` take `CRON_SECRET` as
a bearer token alone, so through the Pi nothing but forward auth would stand
before them. The timer runs Node's fetch inside the container against its
own loopback, so the secret is read from the container's environment and
reaches no command line. `carddav-sync` and `geocode` serve features that
cannot work here (the next sections). The native apps' sign-in through a
browser mints device sessions whose refresh tokens outlive the Authentik
session that made them (`lib/native-auth`), and billing serves the hosted
service alone. Next.js matches a path's case exactly, and the rule any case.
The route keeps no access log, as Actual's and Ghostfolio's do not, since
its paths name the people the couple knows.

**What a naive change would break.** Through the Pi, a leaked cron secret
would let anyone past forward auth send the reminders or empty the trash.
The native sign-in admitted gives a phone a session that Authentik cannot
end.

### Nametag's mail optional, with STARTTLS required on 587 (2026-12-02)

Nametag reaches DNS and SMTP submission on 465 and 587 from its fixed
address alone, and `make validate` refuses another port or a private host.
`SMTP_REQUIRE_TLS=true` makes its mailer refuse a server on 587 that offers
no STARTTLS (`lib/email.ts`). While `NAMETAG_MAIL_HOST` is empty nothing is
sent, and each reminder waits for the first daily run after it is set.

**Why.** With STARTTLS required, the mail password never goes in clear on
587, so a provider without 465 is as safe as one with it. `EMAIL_DOMAIN`
only marks mail as set up: every mail is from `NAMETAG_MAIL_FROM_ADDRESS`.

**What a naive change would break.** Turning `SMTP_REQUIRE_TLS` off on 587
sends the mail password in clear to a server whose STARTTLS offer is
stripped.

### Nametag's geocoding off, every other outbound feature left to fail at the firewall (2026-12-02)

`DISABLE_GEOCODING=true`. CardDAV, webhooks, ntfy, browser push and photos
by URL stay in the app and fail where they are made.

**Why.** Geocoding would send each address to OpenStreetMap's Nominatim,
which the firewall drops, and the map would wait on it. The other features
each ask a server a partner names, private addresses included in a
self-hosted install (`lib/net/url-validation.ts`). CardDAV has no switch
(`lib/features.ts`), and webhooks are open to every account
(`lib/notifications/entitlements.ts`). The firewall holds Nametag to the
Pi's 443, where every route but Authentik's asks for a session it does not
hold, and to public 465 and 587, so none reaches the internet or the LAN.

**What a naive change would break.** On `personal_direct` they would work,
and a taken-over server, or a partner's mistyped server, would reach the
internet with the couple's people.

## openNutrition

### openNutrition on this VM, under the profile `nutrition` (2026-12-08)

openNutrition runs under the profile `nutrition`, shipped on, at
`nutrition.${DOMAIN}` behind forward auth bound to `personal`, with its
Postgres 19 beside it on `personal_nutrition`. Its image is upstream's,
`ghcr.io/duartesantos8/opennutrition`, by tag and digest. It runs as the
stack's account on a read-only root with no capability, `init` reaping
what its server leaves, and migrates its database at each start
(`AUTO_MIGRATE`). It sits on `personal_direct`, on the internal
`personal_nutrition` with its database alone, and on `personal_gym` from a
fixed address (`172.29.6.11`) for openGym's server.

**Why.** It keeps each partner's food diary: meals by barcode, search or
recipe, daily targets, supplements, body weight and a fasting timer. Its
server looks up each barcode at Open Food Facts and each supplement at
NIH's label database and sends its own browser push, so it needs the
internet, and nothing it does needs an address at home. USDA's live search
needs a key of its own and stays off (`USDA_ENABLED`), the bundled
Foundation Foods standing in. Its meal photos sit in
`CONFIG_ROOT/opennutrition`, which the backup keeps beside its dumps.

**What a naive change would break.** On `personal_ingress` every lookup
fails at the firewall. Without the fixed address on `personal_gym` the
link to openGym fails there too.

### openNutrition behind forward auth (2026-12-08)

openNutrition has no OpenID sign-in at 0.3.2, so the gateway puts
`chain-personal` in front of it, and behind that each partner signs in to
an account of their own. `REGISTRATION_OPEN=false`: the first account made
is its admin, and each after it needs an invite the admin makes, which
works once within seven days. `LOGIN_REQUIRED` and `COOKIE_SECURE` are
true, and `validate.sh` pins all three.

**Why.** Forward auth brings Authentik's second factor and the group
`personal`: nothing reaches its sign-up, its sign-in or its API without an
Authentik session there. Its own accounts keep each partner's diary apart.
A sign-in lasts 30 days, renewed while used, in a cookie that is `Secure`,
`HttpOnly` and `SameSite=Lax`. With registration closed, once the admin
exists nothing waits for whoever reaches the route next. The gateway also
empties `CF-Connecting-IP` on every request, which `TRUST_PROXY` would
otherwise read before Traefik's own `X-Forwarded-For`, so its throttles on
sign-in, sign-up and the pairing code count each client (the gateway's
docs/decisions.md). Its phone apps, which forward auth turns away, are the
cost: a phone uses it in the browser, from the home screen.

**What a naive change would break.** Registration open lets anyone past
forward auth make an account. `LOGIN_REQUIRED` off makes it a server of
one local account with no sign-in, the two diaries one
(`src/modules/account/local.ts`).

### The gateway refuses openNutrition's AI settings and device sign-in (2026-12-08)

`AI_PROVIDER=none`, and the gateway's `opennutrition-refused` router
answers 418, ahead of openNutrition's routes, for the admin's AI settings
and the sign-in by one-time code for another device, in any case.

**Why.** Its AI would send meal photos and descriptions to a model's
provider. The admin's AI settings are kept in its database and outrank
`AI_PROVIDER` (`loadAiConfig` in `src/modules/ai/settings.ts`), so the
switch alone holds only until one save. The device sign-in serves the
phone apps, and would mint a session for a device on a code typed in a
browser that has passed forward auth.

**What a naive change would break.** The admin's route open lets one save
send the couple's meal photos out. The device sign-in open gives a phone a
session that Authentik cannot end.

### openGym's web app reaches two of openNutrition's routes without forward auth (2026-12-08)

The gateway's `opennutrition-integration` router puts `chain-internal` in
front of the pairing code's redeem and the summary, by their exact paths
and methods, above openNutrition's own router and below its refusals.
`INTEGRATION_ORIGINS` names openGym's origin alone.

**Why.** openGym's web app calls both from the partner's browser,
cross-origin and with no cookie, so forward auth would answer each with a
redirect no fetch follows. Each takes openNutrition's own credential
alone: a one-time code that works within ten minutes, wrong ones refused
10 to an address each 15 minutes, or a token with `summary:read` alone.
That token reads daily totals, protein meals, body weight and the fasting
timer, no food names or photos, and is refused everywhere else (403 on
`/api/v1/me` and the diary in the run, docs/records.md). `chain-internal`
holds both routes to the LAN and the VPN, and their answers carry
openGym's origin alone, so no other site's script reads them.

**What a naive change would break.** A prefix for either path leaves more
of openNutrition to a token or to nothing. Another origin in
`INTEGRATION_ORIGINS` lets that site's scripts redeem a code and read the
summary in a partner's browser.

### openNutrition holds an openGym session for each partner who links them, accepted (2026-12-08)

`OPENGYM_URL` is openGym's server by its fixed address on `personal_gym`,
the one plain-HTTP address openNutrition accepts (`normalizeBase` in
`src/modules/integration/opengym.ts`). The firewall lets openNutrition's
address open that port and nothing else there, and nothing there open
openNutrition.

**Why.** openNutrition reads a partner's weigh-ins, workouts, plan and
weight goal by redeeming a pairing code openGym gives under its settings,
which hands it a whole openGym session. It keeps that session in its
database in plain text, so in every archive of it, and it is renewed while
used and honoured up to 90 days unused. Disconnecting in openNutrition
deletes its copy alone, so ending it takes signing out everywhere in
openGym too (docs/04-security.md). It was accepted because the session
reaches only that partner's own training, the firewall holds openNutrition
to openGym's one port, every archive is encrypted, and each partner
chooses whether to link at all. The other direction, openGym showing the
day's meals, holds no session of either.

**What a naive change would break.** openGym's public name in
`OPENGYM_URL` puts forward auth in front of a server-to-server call that
has no Authentik session, and the link fails. The firewall's exception
widened to the bridge lets a taken-over openNutrition reach openGym's web
container too.

### openNutrition's food data loaded once by its tools image (2026-12-08)

`opennutrition-seed`, under the profile `jobs`, runs the seed from
upstream's tools image against the database. `scripts/nutrition.sh --seed`
runs it while the database holds no food, from `make nutrition` and from
setup.

**Why.** The app's image carries no seed, and the tools image's scripts run
from TypeScript as root by default. As the stack's account on a read-only
root, with `HOME` and npm's cache in `/tmp`, on `personal_nutrition`
alone, it loaded USDA's 363 Foundation Foods and 14 NIH supplement labels
in 2 seconds, and a second run changed nothing (docs/records.md).

**What a naive change would break.** Without the load the food search has
none of the bundled foods, and `make smoke` fails. On `personal_direct` the
seed would have the internet for nothing.

## Dawarich

### Dawarich on this VM, under the profile `places` (2026-12-25)

Dawarich runs under the profile `places`, shipped on, at `places.${DOMAIN}`,
its pages behind forward auth bound to `personal`, with its Postgres and its
Valkey beside it on the internal `personal_places`. Its image is upstream's,
`docker.io/freikin/dawarich`, by tag and digest. It runs as the stack's
account on a read-only root with no capability, its pages and its jobs in
the one container, one job at a time.

**Why.** It keeps where each partner has been, which is worth more, and
tells more, than anything else here but the budgets, so it sits where the
couple's own things are, and no household account opens it. Upstream runs
two containers of the same image, one for the pages and one for the jobs, at
306 and 331 MiB at rest. In one it holds 222 to 309 (docs/records.md,
Dawarich). Three settings stand in for what a read-only root refuses:
`APP_PATH` names a folder that is not there, so its entrypoint copies no
files into its own tree, `PIDFILE` puts its pid file in `/tmp`, where the
start after a power cut does not find the last one's, and `TMPDIR` stages
uploads on the disk. With them in memory, an upload of 350 MB had it killed
at its limit.

**What a naive change would break.** On `personal_direct` a leaked key,
which can add a webhook, could have every position posted to any address on
the internet. A second job at a time takes a second job's memory.

### Dawarich reaches Authentik and nothing else (2026-12-25)

Its fixed address, `172.29.2.18` on `personal_ingress`, opens the Pi's 443
alone. No lookup service, mail server, error reporter or metrics exporter is
set, `STORE_GEODATA` is off, and `validate.sh` refuses the setting of any.

**Why.** A lookup service is told the coordinates of every position, which
is the whole history. Dawarich knows countries from the borders in its own
database, and goes without towns and streets (docs/gaps.md, item 55). It may
call any address a member or a member's key names, private ones included, as
upstream means a self-hosted install to, so the firewall is the only limit.

**What a naive change would break.** With a provider set, a nightly job
looks every position up, `STORE_GEODATA` or not. Naming one here fails
`make validate`, and each lookup would fail at the firewall.

### Dawarich signs in through Authentik alone, its first-run page shut by its own command (2026-12-25)

OpenID by the client `dawarich`, with PKCE, makes each account at its first
sign-in. Password sign-in and sign-up are off in the environment, and the
switch for sign-up that Dawarich keeps in its cache, which outranks it, is
turned off at each start. `User.mark_setup_complete!`, upstream's own, runs
in the container's command before the server listens.

**Why.** On a database with no account, `/setup` makes whoever opens it the
administrator, with OpenID on and passwords off as well. A hook after the
start leaves it open from the moment the server listens. In the command it
was never open: asked five times a second from before the start, it gave
refused connections and then the sign-in page. A database made anew or
restored empty is covered with no step to remember, at two seconds of
processor a start. The gateway refuses the page as well.

**What a naive change would break.** Upstream's own command brings the page
back on the next empty database. The sign-up switch left on in the cache
outlives any change of the environment.

### One administrator of Dawarich, named in `.env`, or nobody (2026-12-25)

`DAWARICH_ADMIN_EMAIL`, empty as shipped, names the one account that is
Dawarich's administrator. `make places ADMIN=<address>` writes it, and
`scripts/places.sh --settle`, in the `stack` step, keeps that account and no
other so. An account that did not come from Authentik never becomes one.

**Why.** No claim or group of Authentik's makes one. An administrator opens
every member's key, and with it everywhere they have been, so which of the
two holds it is theirs to agree on and not the first sign-in's to decide.
Nothing they do with it day to day needs one.

**What a naive change would break.** Making the first account the
administrator, as Ghostfolio and Actual do, hands one partner's history to
the other by the order they signed in.

### Dawarich alone has a memory limit (2026-12-25)

`mem_limit: 1g`, on the app and neither its database nor its cache.

**Why.** Its memory follows what a member asks of it. An OwnTracks file is
read whole, at about five times its size, and one call for the visited
cities reads every position there is: three at once over ten years took it
past 1.5 GiB. With no limit the kernel picks what to kill across the VM, and
the budgets are on it. At 1 GiB it ends itself, comes back in half a minute
and its queue goes on. The worst that its own pages, an import and an export
together drew from it was 691 MiB, with Ruby's heap growing by a tenth at a
time and collected every 16 MiB, against 1,020 as shipped (docs/records.md,
Dawarich). Its peak is measured, so the limit is not a guess, which is why
it alone has one. Its database gets none, as a limit kills a Postgres
mid-write.

**What a naive change would break.** Raising it does not help the call that
reads everything, which took 1.5 GiB as readily. Lowering it to 768 MiB had
the kernel end it under ordinary pages. `deploy.resources.limits` in its
place reaches no unit, and `tools/quadlet.py` refuses it.

### Dawarich's queue on disk, and in no archive (2026-12-25)

Its Valkey saves as it stops, and once an hour while anything has changed
(`--save 3600 1`), into `CONFIG_ROOT/dawarich-cache`, which the backup
leaves out.

**Why.** The queue of its jobs is in it. An import cut by a stop goes back
into the queue, and with the cache in memory alone it was gone after the
restart, while Dawarich called the import completed with 64,000 of 100,000
positions and no notice. With the file it ran again by itself and ended
whole. An append-only file did the same and wrote about 70 MB a day at rest.
A restored database must start with an empty cache, which would otherwise
answer for the data it was filled from.

**What a naive change would break.** `--save ''`, as the other two have it,
loses an import at any reboot in silence.

### PostGIS's own image of Postgres, its functions moved with it (2026-12-25)

Dawarich's database is `docker.io/postgis/postgis:19-3.7-alpine`, by digest,
held at both numbers in `scripts/check-tags.sh` and in Renovate. After the
image moves, `scripts/places.sh --settle` runs
`postgis_extensions_upgrade()` where the functions in the database are older
than the image's.

**Why.** Dawarich keeps its positions in PostGIS's types, which the estate's
other image lacks. This one is built on it, at the same major, by PostGIS's
own project, and starts through the same `start.sh`. Building PostGIS here
would be one more image to keep. A newer build brings a newer library and
leaves the functions as they were made, which upstream says to update by
that call. The dump holds the extension `postgis_topology`, which this image
makes in each new database, so an image without it refuses the dump.

**What a naive change would break.** Another image of PostGIS that lacks
`postgis_topology` refuses this database's dump, which would show on the
night it is needed.

## Containers, secrets and backups

### An archive comes before any service in place moves to another image (2026-12-25)

The `stack` step asks which containers in place the stacks now give another
image (`../tools/stack.sh . moving`), and takes an archive before the first
of them starts on it. While none can be made, those stay on the image they
have and everything else starts. `NO_BACKUP=1` moves them without one.

**Why.** Most apps here migrate their database at the start of a new
release, and none goes back, so the archive from before the move is the way
back. It was a step to remember, `make backup` before `make update`. The
step sees what is about to move whichever command brought it, `make up`,
`make update` or a `make reload` after a pull, and takes nothing when
nothing moves.

**What a naive change would break.** Stopping the run where the backup fails
keeps every other service down for it. Leaving out what would move, as an
image that is not here is, takes a stopped service's unit away.

### Each service's account, declared (2026-10-09)

Every service runs as `PUID:PGID`, with no capability and a read-only root,
but two. Wallos runs as root at start, its PHP as 82, with six
capabilities: CHOWN, DAC_OVERRIDE, FOWNER, KILL, SETGID and SETUID.
linkding runs as root at start, its servers as 33, with five: CHOWN,
DAC_OVERRIDE, KILL, SETGID and SETUID. `validate.sh` holds each `user:` and
`cap_add` to these.

**Why.** Every image that allows it runs as the stack's account, and the
rest are named. Actual's image never switches account and writes only
`/data`. Ghostfolio's runs as `node` and writes only `/tmp`. Postgres takes
`user:`, with its socket directory on tmpfs. Wallos's `startup.sh` must run
as root: it chowns the web root, its database and its logos to www-data and
starts nginx, php-fpm and cron, and those six capabilities are what that
needs. linkding's bootstrap chowns its data to www-data at every start too
(`bootstrap.sh`). Both trees are therefore the image's own www-data's, 33's
and 82's, as `PERSONAL_IMAGE_OWNED` says to the host step. Each running
container's `/proc` showed these accounts and no other effective capability
(docs/records.md).

**What a naive change would break.** A `PUID` given to linkding locks it out
of its own state. Given to Wallos, it renumbers www-data to an account that
the VM knows by another number than `PUID`, since its root and no other
account is the stack's there (rootless Podman). The host step, which every
`make reload` runs, would then hand `wallos/db` to an account that PHP is
not, and Wallos would show an error until its next restart while its health
check still passed. Another capability is reach a compromised container has
past itself.

### Every service has a PID limit of 2048 (2026-12-25)

Every service has a PID limit of 2048, its processes and threads together,
from each stack file's `x-hardening`, and `validate.sh` fails one without a
limit from 1 to 2048. No service but Dawarich has a memory limit ("Dawarich
alone has a memory limit", above).

**Why.** Podman's 2048 is a setting a host may change (`pids_limit`,
containers.conf(5)), so without the stacks' own a fork bomb or a thread leak
in one container could take every process the VM can start. The services sit
far below it at rest (docs/records.md), and the most seen in the estate was
FlareSolverr's 128 while it loaded a page. `personal-health.timer` names any
container past `HEALTH_PIDS_PCT`, 75 per cent, of its limit. The others'
memory peaks are not measured on the VM, and a limit under one would kill
Postgres mid-write.

**What a naive change would break.** Removing a limit hands one container
the VM's whole process table. Lowering one under a service's peak fails its
forks and threads, and Postgres refuses connections. Raise one only with its
peak measured on the VM, recorded in docs/records.md.

### Secrets generated once, never over a database bound to them (2026-10-09)

`setup.sh`'s `env` step generates each secret once, and refuses to generate
a secret bound to a database over a directory that holds one, naming where
the old value is: every archive's `env.age`.

**Why.** `GHOSTFOLIO_DB_PASSWORD` and `GHOSTFOLIO_ACCESS_TOKEN_SALT` are
bound to `CONFIG_ROOT/ghostfolio-db`, Inbox Zero's database password and the
key and salt it encrypts each mailbox's Google tokens with to
`CONFIG_ROOT/inbox-zero-db`, `NAMETAG_DB_PASSWORD` to
`CONFIG_ROOT/nametag-db`, and `DAWARICH_DB_PASSWORD` and
`DAWARICH_SECRET_KEY_BASE`, which Dawarich encrypts the keys of other
services with, to `CONFIG_ROOT/dawarich-db`. Each database took the value
when it was made, or encrypted with it, and a new one would not open it. The
step asks as root whether each directory holds anything. Each database
password is hex, as it sits unescaped in a `DATABASE_URL`.

**What a naive change would break.** Generating over a database leaves it
unopenable, or leaves each mailbox to be linked to Google again.

### Valkey's password through the environment, not its command line (2026-12-25)

A shell given the password in its environment passes it to `valkey-server`,
and `REDISCLI_AUTH` lets the healthcheck authenticate with nothing on its
command line either. No Valkey keeps an append-only file, and only
Dawarich's saves at all ("Dawarich's queue on disk, and in no archive",
above).

**Why.** Given as `--requirepass` on the command line the stack gives it,
the password sat in the container's PID 1's command line, tini's, which any
account on the host reads in its process list, and Valkey hides only its own
arguments once it starts. Ghostfolio's and Inbox Zero's hold nothing that
outlives a restart.

**What a naive change would break.** Putting the password back in `command:`
publishes it to every local account.

### A shorter tag is counted only once its line has a release (2026-10-10)

`check-tags.sh` counts a tag with fewer leading parts than the pin, such as
`9.2-alpine` beside `9.2.1-alpine`, only once its line holds a release that
long and no pre-release.

**Why.** An alias can name a release candidate: `9.2-alpine` was once
`9.2.0-rc1-alpine`, digest for digest, before 9.2 had a release.

**What a naive change would break.** Pinning the alias puts a release
candidate under a tag that moves. A hold in `HELD` in its place would hide
the release when it ships.

### Each Postgres dump is read to its end by the stack's own Postgres, with no network (2026-12-04)

`pg_dump -Fc` runs inside each database's container, as the database's own
user. The drill reads each dump with `pg_restore --file=/dev/null` in a
throwaway container of the stack's pinned Postgres image, with no network,
the dump on its standard input.

**Why.** `pg_dump` reads every table in one transaction, as the database had
them at its start, and blocks none of the app's reads or writes. Writing the
script it would run, `pg_restore` reads every block of the dump without a
server, where `--list` reads only the table of contents, which a dump cut
short still has. The scratch directory is root's alone, which the account's
Podman cannot mount, so the dump goes in on standard input. The drill takes
the image from the stacks' `image:` lines and fails unless it is pinned
exactly once, so a dump is read by the server that wrote it or a later one,
never an older one that cannot. The same image reads Dawarich's, though its
server is PostGIS's: writing a dump out loads no extension, and
`validate.sh` holds the two images to one major.

**What a naive change would break.** A drill pinned apart from the stack
lags it, and fails every week from the day the stack moves to an archive
format its `pg_restore` does not know. `--list` in its place passes a dump
cut short.

### Postgres 19 for every database here (2026-12-25)

Each database runs `postgres:19.0-alpine`, pinned by digest, with its volume
on `/var/lib/postgresql`, and Dawarich's the same major in PostGIS's image.

**Why.** The major moved while nothing held data, the one time it costs a
tag rather than a migration. From empty, each app ran on 19.0 as on 18.7:
the same migrations, tables and health, and no error that 18.7 did not log
as well (docs/records.md, PostgreSQL 19.0). None of 19's incompatibilities
reaches them: no RADIUS, MD5 password, `btree_gist` index on `inet` or
`standard_conforming_strings` off. 19.0 came out on 2026-11-19, and
upstream's schedule puts 19.1 in February 2027, which `check-tags.sh`
reports within the held line. The gateway's Authentik runs 19 as well
(gateway/docs/decisions.md, Postgres 19, carried between majors by
`pg-upgrade.sh`), so the estate runs one major. openNutrition
came on 19 from its first start (2026-12-08), though upstream's own Compose
file runs 17: its migrations use nothing 18 or 19 changed, 0.3.1 applied
all 19 of them, `pg_trgm` among them, on 19.0, and 0.3.2 the three after
them (docs/records.md, openNutrition).

**What a naive change would break.** The image keeps its data under
`19/docker` below the mount. Putting 18 back would start an empty cluster
under `18/docker` beside it, and each app would migrate it from nothing.
`start.sh` refuses that start, and the next major's beside 19 alike, until
the data is carried to the new cluster by hand: a dump with the old major,
a replay into the new (../../docs/decisions.md, Every Postgres starts
through one start script).

### A restore puts every file's owner and mode back as recorded, never `chown -R` (2026-10-09)

`config.tar` is made and unpacked with numeric owners, and `OWNERS` records
each SQLite snapshot's owner and mode, which the restore places by
descriptor, never through a link, refusing anything already there.
`host-prep.sh` then puts each declared tree's top back.

**Why.** Two accounts write `CONFIG_ROOT`: `PUID`, and 33 for linkding. A
blanket chown to `PUID`, as the media VM's restore does, locks linkding out
of its own state.

**What a naive change would break.** linkding's uWSGI cannot read its
database after any restore.

### A restore keeps the owners it recorded, on a host whose `PUID` differs too (2026-11-30)

The archive records each file's owner and a restore puts it back, saying so
where `PUID` differs.

**Why.** Renumbering would guess which recorded owner was `PUID` and which
an image's own account, linkding's 33 among them, and a wrong guess hands
one service's files to another. `PUID` is fixed at install, so a rebuilt VM
takes the same.

**What a naive change would break.** Renumbering at restore gives a file to
the wrong account wherever an image runs as its own.

### Backups on the VM's data disk, an age recipient required, the copy off the VM the operator's to switch on (2026-10-09)

Archives go to `BACKUP_DEST`, on the data disk from the host's second HDD, or
beside `CONFIG_ROOT` on a VM made without one. `BACKUP_AGE_RECIPIENT` is
required: `validate.sh` fails it empty or with a bad checksum, and
`backup.sh` fails a night it cannot encrypt `.env`, after writing the archive
with the variable names alone. `BACKUP_OFFBOX_REMOTE` empty is a decision,
not a default: `validate.sh` notes it on every run, `host-prep.sh` notes it
where the archives share `CONFIG_ROOT`'s disk and `smoke.sh` notes it daily
without failing. The host's weekly dump takes this VM's OS disk only to the
host's own USB disk, never a NAS share or `local` (the gateway's
docs/08-proxmox.md, section 12).

**Why.** Archives on the data disk undo a mistake made in an app, give the
drill something to prove and outlive the SSD that holds what they copy (the
estate's docs/decisions.md, The rootless VMs' bulk on a data disk from the
HDD). They die with the host, which the copy off the VM survives. Each
archive holds the household's finances, and `.env` holds the sign-on seed and
secrets and the keys that open Ghostfolio's and Inbox Zero's data. A dump is
the VM's disk unencrypted, the finances and `.env` in the clear, so it stays
where the VM's disk already is, within the host's reach alone, and with a NAS
the rebuild is the recovery (docs/01-proxmox.md, sections 3 and 4).

**What a naive change would break.** An optional recipient leaves the
finances and the sign-in secrets in the clear in every archive. A silent
empty remote reads as a backup policy that survives the host. A dump on a
NAS share puts the finances unencrypted on another machine, which every
archive was encrypted to avoid.

### The copy off the VM is a unit of its own, encrypted whole, sent by a key the push proves cannot delete (2026-10-09)

`personal-backup-push.service`, timed after the backup, encrypts each
archive whole to `BACKUP_AGE_RECIPIENT` and sends it with `rclone copyto` to
a named remote. Every run writes a probe of a new name beside the archives
and tries to delete it for good, failing the unit if it can. The `.pushed`
mark beside each archive says what went where, and the backup's prune
removes it with its archive.

**Why.** As its own unit, a failed upload never reads as a failed backup,
never runs inside `backup.sh`'s cleanup and never stops the prune. The
recipient's private half is not on the VM, so a compromised VM cannot read
back what it sent. `copyto`, never `sync`, deletes nothing, and since root
on a compromised VM reads the same `rclone.conf`, the probe proves the key
cannot delete either. An inline connection string carries the key into
rclone's command line and the journal, so `validate.sh` and the push refuse
one. The push sends every archive made since the newest one it has sent,
oldest first (2026-12-25), so a failed upload goes with the next night's. It
waits up to an hour for a running backup, holding the backup's lock only to
see it free.

**What a naive change would break.** A push inside `backup.sh` turns a
network blip into a discarded backup. `sync` lets a wrong VM erase the
copies. A key that can delete leaves them to whoever takes root here.

### An unfinished restore is recorded, and the backup refuses while it stands (2026-10-09)

`restore.sh` writes `/var/lib/selfhost-personal/restore-unfinished` just
before it moves `CONFIG_ROOT` aside and removes it once each database is
loaded and the stack started, whether or not every service then comes up. The
backup refuses while it stands. A second attempt keeps the first's line. The
restore refuses at once, changing nothing, while a one-off run of the
household job holds a mount of the tree. It stops `personal-household.timer`
and `personal-rent.timer` for its length, each keyed on its being enabled so a
retry starts it again.

**Why.** A restore that fails after the move leaves half a restore in its
place, and the next night's archive of it would become the newest and, night
by night, prune the good ones. The first attempt's line names the tree that
holds the stack as it was before either. Every way out before the tree is
moved starts the timers again, as does the restore's end, since the tree
they read is then whole. Only half a restore leaves them stopped. A container still
running after the stop also says that the rest of the stack was stopped, and
that `make up` starts it.

**What a naive change would break.** Without the marker, a failed restore
becomes the newest archive and pushes the good ones out. Without the timers
stopped, the mirror or the rent book writes a budget the moment Actual
returns, before the restore has finished.

### `make purge` and `make reinstall` remove what the install made and install it again (2026-12-01)

`make purge` and `make reinstall` work as the gateway's do, by
`../tools/reinstall.sh`. A reinstall backs up first and drills the archive.
`.env`, the backups, the keys beside the stack's environment, the firewall,
the service account, its images and the packages stay.

**Why.** Everything the install made comes back from `.env` and the
checkout: the stack's units and environment, the schedule, its networks, its
volumes and `CONFIG_ROOT`'s apps as on a first install. Only what the
checkout cannot make again, or makes again at a cost, stays. The firewall
keeps SSH reachable. A run stopped part way is recorded, and the next goes
on only from the archive the first took.

**What a naive change would break.** Removing the account, the images or the
firewall is slow, and SSH could go with the firewall. A reinstall that
backed up again after a failed one would archive what that one left.

## Checks and schedules

### `validate.sh` pins each app's sign-in settings, capabilities and accounts in tables of its own (2026-10-09)

`validate.sh` keeps `PINS`, `CAP_ADD` and `RUNS_AS` among its invariants. It
holds each service to one profile at most, with repository mounts read-only,
no named volume and nothing mounted from outside `CONFIG_ROOT` and the
repository.

**Why.** Each section above that fixes a setting is a check, not a comment:
a stack file changed without it fails. The gateway's monitor for a service
waits for one profile. A named volume is never backed up. A repository file
mounted writable is code root runs. A deliberate change to a pinned setting
changes `validate.sh` in the same commit, and its section here.

**What a naive change would break.** A setting relaxed in a stack file
passes unnoticed until the app is reached round Authentik.

### Checks that read another file's text stay, failing loudly when that text changes (2026-11-30)

`validate.sh` reads `backup.sh`'s `EXCLUDES`, `package-lock.json`'s
structure and the stacks' `image:` lines as the drill reads them, and
`firewall.sh` finds the Pi's accept in nft's listing. Each fails, never
passes, when the text it reads moves.

**Why.** Reading them properly would want a shell parser, or nft's JSON, for
no check more. A reformatting costs a fix in the check, made when it fails.

**What a naive change would break.** Making a check skip what it cannot read
turns a reformatting into a pass.

### The household mirror's alerts wait for a second failure, then remind hourly (2026-10-09)

`alert.sh` holds the first failure of `personal-household.service`, reports
the second and then sends at most one reminder an hour. A success clears the
count through the unit's `ExecStartPost=`. Every other unit runs daily or
weekly and reports every failure.

**Why.** The mirror runs every fifteen minutes, and one failure is most
often Actual being recreated under it by `make update`.

**What a naive change would break.** Every-failure alerts send nearly a
hundred a day while the two IOU accounts disagree.

### Timers away from the other VMs' (2026-10-09)

The backup runs at 02:00, the copy off the VM at 03:50, the drill on Sundays
at 04:10 and smoke at 05:00, each with up to twenty minutes' random delay,
all in `TZ`. The backup's timer also fires at 03:00, and `--nightly` does
nothing once the night's archive exists.

**Why.** The VMs share the Proxmox host's SSD and the house's uplink. The
apps VM's backup runs at about 02:40 and the media VM's at about 03:15, each
with its own twenty minutes' delay. So this one, starting by 02:20, is clear
of both. The push (03:50 to 04:10) starts once two others have started: the
apps VM's own push (03:30 to 03:50), which shares the uplink, and the media
VM's backup (03:15 to 03:35), which reads the same disk. It waits for this
VM's backup if that is still running, and takes the newest archive finished,
so its place in the night is for the neighbours, not a guard. On the night
the clocks go forward, where `TZ` keeps daylight saving, 02:00 does not come
and systemd skips it, so 03:00 takes the backup.

**What a naive change would break.** Two nightly backups at once read the
same disk twice over. Two pushes at once share one uplink. Without the
second time, the night the clocks go forward has no backup.

### `check-tags.sh` holds within a release line (2026-10-09)

`check-tags.sh` holds Postgres at 19 and Node at 26, and checks the
household lockstep.

**Why.** A hold keeps a pin within its line rather than at its tag, so a
patch within the line is still reported. Postgres's major is a `pg_upgrade`
once there is data. The household job is built and tested on Node 26, an LTS
line.

**What a naive change would break.** Holding whole images hides security
patches within the line.

### `check-tags.sh --json --min-age DAYS`, for the gateway's dashboard (2026-10-23)

A timer on the Pi runs each repository's own `check-tags.sh --json --min-age
3`, from a directory beside the gateway's, and the admin dashboard shows the
merged result. `--min-age` counts a newer release only once it was published
that many days before: Docker Hub's `tag_last_pushed` for the tag, else its
`last_updated`, and on GHCR the OCI annotation
`org.opencontainers.image.created` on the index or its linux/amd64 manifest,
else that image config's `created`.

**Why.** The dashboard should show an update only once it has been out a few
days. The newer releases are dated newest first, ten at most, and the first
old enough is the update. A pin whose newer releases are all younger is
reported as waiting (not behind), with the newest and its age. One whose
candidate has no date is reported as unverified, so an undated release never
shows as an update. `--json` prints one document and nothing else on stdout:
`repo`, `checked`, `min_age_days` and an entry per line of the report, in
its order, with `name`, `ref`, `pin`, `status` (`update`, `waiting`,
`current`, `held`, `rebuilt` or `unverified`), `candidate`, `published`,
`major` and `note`. The household lockstep is an entry of its own, `current`
or `unverified`. An image built here has none, since each image its
Dockerfile builds from has its own. It exits 0 whatever it found, and
non-zero only for a usage error (2) or a crash. A hold still reports a newer
release inside its line as `update` or `waiting`, and a `held` entry names
the newest release beyond the line in its note, not as a candidate. With
neither option the report and its exit status are as before.

**What a naive change would break.** A release published an hour ago would
show as one to take. A second document or a line of text on stdout breaks
the Pi's merge. A non-zero exit for a pin behind reads there as the check
failing.
