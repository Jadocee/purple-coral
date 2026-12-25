# 8. What was run, and what it showed

The latest run of each part of this VM that no automated check repeats:
when it ran, what ran, what it showed and what it did not run. A new run
replaces its part's entry. Earlier runs are in this page's history, up to
commit 6e0eafe. `make validate` and `../tests/validate.sh` repeat the rest
on every change.

### The install, in Debian 13 under systemd (2026-11-19)

`setup.sh`'s steps, one at a time, in a Debian 13 test container under
systemd, on a network of its own with stand-ins for the Pi, the resolvers,
the internet, GitHub's API and the alert receiver. The stack ran under
Docker then, before the estate moved to Podman.

- **Steps.** packages, preflight and validate passed. The host step set up
  the baseline and left SSH on passwords, since no account that can sudo
  held a key, as designed. The firewall was applied, kept and persisted, and
  a second run changed nothing. The schedule's next run was Monday
  2026-11-23 at 04:47 AEDT.
- **Smoke.** The container resolved through `DNS_SERVERS` and reached HTTPS
  on the stand-in internet, the control. It was refused that address's 53,
  the Pi's 443 and a resolver's 443. GitHub's stand-in accepted the token,
  push allowed, with 40 days left. It failed where the test is not a VM: with
  no Proxmox firewall, the Pi's 80 opened.
- **`make run`**, with the fixture's token: Renovate exited 1,
  "Authentication failure", so the token had reached it. No command line
  held the token, sampled each second through the run. The unit failed,
  and `alert.sh` posted the failure with no line of the log in it.

Not run: on Proxmox, with its firewall. Against GitHub with a real token
(section 7, item 1). The whole install since the move to Podman, rootless
as the account `renovate`, is the clean install's below.

### Renovate's clone in memory (2026-11-19)

The service as `compose.yaml` defined it, under Docker on a test host, with
a shell in place of Renovate.

- Renovate's account cloned this tree into the tmpfs, 13 MiB, and set a
  stand-in token in the remote. The container was killed partway and
  removed. The volume held the cache and an empty `repos/`, and no file in
  it named the token.
- Without a mode, the tmpfs took 1777 on a new volume and root's 755 on
  every run after, so every run after the first would have failed. With
  `mode: 0o1777`, three runs in a row on one volume each cloned.
- A blobless clone of `dev` from GitHub, as Renovate makes one: 12 MiB.

Not run: under Podman. Renovate cloning from GitHub (section 7, item 1).

### The dashboard's status account (2026-11-20)

The host, firewall and schedule steps in Debian 13 under systemd, beside a
stand-in for the Pi, its resolvers and GitHub's API.

- The host step made `renovate-status`: password `*`, its home, `.ssh` and
  its one key root's, the key with `restrict` and the command
  `scripts/status.sh`.
- `status.sh --refresh`, as root, kept the two pull requests of four on
  `renovate/` branches into `dev`, one marked `read-the-notes`, and the two
  approvals waiting. Refused by GitHub with a 401, it kept the error and
  exited 0. Run as another account, it refused.
- Over SSH from the Pi's address, with the gateway's key: the document,
  whatever command was asked. A terminal and a forward were refused, and so
  was the key on another account. A host key that differed was refused by
  the client.

On 2026-12-02, under the estate's SSH policy, a key with `restrict,command=`
as this account holds it ran its command alone (`../tests/ssh.sh` repeats
it).

Not run: on Proxmox. Against GitHub with a real token.

### Renovate at its pin, 45.51.0 (2026-12-24)

Its 22 commits since 45.49.6, read at its tag, commit a879c72c, and taken
before the three days the estate waits, move its base image to 14.20.0, share
how platforms match a pull request's state and list, and keep every hyphen
part of a Composer constraint. They change no manager, datasource or option
the estate uses, and the one change to `lib/config/options/index.ts` is the
base image's default. `lib/util/git/url.ts`, the Debian datasource's
`packages.ts` and `generate.ts` are unchanged. Under Podman 4.9.3 with no
network it gave its version, and `renovate-config-validator --strict` accepted
`renovate.json5` as a repository configuration and as a global one. An option
planted in a copy, `notAnOption`, was refused, exit 1.

On 2026-12-23, 45.49.6. Its 30 commits since 45.47.3, read at its tag and
taken before the three days the estate waits, move its base image to 14.18.8,
rework how a commit is prepared and pushed and add a workaround preset for Zig
on Codeberg. They change no manager, datasource or option the estate uses, and
the one change to `lib/config/options/index.ts` is the base image's default.
`lib/util/git/url.ts`, the Debian datasource's `packages.ts` and `generate.ts`
are unchanged. Under Podman 4.9.3 with no network it gave its version, and
`renovate-config-validator --strict` accepted `renovate.json5` as a repository
configuration and as a global one. An option planted in a copy, `notAnOption`,
was refused, exit 1.

On 2026-12-22, 45.47.3. Its 39 commits since 45.43.4, read at its tag,
commit ed01bb28, move its base image to 14.17.1, rename a replacement
preset's target, add a workaround preset for Mend's self-hosted images and
six tools to mise's static data. They change no manager, datasource or
option the estate uses, and the one change to `lib/config/options/index.ts`
is the base image's default. The files cited here, `lib/util/git/url.ts`,
the Debian datasource's `packages.ts` and `generate.ts`, are unchanged.
Under Podman 4.9.3 with no network it gave its version, and
`renovate-config-validator --strict` accepted `renovate.json5` as a
repository configuration and as a global one. An option planted in a copy,
`notAnOption`, was refused, exit 1.

On 2026-12-19, 45.43.4 moved its base image to 14.16.5, dropped a
replacement preset, added one for Biome and added a global `urlReplacements`
that reaches Maven alone and does nothing unset.

Not run: the lookup of this tree, on this VM or against GitHub.

### The post-upgrade tasks' Python (2026-12-09)

Renovate's image at 45.24.5, read with no network:

- **No Python.** Neither `python3` nor `python` is on its path, and
  containerbase's `python` directory is empty. The image installs a tool
  on demand (`binarySource` defaults to `install`).
- **A task names its tools.** `execute-post-upgrade-commands.js` hands a
  task's `installTools` to the command as tool constraints, and nothing
  else installs a tool for a task. Before this change neither task in
  `renovate.json5` named Python, so each `python3 tools/estate.py` would
  have failed as a move's artifact error.
- **Validated.** `renovate-config-validator --strict` accepted
  `installTools: { python: {} }` on both tasks, as a repository
  configuration and as a global one. It refused a planted `pythonx` as
  "not a valid tool name". `validate.sh` failed a planted task without it.

Not run: Python's install in the container, which fetches containerbase's
build from GitHub, and a move's tasks end to end (section 7, item 1).

### The firewall, walked (2026-11-30)

`validate.sh` walks `table inet renovate` with `../tools/nftwalk.py` over
29804 flows, as on the apps and personal VMs. Seven copies of the template,
each broken once, each failed and named what it broke: SSH from anywhere,
HTTPS accepted before home is refused, port 80 for the account, a second
port in, the forward chain's policy `accept`, the account's IPv6 drop
removed and fail2ban's table made and deleted.

Not run: on this VM.

### What `validate.sh` holds Renovate's settings to (2026-12-03)

On a copy of the tree, through `../tests/validate.sh renovate`, nine copies,
each broken once, each failed and named what it broke: the wait taken from
the top, a wait of a day, a wait of 71 hours, a rule's wait of `null`,
`docker:pinDigests` dropped, `helpers:pinGitHubActionDigests` dropped,
`automerge: true` in a rule, the preset `:automergeDigest` and
`RENOVATE_EXPOSE_ALL_ENV` in `compose.yaml`. A wait of a week passed.

Not run: on this VM.

### The image scan (2026-12-07)

Trivy 0.77.0, the pin, and 0.76.2 under Podman 4.9.3 on a test host, then
`scan.sh`, `findings.py` and the units in a Debian 13 box under systemd
257.

- **The databases.** The vulnerability database took 1.93 GB on disk,
  fetched as 144 MiB in 11 to 16 seconds, and the Java index 1.6 GB,
  fetched as 965 MiB in about 55 seconds: 3373 MiB together. Fetched from
  nothing, the disk peaked at 3611 MiB with the Java index first and at
  5277 MiB with it second. Fetched over last week's pair, it peaked at
  about 5.3 GiB.
- **The images.** Tdarr's, the largest, took 509 to 511 MiB of memory and
  57 to 83 seconds. FlareSolverr's took about 250 MiB and 12 seconds,
  Renovate's 218 to 246 MiB and 16 seconds, Janitorr's about 275 MiB and
  6 seconds. Temporary files reached 242 MiB. What Trivy kept of four large
  images' layers came to 7 MiB.
- **The Java index.** Without it, every image holding jars failed. With
  it, Janitorr's showed 16 findings in its system's packages and 35 in its
  jars. The two releases gave the same findings for four images.
- **The registries.** Docker Hub answered an anonymous pull with
  `ratelimit-limit: 100;w=3600`. Run with the test host's whole
  environment, Trivy was refused an image by ghcr.io with `DENIED`, and
  pulled it with an empty one. Which of that environment's credentials it
  sent was not established.
- **The disk.** Debian 13's cloud image, as `gateway/scripts/proxmox-vm.sh`
  pins it, read from its partition table: BIOS boot from 1 MiB, the EFI
  partition of 124 MiB from 4 MiB, then root from 128 MiB, last, which
  cloud-init's growpart and fstab's `x-systemd.growfs` grow to the disk's
  end at the first boot. Its fstab names no swap. A 16 GiB disk gives root
  about 15.9 GiB and a 12 GiB disk about 11.9 GiB. Each root's room under
  85% is reckoned for ext4 with 5% reserved.
- **`scan.sh` and `findings.py`**, against stand-ins for GitHub's contents
  API, for Trivy (reports it had written of the 65 images) and for the
  alert service:
  - The first scan read 65 of 65 and took 6814 findings as known, with no
    alert. A second found none new.
  - A critical finding with a fix, planted in linkding's report, made one
    alert, "Renovate VM: 1 new fixable vulnerability in 1 image". Its
    siblings with no fix or a medium rating were left out. An image that
    failed twice was named and the scan exited 1. One that failed once was
    read on its retry.
  - A move of linkding's tag and digest reported nothing new.
  - An alert answered with 500 was not taken as known, and the next scan
    sent it again.
  - With GitHub answering 404, the checkout's list was read. Its unpinned
    line and its line naming `--output=/etc/passwd` were refused and named.
  - Databases refused, a disk past `HEALTH_DISK_PCT` and a corrupt record
    of known findings each stopped the scan, named.
- **In the box.** `systemd-analyze verify` passed the scan's service and
  timer, and systemd read `JobTimeoutSec=4h 15min`, both `ExecStopPost=`
  lines and the order after the run. The timer's next run was Monday
  2026-12-14 at 05:47 AEDT, an hour after the run's. With no registry
  reachable, the scan failed. The cleanup then found no image of Trivy's
  and claimed nothing, and `alert.sh` posted "The image scan last ran to
  the end: never on this VM." `smoke.sh` failed the scan and refused the
  room the box's disk lacked.
- **The pull step's removal** of images no pin names, against a stand-in
  for Podman, removed the one image no pin named, left the one in use and
  removed nothing when `compose.yaml` named no image.

Not run: a scan on this VM, rootless as `renovate` through its firewall,
or one of Trivy's own pulls under the account. fstrim handing blocks back
to Proxmox's pool. The removal on a real Podman. Debian's installer on a
16 GiB disk (section 7, item 3).

### A clean install (2026-12-24)

On 2026-12-24, `fresh` ran preflight, validate, host and firewall again,
each step as `estate` under the `PATH` OpenSSH's server gives an account
but root on Debian, without `/usr/sbin`. Each passed, as did the login, the
baseline's check, the purge and the host step and its check again.
`host-packages.sh --check` failed one line: the image's sudo, built before
sudo's floor last moved, which the packages step, not taken, upgrades. The
runs of 2026-12-14 follow.

In sandbox boxes made fresh (`../docs/sandbox.md`), Debian 13 with OpenSSH
10.6p2 from the backports and Podman 5.4.2, rootless.

- In a box on the sandbox's LAN, with no gateway, `setup.sh` ran every
  step. packages, preflight, validate, host and firewall passed, the
  firewall applied and kept. The machine reaches the internet only through
  a proxy on its own loopback, so the box's Podman went through a relay to
  it, trusting its certificate. pull stopped at Trivy's image, since the
  firewall step's table refuses the account that relay, as it should. With
  a rule inserted for the test, pull took 21 seconds, and schedule passed.
- `make smoke` passed 22 checks. Each FAIL left came of the test's own
  rule, the missing gateway and resolvers, the fixture's token, which
  GitHub refused, no refresh yet run or the SSH policy, with no key in that
  box.
- In a second box, made by `tests/sandbox.sh fresh` with the fixture's
  `.env` and the run's own Ed25519 key set over it as `ADMIN_SSH_KEYS`,
  `make purge YES=1` before any install found nothing and exited 0.
  Preflight found `ens18`, the fixture's `LAN_IF`, holding the VM's address.
  The host step made the account, put sudo-rs in place and applied the SSH
  policy. The firewall step applied its table and kept it. `estate` then
  logged in over SSH by the key from the admin's address on the box's
  stand-in LAN, through that table, and `host-baseline.sh --check` and
  `host-packages.sh --check` passed with no FAIL line. A purge, the host
  step again and the baseline's check again passed the same way.
- Not run: Renovate against GitHub with a real token, or the VM.

### A renamed repository (2026-12-19)

Against a stand-in for GitHub's API on this machine's loopback, which
answered the old name `Jadocee/Estate` with 301 to `/repositories/42`, as
GitHub answers a renamed repository, and that with `Jadocee/purple-coral`.

- `follow_rename`, under `set -euo pipefail`, took the new name and said so.
  The token reached the redirect's target. The same name in other letter
  case, a repository the stand-in did not know, an answer that was not
  JSON, a name that was not owner/name, a null name and no answer at all
  each left the name as it was, and returned 0.
- `status.sh --refresh`, as root in a container of the sandbox's image with
  `.env` naming the old one, asked for the pull requests and issues under
  the new name and kept them, exiting 0. Before, it kept the error "GitHub
  answered 301 for the open pull requests".
- `smoke.sh` failed the token's check, naming the rename and the line for
  `.env`.
- The scan's download before the change, by its own `curl -f`, exited 0
  with GitHub's answer `{"message": "Moved Permanently"}` as the list, which
  `findings.py plan` read as no image to scan.
- Not run: `run.sh` or `scan.sh` whole, since each runs its image. Against
  GitHub, or on the VM.
