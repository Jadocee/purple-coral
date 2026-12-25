# Installing

From the Pi, `make proxmox-vm VM=apps` does sections 1 to 3 and Proxmox's
firewall, and runs again from wherever it stopped. Then take section 4. By
hand, take them in turn.

## Before you start

These are yours to decide or supply. Nothing here chooses them for you. The
rest of `.env` has working defaults, or is generated.

| Decide or supply | Why | Where it goes |
|---|---|---|
| Which optional services run: `paste`, `convert`, `watch`, `omada`, any or none | the core (SearXNG, BentoPDF, IT-Tools and CyberChef) always runs. Each profile adds a service and its state, and `watch` a second one that fetches from the web | `COMPOSE_PROFILES`, and the same list in the gateway's `APPS_PROFILES` (section 2) |
| With `convert`, 3 GiB of memory for the VM rather than 2, and a ballooning minimum of 2 GiB rather than 1 | ConvertX's converters, and its 512 MiB `/tmp` held in memory, which the balloon cannot take back | the VM's **Hardware > Memory**, before `convert` is added (docs/01-proxmox.md, section 2) |
| With `omada`, 2 GiB more memory and a 2 GiB higher minimum | the controller's Java and MongoDB | `--omada` at the VM's creation (docs/01-proxmox.md, section 2) |
| With `omada`, the access points' and switches' addresses, reserved in the router | the firewall admits those alone to the controller's ports | `OMADA_DEVICES` |
| The backups' age key pair, which the gateway's setup makes or takes from you, its private half in your password manager and on no host, or the decision to go without | with it, `.env` goes into each archive encrypted. Without it, only its variable names go in, and nothing is copied off the VM | `BACKUP_AGE_RECIPIENT`, the Pi's own, brought by `make env-import` (section 3, and docs/01-proxmox.md, section 4) |
| An rclone remote whose key can write and list but not delete, or the decision to keep every archive on the host | the off-box copy is the only one that outlives the host. `make validate` notes while there is none | `BACKUP_OFFBOX_REMOTE`, named in root's `rclone.conf` (docs/01-proxmox.md, section 4) |
| An ntfy topic, or another alert URL, that someone is subscribed to | a failed backup, off-box push, drill or smoke test is reported there. While it is empty, only the VM's journal records one | `ALERT_URL` |
| A way Wikimedia can reach whoever runs this SearXNG: an email address (as `mailto:`) or a web address | SearXNG loads its Wikipedia, Wikidata and map engines only with one, which goes to Wikipedia and Wikidata alone in their User-Agent (docs/decisions.md). `make validate` fails while it is empty | `SEARXNG_CONTACT_URL` |
| The VM's address, `192.168.0.21` in the examples, outside the router's DHCP pool and reserved there to the VM's MAC | the gateway forwards to it. Proxmox's firewall passes no DHCP, so the address is set in the VM itself, and `make smoke` fails a lease | `VM_APPS_HOST`, the router (the gateway's docs/05-router.md, section 1) and the VM's `/etc/network/interfaces` (docs/01-proxmox.md, section 1) |

## 1. The VM

A Debian 13 VM built as docs/01-proxmox.md describes, holding `VM_APPS_HOST`
on `LAN_IF`, its kernel with IPv6.

Nothing more is installed by hand. `setup.sh`'s first step, `packages`,
installs every package the VM runs outside its containers, as
`../tools/host-packages.txt` lists them and the estate's
[docs/facts.md](../../docs/facts.md) shows them: Podman with netavark,
aardvark-dns, crun, conmon and catatonit, then pasta, uidmap and
dbus-user-session for a rootless account, then nftables, Python with PyYAML,
curl, sudo, iproute2, kmod, procps, the guest agent, age, rclone and the
rest. All but age are Debian's own, each at least the release the list names
and newer as unattended-upgrades brings it, and age is built from its source
at the list's pin. `make reload` runs the step again, so a floor raised in
the repository reaches the VM at its next reload, and `make smoke` fails a
package below its floor. A VM with Docker's engine is refused.

Each has its use. `nft` loads the firewall. `python3-yaml` lets
`make validate` refuse a key given twice in SearXNG's settings, which SearXNG
would read as the last, and without it or `yq` those settings go unchecked,
which `make validate` notes. `ip`, `modprobe` and `sysctl` are what `setup.sh`
and `host-prep.sh` check the address and bridge filtering with. `ping` is the
smoke test's IPv6 check. `age` encrypts `.env` into each archive once
`BACKUP_AGE_RECIPIENT` is set, and `rclone` copies the archives off the VM
once `BACKUP_OFFBOX_REMOTE` is (docs/01-proxmox.md, section 4).

The operator, the account that runs `setup.sh` and owns `.env`, needs sudo.
The stacks are the account `apps`'s, at `PUID`, rootless under its own Podman
in a session of its own, and nothing of theirs is root's. The steps that make
the account, or work as it, ask for root themselves.

## 2. The gateway side

Install the gateway first: this VM is reached through it alone, and its
routes, Authentik and DNS are in place before anything here answers. On the
Pi, set the gateway's `VM_APPS_HOST` to this VM's address and its
`APPS_PROFILES` to a copy of `COMPOSE_PROFILES` here, then `make reload`
there: the gateway ships its VMs' addresses empty, and while this one is, it
routes nothing here and watches none of it (the gateway's
docs/08-proxmox.md, section 13). With the address set, the apps VM's side is
there:

- **Eight routes**, one per service, in its
  `config/templates/traefik/dynamic/apps.yaml.tmpl`: `search`, `pdf`,
  `tools`, `chef`, `paste`, `convert` and `watch` under `${DOMAIN}`, each on
  `chain-household`, and `omada`'s. A route whose service is not running answers 502 or 503.
- **Eight forward-auth applications**, one per route, in its
  `config/static/authentik/blueprints/access.yaml`, Omada's for
  `gateway-admins` alone and the rest bound to no group: anyone who can sign
  in passes, with a second factor. Nothing is created in
  Authentik by hand.
- **Uptime Kuma's monitors**, one per service, and a SearXNG tile on its
  Homepage. The optional services' monitors wait for their profiles in the
  gateway's `APPS_PROFILES`.
- AdGuard's `*.${DOMAIN}` rewrite already sends every name to the Pi.
  `DOMAIN` is the gateway's private zone: none of these names resolve off
  the LAN or the tunnel, and none is published. From outside the house,
  connect WireGuard first.

Check that the shared values agree: `VM_APPS_HOST`, `PI_LAN_IP`,
`ADMIN_SUBNET` and `DOMAIN` are spelled the same in both directories' `.env`
and must hold the same values there. `COMPOSE_PROFILES` here must equal
`APPS_PROFILES` there. With this directory beside the gateway's in the same
repository, its `make validate` also compares the ports, health paths,
monitors and profiles.

## 3. Configure and install

```bash
sudo mkdir -p /opt/selfhost && sudo chown "$USER": /opt/selfhost
git clone --filter=blob:none --sparse https://github.com/Jadocee/purple-coral.git /opt/selfhost
git -C /opt/selfhost sparse-checkout set apps tools   # this VM's directory, and the scripts hosts share
```

Then, from the admin machine, which reaches both over SSH, bring the Pi's
values into this VM's `.env`:

```bash
ssh <you>@<the Pi> 'cd /opt/selfhost/gateway && make vm-env VM=apps' |
  ssh <you>@<this VM> 'cd /opt/selfhost/apps && make env-import'
```

`make env-import` makes `.env` from `.env.example` at mode 600, fills each
value this VM shares with the Pi and names each key it set, never a value
(`../tools/vm-env.py`). Run it again whenever one changes on the Pi, then
`make reload` here. A value empty on the Pi, such as `VM_APPS_HOST`
until it is set there, stays as `.env.example` gives it. Before the Pi is
installed, `cp .env.example .env && chmod 600 .env` stands in for it, and
those values are filled by hand.

```bash
cd /opt/selfhost/apps
$EDITOR .env
```

Fill in `SEARXNG_CONTACT_URL`, the paths, anything the Pi left as the example
gives it and, if you want a copy off the VM, the backup section
(docs/01-proxmox.md, section 4). Where `ADMIN_SSH_KEYS` is still empty, put
your public key in it as your `.pub` file holds it, ML-DSA-44 with Ed25519,
Ed25519, ECDSA or RSA of 3072 bits or more: the `host` step adds it to your
`authorized_keys`, then holds SSH to the estate's policy, keys alone among
it (the gateway's docs/03-security.md, SSH on every host). Without a key
there, password logins stay on and `make smoke` fails. Leave the two secrets
empty: the `env` step generates each one.

```bash
make setup
```

| Step | Runs as | What it does |
|---|---|---|
| `packages` | root | Podman and its parts, those a rootless account needs among them, and Debian's other packages the VM needs, at or above their floors in `../tools/host-packages.txt`. It refuses a release other than Debian 13 (trixie), a package past its pin and a VM that still has Docker's engine. Again at each `make reload` |
| `preflight` | you | the tools, rootless Podman's `newuidmap` among them, and that `LAN_IF` really holds `VM_APPS_HOST`. It makes `.env` from the example if there is none, and stops |
| `env` | you | generates `SEARXNG_SECRET` and `CONVERTX_JWT_SECRET` while empty, never replacing one that is set. Where empty it also sets ConvertX's account, `CONVERTX_EMAIL` and `CONVERTX_PASSWORD`, and changedetection.io's password, `CHANGEDETECTION_PASSWORD`, keeping a password already set in changedetection.io's Settings as its hash alone. It makes `CHANGEDETECTION_SALTED_PASS`, the hash changedetection.io checks, from the password, afresh only when the password changes |
| `validate` | you | `scripts/validate.sh --install`, the same gate as `make validate`, printing only what fails |
| `storage` | root | `../tools/data-disk.sh`: gives a blank data disk from the host's HDD two ext4 partitions, `backup` and `podman`, or takes a disk already labelled so, and mounts them by label at `BACKUP_DEST`'s parent and the `apps` account's home, `/var/lib/selfhost-apps/podman`, moving what each held. It refuses a disk whose `backup` holds another VM's archives, and grows `podman`, the last partition, into a disk grown on the host, while mounted. The account's services then wait for the home's mount, so a disk missing at boot keeps the stack down rather than starting it afresh on the OS disk. A VM without the disk is told so and keeps both on its OS disk (docs/01-proxmox.md, section 1). Again at each `make reload` |
| `host` | root | refuses a kernel without IPv6, then makes the `apps` account at `PUID`, the trees in `CONFIG_ROOT`, bridge filtering, the account's subordinate IDs, lingering session and Podman settings and the two networks in its Podman. Then the OS baseline, `../tools/host-baseline.sh`: unattended-upgrades for Debian's security suite and point updates, rebooting at `HOST_REBOOT_TIME` when they need it, sudo-rs as sudo once it reads the policy cleanly (`../tools/sudo-rs.sh`), su for the group `sudo` alone, the kernel's settings in `../tools/kernel-hardening.conf`, the journal kept on the disk and SSH, installed if missing and held to the estate's keys-only policy once an account that can sudo holds a key, which it asks for on a terminal |
| `firewall` | root | applies `table inet apps`, then waits for you to type `keep` |
| `stack` | root | pulls the pinned images and pulls or builds those made here into the account's, renders its units and stops and removes those of a profile switched off, restarts any that changed or started before Podman's settings last did, and waits for every container to be healthy. A service that does not come up, or whose image cannot be had, is named, with the last lines it has logged, and costs itself alone. Then, with `convert` on, it makes ConvertX's account from `.env` (`scripts/convertx-account.sh`) |
| `schedule` | root | the backup, drill and smoke timers, the off-box push with both its variables set, and the failure alert with `ALERT_URL` |
| `backup` | root | the first archive, which `make smoke` and its daily timer look for. The timer's first is that night |

At the `firewall` step, open a second SSH session before typing `keep`: if the
new session cannot connect, let the 120 seconds run out and the previous table
comes back.

A step that fails stops the run, which exits 1 and names the command that
resumes from it, or the Pi's `make proxmox-vm` where that ran it. The `stack`
step does not where only some services are not up, nor does `backup`. The run
goes on to the timers, exits 3, and its last lines name each step it went on
without and what tries it again. `sudo make smoke` fails until that passes.

Setup does not run the smoke test. On a first install `sudo make smoke`
fails on what only you can settle, and says so: **Proxmox's firewall**, not
yet in force (docs/01-proxmox.md, section 6), and with `omada` on the
controller's wizard and its **Backup Schedule** (docs/03-services.md).

## 4. First run, app by app

Every URL is the gateway's route, from any LAN device or WireGuard peer:
Authentik asks for the password and the second factor first, and then, for
most of these, nothing more.

1. **SearXNG** at `https://search.${DOMAIN}`. Its settings are
   `config/static/searxng/settings.yml` and need nothing on a first run.
   Each browser keeps its own preferences in a cookie, and may change
   anything but the method and the image proxy, which are locked
   (docs/03-services.md). Add it as the browser's search engine **by hand**:
   its one-click OpenSearch add and the address bar's suggestions fail
   behind forward authentication, because the browser fetches both without
   the page's cookies. The address is
   `https://search.${DOMAIN}/search?q=%s`:
   - Firefox 140 or later: Settings, Search, Search Shortcuts, Add, with that
     address. Then choose it as the default above.
   - Chrome and Edge: `chrome://settings/searchEngines`, Site search, Add,
     with that address. Then Make default.
   - Firefox on Android: Settings, Search, Add search engine.
   - Safari on iOS cannot use a search engine of your own.

   A search typed in the address bar then goes to SearXNG, and survives a
   lapsed Authentik session: the browser is sent through the sign-in and
   back to the search.
2. **BentoPDF** at `https://pdf.${DOMAIN}`, **IT-Tools** at
   `https://tools.${DOMAIN}` and **CyberChef** at `https://chef.${DOMAIN}`.
   Nothing to set: each runs in the browser and keeps what it keeps there.
   BentoPDF's PDF engines, OCR and editor's fonts come from the image this VM
   builds for it (images/bentopdf), not from jsDelivr. docs/03-services.md
   lists what each browser still fetches from elsewhere.
3. **PrivateBin** (`paste`): add `paste` to `COMPOSE_PROFILES` and
   `make reload`. On the Pi, add it to `APPS_PROFILES` and `make reload`
   there, so Uptime Kuma watches it. Then `https://paste.${DOMAIN}`. A
   paste's link carries its key after `#`, so share the whole link. Its
   reader must be signed in to the gateway too.
4. **changedetection.io** (`watch`): add `watch` the same way, then
   `https://watch.${DOMAIN}`:
   - It starts with no watches: the image built here leaves out the two
     upstream adds to a fresh datastore (`images/changedetection`).
   - Its password is `CHANGEDETECTION_PASSWORD` in `.env`, which it asks
     for from its first start: keep it in the password manager. To change
     it, change it there, then `make reload`, which signs everyone out. Its
     **Settings > General** can neither change nor remove it. Leave "access
     token" ticked in **Settings > API**, as it is, or `make smoke` fails.
   - It fetches each page plainly, without a browser, and reaches only TCP
     80 and 443 and UDP 443 on public addresses: a page that needs
     JavaScript shows nothing, and a watch on another port or on an address
     at home fails (docs/03-services.md).
5. Before ConvertX, give the VM 3 GiB of memory and a minimum of 2 GiB
   (docs/01-proxmox.md, section 2).
6. **ConvertX** (`convert`): add `convert` the same way. Members open
   `https://convert.${DOMAIN}/` and convert, with no sign-in after the
   gateway's: each browser has files of its own for a day. ConvertX still
   gives its first account to whoever opens its setup first and refuses
   every account after it, so `make reload` makes that account the moment
   ConvertX serves, from `CONVERTX_EMAIL` and `CONVERTX_PASSWORD` in
   `.env`. Nobody needs to sign in with it, and `make smoke` does. An
   account made before keeps its own address and password, which then
   belong in `.env`. Uploads and results are deleted after a day.

Then `make smoke`, and from a LAN machine that is not the Pi, the one check
the VM cannot make of itself (docs/04-security.md):

```bash
nc -vz -w3 192.168.0.21 8080     # must time out: only the Pi reaches the stack
```

7. **The Omada controller** (`omada`): fill `OMADA_DEVICES`, add `omada` the
   same way, then docs/03-services.md for its wizard, its hostname and its
   backup schedule.

## 5. Changing things later

Edit `.env`, then `make reload`: it re-runs the install order without the
install-only steps, applies the firewall only when what it would load
differs from what is loaded or from what the next boot would load, and
restarts each unit the change touched. A change to the account's Podman
settings, which a new `DNS_SERVERS` makes, restarts every unit: a container
keeps the DNS servers it started with. A profile switched off has its units
stopped and removed by the stack step of `make reload` or `make setup`, and
by `make up`. Copy `COMPOSE_PROFILES` to the gateway's `APPS_PROFILES`
whenever it changes.

After a `git pull` that raises a floor in `../tools/host-packages.txt`,
`make reload` moves the package with it in its first step. Podman runs no
daemon, so a move of its packages leaves the containers running.

`config/static` is mounted file by file, so a container keeps the file it
started with when an edit or a `git pull` writes a new one in its place, and
SearXNG and PrivateBin read theirs at start alone. After an edit there,
`../tools/stack.sh . restart searxng`, `privatebin` or `convertx`, then
`make validate`, which holds each file to what the stack relies on.
