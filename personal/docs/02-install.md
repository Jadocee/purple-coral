# Installing

From the Pi, `make proxmox-vm VM=personal` does sections 1 to 3 and Proxmox's
firewall, and runs again from wherever it stopped. Then take section 4. By
hand, take them in turn.

## Before you start

These are yours to decide or supply. Nothing here chooses them for you. The
rest of `.env` has working defaults, or is generated.

| Decide or supply | Why | Where it goes |
|---|---|---|
| The VM's address, `192.168.0.23` in the examples, outside the router's DHCP pool and reserved there to the VM's MAC | the gateway forwards to it. Proxmox's firewall passes no DHCP, so the address is set in the VM itself, and `make smoke` fails a lease | `VM_PERSONAL_HOST`, here and in the gateway's `.env`. The router (the gateway's docs/05-router.md, section 1). The VM's `/etc/network/interfaces` (docs/01-proxmox.md, section 1) |
| The gateway's `PERSONAL_SSO_SEED` | each app that signs in through Authentik refuses to start without its client's secret, which each side derives from this seed | `SSO_SEED` here, brought by `make env-import` with the other values shared with the gateway, or typed when the `env` step asks for it (sections 2 and 3) |
| The household's currency, an ISO 4217 code such as `AUD` | Wallos's account is made in it, and each Ghostfolio account takes it as its base currency | `CURRENCY` |
| Whether openGym runs, and who administers it | it is on as shipped. Each partner signs in through Authentik, and an administrator sees every profile's counts and makes invite codes | `COMPOSE_PROFILES` and the gateway's `PERSONAL_PROFILES`, then `OPENGYM_ADMIN_UIDS` (section 4, step 5) |
| Whether to move the pins `make check-tags` reports as behind | a pin moved before any data exists costs nothing. Actual's moves later only in lockstep with the household job | the stack files (section 3) |
| Each partner's everyday Authentik account, invited with the gateway's `make invite`, with an e-mail address, added to `personal` by hand and marked `email_verified: true` | an invitation never grants `personal`. linkding finds an account by its address, and Nametag refuses one not verified. An administrator's `gateway-admins` account stays out | the gateway's Authentik (section 2) |
| Who owns Actual, and who administers Ghostfolio | the first account to sign in to each owns it. Actual's owner can open every budget on the server, so a third account may own it instead | the order of first sign-ins (section 4, steps 1 and 2, docs/06-household.md, section 3, Privacy) |
| A mail provider for Nametag (its submission server, a user, an app password and a From address it lets you send as), or none yet | its reminders, birthdays and weekly digest. Without one, each waits unsent | `NAMETAG_MAIL_*` (section 8, step 4) |
| Which of you makes openNutrition's first account, and a mail address of yours for Open Food Facts, or none | the first account is its admin, and invites the other. Open Food Facts asks every app that looks up a barcode for a contact | the order of first sign-ups, and `OPENNUTRITION_CONTACT` (section 9) |
| Whether Dawarich runs, and which of you administers it, or neither | it is on as shipped. Its administrator can open the other's account there, and with it everywhere they have been | `COMPOSE_PROFILES` and the gateway's `PERSONAL_PROFILES`, then `make places ADMIN=<address>` (section 10) |
| Which of you is A, and each of your names | `HOUSEHOLD_SPLIT` is A's share. The names go into notes and into `IOU <name>` | `HOUSEHOLD_A_NAME`, `HOUSEHOLD_B_NAME` (docs/06-household.md, section 3) |
| A's percentage of every shared purchase | rule S and the job split every shared purchase by it | `HOUSEHOLD_SPLIT` |
| The `Shared` categories, agreed between you | a purchase in one is shared, and a share finds its category in the other budget by name. The shipped list is a proposal | `config/static/household/categories.txt`, before `make household` |
| Each budget's name, and the accounts each of you pays shared purchases from, never a joint account | the job finds each budget by name, and splits only what is paid from a listed account | `HOUSEHOLD_<X>_BUDGET`, `HOUSEHOLD_<X>_ACCOUNTS` (docs/06-household.md, section 4) |
| One settlement reference you both type on every transfer between you, such as `IOU SETTLE` | rule T knows a settlement by it. Each bank prints names its own way | both `HOUSEHOLD_<X>_SETTLE_MATCH` |
| The day the ledger starts | its first run splits every whole purchase from that day on that is in a `Shared` category or tagged `#theirs`. Nothing earlier is touched | `HOUSEHOLD_SINCE` |
| The backups' age key pair, which the gateway's setup makes or takes from you, its private half in your password manager and on no host | required: `.env` goes into every archive encrypted to it, and the copy off the VM whole | `BACKUP_AGE_RECIPIENT`, the Pi's own, brought by `make env-import` (section 3, and docs/01-proxmox.md, section 3) |
| An rclone remote whose key can write and list but not delete, or the decision to keep every archive on the host | the copy off the VM is the only one that outlives the host. `make validate` notes while there is none | `BACKUP_OFFBOX_REMOTE`, named in root's `rclone.conf` (docs/01-proxmox.md, section 3) |
| The Pi's own ntfy, its topics both of you subscribe to | a failed backup, push, drill, smoke test or mirror is reported to its `alerts` topic, and rent's notices to its `household` topic. With one subscriber, only they hear that the ledger stopped | `ALERT_URL` and `HOUSEHOLD_ALERT_URL`, which the gateway's `make ntfy` sets there and `make env-import` brings here (section 3) |

The household job's own Authentik account is made when the ledger is set
up, and docs/06-household.md, section 3, describes it.

## 1. The VM

A Debian 13 VM built as docs/01-proxmox.md describes, holding
`VM_PERSONAL_HOST` on `LAN_IF`.

Nothing more is installed by hand. `setup.sh`'s first step, `packages`,
installs every package the VM runs outside its containers, as
`../tools/host-packages.txt` lists them and the estate's
[docs/facts.md](../../docs/facts.md) shows them: Podman with netavark,
aardvark-dns, crun, conmon and catatonit, then pasta, uidmap and
dbus-user-session for a rootless account, then nftables, Python, curl, sudo,
kmod, procps, the guest agent, age, rclone and the rest. All but age are
Debian's own, each at least the release the list names and newer as
unattended-upgrades brings it, and age is built from its source at the
list's pin. `make reload` runs the step again, so a floor raised in the
repository reaches the VM at its next reload, and `make smoke` fails a
package below its floor. A VM on any release but Debian 13 (trixie) is
refused, as is one with Docker's engine.

`age` is required: every archive carries `.env` encrypted with it, and
`setup.sh`'s preflight stops without it. `shellcheck`, where installed, is
run by `make validate`, which otherwise notes that the scripts were only
parsed.

The operator, the account that runs `setup.sh` and owns `.env`, needs sudo.
The stacks are the account `personal`'s, at `PUID`, rootless under its own
Podman in a session of its own, and nothing of theirs is root's. The steps
that make the account, or work as it, ask for root themselves.

## 2. The gateway side

Install the gateway's side first. This stack cannot start without it: each
app that signs in through Authentik refuses to start without its client's
secret, and the two sides derive each secret from one seed, which the
gateway makes. On the Pi:

- **Its `.env`** holds `VM_PERSONAL_HOST=192.168.0.23`, the same value as
  here, which the gateway ships empty. While it is, the gateway routes
  nothing here and watches none of it, so set it, then `make reload` there
  (the gateway's docs/08-proxmox.md, section 13). It also holds
  `PERSONAL_PROFILES`, a copy of `COMPOSE_PROFILES` here
  (`gym,circle,nutrition,places` as both ship), and `PERSONAL_SSO_SEED`, the
  seed of every client's secret here. Its `make reload` makes the seed where
  its `.env` holds none, derives each empty `<APP>_OIDC_CLIENT_SECRET` from
  it and gives each to its client, and keeps a secret already set. Its
  `make vm-env VM=personal` carries the seed here (section 3). The router
  reserves `VM_PERSONAL_HOST` outside its DHCP pool (the gateway's
  docs/05-router.md, section 1).
- **Its routes** to this VM are in
  `config/templates/traefik/dynamic/personal.yaml.tmpl`, each on
  `chain-personal`: `budget`, `wealth`, `subs`, `links`, `gym`, `inbox`,
  `circle`, `nutrition` and `places` under `${DOMAIN}`, the last on the same
  chain with a policy of what its pages may load, with openNutrition's two
  routes that openGym's web app calls from the browser on `chain-internal`,
  the LAN and the tunnel alone (section 9). The bills' calendar's route,
  `bills`, for its one secret path alone, and what the phones ask of
  `places` with a key (section 10) are in `personal-polled.yaml.tmpl` beside
  it, also on `chain-internal`. AdGuard's `*.${DOMAIN}` rewrite already
  sends every name to the Pi. A route whose service is not running answers
  502. `DOMAIN` is the gateway's private zone: none of these names resolve
  off the LAN or the tunnel, and none is published. From outside the house,
  connect WireGuard first.
- **Its blueprints** declare everything Authentik needs: the group
  `personal`, a forward-auth application per route bound to it alone, and
  the OpenID clients, `actual`, `ghostfolio`, `wallos`, `linkding`,
  `nametag`, `opengym`, `inbox_zero` and `dawarich`, each bound to it alone,
  with the scope mappings `Personal email`, `Wallos household account`,
  `openGym household` and `Inbox Zero address`. Nothing is created in
  Authentik by hand but who is in the group.
- **The couple are added to `personal` by hand.** Invite each partner with
  the gateway's `make invite FOR=<name>`, as anyone else: the link makes an
  Authentik account with a password and a second factor, in
  `jellyfin-users`, which reaches none of this. A partner who
  administers the gateway invites themselves the same way, an everyday
  account for these apps, and their account in `gateway-admins` stays out
  of `personal`: the account that opens the finances every day then cannot
  administer the house, and the one that can is never signed in to them.
  Then, in Authentik, **Directory > Groups > personal > Add existing user**,
  and add both everyday accounts. An invitation never grants `personal`, so
  a leaked link opens none of the finances.
- **Each partner's address is vouched for.** Enrolment asks for an e-mail
  address but does not require one: each partner fills theirs in there, or
  you add it to their account under **Directory > Users**. Once each address
  is known to be theirs, set `email_verified: true` in that account's
  attributes, there too. The clients' `Personal email` scope passes that
  attribute on, where Authentik's own sends `false` for everyone. linkding
  finds an account by address, and Nametag and Inbox Zero refuse a sign-in
  without a verified one, so each partner needs one.
- **The household job's account**, `actual-bot`, is made in Actual by
  `make household`, never in Authentik, where the gateway keeps its name by
  an account no one can sign in as. docs/06-household.md, section 3,
  describes it.

Check that the shared values agree: `VM_PERSONAL_HOST`, `PI_LAN_IP`,
`ADMIN_SUBNET` and `DOMAIN` are spelled the same, and must hold the same
values, in both directories' `.env`. With this directory beside
the gateway's, the gateway's `make validate` also compares the ports, the
health paths, the clients and the profiles.

## 3. Configure and install

```bash
sudo mkdir -p /opt/selfhost && sudo chown "$USER": /opt/selfhost
git clone --filter=blob:none --sparse https://github.com/Jadocee/purple-coral.git /opt/selfhost
git -C /opt/selfhost sparse-checkout set personal tools   # this VM's directory, and the scripts hosts share
```

Then, from the admin machine, which reaches both over SSH, bring the Pi's
values into this VM's `.env`:

```bash
ssh <you>@<the Pi> 'cd /opt/selfhost/gateway && make vm-env VM=personal' |
  ssh <you>@<this VM> 'cd /opt/selfhost/personal && make env-import'
```

`make env-import` makes `.env` from `.env.example` at mode 600, fills each
value this VM shares with the Pi and names each key it set, never a value
(`../tools/vm-env.py`). Run it again whenever one changes on the Pi, then
`make reload` here. A value empty on the Pi, such as `VM_PERSONAL_HOST`
until it is set there, stays as `.env.example` gives it. Before the Pi is
installed, `cp .env.example .env && chmod 600 .env` stands in for it, and
those values are filled by hand.

```bash
cd /opt/selfhost/personal
make check-tags
```

`make check-tags` needs no `.env`, and reports each pin that has moved
upstream since it was set. Decide on each now, while no app holds data: read
its release notes and move its tag in the stack file, or leave it on
purpose. Actual's pin moves only together with the household job's API and
image tag, as docs/06-household.md, section 9, gives, now or later.
`./scripts/check-tags.sh --min-age 3` counts only releases at least three
days old, as the gateway's dashboard does (docs/05-operations.md).

```bash
$EDITOR .env
```

Fill in `CURRENCY`, the paths and anything the Pi left as the example gives
it, `ADMIN_SSH_KEYS` among them, your public key as your `.pub` file holds
it, ML-DSA-44 with Ed25519, Ed25519, ECDSA or RSA of 3072 bits or more,
which the `host` step adds to your `authorized_keys` before it holds SSH to
the estate's policy, keys alone among it (the gateway's docs/03-security.md,
SSH on every host). `BACKUP_AGE_RECIPIENT` still empty means the Pi has
none: `make age-key` there, then the pipe above again. `SSO_SEED` is the
gateway's `PERSONAL_SSO_SEED`, which `make env-import` brought. Without it,
the `env` step asks for it on the terminal, without echo. The
`<APP>_SSO_CLIENT_ID` values ship filled and must stay as they are. Leave
the other secrets empty: the `env` step generates each one, and derives each
client's secret from `SSO_SEED`. Leave the `HOUSEHOLD_*` values empty for
now (section 5).

```bash
make setup
```

| Step | Runs as | What it does |
|---|---|---|
| `packages` | root | Podman and its parts, those a rootless account needs among them, and Debian's other packages the VM needs, at or above their floors in `../tools/host-packages.txt`. It refuses a package past its pin, and a VM that still has Docker's engine. Again at each `make reload` |
| `preflight` | you | the tools, `age` among them, `rclone` with `BACKUP_OFFBOX_REMOTE` set and rootless Podman's `newuidmap`, and that `LAN_IF` really holds `VM_PERSONAL_HOST` |
| `env` | you | generates every empty secret, never one bound to a database that already holds data, which it asks root to look for. Derives each client's empty secret from `SSO_SEED`, which it asks for on a terminal while it is empty too |
| `validate` | you | `scripts/validate.sh --install`, the same gate as `make validate`, printing only what fails |
| `storage` | root | `../tools/data-disk.sh`: gives a blank data disk from the host's HDD two ext4 partitions, `backup` and `podman`, or takes a disk already labelled so, and mounts them by label at `BACKUP_DEST`'s parent and the `personal` account's home, `/var/lib/selfhost-personal/podman`, moving what each held. It refuses a disk whose `backup` holds another VM's archives, and grows `podman`, the last partition, into a disk grown on the host, while mounted. The account's services then wait for the home's mount, so a disk missing at boot keeps the stack down rather than starting it afresh on the OS disk. A VM without the disk is told so and keeps both on its OS disk (docs/01-proxmox.md, section 2). Again at each `make reload` |
| `host` | root | the account `personal` at `PUID`, with its subordinate IDs, lingering session and Podman settings, the trees with their owners, bridge filtering and the declared networks in its Podman. Then the OS baseline, `../tools/host-baseline.sh`: unattended-upgrades for Debian's security suite and point updates, rebooting at `HOST_REBOOT_TIME` when they need it, sudo-rs as sudo once it reads the policy cleanly (`../tools/sudo-rs.sh`), su for the group `sudo` alone, the kernel's settings in `../tools/kernel-hardening.conf`, the journal kept on the disk and SSH, installed if missing and held to the estate's keys-only policy once an account that can sudo holds a key, which it asks for on a terminal |
| `firewall` | root | applies `table inet personal`, then waits for you to type `keep` |
| `stack` | root | pulls the pinned images and pulls or builds those made here into the account's, the household job's among them, renders its units and stops and removes those of a profile switched off, and starts everything `COMPOSE_PROFILES` enables, waiting for every container to be healthy. A service that does not come up, or whose image cannot be had, is named, with the last lines it has logged, and costs itself alone. Where a service in place is about to move to another image, it takes an archive first (docs/05-operations.md, Updating). Then it makes Wallos's one account (`scripts/wallos.sh`), sets Ghostfolio's sign-up and currency (`scripts/wealth.sh`) and, with `nutrition` on, loads openNutrition's bundled food data once (`scripts/nutrition.sh --seed`), and, with `places` on, keeps Dawarich's administrator and its database's PostGIS as they should be (`scripts/places.sh --settle`) |
| `household` | you | with `HOUSEHOLD_MIRROR=true`, checks that both budgets hold the ledger's model (docs/06-household.md). Otherwise says there is nothing to prepare |
| `schedule` | root | the backup, drill and smoke timers, and Ghostfolio's every five minutes. The copy off the VM's with `BACKUP_OFFBOX_REMOTE` set, the household mirror's with `HOUSEHOLD_MIRROR=true`, and Nametag's daily calls with `circle` on |
| `backup` | root | takes an archive now, which `make smoke` requires and the first drill reads, rather than leaving the first to the night |

At the `firewall` step, open a second SSH session before typing `keep`: if
the new session cannot connect, let the 120 seconds run out and the previous
table comes back.

A step that fails stops the run, which exits 1 and names the command that
resumes from it, or the Pi's `make proxmox-vm` where that ran it. The `stack`
step does not where only some services are not up, nor do `household` and
`backup`. The run goes on to the timers, exits 3, and its last lines name each
step it went on without and what tries it again. `sudo make smoke` fails until
that passes.

The `stack` step starts Actual, which asks Authentik for its discovery
document at its first start: the gateway must be up and `auth.${DOMAIN}`
must answer by then, or Actual starts without a sign-in method (step 1
below).

Setup does not run the smoke test. After a first install, its Proxmox
block fails until Proxmox's firewall around the VM is written
(docs/01-proxmox.md, section 6), which `make proxmox-firewall` can print
from now on. With `BACKUP_OFFBOX_REMOTE` set, it fails until an archive
has gone off the VM,
as the first night's push or `make backup-push` sends one
(docs/05-operations.md, Backups). Work through section 4, then
`sudo make smoke`.

## 4. First run, app by app

The order below avoids doing anything twice. Every URL is the gateway's
route, from any LAN device or WireGuard peer. Each asks first for an
Authentik session, which admits the group `personal` alone, then for the
app's own sign-in. Each partner signs in through Authentik as themselves.

1. **Actual** at `https://budget.${DOMAIN}`. The first account to sign in
   owns the server, its administrator, so the partner meant to own it signs
   in first, at once, through Authentik, the only sign-in Actual offers.
   Actual makes the account at that sign-in. The other partner then signs in
   the same way and is made an ordinary user, as is anyone else Authentik
   admits (`ACTUAL_USER_CREATION_MODE=login`). Each makes their own budget.
   To share a budget, its owner opens it and adds the other under **User
   Access Management**. The household ledger keeps two private budgets and
   shares neither (step 6). The owner can open every budget on the server,
   the other partner's included. For privacy between the two of you, neither
   need own it: an Authentik account made for the purpose, in `personal`,
   signs in first, in a private window, before either partner. Then it is
   removed from `personal` and deactivated, and both of you are ordinary
   users (docs/06-household.md, section 3, Privacy).

   If Actual started while Authentik did not answer it (the gateway still
   coming up, a name that did not resolve), it has no sign-in method, and
   whoever reaches it first could set a password and own it. `make smoke`
   fails that: "Actual is not bootstrapped", or "holds no sign-in method".
   Before anyone has made a budget, start it afresh once Authentik answers,
   from the repository, removing its account database and `.migrate`, its
   record of the migrations that made that database's tables, both under
   `CONFIG_ROOT/actual`:

   ```bash
   ../tools/stack.sh . down actual
   root="$(sed -n 's/^CONFIG_ROOT=//p' .env)"
   sudo rm "${root}/actual/server-files/account.sqlite" "${root}/actual/.migrate"
   ../tools/stack.sh . up actual
   sudo make smoke
   ```

   It then bootstraps OpenID as a first start does, and no password exists.
   With `.migrate` kept, Actual makes an empty account database, runs no
   migration on it, and answers every sign-in with an error while its health
   check passes. `make smoke` says its account database has no tables. If
   budgets were made meanwhile, or `make smoke` finds a `password` row,
   export each budget from Actual's **Settings** first, start afresh as
   above, and import them as their owners. That export and import has not
   been run.
2. **Ghostfolio** at `https://wealth.${DOMAIN}`, signing in through
   Authentik, its only sign-in offered, which makes each partner's account
   at their first sign-in. The first account is Ghostfolio's administrator:
   the partner meant to be signs in first. The `stack` step has already
   added `CURRENCY` to the currencies Ghostfolio follows, and within five
   minutes of each first sign-in `personal-wealth.timer` makes `CURRENCY`
   that account's base currency, and its first account's, which Ghostfolio
   makes in US dollars, while that one is still empty. Leave **User Signup**
   on under **Admin Control > Settings**: off, a first sign-in through
   Authentik makes no account, and the timer turns it back on. The gateway
   refuses the anonymous sign-up, the sign-in by security token and the
   routes that issue one, so Authentik is the one way to an account, and
   `make smoke` fails a token found all the same.
3. **Wallos** at `https://subs.${DOMAIN}`. One account serves the two of
   you, which the `stack` step made in `CURRENCY` before anyone could reach
   Wallos, keyed to the claim the gateway's client gives you both,
   `wallos_account: household`. Each partner signs in with Authentik and
   lands in it. Its password is random and kept nowhere, since Wallos
   refuses a posted password while Authentik is its only sign-in. Wallos
   makes no account at a sign-in (`OIDC_AUTO_CREATE_USER=false`), so anyone
   else Authentik admitted would be refused. Never switch on **Disable
   Login** in its admin page: it signs every visitor in as that account, and
   `make smoke` fails it.
4. **linkding** at `https://links.${DOMAIN}`, signing in through Authentik,
   the form being hidden. Each partner's account is made at their first
   sign-in, named after their Authentik username, with no password. linkding
   then finds it by e-mail address. No account here may have a password: the
   hidden form still takes one (round Authentik), and `make smoke` fails any
   account that has one. linkding needs no administrator. If you want its
   admin pages, make one of the accounts a superuser through Django's shell,
   as uWSGI's own account so that nothing it writes is root's, and never
   with `createsuperuser`, which sets a password. Run on 1.47.0's image,
   this left the account a superuser with still no usable password:

   ```bash
   ../tools/stack.sh . exec -u 33:33 linkding python3 manage.py shell -c \
     "from django.contrib.auth import get_user_model; u = get_user_model().objects.get(username='<you>'); u.is_staff = u.is_superuser = True; u.save()"
   ```

   linkding's browser extension and phone apps send an API token, which
   forward auth refuses (the gateway's docs/decisions.md). The bookmarklet,
   a page of its own, works.
5. **openGym** (`gym`) at `https://gym.${DOMAIN}`, each of you on your own
   phone or computer, signing in through Authentik, the one way in it
   offers. openGym makes each partner's profile at their first sign-in,
   keyed on their Authentik account, for members of `personal` alone, and
   refuses a passkey or a password sign-up. Nobody administers it unless
   `OPENGYM_ADMIN_UIDS` names their account ID, from **Settings > Account**,
   and an administrator alone may also sign in by passkey, bound to
   `gym.${DOMAIN}` and working there alone. Leave its notifications off: its
   server reaches Authentik and nothing else outside the VM, so neither the
   rest timer's alert nor the workout-day reminder can arrive. An
   administrator's device that loses its passkey is given a recovery code on
   the VM (docs/05-operations.md).

6. **The household ledger**, once both partners have their budgets in
   Actual: docs/06-household.md, section 3, makes the job's account and its
   session, takes the account out of `personal` again, fills the
   `HOUSEHOLD_*` values and converges both budgets (section 5 below).
7. **Nametag** (`circle`) at `https://circle.${DOMAIN}`, each of you signing
   in through Authentik: section 8, step 3.
8. **openNutrition** (`nutrition`) at `https://nutrition.${DOMAIN}`, its
   first account before anyone else's: section 9, step 3.
9. **Dawarich** (`places`) at `https://places.${DOMAIN}`, each of you
   signing in through Authentik, then each phone: section 10, steps 3 and 4.

Then `sudo make smoke`, and from a LAN machine that is not the Pi, the one
check the VM cannot make of itself (docs/04-security.md):

```bash
nc -vz -w3 192.168.0.23 5006     # must time out: only the Pi reaches the stack
```

## 5. The household ledger

The ledger needs each partner to have signed in to Actual once:
docs/06-household.md, section 3, gives each step. In short, the
`HOUSEHOLD_*` values name each partner's account in Actual, the two budgets,
their accounts, the split, the settlement reference and the first day. They
also name a joint budget for 2Up if you share one. `make household` then
makes the job's own account in Actual, `actual-bot`, and its session,
written to `.env` as `HOUSEHOLD_TOKEN`. It makes each budget a partner does
not have yet and hands it to them, then the accounts `.env` names and the
model in both budgets. `HOUSEHOLD_MIRROR=true` with `make reload` installs
the timer that, every fifteen minutes, splits what was categorised after its
import and mirrors the shares. `make validate` checks each value's shape
once it is set, and all of them once the mirror is on.

## 6. Changing things later

Edit `.env`, then `make reload`: it re-runs the install order without
preflight and the backup, applies the firewall only when what it would load
differs from what is loaded or from what the next boot would load, builds
the household job's and Up's fetch's images and restarts each unit the
change touched. A change to the account's Podman settings, which a new
`DNS_SERVERS` makes, restarts every unit: a container keeps the DNS servers
it started with. After a `git pull` that raises a floor in
`../tools/host-packages.txt`, `make reload` moves the package with it in its
first step. Podman runs no daemon, so a move of its packages leaves the
containers running. `host-prep.sh` owns the account's Podman settings,
`~/.config/containers/containers.conf` under its home, and writes it whole
from `.env`. A profile switched off has its units stopped and removed by the
stack step of `make reload` or `make setup`, and by `make up`.
The `schedule` step installs or removes the copy off the VM's timer and the
household mirror's as their settings say.

A change to `COMPOSE_PROFILES` belongs in the gateway's `PERSONAL_PROFILES`
too, followed by `make reload` there, so its Uptime Kuma watches what runs
here and nothing else.

## 7. Inbox Zero

Inbox Zero sorts each partner's Gmail, archives and labels by rules you
write in plain words, drafts replies and answers questions about the mail,
with a model of your choice. It is optional, under the profile `inbox`, and
an install of its own: until `make inbox` turns it on, nothing of it is
generated, built or started, and `.env` needs none of its values. Each of
you signs in through Authentik, by the gateway's client `inbox_zero`, which
the container writes into Inbox Zero's database each time it starts. It
needs a Google Cloud project of your own: its OAuth client grants each
mailbox, and its Pub/Sub tells Inbox Zero of new mail. Nothing reaches this
VM from the internet for it: the relay pulls Gmail's notifications from a
subscription and makes the calls upstream's hosted service makes on a timer
(docs/decisions.md). Gmail alone is wired. Outlook's notifications must
reach a public address, which nothing here offers.

1. **A Google Cloud project.** At console.cloud.google.com, signed in as
   whichever of you will own it, make a project. Its ID, lower case with
   hyphens, is what the steps below call `<project>`. A project outside any
   organisation, as a personal Google account's are, may make the key in
   step 4. Under **APIs and services**, enable the Gmail API.

2. **Its consent screen**, under **Google Auth Platform**: an External app,
   named as you like, with each of your Google addresses as a test user.
   Under **Data access**, add the scopes `gmail.modify` and
   `gmail.settings.basic` beside `openid`, `email` and `profile`. Then
   **Publish app**, to **In production**: while it is in Testing, Google
   ends each refresh token after seven days, and each of you would link
   the mailbox again weekly. Google does not verify an app for two people,
   so its sign-in shows a warning that the app is unverified. It is yours:
   **Advanced**, then go on.

3. **Its OAuth client**, under **Clients**: a Web application, whose
   authorised redirect URIs are

   ```text
   https://inbox.<DOMAIN>/api/auth/callback/google
   https://inbox.<DOMAIN>/api/google/linking/callback
   ```

   Keep its client ID and secret for step 5. Calendar, which Inbox Zero
   offers too, needs `/api/google/calendar/callback` added and its API
   enabled. Drive, for filing attachments, is switched off here
   (docs/03-services.md).

4. **Pub/Sub**, where gcloud is signed in as the project's owner, your own
   computer or Cloud Shell, from a checkout of this directory:

   ```bash
   make inbox-google PROJECT=<project>
   ```

   It enables the APIs, makes the topic `inbox-zero-gmail`, which only
   Gmail may publish to, the pull subscription `inbox-zero-relay` on it,
   which keeps an unread notification seven days, and the service account
   `inbox-zero-relay`, which may pull from that subscription and nothing
   else, with one key. It writes `INBOX_ZERO_PUBSUB_TOPIC`,
   `INBOX_ZERO_PUBSUB_SUBSCRIPTION` and `INBOX_ZERO_PUBSUB_KEY` to
   `inbox-zero-pubsub.env`, readable by you alone: copy it to the VM for
   step 5, then remove both copies once Inbox Zero runs. Run again, it
   keeps what exists and makes no second key. By hand instead: the same
   four things in the console, and step 5 asks for the three values, the
   key's JSON file base64-encoded on one line (`base64 -w0 key.json`).

5. **Turn it on**, on the VM:

   ```bash
   make inbox FROM=inbox-zero-pubsub.env
   ```

   or `make inbox` alone, without the file from step 4. It asks for each
   value `.env` lacks (a secret without echo), and asks again for one that
   will not do. The values are the addresses that may make an account, each
   partner's as their Authentik account holds it, and the OAuth client's ID
   and secret. The three Pub/Sub values follow unless the file gave them.
   Then comes the model's provider. `ollama`, the default, is the media VM's
   model on its card, which asks for no key and no name and keeps the mail
   in the house. It needs the media VM's `ollama` profile, there and in the
   gateway's `MEDIA_PROFILES` (the media VM's docs/03-services.md).
   `anthropic`, `openai`, `google`, `openrouter` or `groq` is a provider on
   the internet, which then reads the mail Inbox Zero hands it: for one, it
   asks for its API key and a model's name, or Enter for Inbox Zero's
   default for that provider. Each value is written to `.env` as it is
   given. Then the profile `inbox` is added to `COMPOSE_PROFILES` and
   `make reload` runs. That generates the secrets, derives the client's from
   `SSO_SEED`, builds the image for your domain in about a minute and starts
   the five containers, the app once its migrations have applied and its
   client is written. Then, as it says, add `inbox` to `PERSONAL_PROFILES`
   in the gateway's `.env` and `make reload` on the Pi, so Uptime Kuma
   watches it.

6. **Sign in and connect Gmail**, each of you, from **Inbox Zero** in
   Authentik's library or at `https://inbox.<DOMAIN>`. Authentik signs you
   in, as `personal`, and Inbox Zero makes your account at the first visit
   from the address Authentik vouches for (section 2, "Each partner's
   address is vouched for"), asking nothing. **Connect your mailbox** comes
   next: **Add Google**, choose the Gmail to sort, which need not be the
   address Authentik holds, and grant what it asks for. Inbox Zero links
   that mailbox and asks the relay's topic to watch it, and each later visit
   goes straight to it. Its **Settings** let each of you change what it
   does, the sensitive-data setting included (docs/04-security.md). The
   model is `.env`'s for both. `sudo make smoke` then checks each mailbox's
   watch and the relay's last pull from Google.

`scripts/inbox.sh --status` says whether it is on and what `.env` still
lacks. `make inbox OFF=1` turns it off: the profile leaves
`COMPOSE_PROFILES` and its containers stop and go. Its database and its
values in `.env` stay, so `make inbox` brings it back as it was. Turned off,
take `inbox` out of `PERSONAL_PROFILES` on the Pi too, and each of you may
revoke its access at myaccount.google.com, under third-party connections. To
start again with Google, delete the key in the console and run
`make inbox-google` again for a new one. Each mailbox's tokens are encrypted
in Inbox Zero's database with a key `.env` holds: a new
`INBOX_ZERO_EMAIL_ENCRYPT_SECRET` or `INBOX_ZERO_EMAIL_ENCRYPT_SALT` means
linking each mailbox again, and `setup.sh` never makes one over a database
that exists.

## 8. Nametag

Nametag keeps the people in your lives: who each is, how they know one
another, the groups they belong to and the dates worth remembering, with a
reminder by mail before each. It is optional, under the profile `circle`,
which `.env.example` ships on, with its Postgres beside it on a network of
its own that reaches nothing. Each partner signs in through Authentik by the
gateway's OpenID client `nametag`, to an account of their own, keyed on
their address: each of you keeps your own people, and neither sees the
other's. Its password sign-in, sign-up and reset are off, so Authentik is
the only way in, and its geocoding is off, so no address leaves for
OpenStreetMap.

1. **The gateway's client**, on the Pi:

   ```bash
   make nametag
   ```

   It adds `circle` to `PERSONAL_PROFILES` and runs `make reload` there,
   which puts Nametag's monitor into Uptime Kuma. The gateway's route and
   client for it are there from its install.

2. **Turn it on**, on the VM:

   ```bash
   make circle
   ```

   It adds `circle` to `COMPOSE_PROFILES` and runs `make reload`: its
   sign-in secret is derived from `SSO_SEED`, its three others generated,
   its trees made, its two containers started, the app once its migrations
   have applied, and its daily timer installed. An install with `circle` in
   `COMPOSE_PROFILES` from the start needs nothing more (section 3).

3. **Sign in**, each of you, at `https://circle.${DOMAIN}`: Authentik first,
   as `personal`, then **Sign in with Authentik** on Nametag's page, which
   asks nothing more. Nametag makes each account at its first sign-in, from
   the address Authentik gives it, and refuses one whose `email_verified` is
   not `true` (section 2, "Each partner's address is vouched for").
   `sudo make smoke` then checks its health, its database's migrations, its
   timer's last run and that it offers Authentik alone.

4. **Its mail**, for the reminders, birthdays and the weekly digest: in
   `.env`, `NAMETAG_MAIL_HOST` your provider's submission server by name,
   `NAMETAG_MAIL_PORT=465` with `NAMETAG_MAIL_SECURE=true`, or `587` with
   `false`, `NAMETAG_MAIL_USERNAME`, `NAMETAG_MAIL_PASSWORD` and a
   `NAMETAG_MAIL_FROM_ADDRESS` the server will send as, then `make reload`.
   Until the host is set nothing is sent, and each reminder waits, unsent
   and not lost, for the first daily run after it is. On 587 Nametag insists
   on STARTTLS, refusing a server that offers none, so the password never
   goes in clear. The firewall lets Nametag reach 465 and 587 on the
   internet and nowhere else, and `make validate` refuses another port or a
   private address.

`personal-circle.timer`, daily at 07:45 in `TZ`, makes Nametag's two
scheduled calls from inside its container: the reminders, then the purge of
what has been in its trash for 30 days. `sudo scripts/circle.sh --run` makes
them now. `scripts/circle.sh --status` says whether it is on and whether
`.env` holds the client's secret. `make circle OFF=1` turns it off: the
profile leaves `COMPOSE_PROFILES` and its containers stop and go. Its
database, its photos and its values in `.env` stay, so `make circle` brings
it back as it was. Then `make nametag OFF=1` on the Pi, which stops Uptime
Kuma watching it and keeps the client. Its phone apps' sign-in is refused at
the gateway, and its CardDAV sync, which it always offers, reaches no
server: the firewall drops it (docs/03-services.md).

## 9. openNutrition

openNutrition is a diary of what you eat: meals by barcode, search or a
saved recipe, daily targets for energy and each nutrient, supplements and
body weight. It is optional, under the profile `nutrition`, which
`.env.example` ships on, with its Postgres beside it on a network of its own
that reaches nothing. It has no OpenID sign-in at 0.3.3, so the gateway's
forward auth stands in front of it, for `personal` alone, and behind that
each of you signs in to an account of your own there. Its AI features are
off, and the gateway refuses its AI settings and its phone apps' sign-in,
so nothing of your diary leaves for an outside provider (docs/decisions.md,
"openNutrition behind forward auth").

1. **The gateway's monitor**, on the Pi:

   ```bash
   make nutrition
   ```

   It adds `nutrition` to `PERSONAL_PROFILES` and runs `make reload` there,
   which puts openNutrition's monitor into Uptime Kuma. The gateway's routes
   and its forward-auth application are there from its install.

2. **Turn it on**, on the VM:

   ```bash
   make nutrition
   ```

   It adds `nutrition` to `COMPOSE_PROFILES` and runs `make reload`: its
   database's password is generated, its trees made, its two containers
   started, the app once its migrations have applied, and the food data it
   ships loaded once: USDA's Foundation Foods and a set of NIH supplement
   labels. An install with `nutrition` in `COMPOSE_PROFILES` from the start
   needs nothing more (section 3).

3. **Your accounts.** The first of you opens `https://nutrition.${DOMAIN}`,
   passes Authentik as `personal`, and makes an account there, with an
   address and a password of its own: that account is openNutrition's
   admin. From **Settings, Account, Invites** the admin makes an invite, a
   code that works once within seven days, and gives it to the other, who
   makes their account with it. A sign-up without one is refused. A sign-in
   lasts 30 days, renewed while it is used. `sudo make smoke` then checks
   its health, its migrations, that its food data is loaded, that a sign-up
   needs an invite and that its pairing answers openGym's address and no
   other.

4. **Its contact**, if you like: in `.env`, `OPENNUTRITION_CONTACT` a mail
   address of yours, then `make reload`. openNutrition sends it to Open
   Food Facts with each barcode lookup, as Open Food Facts asks every app
   to, and shows it on its privacy page. Empty, neither names anyone, and
   `make validate` notes it.

5. **openGym and openNutrition, linked**, each of you for your own
   accounts, either way or both:

   - **openGym shows your daily totals.** In openNutrition, **Settings,
     Your data, Connected apps, Link openGym** gives a code that works once
     within ten minutes. In openGym, **Settings, Integrations, Sister apps,
     openNutrition** takes `https://nutrition.${DOMAIN}` and the code. From
     then on openGym's web app reads, from your browser, your daily totals,
     protein meals, body weight and fasting timer, and no food names or
     photos, with a token that reads nothing else. Revoke it under
     **Connected apps** whenever you like.
   - **openNutrition reads your training.** Its **Connect openGym** finds
     openGym's server by itself and asks for a pairing code, which openGym
     gives under **Settings, Account, Pair the mobile app** once you have
     signed in through Authentik again. openNutrition then takes your
     weigh-ins, workouts, plan and weight goal, on its own each time you
     open **Stats** and three hours have passed. It only reads, and a
     weight you enter in openNutrition wins over openGym's. The pairing
     gives openNutrition's server a whole openGym session of yours, though:
     it is renewed while used, kept in openNutrition's database in plain
     text, and so in every archive of it. To end it, disconnect openGym in
     openNutrition and sign out everywhere in openGym (docs/04-security.md).

`scripts/nutrition.sh --status` says whether it is on and, as root, whether
its database holds the food data. `sudo scripts/nutrition.sh --seed` loads
the food data where it is missing, and does nothing where it is there.
`make nutrition OFF=1` turns it off: the profile leaves `COMPOSE_PROFILES`
and its containers stop and go. Its database, its meal photos and its
values in `.env` stay, so `make nutrition` brings it back as it was. Then
`make nutrition OFF=1` on the Pi, which stops Uptime Kuma watching it. Its
phone apps cannot pass the gateway's forward auth, so use it in a browser,
which on a phone can add it to the home screen as an app of its own.

## 10. Dawarich

Dawarich keeps where each of you has been: a map of every day, the trips and
the countries and distances of each month, drawn from the positions your
phones send. It is optional, under the profile `places`, which
`.env.example` ships on, with its Postgres, which holds PostGIS too, and its
cache beside it on a network of their own that reaches nothing. Each partner
signs in through Authentik by the gateway's OpenID client `dawarich`, to an
account of their own, keyed on their Authentik account, and neither sees the
other's map unless it is shared. Its password sign-in and sign-up are off,
and its first-run page, which would make whoever opened it the
administrator, is shut before it first listens. It reaches Authentik and
nothing else, so no position leaves for anyone to look an address up. It
knows the countries from the borders in its own database, and names no town
or street (docs/gaps.md, section 7, item 55).

1. **The gateway's half**, on the Pi:

   ```bash
   make places
   ```

   It adds `places` to `PERSONAL_PROFILES` and runs `make reload` there,
   which derives its client's secret, declares the client in Authentik,
   opens its routes and puts its monitor into Uptime Kuma. A gateway
   installed with Dawarich already in its checkout has all of it.

2. **Turn it on**, on the VM:

   ```bash
   make places
   ```

   It adds `places` to `COMPOSE_PROFILES` and runs `make reload`: its
   sign-in secret is derived from `SSO_SEED`, its three others generated,
   its network and trees made and its three containers started. Its first
   start makes and fills its database before it answers, which took from
   one to two and a half minutes where it was timed. An install with
   `places` in `COMPOSE_PROFILES` from the start needs nothing more
   (section 3).

3. **Sign in**, each of you, at `https://places.${DOMAIN}`: Authentik first,
   as `personal`, then **Sign in with Authentik** on Dawarich's page, which
   asks nothing more. Dawarich makes each account at its first sign-in, and
   never as an administrator's. `sudo make smoke` then checks its health,
   its migrations, that it offers Authentik alone, that its API refuses
   whoever holds no key and that nobody administers it but the one `.env`
   names.

4. **Each phone**, on the home network or with WireGuard on. In Dawarich's
   own app, for iPhone and Android, choose **For self-hosters**, then
   **Scan QR Code**, and scan the code its pages show you under **Account,
   API access**, within five minutes of signing in. Then let it use your
   location always. OwnTracks and Overland send to the same account, each by
   the address that page gives under **Usage examples**, and Traccar Client
   by `https://places.${DOMAIN}/api/v1/traccar/points?api_key=<your key>`.
   Away from home a phone sends through WireGuard, and Dawarich's own app
   keeps what it could not send.

   The key in that code opens everything in the account to whoever holds it.
   When a phone is lost, sign in from another device and **Generate new API
   key** on the same page, which ends the old one. Taking someone out of
   `personal` ends their sign-in and not their phone's key, so do the same
   first (docs/04-security.md).

5. **Its administrator**, if you want one, after that partner's first
   sign-in, by the address Authentik has for them:

   ```bash
   make places ADMIN=<address>
   ```

   It writes `DAWARICH_ADMIN_EMAIL` to `.env` and makes that account the one
   administrator, which each `make up`, `make update` and `make reload`
   keeps so. `make places ADMIN=none` takes it back. An administrator sees
   Dawarich's jobs and its settings for everyone, and can open the other's
   key, and so everywhere they have been. Agree on it between you first.
   Nothing you do with it day to day needs one.

6. **Where you have been so far**, if another app or Google holds it:
   **Imports** takes Google's Timeline, GPX, GeoJSON, OwnTracks' files and
   more. Send a large file by day, outside the Proxmox host's quiet hours
   (the gateway's docs/08-proxmox.md, section 14): 100,000 positions took a
   minute or two and up to seven more of its own jobs, and ten years of one
   person's, almost 400,000, six minutes and half an hour more. If the VM
   stops during an import, the import runs again by itself after the next
   start, though it may be an hour until its turn comes. Until then Dawarich
   calls it completed, with too few points or none. If an import still says
   processing long after a power cut, send the same file again. Points that
   are already there are not stored twice.

7. **One another's place**, if you both want it: under **Family**, one of you
   makes a family and invites the other, by a link to copy, as Dawarich
   sends no mail. Sharing starts off, and each of you turns on your own, for
   some hours or for good, and your history apart from it.

The map is drawn from tiles that your browser asks of the authors' server,
`tyles.dwri.xyz`, with the lettering from `protomaps.github.io`. Each learns
the house's address on the internet and which parts of the map are looked
at, which says much about where you have been, and nothing of the positions
themselves. The gateway's policy lets the pages ask those two and no other,
so another source, which each of you can name in the map's settings, draws
nothing until the policy names it as well.

`scripts/places.sh --status` says whether it is on, whether `.env` holds the
client's secret and whether it names an administrator. `make places OFF=1`
turns it off: the profile leaves `COMPOSE_PROFILES` and its containers stop
and go. Its database, its files and its values in `.env` stay, so
`make places` brings it back as it was. Then `make places OFF=1` on the Pi,
which stops Uptime Kuma watching it.
