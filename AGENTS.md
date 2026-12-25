# AGENTS.md

The briefing across the estate, for whoever changes it. Read it, then the
AGENTS.md of each directory a change touches. Each directory's briefing says
what its host runs and why. This page says how the six fit together and what
holds for all of them.

## 1. Layout

| Path | What | Briefing |
|---|---|---|
| `gateway/` | the Raspberry Pi 4: the boundary | gateway/AGENTS.md |
| `standby/` | the Pi Zero 2 W, optional: DNS when the Pi cannot answer | standby/AGENTS.md, and the gateway's |
| `media/`, `apps/`, `personal/` | the three service VMs | each one's AGENTS.md, and the gateway's §2 and invariant 16 |
| `renovate/` | Renovate's VM: the estate's pins, proposed weekly | renovate/AGENTS.md |
| `docs/` | the estate's own pages, listed in README.md | as needed |
| `tests/`, `tools/` | the test runners and the scripts every host shares, below | before changing one |
| `.github/workflows/` | CI and the image build on a release candidate (a pull request from `dev` into `main`), publishing on a push to `main` and Renovate by hand | when one fails |

**Tests.**

| Script | What it runs | When |
|---|---|---|
| `tests/validate.sh` | every directory's `validate.sh` against `tests/fixtures/`, on a scratch copy, then on the `.env` each host's install leaves it, which `tests/install-env.sh` makes. `--env` and `--patch` plant a fault in the copy, and `--since` runs only what a change reaches | before every push |
| `tests/faults.sh` | faults planted in a scratch copy, a row each, all of which a host's `validate.sh` must fail: about a minute and a half | when a `validate.sh`, `tools/nftwalk.py` or `tools/quadlet.py` changes. A new check brings its row |
| `tests/quadlet.sh` | what `tools/quadlet.py` renders of a small stack, and each key, flag and value it refuses rather than drops | when it changes |
| `tests/sandbox.sh` | each host as a box of Debian 13 under systemd, with Podman inside ([docs/sandbox.md](docs/sandbox.md)) | to run a change on a host's stacks before a host does |
| `tests/sandbox.sh check` | `tests/validate.sh --strict` in a box | where this machine's Podman is older than the hosts' |
| `tests/sandbox.sh fresh` | each host's install from nothing in a new box, a line for each step | when a setup step, a purge or the baseline changes |
| `tests/rehearse.sh` | the apps or personal VM's whole install as the Pi drives it, in a box with the VM's memory, a blank data disk and a stand-in for the Pi: setup twice, a cold start, the restore drill, sign-ins and the optional apps. It pulls and builds every image, so 20 to 45 minutes and 12 GB of disk | when a VM's setup, a stack of the apps or personal VM or `tools/stack.sh` changes |
| `tests/stack.sh` | `tools/stack.sh up` over services planted to fail, as root and rootless, in a box of the sandbox's image: one whose command exits at once, one crun refuses, one that dies between two looks, two that never turn healthy, one of them found through the service that waits for it, one whose server never answers its health check, a one-shot that fails when it runs again and one that logs its own secret, each named with the lines that say why, one up at its third start, one that dies after a long first start, and two changed while they were still starting or waited to stop, restarted. Services whose image is not here, or that it is told to leave out, left out or as they were with those that need them, two told to keep the image they have, and all else up beside one that never starts, with what `check` then says is behind. First, what `tools/stack-why.py` hides and what it leaves, and `tools/images.sh` past a download that fails once, one that fails each time and a registry that says nothing. Last, two `up`s at once, one cut short, one of a single service beside another's change, and a registry that refuses for its limit or never answers. The files of a rootless service's image, copied once for the user it runs as, for its unit or for a one-off. A `down`, which returns once every container has stopped and passes where none is installed | when `up`, `down` or `check` in `tools/stack.sh`, the units' install or the wait in `tools/podman.sh`, `health_cmd` in `tools/quadlet.py`, `tools/stack-why.py` or `tools/images.sh` changes |
| `tests/sudo-rs.sh` | `tools/sudo-rs.sh` through its checks, then the baseline's su, in a Debian 13 container | when either, or sudo-rs's floor, changes |
| `tests/pi.sh` | the gateway's and the standby's firewall steps, each host a box of the sandbox's image on a stand-in LAN: applied with an operator's answers, taken again with nothing to ask, then `--check` over an accept put ahead of the rules, a rule gone, a value changed in `.env` and `nftables.service` left to Debian's stop, each named. The standby's keepalived is asked after the same way, a reload it refuses must fail the step and the watch, and it must start again once an interface that was missing is there. What would stop its AdGuard must refuse while it holds `DNS_VIP`, its host step must ask for a reboot until one has come, a blocklist nobody can fetch must stop no later step, and AdGuard's certificate must outlive a purge | when a script of either Pi's that it runs, `tools/in-force.sh` or `tools/keepalived-log.sh` changes |
| `tests/host-health.sh` | the health check's weekly read of every package's files under `/usr`, and its check of the filesystems `/etc/fstab` mounts at boot, in a Debian 13 container | when either changes |
| `tests/kernel.sh` | the media VM's host step and two of its units under Debian's own kernel, the sandbox's box image booted in QEMU, for what a box cannot show ([docs/sandbox.md](docs/sandbox.md)): each container under Podman's AppArmor profile alone and its processes' signals, Postgres started from an empty folder and stopped, a container left under two profiles made again, a `containers.conf` that keeps the profile off named, the kernel's settings and the journal on the disk beside the files Raspberry Pi OS ships, PID and memory limits, and all of it again once Debian's apparmor is reinstalled and after a reboot. Then a file that would undo a kernel setting at the next boot, named before it does. `--shell` leaves the guest up with a shell in it | when `stack_host_prepare`, `stack_stale`, `tools/kernel-hardening.conf`, how the baseline applies or reads it or keeps the journal, or the health check's read of AppArmor labels changes, or the floor of podman, crun or golang-github-containers-common moves |
| `tests/wg-record.sh` | `gateway/scripts/wg-record.py` against a stand-in for Cloudflare's API on a loopback port: a proxied `WG_HOST` record and its duplicate set DNS-only in the zone nearest the name and nothing else touched, a second run that writes nothing, records read across pages, no record yet, a CNAME holding the name, no token and each refusal, with the token never printed | when the script or the API it speaks changes |
| `tests/adguard-filters.sh` | `gateway/scripts/adguard-filters.sh` against a stand-in for AdGuard Home on a loopback port, which ranks rules and loads them in the background as AdGuard does: each block, list, service and client written once and in one session, a second run that writes nothing, a change AdGuard is slow to load, `.env` naming less than it holds, a second copy of a list, each refusal and the vacuum's report, with the operator's own rules left in place | when the script, `gateway/scripts/adguard.py` or AdGuard's pin changes |
| `tests/standby-sync.sh` | `gateway/scripts/standby-sync.sh` in a Debian 13 container, over stand-ins for this Pi's AdGuard, for the standby's behind its certificate and for adguardhome-sync: a push after a change on either side, a push that failed, a day, a new `.env` or `FORCE=1`, and none while nothing has changed, an edit on the standby refused, a wrong password, another certificate and a standby that stops answering each named, and each side read in one session that is closed after | when the script, `gateway/scripts/adguard.py` or the pin of AdGuard or of the sync changes |
| `tests/wg-easy.sh` | `gateway/scripts/wg-easy-config.sh --first-start` over wg-easy itself, on the image the stacks pin: on a new volume the image alone exits at each start, and the flag has it make its database, empties the hooks it seeded and leaves it up. A second run stops nothing, one after a run stopped in the middle waits for what wg-easy had begun, hooks somebody set are kept, those left by an install cut short or an older release are emptied, and where wg-easy makes no database it says why and the stack step goes on | when the script, wg-easy's pin or its service changes |
| `tests/weekly-reboot.sh` | `gateway/scripts/weekly-reboot.sh` in a Debian 13 container, with stand-ins for systemd, the logins, SSH, the package managers, the internet and the handover: each hold named once, the wait to its deadline, the handover before the reboot and a refused reboot taken back | when the script changes |
| `tests/authentik.sh` | `gateway/scripts/authentik-blueprints.sh --check` in a Debian 13 container, against a stand-in for Authentik's worker: Authentik as the blueprints declare it, then one thing changed at a time, each named with the exit status `make smoke` reads, from one read of the worker and nothing asked of it after | when the script's comparison or a blueprint it reads changes |
| `tests/ssh.sh` | the baseline's SSH part, past another apt at work, with logins tried against the policy | when that part, `tools/apt-lock.sh` or openssh-server's floor changes |
| `tests/proxmox-host.sh` | `gateway/scripts/proxmox-host.sh` in a container dressed as a Proxmox VE 9 host, `--gpu`, the quiet hours and the radios against a sysfs of stand-in devices, with `--hdd`'s thin pool against stand-in disks and LVM and the kernel's settings against a stand-in for systemd-sysctl. Then `make proxmox-host` and the gateway setup's `env` and `proxmox` steps as an account of the Pi's, held to the host's post-quantum key, the host's CA kept for Traefik, with the restart a run needs and each way ssh fails | when the script, `gateway/scripts/proxmox-ssh.sh`, `gateway/scripts/ssh-hold.sh`, those steps, `tools/kernel-hardening.conf` or openssh-server's floor changes |
| `tests/proxmox-vm.sh` | `gateway/scripts/proxmox-vm.sh` against a stand-in for Proxmox, booting the pinned cloud image under QEMU and logging in over SSH, the apps VM with a data disk from storage `hdd` and the media VM with a library disk, each with its `storage` step and then booted with the disk gone. The apps VM is then made again around the data disk it left. `--quick` checks its refusals and cloud-init's files alone | when the script, its image, openssh-server's floor or a `storage` step changes |
| `tests/vm-install.sh` | `make proxmox-vm` and the gateway setup's `vms` and `monitors` steps as an account of the Pi's, in a Debian 13 container with a stand-in Proxmox host and four stand-in VMs, each an sshd in a mount namespace of its own. The questions, what the backups are encrypted to first among them and the personal VM left out without it, the card's handover, a media VM without one and so without `ollama`, each build, the post-quantum holds, the Pi's `.env` and reload, then each VM's checkout, `.env` and `make setup` answered through `gateway/scripts/vm-drive.py`, under sudo and sudo-rs, and what the terminal shows in place of sudo's prompt. The firewall rendered on the Pi, kept or put back by a fresh login, a VM's printer altered to widen it, and a second run over VMs made before, one that is off started first, or left out where it does not start. A setup that went on past a step, `make transcode` and a smoke test failing, with **Start at boot** and the run's status after each. What each run says is next for each VM, and what is left for one that is installed, which the next run offers again. Ctrl-C at each stage and a session that drops, with nothing left half done, and a second run beside one under way | when `gateway/scripts/vm-install.sh`, `gateway/scripts/vm-drive.py`, the survey in `gateway/scripts/proxmox-vm.sh`, the `monitors` or `vms` step or a VM's questions change |
| `tests/backup.sh` | The archive `tools/archive-vm.sh` and `tools/sqlite-archive.py` make, on a tree of its own with a stand-in for Podman: a whole night and its drill, a SQLite database or a Postgres dump that fails and the incomplete archive that holds the rest, and which archives are pruned | when either tool changes |
| `tests/data-disk.sh` | `tools/data-disk.sh`, the apps and personal VMs' `storage` step, in a privileged Debian 13 container on loop disks: a blank disk partitioned and mounted with the account's home moved onto it whole, a kept disk taken as it is, a disk grown on the host taken up by `podman` and its refusals | when the step changes |
| `tests/media-vm.sh` | the media VM's `storage` and `gpu` steps in a privileged Debian 13 container, on loop disks and a stand-in PCI bus, with Debian's NVIDIA driver built by DKMS and the toolkit installed at its pin, past another apt at work, a package apt cannot install and a build that fails. Then a container on the root of each unit given the card, made from the toolkit's own spec with its hooks run for real. `--ca FILE` trusts a proxy's certificate authority | when either step, `media/compose.gpu-nvidia.yaml`, the toolkit's pin or the driver's packages change |
| `tests/setup-vm.sh` | the four VMs' `scripts/setup.sh`, which `tools/setup-vm.sh` drives, in a Debian 13 container, with a stand-in for each script their steps run. On the media VM's: the order, a step that stops the run, and each late step failing, alone and all at once, with the timers and the first archive made all the same. Then a stop after one failed, Ctrl-C, a reload, one step alone and what a run from the Pi leaves it to read, each with its exit status and last lines. On each: a stack step that does not get all up, on the media VM's an app whose first account cannot be made, alone left out, and on the personal VM's an image that moves only behind an archive. Then `make reinstall` over a setup that went on without a step, its restore made all the same, again after its own restore stopped, and from an archive that the backup at setup's end would delete, refused. Last, the end of the gateway's and of each VM's `scripts/restore.sh`, whole though a service does not come up | when a VM's steps or its setup's end, a `restore.sh`'s end, `tools/setup-vm.sh`, `tools/reinstall.sh` or `tools/progress.sh`, change |
| `tests/media-firstrun.sh` | `media/scripts/firstrun.sh` against stand-ins for Seerr's setup, Jellyfin, a stranger's server that answers as one and Bazarr on a loopback address: the setup done, a stranger there first in each way, so that the administrator's password reaches this VM's Jellyfin or none, a setup begun by hand finished, an app that is not running holding up no other, and what the smoke test says of each Seerr | when `media/scripts/firstrun.sh`, the smoke test's part on each setup or Seerr's pin changes |
| `tests/media-downloads.sh` | `media/scripts/downloads.sh` against a stand-in for each app it speaks to on a loopback address: a first converge with nothing outside the VM answering, then with all of it, then one that changes nothing. Indexers whose sites fail, an \*arr's copy lost or mixed up, an account refused and an app that does not answer follow, each with its exit status, what is named last and what `--check` says | when the script, `downloads.yaml` or the pin of an app it speaks to changes |
| `tests/media-ollama.sh` | the pull of `media/scripts/ollama.sh` against a stand-in for Ollama's server on a loopback address: one that ends, one that stalls or fails after some came and goes on from there, a disk that fills and is left with no part of the model, nothing coming, a refusal, the limit on the whole and a server that dies, each with its reason, a part file cut short cleared, and Ctrl-C, a stop and a lost session with what came kept | when `media/config/static/ollama/pull.sh`, the script's pull or Ollama's pin changes |
| `tests/lan-smoke.sh` | the Pi's smoke checks of the LAN itself, in a privileged Debian 13 container, with network namespaces for the Pi, the LAN's switch, two servers, each dnsmasq or an IPv6 router, two VMs and a device, the Pi's input chain dropping each offer: `tools/dhcp-offers.py` and `tools/router-adverts.py` alone, then the smoke's checks of what the LAN's DHCP hands out, a second resolver and a second server among it, of a router that offers IPv6, and of who holds each VM's address | when either tool, `tools/lanask.py` or one of those checks in `gateway/scripts/smoke.sh` changes |
| `tests/gateway-web.sh` | the gateway's web front in the images its stacks pin, in throwaway containers on no network: which request already in its file holds back the page that wakes the Proxmox host | when that page or busybox's pin changes |
| `tests/vm-env.sh` | `tools/vm-env.py` from the gateway's fixture to each VM: what each is sent, the media VM's links among them, a second run that changes nothing, `COMPOSE_PROFILES` kept once the VM has its own, and input refused whole when it is another VM's, cut short or carries a key the VM does not take | when the tool, a `vm-env` or `env-import` target or a VM's `.env.example` changes |
| `tests/age.sh` | age and age-keygen built at their pin by `tools/go/Containerfile`, a post-quantum key and an archive to it, `tools/age_recipient.py`'s refusals, `tools/host-packages.sh --check` on the build and the script past a build a registry refuses, then `tests/age-key.sh` with the two commands built. `--ca FILE` trusts a proxy's certificate authority | when age's pin, the Containerfile, how `tools/host-packages.sh` builds or the recipient check changes |
| `tests/age-key.sh` | `gateway/scripts/age-key.sh` and the gateway setup's `agekey` step on tmux's terminal in a Debian 13 container, with the age and age-keygen in the directory given: a recipient given or refused and a key pair made. The pair's private half opens what age encrypts to the recipient, and is left in no file, process, screen or scrollback. A run stopped at any point leaves `.env` as it was | when the script or the step changes |
| `tests/notices.sh` | `personal/scripts/notices.py`, which sends rent's and the bills' notices, against a stand-in for ntfy on a loopback port: each notice's headers, each sent once, its bodies with and without amounts, and its refusals | when the sender, `tools/nofollow.py` or a notice the household job writes changes |
| `tests/inbox-sso.sh` | `personal/tools/inbox-zero/sso.mjs`, which writes Inbox Zero's Authentik client and each account's subject into its database, on the tables its pinned release makes in the Postgres its stack pins | when it, Inbox Zero's release or its Postgres changes |
| `tests/postgres.sh` | `config/static/postgres/start.sh`, every Postgres's entrypoint, on the pinned images, PostGIS's among them, with each stack's own settings: a first start killed at six moments and the next one whole, the image's temporary server passing no stack's health check, a cluster without its database set aside and made again, a finished one kept with its rows and the refusal of another major's, a damaged and an unreadable one, each left as it is | when the script, a stack's Postgres or either image's pin changes |
| `tests/email-aliases.sh` | `tools/email-aliases.py` against a stand-in for Cloudflare's API on a loopback port: routing started, the mailbox's link awaited, the catch-all and the gateway's own addresses kept, aliases made, burnt, put back and moved, rules read across pages and its refusals, with the token in a header alone. With `EMAIL_SEND_FROM` set, Email Sending started and kept without copies under a token of its own, and the members' addresses made destinations and counted, never printed | when the tool, or the part of Cloudflare's API it speaks, changes |

**Shared tools.**

| Script | What it does | Run by |
|---|---|---|
| `tools/estate.py` | `check`: the checks across directories, listed below. `floors`: Debian's archive against the hosts' floors, `--write` to raise them. `vm-image`: the VMs' cloud image against Debian's sums, `--write` to set them | `check` before every push. `floors` when the dashboard's Host packages tile names a package. Renovate runs `vm-image --write` when it moves the image |
| `tools/quadlet.py` | renders a directory's `compose.yaml` and `.env` as one Quadlet unit per service. `config` prints the model | `tools/stack.sh` and every `validate.sh` |
| `tools/podman.sh`, `tools/stack.sh` | run a host's stacks under Podman, as root or as its service account ([docs/podman.md](docs/podman.md)) | every Makefile and `setup.sh`, and every script through its `lib.sh` |
| `tools/stack-why.py` | says why a unit is not up: the last lines of its container's log and of its unit's journal, its last failed health check and what AppArmor refused it, the secrets in them hidden | `tools/podman.sh`, for each unit a wait names |
| `tools/images.sh` | pulls the images made here where CI built them from the same files, and builds them otherwise, each tried three times and one that fails named past the rest | when an image is made |
| `tools/host-lib.sh` | what every host's scripts need: `.env` read and written, a profile asked after, the backups' lock, names and unfinished restore, and an alert sent | each `scripts/lib.sh` |
| `tools/render-pi.sh`, `tools/render-vm.sh` | render `config/templates`, the two Pis' and the VMs' | each `scripts/render.sh` is a link to one of them |
| `tools/postgres-start.sh` | starts a Postgres sized to its host, and refuses an empty cluster beside a full one | each `config/static/postgres/start.sh` is a link to it |
| `tools/host-prep-lib.sh`, `tools/secretfile.py` | a rootless VM's account, the declared networks, and a secret written out as a file only when it changed | each `scripts/host-prep.sh` but the standby's, which reads neither, and the gateway's `scripts/secret-files.sh` |
| `tools/vmfirewall.py`, `tools/vm-firewall.sh` | the values and rules every VM's two firewalls share, and a VM's own ruleset applied with a way back | each VM's `scripts/lib.sh` and `scripts/firewall.sh` |
| `tools/schedule-vm.sh`, `tools/alert-vm.sh` | write a VM's timers and services, and report one that failed to `ALERT_URL` | each VM's `scripts/schedule.sh` and `scripts/alert.sh` |
| `tools/archive-vm.sh`, `tools/sqlite-archive.py` | make, prove and unpack a VM's backup | the media, apps and personal VMs' `scripts/backup.sh` and `scripts/restore.sh` |
| `tools/offbox-push.sh` | encrypts each new backup, copies it off the host and fails if the key could delete it | each `scripts/backup-push.sh` |
| `tools/tagcheck.py` | asks each registry which pinned images have moved on | each `scripts/check-tags.sh` |
| `tools/smoke-lib.sh` | how a smoke check reports, and the checks of a VM itself | each `scripts/smoke.sh` |
| `tools/validate-lib.sh`, `tools/envcheck.py`, `tools/pvewalk.py` | how a VM's checks report, and those every VM's `.env`, templates, Proxmox firewall, stacks and scripts must pass | each VM's `scripts/validate.sh`, and the standby's for the lines of its `.env` |
| `tests/lib.sh` | how a test counts and shows its cases, its Debian container and its loop disks | `tests/validate.sh`, `tests/sandbox.sh` and each test that starts a container |
| `tools/host-packages.sh` | installs the host's packages at the versions `tools/host-packages.txt` gives, with Debian's backports as a source pinned to what the list takes from it, and builds its Go commands, age and on the Pi age-keygen, at their pins with `tools/go/Containerfile`. `--check` reports them, `--sources` writes the sources alone | each `setup.sh`'s first step and every `make reload`. Each `smoke.sh` reads it. `tests/ssh.sh` and the sandbox's image run `--sources` |
| `tools/age_recipient.py` | holds `BACKUP_AGE_RECIPIENT`, read on its standard input, to age's post-quantum recipient, checked to its checksum, and says why another is refused | each `validate.sh` that backs up, and the gateway's `agekey` step |
| `tools/apt-lock.sh` | waits while another apt holds its locks, as Debian's daily update does just after a boot, naming the process once, and refuses one that has held them for an hour or more | sourced by `tools/host-packages.sh`, `tools/host-baseline.sh` and `media/scripts/gpu.sh` before each call of apt's |
| `tools/host-baseline.sh` | sets the system under each stack: unattended-upgrades, sudo-rs, su for the group `sudo`, the kernel's settings in `tools/kernel-hardening.conf`, the journal kept on the disk and SSH. `--check` reports it, `--keys` prints the host keys | each `host-prep.sh`. Each `smoke.sh` reads it |
| `tools/sudo-rs.sh` | puts sudo-rs in sudo's place, and the original back at any failure | `tools/host-baseline.sh` |
| `tools/host-health.sh` | checks a host's disks, memory, PID limits and a Pi's temperature against `.env`, holds each container of root's Podman to Podman's AppArmor profile alone, and reads every package's files under `/usr` against dpkg's checksums each week | each `<host>-health.timer`, every five minutes |
| `tools/in-force.sh` | holds what a Pi runs to what its checkout and `.env` give: its firewall rule by rule as loaded, `nftables.service` and each file installed | the two Pis' firewall scripts and their `failover-setup.sh`, for their `--check`, and `tools/stack.sh`'s `check`, which `setup.sh` and `smoke.sh` ask |
| `tools/keepalived-log.sh` | what keepalived's log says of the configuration it runs: a script it dropped, a reload it refused | each Pi's `failover-setup.sh` and `smoke.sh`, and the standby's `standby-watch.sh` |
| `tools/unit-sandbox.conf` | the systemd sandbox of each scheduled unit that runs no container: no device, no kernel setting, no new privilege and five capabilities ([docs/decisions.md](docs/decisions.md)) | each `schedule.sh`, for the alert handlers, the Pi's log prune, wake on request and weekly reboot, the standby's heartbeat and the VMs' off-box push and read-back |
| `tools/offbox-verify.sh` | reads the newest off-box copy back against what its push recorded | each `<host>-offbox-verify.timer`, twice a month |
| `tools/setup-vm.sh` | drives a VM's `scripts/setup.sh`: its options, what several steps do alike, the run of its steps and what the run goes on without | the media, apps, personal and Renovate VMs' `setup.sh` |
| `tools/progress.sh` | draws each `setup.sh`'s progress bar, and keeps the account's sudo fresh through a long run | the gateway's and the standby's `setup.sh`, `tools/setup-vm.sh` for the VMs', and `gateway/scripts/vm-install.sh` for the sudo alone |
| `tools/sso-secret.py` | derives each OpenID client's secret from its VM's seed, so the gateway and the VM compute the same value. `gateway` makes the seeds, `vm` fills a VM's secrets | the gateway's `sso` step, and the media and personal VMs' env step |
| `tools/vm-env.py` | carries the values a VM's `.env` shares with the gateway's, the seed and its secrets among them, through a pipe: `export` prints them on the Pi, refusing a terminal, and `import` writes them into the VM's `.env`, made from `.env.example` where there is none | the gateway's `make vm-env`, piped from the admin machine into a VM's `make env-import` |
| `tools/dhcp-offers.py` | sends one DHCP DISCOVER on an interface, which takes no lease, and prints each server's offer: its address, MAC and the DNS servers it hands out | the gateway's `smoke.sh` |
| `tools/router-adverts.py` | sends one IPv6 router solicitation on an interface, which no router keeps, and prints what each router advertises: its address, MAC, lifetime, prefixes and DNS servers | the gateway's `smoke.sh` |
| `tools/lanask.py` | sends one frame through a packet socket and reads the answers, which it sees before the firewall does | `tools/dhcp-offers.py` and `tools/router-adverts.py` |
| `tools/healthchecks.py` | makes a host's heartbeat check on healthchecks.io from `HEALTHCHECKS_API_KEY`, or finds it by its name, then stores its ping URL as `HEARTBEAT_URL` and empties the key | the gateway's and the standby's `heartbeat` step |
| `tools/email-aliases.py` | keeps Cloudflare Email Routing for `EMAIL_ALIAS_DOMAIN` to `.env`, and makes, burns and lists the household's email aliases. While `EMAIL_SEND_FROM` is set, it keeps the domain's Email Sending for Authentik's password recovery, and makes each address `--members` reads a destination. `check` reports it to `make smoke`, naming no alias, no mailbox and no member | the gateway's `email` step, `make email`, `make alias`, `make alias-burn`, `make aliases` and `make smoke` |
| `tools/envfile.py` | reads a host's `.env` and writes it back in one step, its owner and mode kept | `tools/host-lib.sh`, `tools/sso-secret.py`, `tools/healthchecks.py`, `tools/email-aliases.py`, `tools/vm-env.py`, the media VM's `scripts/gpu.sh` and the gateway's `scripts/wg-record.py` |
| `tools/nofollow.py` | opens, as root, a file in a folder a container writes, through no link: a regular file read whole up to 64 MiB, a SQLite connection kept only to the file it checked, or a socket reached by its descriptor | the gateway's `heartbeat.sh`, `backup.sh`, `wg-easy-config.sh`, `wg-easy-totp.sh` and `smoke.sh`, the media VM's `setup.sh` and `firstrun.sh`, the apps VM's `setup.sh`, the personal VM's `smoke.sh` and `notices.py` and `tools/reinstall.sh` |
| `tools/reinstall.sh` | removes a host's install (`purge`) and makes it again (`reinstall`) | `make purge` and `make reinstall` on the standby and the VMs |

`tools/estate.py check` holds:

- `docs/facts.md` and the image scan's list, `renovate/estate-images.txt`,
  current, and every image reference on a page of current state at its pin
- every pulled image pinned by digest, the helper images that scripts, tests
  and workflows run among them, and the tags of images built here at their
  upstream release
- every relative link, and the typography of pages, comments and messages
- no page, comment or message that has sudo run `setup.sh`, or a make target
  that does, as `.env` must stay the operator's
- the copies kept in several directories, the links to a script in `tools/`,
  how each host's input chain ends, and the diagrams
- a line in a directory's `.env.example` for each variable its stacks name and
  each OpenID client's ID and secret
- the host packages' list and keys, every timer's zone, and no unit with
  `tools/unit-sandbox.conf` running Podman
- each Postgres's start and its health asked over TCP, and every health check's
  startup check, two-minute pace and end
- the workflows' grants, pins, triggers, scripts and checkouts

**Each directory stands alone on its host.** Its scripts find their tree from
their own path. Its project, named in its `compose.yaml`, names its units, its
environment directory and its target. Its `.env` is its own, mode 600, and
never committed. No directory's scripts reach into another's, except the
gateway's checks, which read their siblings by path.

**Each directory's pages.**

| Page | Holds | Read |
|---|---|---|
| `README.md` | what the host runs, and how to install and run it | first |
| `AGENTS.md` | the goal, the architecture, the invariants, the conventions and the deployment | in full, before any change |
| `docs/0N-*.md` | the guides, one task or area each | for the task at hand |
| `docs/decisions.md` | each decision in force: what, why and what not to do | the sections a change touches |
| `docs/gaps.md` | the open gaps, numbered | the ones a change touches |
| `docs/records.md` | the latest verification of each area that no check repeats | where a page cites it |

The gateway and the standby add `docs/failure-modes.md`: a symptom, its likely
cause and the fix. Section numbers stay the briefing's, so "§5" or "section 7,
item 17" leads to the page through the briefing's stub.

## 2. What crosses directories

- **The gateway holds each VM's side of the boundary**: its routes file
  (`config/templates/traefik/dynamic/<vm>.yaml.tmpl`), its forward-auth
  providers and OpenID clients
  (`config/static/authentik/blueprints/access.yaml`), its monitors, its
  dashboard tiles, the firewall rules that name its address and the Dozzle
  agent there. The VM holds the services. The gateway's `validate.sh` holds the
  two equal (its invariant 16) by reading `../media`, `../apps` and
  `../personal`, or `MEDIA_REPO`, `APPS_REPO` and `PERSONAL_REPO`.
- **The standby runs the gateway's DNS pins**, AdGuard Home and Unbound, with
  copies of `gateway.conf`, `dns-health.sh` and `lib.sh` and keepalived's
  shared parameters. The gateway's `validate.sh` compares them with
  `../standby` (`STANDBY_REPO`) while failover is on, and CI always does.
  A pin moves on the standby first, then on the Pi
  (gateway/docs/07-standby.md).
- **The standby is optional.** With the gateway's `DNS_VIP` and
  `STANDBY_LAN_IP` empty, nothing on the Pi reads, runs, monitors or waits for
  it. `tests/validate.sh` runs the gateway that way without `standby/` beside
  it, so a change that makes the Pi need the Zero fails.
- **So is the Proxmox host, and each of its guests.** With the gateway's
  `PROXMOX_HOST`, a VM's `VM_*_HOST` or a DMZ host's address empty, nothing on
  the Pi routes to, watches, tiles or compares that guest. Setting the
  address, then `make reload`, brings it in (gateway/docs/08-proxmox.md §13).
  `tests/validate.sh gateway-pi` runs the gateway with every one empty.
- **Shared values are spelled alike in both `.env` files**: `DOMAIN`,
  `PI_LAN_IP`, each VM's address and `ADMIN_SUBNET`. Each VM's
  `COMPOSE_PROFILES` is copied into the gateway's `.env` as `MEDIA_PROFILES`,
  `APPS_PROFILES` or `PERSONAL_PROFILES`. On the Pi, a VM directory's `.env`
  holds only the lines the comparison reads (gateway/docs/04-services.md).
- **The dashboard's Updates group** runs each directory's
  `check-tags.sh --json --min-age 3` from the Pi's full clone, for each VM whose
  address is set. With the Renovate VM's set, it reads that VM's
  `scripts/status.sh` over SSH as `renovate-status`, whose one key runs that
  script alone (gateway/docs/04-services.md, "Renovate on the dashboard").
- **Renovate's VM runs `renovate/compose.yaml`**, as does the workflow when
  started by hand. Each run reads the root's `renovate.json5` from GitHub and
  runs `tools/estate.py` after a move. `renovate/`'s `validate.sh` holds the
  run's time to `renovate.json5`'s schedule, and the workflow to runs by hand.
  The VM's weekly scan reads every directory's pins from
  `renovate/estate-images.txt`, which `tools/estate.py facts --write` makes.

A change to any of these is one commit that touches both sides.

## 3. Names that stay

Host state keeps the names it had before the five repositories became one, and
no change of layout renames it:

- the project names, and with them every container, unit, volume and network
  (`gw-*` and `gw_*`, `sb-*` and `sb_*`, and each VM's)
- the systemd units
- the paths `/etc/selfhost-<host>/`, `/var/lib/…` and `/srv/backup/<host>`
- the `# BEGIN selfhost-gateway` markers that installed hosts carry

A unit names the path of the checkout it runs from, so a host that moves its
checkout reinstalls its units from the new one.

## 4. Workflow

1. Branch from `dev`. Make one pull request into `dev` per change, however
   many directories it touches. `dev` reaches `main` by a release candidate, a
   pull request from `dev` into `main`, opened when `dev` is to be released.
2. Read the briefing of each directory touched, and the gateway's when a VM's
   routes, sign-in, monitors or profiles change. Search each one's
   `docs/decisions.md` for what the change touches, and read each section
   whose title names it or its route. A change to behaviour a section describes updates that
   section in the same commit.
3. Run `tests/validate.sh --strict` and `python3 tools/estate.py check` before
   pushing. CI runs them on a release candidate alone, `validate.sh` for each
   run its changes reach (`.github/workflows/ci.yml`), so for a pull request
   into `dev` they are the proof. `--since origin/dev` chooses the runs the
   same way here. The first runs each directory's `validate.sh` against
   `tests/fixtures/`, never a real `.env`. It runs the gateway three times: with
   failover off and no `standby/` beside it, with failover on, and with no
   Proxmox host. It then runs each host's as its install does, on the `.env`
   that install leaves, where a value nobody has set is empty
   (docs/decisions.md, Testing). A fixture gains a variable when
   `.env.example` gains one.
   Where this machine's Podman is older than the hosts',
   `sudo tests/sandbox.sh check` runs the same on theirs. On a host,
   `make validate` checks the host's own `.env`.
4. Move a pin only once its release notes and source are read, its citations
   moved and the image run.
5. Record a verification that no automated check repeats in the directory's
   `docs/records.md`, in place of that area's entry. The guides and decisions
   say what is true now, and cite the record where it matters.

## 5. Conventions

- **Commits** follow Conventional Commits, `type(scope): summary`
  ([the specification](https://www.conventionalcommits.org/en/v1.0.0/)).
  - The type is `feat`, `fix`, `perf`, `refactor`, `docs`, `test`, `build`,
    `ci`, `chore` or `revert`.
  - The scope is what the change is about: a directory (`gateway`, `standby`,
    `media`, `apps`, `personal`, `renovate`), `tools`, `tests`, `docs` or
    `estate` for one across several. A pin's move is `build(deps)` and an
    Action's `ci(deps)`, as Renovate writes them.
  - The summary is imperative and lower case with no full stop, and the
    subject line is at most 72 characters. The body says why.
  - A change a host cannot take by `make reload` alone, such as a new `.env`
    value, a router setting or a step by hand, adds `!` before the colon and
    a `BREAKING CHANGE:` footer that says what to do.
  - Commits before 2026-11-19 keep their own form. History is never rewritten
    for it.
- **Typography.** No em dash and no semicolon in any sentence a person reads:
  pages, comments, the messages a script prints, commit messages and pull
  requests. A spaced hyphen or en dash standing for a dash counts as one. Use a
  full stop, a comma, a colon, brackets or a new sentence instead, in plain and
  grammatical Australian English, with no Oxford comma. `tools/estate.py check`
  fails a page whose prose or diagram labels break the rule and an em dash in
  any other file. It also fails a semicolon or a spaced dash in a comment, a
  docstring or a message a script prints. In `gateway/`, `standby/`, this page
  and `docs/`, `§` is allowed and lines wrap at 80. In `media/`, `apps/`,
  `personal/` and `renovate/`, write "section N" for `§` and wrap lines at about
  76 to 78.
- **Writing.** Pages are for reading, so keep each one short and plain.
  - One idea per sentence. Break a chain of commas into a list or more
    sentences.
  - A guide leads with the task. Steps are numbered and imperative, the main
    path first and the edge cases after.
  - A table cell holds a phrase or a sentence or two. Anything longer is text.
  - Each fact lives in one place. Elsewhere, link to it.
  - A page of current state says what is true now. How it came about is in
    git history, and the evidence in `docs/records.md`.
  - Exact names: every `make` target, script, path and variable a page names
    exists.
- **Nobody is named as asking for a change or making it**, in a page, a comment,
  a commit or a pull request. A page says what was decided, when and why. It
  calls whoever runs the estate the operator. A commit carries no co-author
  trailer, and nothing links to a chat session. Names that are facts about a
  product, such as a test account's, a model's or an upstream file's, stay.
- **The pages that keep history are kept current.**
  - `docs/decisions.md`: one section per decision in force, headed with its
    title and date, then what, why and what not to do. A decision reversed is
    replaced, with the reason.
  - `docs/gaps.md`: open gaps alone. Each keeps its number, which code and
    pages cite. A gap that closes is removed, and the change that closed it
    says so in its commit.
  - `docs/records.md`: the latest verification of each area, with its date,
    what ran, the result and what did not run. A new run replaces its area's
    entry. Earlier runs are in git history.
- **History reads through the move.** Every file carries its repository's
  whole history, rewritten under its directory on 2026-11-06, so
  `git log --follow <dir>/<file>` and `git blame` reach its first commit.
- **A briefing stays short.** It says what is true now and what must hold. The
  argument for a choice goes in `docs/decisions.md`, the evidence in
  `docs/records.md`, each cited from where it matters.
- **A version on a page of current state is its pin.** An image's reference, a
  version beside its name, or a tag named alone in a shape only that image's
  pins have, fails `tools/estate.py check` unless it is the pin. So a pull
  request that moves a pin fails until the prose naming the old one moves too.
  A version kept on purpose, such as the one a test ran against, carries
  `<!-- not a pin -->` on its line. Decisions, gaps, records and failure modes
  may quote old versions. Better still, name no version in prose:
  `docs/facts.md` has them.
- **A workflow reads, and pins what it runs** (2026-12-03). Its top grants
  `contents: read`, and a job that needs more grants it alone. Each action is
  pinned by a commit's full SHA and each image by digest. No trigger a fork can
  start runs it with this repository's secrets, `pull_request_target` and
  `workflow_run` among them. A value from `${{ }}` reaches a script through
  `env:`, never inside it. Every checkout sets `persist-credentials: false`,
  so no later step finds the job's token on the disk. `tools/estate.py check`
  fails a workflow that breaks any of these.

## 6. Decided for the estate

[docs/decisions.md](docs/decisions.md) holds the decisions in force for every
host, one section each: the layout, the images, the hosts' system and
packages, Podman, the optional hosts, Renovate, CI and the sandbox. Read the
sections a change touches.
