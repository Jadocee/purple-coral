# 5. Decisions already made: do not silently revert

Each section is a decision in force on this VM: what it is, why it stands
and what a naive change would break. The estate's own decisions are in
[../../docs/decisions.md](../../docs/decisions.md).

A change to behaviour a section describes updates that section in the same
commit. A decision that is reversed is replaced, with the reason, so the
page holds only what is in force. Section numbers are AGENTS.md's: section
5 is this page, section 7 docs/gaps.md and section 8 docs/records.md.

## Where it runs

### A VM of its own on the Proxmox host (2026-11-19)

Renovate runs on a VM that runs nothing else.

**Why.** Its one secret pushes branches and opens pull requests to `dev`,
workflows among them, and every host deploys `dev`. On a VM of its own,
nothing runs beside it: not the apps VM's web fetchers, the media VM's
downloads, the household's finances or the boundary. The apps VM, which has
the room, and GitHub's runners, which lend the token to one job, were
weighed. Isolation was chosen, at a cost in memory the host has not got to
spare (section 7, item 2).

**Do not** move it onto another VM, where a token that can change what
every host runs would sit beside services that fetch untrusted content. Nor
onto the Pi, beside the boundary itself.

### A VM, not an LXC container (2026-11-19)

**Why.** A VM's own kernel owns its nftables table and its containers, as
on every VM here.

**Do not** use an LXC container. It shares the host's kernel and nftables.

### A 16 GiB disk and 1.5 GiB of memory, ballooning to 512 MiB (2026-12-07)

**Why.**

- Lookups of the whole repository peaked at up to 732 MiB in Renovate's
  container, and Debian and Podman take some 300 MiB more. Trivy's largest
  scan took 511 MiB, never beside a run. Idle, the VM needs a fraction of
  that, and the balloon gives the rest back.
- The disk holds Debian, Podman, the two pinned images and Renovate's
  cache, some 5 GB. Each scan adds Trivy's databases, 3.5 GiB at their
  peak, and starts only with 4.5 GiB to spare under `HEALTH_DISK_PCT`.
- Debian 13's cloud image gives root all of a 16 GiB disk but its first
  128 MiB, about 15.9 GiB, so a scan may start with up to about 7.9 GiB
  already used. Of 12 GiB it would leave about 4.8 GiB, scarcely more than
  the VM holds (docs/records.md).
- The disk is thin. What it takes from the pool is what the VM writes,
  and the scan's unit has fstrim hand the databases' blocks back when it
  ends.

**Do not:**

- Give it less memory. A run that clones and pushes, larger than the
  lookups measured, would meet the OOM killer on a Monday.
- Give it less disk. The scan would refuse to start every week.
- Untick *Discard* on the disk. The databases' blocks would stay taken from
  the thin pool the other guests share (the gateway's docs/08-proxmox.md,
  section 10).

### Nothing backed up (2026-11-19)

Nothing here needs keeping. `.env` is kept in the password manager, as
every host's is. The token is issued again in GitHub, and the next run
rebuilds the cache. A VM made again has lost the scan's record of what it
has reported, so its first scan reports nothing and `make findings` lists
what it found.

**Do not** archive `.env` off the VM. The archive would carry the token,
and nothing else here needs one.

## How it runs

### Renovate is a job of `compose.yaml` (2026-11-27)

Renovate is a service of `compose.yaml` with a profile of its own, `job`.
`stack_run` runs it once, and its container is removed when it ends. `up`
never starts it.

**Why.** `compose.yaml` is where every host keeps its pins. So
`tools/estate.py` holds its tag and digest, `docs/facts.md` lists it, and
`renovate.json5`'s Compose manager moves it: Renovate moves itself like any
other pin. The profile keeps an `up` from starting the job as a daemon, so
no unit is rendered for it. The workflow runs the same file on GitHub's
runner, so the two runs cannot differ.

Trivy is a second job, in the profile `scan`, for the same reasons
(section "The estate's images are scanned here weekly").

**Do not** run an inline `podman run` with its own image reference. That is
a second pin, which neither the estate's checks nor Renovate's Compose
manager would see.

### The GitHub workflow is kept, by hand alone (2026-11-19)

`../.github/workflows/renovate.yml` runs `scripts/run.sh` on this
`compose.yaml`, started from the Actions tab.

**Why.** It is the fallback for a week this VM cannot run, with the same
image, settings and repository. `validate.sh` fails it with a schedule, an
image of its own or another script.

**Do not** give it a schedule. A second Renovate would run beside this one,
each pushing over the other's branches, and spend the Actions minutes the
account counts.

### `make run` starts the unit (2026-11-19)

`make run` starts `renovate-run.service`, not the script.

**Why.** A run by hand is then the weekly run: the same environment, one at
a time, with its failure reported the same way. systemd does not start a
unit that is already starting. It refuses while the image scan runs, as the
two together would want more memory than the VM has.

**Do not** run `scripts/run.sh` by hand beside the timer's run. That is two
Renovates on one repository.

### Monday 04:47 in Sydney (2026-11-19)

`renovate-run.timer`'s `OnCalendar=` names Sydney's zone, whatever `TZ`
says.

**Why.** `renovate.json5` reads its schedule in Sydney's time and proposes
the week's digest refresh on Mondays alone, so the run must fall there in
either season, even one the host's quiet hours made late. systemd has taken a zone in a calendar since
version 235, so the run is 04:47 in Sydney all year. `validate.sh` holds
the time to `renovate.json5`'s timezone and digest schedule. `Persistent=`
runs a week the VM slept through at its next boot.

**Do not** move the run to another day, where it never
proposes the week's digests. Nor write it in UTC, which moves with the
season.

### The checkout moves when the operator pulls (2026-11-30)

As on every host, a merged move reaches the VM at its next `git pull` and
`make reload`.

**Why.** What runs is then what the operator chose to take. Pulling by
itself would deploy whatever reached the branch, Renovate's own moves among
them, with no one looking.

**Do not** add a timer that pulls. It would deploy a merge nobody reviewed,
on the host that pushes.

## What it holds and what it reaches

### The token in `.env`, for one run (2026-11-19)

The token is in `.env`, mode 600. Renovate's container gets it in its
environment for the length of one run.

**Why.**

- Every secret in the estate starts in a host's `.env`
  ([../../docs/secrets.md](../../docs/secrets.md)).
- Renovate reads its token from the environment alone. A file under
  `/etc/selfhost-renovate/` would move it nowhere out of reach, since the
  operator who can read `.env` takes root through sudo for every step.
- `run.sh` hands it to `stack_run`, which writes the run's environment to a
  file only the account can read, gives it to `podman run --env-file` and
  removes it after (`../tools/podman.sh`). So the token is never on a
  command line, where every local account could read it from `/proc`.
- The container goes with the run.

**Do not:**

- Keep a root-only token file beside `.env`. It is a second place to keep
  and rotate, for no gain.
- Write the value into `compose.yaml`, which puts it in git.
- Pass it as an argument, which puts it in `/proc/<pid>/cmdline`.

### A renamed repository is followed under its new name (2026-12-19)

Each run, status refresh and scan asks GitHub for the repository `.env`
names, then goes on under the name GitHub gives back and says so in the
journal (`scripts/lib.sh`, `follow_rename`). `make smoke` fails until
`.env` names it.

**Why.**

- GitHub redirects a renamed repository's old name, but Renovate stops at
  it as renamed. A rename would stop every Monday run until `.env` changed.
- Under the old name the refresh put GitHub's 301 on the dashboard in place
  of the proposals, and the scan took GitHub's answer that the repository
  had moved for its list of images, and scanned nothing.
- The old name redirects only until another repository takes it. The runs
  would then reach that one, should the token reach it, so the smoke test
  fails while `.env` names the old one.

**Do not:**

- Rewrite `.env` from a script. It is the operator's file.
- Follow the redirect with curl's `-L` in each call alone. Renovate itself
  would still stop.
- Pass the smoke test while the two names differ.

### Its clone in memory (2026-11-19)

Renovate's clone sits on a tmpfs of 256 MiB, mode 1777, at
`/tmp/renovate/repos`, over the cache volume.

**Why.**

- The clone's remote carries the token (`lib/util/git/url.ts` at 45.30.9).
  Renovate deletes the clone as each run ends
  (`lib/workers/repository/index.ts`). So a run killed partway,
  by its unit's timeout, `systemctl stop` or a power cut, left it in the
  volume until the next run ended.
- On a tmpfs the clone goes with the container. It never reaches the disk,
  as Debian's cloud image gives the VM no swap.
- A blobless clone of `dev`, as Renovate makes one
  (`lib/util/git/index.ts`), was 12 MiB.
- Without a mode, the tmpfs takes the mode of the mountpoint the engine
  left in the volume. Under Docker that was root's 755, and every run after
  the first was refused its clone (docs/records.md).

**Do not:**

- Move the clone back into the volume to save memory. A killed run would
  leave the token on the disk again.
- Drop the mode. The second run would fail, and every one after it.
- Put the whole of `/tmp/renovate` in memory. Each week's lookups would
  lose their cache.

### Pasta, and HTTPS alone (2026-11-27)

Each connection Renovate's or Trivy's container makes is a socket of the
account `renovate`. The output chain holds that account to `DNS_SERVERS`'
53, then refuses everything at home, then allows TCP 443 on the internet,
then refuses the rest.

**Why.** Everything Renovate asks, it asks over HTTPS: GitHub's API and git,
the registries, the package indexes, PyPI and Go's proxy. Trivy reads the
images' registries, and those that hold its databases, over HTTPS too.
Nothing at home is
any business of a run's. Home is refused before the web is accepted. A
release of Renovate that turned on the house, or a script it runs after a
move, reaches none of it. Rootless, the output chain sees the account by its
UID, whatever address the container holds in its namespace.

**Do not** put the container on the host's network, which gives it this
VM's SSH and every port at home. Nor exempt the account from the output
chain, which hands a run the house.

### No capability, port, socket or host file (2026-11-19)

Renovate's container has `cap_drop: ALL`, `no-new-privileges`, an init, a
PID limit, a volume of its own for its cache, and its clone on a tmpfs.

**Why.** Renovate runs as its image's own account and needs none of them. A
container API socket would hand the engine to whatever a run executes. A
host directory would be somewhere a run could leave files for root to read.

**Do not** mount a socket "to let Renovate pull". Every package script a run
executes would get the engine.

## Its checks and its status

### Daily, `make smoke` asks GitHub about the token (2026-11-19)

It asks whether the token is accepted, whether it may push and how long it
has left.

**Why.** An expired token is the likeliest reason a Monday run fails.
GitHub gives a fine-grained token's expiry in a header of each answer, so
the smoke test notes the token a month before it lapses and fails it a
week before.

**Do not** leave the token to the run. It would fail on a Monday, and the
week's moves would wait for someone to notice.

### The token's Workflows permission is learnt from the first move that needs it (2026-11-30)

**Why.** GitHub's answer for a repository says whether a token may push,
not whether it may change a workflow, and the only test is a push that
changes one. A token without it fails that move alone, named in the run's
log, and every other move proceeds. docs/02-install.md names the permission
when the token is made.

**Do not** check it by a push. That writes to the repository to learn a
permission.

### No `check-tags.sh` (2026-11-19)

**Why.** The pins here are Renovate's own image and Trivy's, which
Renovate proposes as it does every other. The Pi's dashboard reads the
gateway's and the other VMs' reports, and none for the standby either,
whose pins are the gateway's.

**Do not** add one. It would report, a week late, the pins Renovate
proposes itself.

### The gateway's dashboard reads this VM over SSH (2026-11-20)

The account `renovate-status` has one key, `GATEWAY_STATUS_KEY`, written
with `restrict` and the command `scripts/status.sh`. It is in `ssh-users`,
the group the estate's SSH policy admits beside `sudo`.

**Why.**

- The dashboard shows this VM's runs and, from GitHub, the open pull
  requests and the approvals waiting. Only `RENOVATE_TOKEN` can read those,
  so the token stays here.
- `status.sh --refresh`, as root, every six hours and after each run, keeps
  what it asked in a file that holds no secret. `status.sh` prints it for
  whoever logs in as `renovate-status`.
- sshd runs that and nothing else, whatever is asked, with no terminal,
  forwarding or agent (docs/records.md).
- sshd already listens, for the Pi and the admin range alone, so nothing new
  answers on the network.
- The account's password is `*`, which matches none. Unlike a locked
  account, it refuses no key whether or not sshd uses PAM.

**Do not:**

- Put a read-only token on the Pi. It is a second GitHub credential, on the
  host at the boundary, for what this VM can already read.
- Serve a status page over HTTP. That is a listening service on the VM that
  holds the token.
- Give the key a shell, or drop `restrict`. The Pi's key would log in here,
  beside the token.

## The image scan

### The estate's images are scanned here weekly (2026-12-07)

`renovate-scan.timer` starts `scripts/scan.sh` on Monday at 05:47 in
Sydney, an hour after Renovate's run. Trivy reads each image of
`estate-images.txt` on its host's platform, for vulnerabilities rated high
or critical that a newer package fixes. `ALERT_URL` is told of each one no
scan before it found, and `make findings` lists them all.

**Why.**

- Renovate proposes a newer release. It says nothing of a flaw in the
  release a host runs while no newer one exists, or while its move waits
  for review. Findings with no fix are left out, since nothing here can
  act on them.
- This VM already reaches the registries and alerts through `ALERT_URL`,
  and is idle but for a few minutes a week. A scheduled workflow on
  GitHub's runners was weighed. It would spend the Actions minutes the
  account counts, on 65 images every week.
- The list is read from GitHub's default branch, which every host
  deploys, so a pin merged there is scanned at the next scan, before this
  checkout is pulled. The checkout's copy stands in when GitHub does not
  answer. `tools/estate.py` makes the list with `docs/facts.md`, each of
  Renovate's moves carries it, and CI fails it stale.
- The first scan is silent. What it finds is taken as known, so an
  install does not open with an alert for each finding the estate already
  holds.
- A finding is known by its platform, image name, vulnerability and
  package, not by its tag, so a move that keeps a flaw does not report it
  again. Two tags of one image on one platform share their findings.
- A finding becomes known once its alert is delivered, so an alert that
  does not arrive is sent again by the next scan. An image Trivy could not
  read keeps what was known of it until it is read again.
- Trivy reads each image's layers from its registry itself
  (`--image-src remote`), so no image is kept here whole. Docker Hub
  answered with a limit of 100 anonymous pulls an hour, and the list holds
  32 images there, each read once, with one retry (docs/records.md).

**Do not:**

- Alert on every finding each week. The same alert every Monday would soon
  go unread.
- Include findings with no fix. They would alert with nothing to do.
- Read the list from this checkout first. A pin merged but not yet pulled
  here would wait a week to be scanned.

### Trivy's databases are fetched for each scan, and removed after (2026-12-07)

Each scan fetches Trivy's Java index, then its vulnerability database. The
scan's unit removes both when the scan ends, however it ended, then has
fstrim hand their blocks back to the thin pool.

**Why.**

- Together they hold 3.3 GiB, and a week later they are stale. Fetched
  from nothing, the Java index first, they peak at 3.5 GiB. The other
  order peaks at 5.2 GiB, and an update over last week's pair at about
  5.3 GiB (docs/records.md).
- Without the Java index, Trivy fails every image that holds jars. With
  it, Trivy reads what the jars hold.
- What Trivy found in each layer stays in its volume, a few MiB, so a
  week's scan reads only the layers a move brought.
- `scan.sh` starts only with 4.5 GiB free that would keep the disk under
  `HEALTH_DISK_PCT`, so a scan never trips the resources check.
  `make smoke` checks that room daily.

**Do not:**

- Keep the databases between scans. They would take 3.3 GiB all week, and
  5.3 GiB while they update.
- Drop the Java index to save room. Every image with jars would go
  unscanned.

### Trivy holds nothing it does not need, and keeps apart from Renovate's runs (2026-12-07)

Trivy's container has `cap_drop: ALL`, `no-new-privileges`, an init, a PID
limit, a volume of its own and no credential. It runs rootless as the
account `renovate`, through pasta, as Renovate does. Its timer fires an
hour after the run's, its unit waits for a run under way, and `make run`
refuses while a scan runs. A scan started by hand in the hour before
Monday's run could still meet it.

**Why.**

- Every image here is public. Run on the test host with that host's whole
  environment, Trivy was refused an image by ghcr.io that an empty
  environment let it pull, and which credential it had found there was not
  established (docs/records.md).
- Renovate's 732 MiB and Trivy's 511 MiB together, with Debian and Podman
  beside them, would pass the VM's memory.
- Trivy parses what it fetches as the account whose runs hold the token,
  so a flaw that let a layer break out of its container would reach that
  account. Every layer it reads is of an image the estate already runs,
  pinned by digest, and the token is outside `.env` only for a run's
  length. An account of its own for the scan was weighed: a second range
  of subordinate IDs, its own firewall rules and Podman settings, against
  a breakout from a container that already has no capability. It was not
  taken.

**Do not:**

- Give Trivy a token, or anything of Renovate's environment. It needs
  neither.
- Run a scan beside a run, by hand or by a timer of its own.

## Reinstalling

### `make purge` and `make reinstall`, as the gateway's (2026-12-01)

`../tools/reinstall.sh` removes what the install made and installs it
again.

**Why.** Everything the install made comes back from `.env` and the
checkout: the stack's units and environment, the schedule, its networks, its
volumes with Renovate's cache and Trivy's, which the next run and scan fill
again. So all of it goes. What the checkout cannot make again, or makes
again only at a cost, stays: `.env`, the keys beside the stack's
environment, the firewall (which keeps SSH reachable), the service account,
its images, the scan's record of what it has reported and the packages. A
run stopped part way is recorded, and the next goes on from there.

**Do not:**

- Remove the account, the images or the firewall. That is slow, and SSH
  could go with the firewall.
- Keep the stack's units or the schedule. A reinstall would then install
  onto what it meant to replace.
