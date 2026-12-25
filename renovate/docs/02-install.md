# Installing the Renovate VM

## Before you start

- The VM, created as docs/01-proxmox.md, section 1, says, with Debian 13 on
  it and its fixed address.
- An account on it that can sudo, with your SSH key, which runs every step
  below. Renovate itself runs rootless, as the account `renovate` the host
  step makes, so no group of Podman's is needed.
- The repository's owner's GitHub account, to make the token (section 2).

## 1. The checkout

As the other VMs do: a sparse clone of this directory and `tools/`, the
scripts the hosts share, with the root's files, `renovate.json5` among
them.

```bash
sudo mkdir -p /opt/selfhost && sudo chown "$USER": /opt/selfhost
git clone --filter=blob:none --sparse https://github.com/Jadocee/purple-coral.git /opt/selfhost
git -C /opt/selfhost sparse-checkout set renovate tools
cd /opt/selfhost/renovate
```

## 2. The token

Renovate's one secret is a GitHub token that pushes branches and opens pull
requests to `dev`, workflows among them. Make a fine-grained personal access
token, in GitHub's **Settings > Developer settings > Personal access tokens
> Fine-grained tokens > Generate new token**:

- **Resource owner**: the account that owns the repository.
- **Expiration**: a date you will be reminded of. `make smoke` notes the
  token from a month before and fails it from a week before.
- **Repository access**: *Only select repositories*, this one alone.
- **Repository permissions**, as Renovate's own documentation lists them
  at its pin (`lib/modules/platform/github/readme.md`):

  | Permission | Access |
  |---|---|
  | Commit statuses | Read and write |
  | Contents | Read and write |
  | Dependabot alerts | Read-only |
  | Issues | Read and write |
  | Pull requests | Read and write |
  | Workflows | Read and write |

  Metadata, read-only, comes with any of them. Workflows is what lets
  Renovate move the Actions' pins in `.github/workflows/`. Without it the
  run fails on that move alone (docs/decisions.md). Issues holds the
  Dependency Dashboard, `renovate.json5`'s issue of what waits.

Copy it once, into `.env` below. GitHub shows it no more. For the
workflow's fallback (`../.github/workflows/renovate.yml`), put the same
token, or a second one made the same way, in the repository's **Settings >
Secrets and variables > Actions** as `RENOVATE_TOKEN`.

## 3. Configure and install

From the admin machine, which reaches both over SSH, bring the Pi's values
into this VM's `.env`: the addresses, `ALERT_URL`, `ADMIN_SSH_KEYS` and, once
the Pi's `make renovate-key` has made its key, `GATEWAY_STATUS_KEY`:

```bash
ssh <you>@<the Pi> 'cd /opt/selfhost/gateway && make vm-env VM=renovate' |
  ssh <you>@<this VM> 'cd /opt/selfhost/renovate && make env-import'
```

`make env-import` makes `.env` from `.env.example` at mode 600 and names each
key it set, never a value (`../tools/vm-env.py`). Before the Pi is installed,
`cp .env.example .env && chmod 600 .env` stands in for it. Then, on the VM:

```bash
nano .env          # RENOVATE_TOKEN, and what the Pi left as the example has it
make setup
```

`setup.sh --list` gives the steps. One that fails stops the run and names
the command that resumes from it, but for `pull`: each timer's run pulls its
image again, so the setup goes on to the timers, exits 3 and says that `make
pull` tries it again. The firewall step applies `table inet renovate` and
asks you to type `keep` within 120 seconds, from the SSH session it did not
cut off. Anything else, or nothing, puts the old table back. Then write
Proxmox's file around the VM (docs/01-proxmox.md, section 5) and run `sudo
make smoke`. It fails until that file is in force.

## 4. The first run and the first scan

The timer's first run is the coming Monday at 04:47 in Sydney. To see one
now:

```bash
make run        # the same unit the timer starts, then its log
make status     # the next run, and how the last one ended
```

The first run with a new token is worth reading whole, `make logs`: it
opens, or finds, the Dependency Dashboard issue, then proposes each pin
with a release at least three days old, each as a pull request into `dev`.
GHCR gives no date, so a move from there is proposed at once and says to look
its release up.
Nothing merges by itself.

The first scan of the estate's images is the coming Monday at 05:47 in
Sydney, an hour after Renovate's run. What it finds is taken as known, and
nothing is alerted. To take that baseline now, and read it:

```bash
make scan                  # reads every layer of every image: an hour or more
make findings              # each image, by its worst findings
make findings IMAGE=tdarr  # each finding of the images the word names
```

From the next scan on, a finding no scan before it had goes to `ALERT_URL`.
Ctrl-C leaves a scan running. `make status` shows when it ends.

## 5. On the gateway's dashboard

The gateway's admin dashboard shows this VM's runs and what Renovate
proposes, read over SSH every six hours (the gateway's docs/04-services.md,
"Renovate on the dashboard"). Optional, and in three halves:

1. On the Pi, `make renovate-key`.
2. From the admin machine, the Pi's `make vm-env VM=renovate` piped into
   `make env-import` here, as in section 3, which carries the key's public
   half as `GATEWAY_STATUS_KEY`. Then `make reload` here: the host step
   gives it to the account `renovate-status`, bound to `scripts/status.sh`
   and nothing else.
3. On the Pi, set `VM_RENOVATE_HOST` to this VM's address and
   `RENOVATE_HOST_KEY` to the first two words of this VM's
   `/etc/ssh/ssh_host_mldsa44_ed25519_key.pub`, its post-quantum host key,
   then run `make reload` there.

`sudo make smoke` here proves the account and the document it prints, and
the gateway's `make smoke` that the Pi reads it. A VM rebuilt has a new host
key, which the Pi then refuses until `RENOVATE_HOST_KEY` is the new one.

## 6. Changing things later

- **A new checkout**, after `git pull`: `make reload`. A merged move of
  Renovate's own pin reaches the VM this way.
- **A new token**, before the old one expires: make it as section 2 says,
  put it in `.env` and run `make smoke`, which asks GitHub whether it is
  accepted. Then revoke the old one in GitHub. Nothing needs a restart: the
  next run reads `.env` afresh.
- **The run's time**: `RENOVATE_RUN_AT` in `scripts/lib.sh`, which
  `validate.sh` holds inside Monday's first six hours in Sydney, the hours
  `renovate.json5` gives the week's digest refresh. Move both together, or
  neither.
- **The scan's time**: `RENOVATE_SCAN_AT` in `scripts/lib.sh`, which
  `validate.sh` holds an hour or more after the run, in the same zone.
- **Stopping either**, for a week: `sudo systemctl stop renovate-run.timer`,
  or `renovate-scan.timer`. `make smoke` fails until it runs again, and
  `make reload` restarts it.

## 7. Reinstalling from nothing

`make reinstall` removes what this VM's install made and installs it again,
as the gateway's own does for the Pi (`../tools/reinstall.sh`).

1. It validates `.env`. This VM keeps no backup, so none is taken: the next
   run fills the cache again.
2. It asks you to type `reinstall`, then stops the timers and the stack. It
   removes every `renovate-` container and `renovate_` volume and network,
   the stack's units, environment files and target, the schedule's units,
   the failure counters, and Renovate's cache and Trivy's.
3. It runs `setup.sh` from the start, so everything is as on a first install.

It keeps `.env`, the keys in `/etc/selfhost-renovate` beside the stack's
environment, the firewall, the service account with its images, the scan's
record of what it has reported and the packages. A run that stops part way
is recorded, and the next goes on from
where it stopped. `make purge` stops and removes alone. `YES=1` asks
nothing, for either. It has not run on this VM's own stack. The personal
VM's ran it, by the same code and rootless as this one is (the personal VM's
docs/records.md).
