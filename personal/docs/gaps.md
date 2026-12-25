# 7. Known gaps

The gaps still open on the personal VM. Each keeps its number, so a
reference such as "section 7, item 17" reads here. A gap that closes is
removed, and its fix is described where it now lives. A new gap takes the
next number, 57.

### 3. Five apps' sign-ins here have not run through Authentik itself

openGym's ran through the pinned Authentik behind the gateway's own forward
authentication, clicked in Chromium (item 39). Inbox Zero's ran through the
pinned Authentik given the gateway's `access.yaml`, from an empty database
and as an upgrade, clicked in Chromium from `/` to Google's consent, but
with neither the gateway's routes nor its forward authentication in front
(docs/records.md, Inbox Zero's sign-in through Authentik). A stand-in
serving Authentik's paths over TLS under a test CA, its clients bound to
`personal` as the gateway's blueprint binds them, signed both partners in to
Actual, Ghostfolio, Wallos and linkding, each app making its code exchange
from its own fixed address, and refused an account outside `personal`. The
gateway's blueprint has since been applied to the pinned Authentik from
empty and as an upgrade. Its `Personal email` and `Wallos household account`
mappings ran for both partners and an account outside `personal` (the
gateway's docs/records.md). Nametag's sign-in has run against neither. Not
run: a sign-in through Authentik itself into Actual, Ghostfolio, Wallos,
linkding or Nametag, and any but openGym's with the gateway's wildcard
certificate in front. Each of those five was driven over HTTP by a script,
never clicked in a browser.

### 5. The household job's and Up's fetch's images have not been built on the VM

Build containers here reach npm's registry only through the test
environment's proxy, so each build of the job's image here used a copy of
the Dockerfile differing only in its `npm ci` line, which read an npm cache
filled from the lock, `--offline`, with no network. Up's fetch's image was
built here from its own Dockerfile, on the host's network with the proxy's
certificate mounted over the image's own (docs/records.md). On the VM each
build's steps leave through pasta as the account's own sockets, which table
inet personal's output chain holds to `DNS_SERVERS`, the Pi's 443 and the
internet, and then through Proxmox's grant of the internet. That path was
read from the template and walked by `validate.sh`, not run on a VM. `make
setup` on the VM is the proof (item 41).

### 6. Wallos's and openGym's nginx have not run with IPv6

The test kernels had no IPv6. Wallos's start script binds nginx to IPv4
itself when the kernel has none (`startup.sh`), and openGym's leaves its
nginx on IPv4 alone (`web/30-listen-on-ipv6.sh`), both of which ran here.
The VM's case with IPv6 on, Wallos's nginx on `[::]:80` for both families
and openGym's on `[::]:8080` beside its IPv4 listen, has not run here.

### 7. No calendar timer has fired at its time

A Debian 13 test host under systemd 257 as PID 1 ran the whole install,
`make smoke` included (item 41). The health timer fired there on its own,
five minutes after start, and a failed drill reached `alert.sh` through
`OnFailure=`, which alerted a stand-in for `ALERT_URL` with the unit and its
result (docs/records.md). No calendar timer was left to fire at its time.

### 11. The copy off the VM has not run against B2

The push ran against an S3 gateway with versioning on, with rclone and age
as Debian 13 ships them (docs/records.md). Under a key holding the scope
docs/05-operations.md gives, the push and a night with nothing new passed,
the probe's delete was refused, the read-back passed and the copy decrypted
to its archive. A key that could delete failed the unit. B2's behaviour,
`--b2-hard-delete` among it, is the gateway's, ported and read here. AWS
itself was not reached.

### 12. Proxmox's firewall was walked, not loaded

`validate.sh` walks the file over more than 4,000 flows with the example
values, and `proxmox_firewall` prints byte for byte what the media VM's does, whose
output Proxmox's own compiler parsed and compiled (media/docs/records.md).
No Proxmox host was in reach.

### 28. The rebuild after a lost disk has not run end to end

docs/01-proxmox.md, section 4, orders steps that were each run on their own:
setup's steps one by one, a restore over a fresh tree and the push's fetch
and decryption. With `BACKUP_OFFBOX_REMOTE` set, root's rclone remote is
gone with the disk, and the steps there configure it again. The smoke test
fails the copy off the VM until the first push.

### 37. Why one run of the household harness was cancelled whole is not known

One run of six drained its event loop about a second into `before()`, inside
`startServer()`'s wait for `/health`, with a request that never settled. The
runs that followed, and some thousands of health requests made as that wait
makes them, never did it again. The harness now aborts each request of that
wait after ten seconds and removes its server whatever happens
(docs/decisions.md). A request deaf to its abort still cancels the suite,
the server removed. A shutdown that never settles leaves the test process
running on the API's own handles until it is killed, and the server is
removed after a minute.

### 38. Up's feed has not run against Up

Its stand-in serves what Up's published API and tim-smart's sync describe.
Round-ups are transactions of their own, named "Round Up", each a transfer
to the saver. Cashback sits inside the purchase it paid back, and a
payment's reference in its `message`. Where the app makes a token, under
Data sharing, is from search results. The first real month settles each,
with a week of dry runs beside the statements imported by hand
(docs/06-household.md, section 11, steps 4 and 5). Meanwhile the balance
check notes any account where the stand-in was wrong.

### 39. openGym's backup and restore have not run

Its sign-in through Authentik, behind the gateway's own routes and forward
authentication, ran in the sandbox: a member's first sign-in and a later
one, the refusals of an account outside `personal`, an administrator's
passkey, the link of a profile made before 2026-12-04, `recover.js` and
`make smoke`'s checks, which failed on the faults planted for them
(docs/records.md). Not run:

- the backup and restore of `CONFIG_ROOT/opengym`
- the two containers' memory under use
- any of it on the VM, with the gateway's wildcard certificate and CrowdSec
  in front (item 41)

### 41. The stack has not run on the VM

On 2026-12-25 the gateway's `make setup` took the install on the VM, which
it had made on the Proxmox host, through packages, preflight and env.
Validate then stopped it for want of the backups' recipient, which the Pi's
setup now settles first.

On 2026-11-28 the whole install ran in a Debian 13 test host under systemd
257, rootless as on the VM, `setup.sh` step by step on the VM's addressing
with the Pi on its LAN (docs/records.md):

- every service then in the stack healthy on its unit in the account's
  session
- the namespace's table letting Ghostfolio's database answer
  `personal_folio` and refusing it every other network
- each published port the account's own relay
- a backup and its drill
- `make smoke`, 35 checks passing

On 2026-12-25 it ran whole in a sandbox box as an install from the Pi does,
on a disk as slow as the VM's, with all 12 units healthy, again after a
cold start (docs/records.md). Not run in either:

- the single sign-on and egress checks, which want the gateway and the
  internet
- each partner's first sign-in, which makes their accounts, and
  `personal-wealth.timer` moving each first Ghostfolio account to `CURRENCY`
  after it

`make setup` then `make smoke` on the VM is the proof.

### 42. 2Up has not run against Up

The joint feed reads 2Up with one partner's token and tells each partner's
contribution by the account it came from, as that 2Up transaction's
`transferAccount`. Up's published API marks 2Up `ownershipType` `JOINT` and
lists it for both customers. Whether it names the other partner's own
account there, read with one partner's token, is the stand-in's assumption
(`tools/household/test/setup.test.mjs`), not read from Up. Should Up leave
it out, that partner's contributions arrive uncategorised under Up's
description, the balance check still agreeing, and the fix is to tell them
by the `performingCustomer` Up names instead. The first real month settles
it (docs/06-household.md, section 12).

### 43. The job's own account is made in a database Actual has open

The identity step writes `account.sqlite` while Actual runs, as the stack's
account, through SQLite's own locking, and Actual reads sessions and access
from the database at every request (`validate-user.ts`, `user-service.ts`).
That ran here against actual-server, by the household tests and by
`household.sh identity` as root against a database the stack's account
owned. It has not run on the VM's own Podman, whose `make household` is the
proof.

### 44. Upstream has numbered no Inbox Zero image since 2.30.0

Its registry holds `latest` and a tag per commit after 2026-05-18, and
`latest` of 2026-12-01 carries 334 migrations to 2.30.0's 213. The estate
pins releases, so the pin stays at 2.30.0, and `make check-tags` calls it
current while nothing numbered is newer. A numbered release closes it: move
the Dockerfile's upstream stage and the stack's tag together, then `make
build`, whose checks and tests read the new release (docs/decisions.md).

### 45. Inbox Zero has not run against Google

Its image, its 213 migrations, the bridge with the real Upstash client and
the scheduled calls ran here against Valkey, Postgres and a stand-in for
Google's token endpoint and Pub/Sub, under a test CA, as did the relay's
signed assertion, pull, delivery and acknowledgement (docs/records.md). The
sign-in through Authentik reached Google's consent for linking a mailbox,
and the list of allowed addresses refused another. Not run: Google's
consent and the linking's return, Google's own sign-in, a mailbox's watch
with Gmail, a real notification and a mail read by a model.
The first mailbox linked on the VM is the proof, and `make smoke` then fails
a lapsed watch or a relay whose pulls Google stops answering.

### 46. Inbox Zero writes its webhook's verification token to its log

The token rides in the webhook's URL, as Pub/Sub's push would send it, and
Inbox Zero logs that URL with each notification (`app/api/google/webhook`),
so the journal holds it. It lets its holder post a notification, which makes
Inbox Zero read the mailbox again and nothing more, on `personal_inbox`
alone, as the gateway refuses the path. The journal is root's and `adm`'s. A
token passed another way needs a change upstream.

### 49. Nametag's and Inbox Zero's Next.js lack upstream's fixes

Nametag 0.70.0 runs Next.js 16.1.6 and Inbox Zero 2.30.0 runs 16.2.6, each
the newest release of its app. Both carry flaws of code execution that
Next.js 16.4.1 fixes: an AVIF image optimised through `sharp`'s `libheif`,
a `use cache` function returning typed arrays and, in Inbox Zero,
`next/og` given a visitor's values. `sharp`'s flaw on glibc does not
apply, as both images are Alpine's. Each app is reached through the
gateway's `chain-personal` alone, so by a member of `personal` signed in to
Authentik from the LAN or a WireGuard peer, and the VM's firewall takes
their ports from the Pi alone. Trivy 0.76.2 read them on 2026-12-06 (the
gateway's docs/records.md, the estate audited). Each closes with a release
of its app on a fixed Next.js, which Renovate moves in. Inbox Zero's waits
on a numbered release (item 44).

### 50. openNutrition has not run with openGym through Authentik

openNutrition ran beside openGym's server in a test host, linked by a
pairing code that server made for a test profile (docs/records.md,
openNutrition). Not run: openGym's pairing code for a partner who signs in
through Authentik, which asks for a fresh sign-in there (`proveOwner` in
`api/server.js`), the sync of workouts, plan and goal, openGym's web app
redeeming a code and reading the summary through the gateway, the
gateway's smoke check of the summary's preflight through the Pi, and
openNutrition's phone apps, which forward auth should turn away. Each
closes with a run on the VM.

### 51. Inbox Zero has not asked Ollama

Inbox Zero's settings for `ollama` were read in its 2.30.0 source, and `make
validate` holds its fixed address, the firewall's exception for it and the
gateway's route to one another. The media VM's step ran on the CPU (the
media VM's docs/records.md, Ollama's step). Not run: Inbox Zero asking the
media VM's `inbox-zero` through the gateway, its tools called by that model,
and how well a 4B model sorts and drafts the couple's mail beside a
provider's. It closes with a run on the VMs, where Inbox Zero's log names
the model each answer came from.

### 52. The data disk has not run on the host's HDD

`../tools/data-disk.sh` ran on loop disks and on a VM booted from the pinned
image, its data disk a file, and grew `podman` into a loop disk that grew
(apps/docs/records.md, The data disk, by script). Not run: on a thin volume
of storage `hdd` on the host's HDD, or on one grown there by `qm resize`. It
closes with a run on the host.

### 53. The rent book has not run on the VM or through ntfy

The job's `rent` ran against actual-server 26.12.0 and its page and
schedule were read back in Actual's own web app. `scripts/notices.py`, which
`scripts/rent.sh` runs, sent its notices to a stand-in for ntfy on a
loopback port (`../tests/notices.sh`). Not
run: `personal-rent.timer` on the VM. `household.sh rent` through
`stack_run`, with Up's feed fetched first. A notice through ntfy.sh to a
phone. The first mornings on the VM settle each, with `make rent DRY_RUN=1`
read beside the landlord's latest statement.

### 54. The bills have not run on the VM, nor on a phone

The job's `bills` ran against actual-server 26.12.0, with schedules made
through Actual's API and a payment linked by its own rule, and its calendar
was served from the job's image (docs/records.md). `scripts/notices.py` sent
the bills' notices to a stand-in for ntfy (`../tests/notices.sh`). Not run:
`personal-bills.timer` on the VM. The calendar through the Pi's route, and
subscribed on an iPhone and in ICSx⁵. A schedule the household made in
Actual's web app, whose amount or date may take a form the API's own did
not. The first mornings settle each, with `make bills DRY_RUN=1` read beside
the Schedules page in Actual.

### 55. Dawarich names no town or street, and its search finds nothing

Dawarich asks a lookup service for the town, the street and the name of each
place. None is set, as one would learn the coordinates of every position
(docs/decisions.md, "Dawarich reaches Authentik and nothing else").
Countries come from the borders in its own database. Its towns, the names it
would suggest for a place and the map's search stay empty.

A lookup service at home would close it, which upstream calls the safest:
Photon, over the names in OpenStreetMap. It is a service of its own, with
its index on a disk, which upstream puts at more than 200 GB for the whole
world and less for one region. Neither the size nor the memory of an index
of one country was measured here. It would take a VM with the room, an
exception for Dawarich's address in table inet personal_netns, and
`PHOTON_API_HOST`, which `validate.sh` refuses while no such service exists.

### 56. Dawarich has met no phone

A script posted positions in the form of each kind of app (docs/records.md,
Dawarich): Dawarich's own, whose source is closed, OwnTracks, Overland and
Traccar. No phone ran one. Not known: whether an app asks for a path that
the gateway answers 418 to, how it takes a day away from the VPN, and what
it costs the battery. The first phone settles each, with the gateway's
access log read beside it for a 418.
