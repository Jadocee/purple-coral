SHELL := /bin/bash
# The stack's units under root's Podman, through the estate's one tool for
# them, which asks for sudo itself (../tools/stack.sh).
STACK := ../tools/stack.sh .

.PHONY: help setup env-import purge reinstall packages reload validate up down restart pull build update logs ps smoke heal \
        backup backup-push backup-verify drill restore firewall firewall-check proxmox-firewall check-tags downloads seeding aurral audiobooks jellyfin firstrun plugins sso dashboard transcode \
        ollama storage gpu \
        dispatcharr-db tunnel-key

help:
	@grep -E '^[a-z-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

setup: ## Install or resume everything (scripts/setup.sh --list for the steps)
	@./scripts/setup.sh

env-import: ## Read the Pi's make vm-env from a pipe into .env, made from .env.example where there is none
	@python3 -I ../tools/vm-env.py import

packages: ## Podman and Debian's other packages at their floors, and age built at its pin
	@./scripts/setup.sh --only packages

reload: ## Apply a changed .env: secrets, host, firewall, containers, timers
	@./scripts/setup.sh --reload

validate: ## Pre-flight checks: .env, rendering, firewall, the stacks, invariants
	@./scripts/validate.sh

up: validate tunnel-key ## Start everything COMPOSE_PROFILES enables, stop what it no longer does, restart what changed
	@sudo ./scripts/homarr.sh --bootstrap
	@sudo ./scripts/qui-account.sh
	@sudo ./scripts/autobrr-account.sh
	@sudo ./scripts/aurral.sh --onboard
	@sudo ./scripts/audiobookshelf.sh --init
	@sudo ./scripts/dispatcharr-db.sh
	$(STACK) up

down: ## Stop the stack, keeping all state
	$(STACK) down

# Restarting gluetun restarts its namespace members, whose units require
# its, so the whole namespace moves together.
restart: tunnel-key ## Recreate every container
	@sudo ./scripts/homarr.sh --bootstrap
	@sudo ./scripts/qui-account.sh
	@sudo ./scripts/autobrr-account.sh
	@sudo ./scripts/aurral.sh --onboard
	@sudo ./scripts/audiobookshelf.sh --init
	@sudo ./scripts/dispatcharr-db.sh
	$(STACK) install
	$(STACK) restart

# Dispatcharr's Postgres starts only once its directory exists, which this
# makes, carrying the all-in-one image's database into it first. up,
# restart and update run it, so a host takes the move with any of them.
dispatcharr-db: ## Carry Dispatcharr's database to its own Postgres (DROP_OLD=1 removes what the carry kept)
	@sudo ./scripts/dispatcharr-db.sh $(if $(filter 1,$(DROP_OLD)),--drop-old)

pull: ## Pull the pinned images
	$(STACK) pull

build: ## Pull the images made here (images/) from the estate's registry, or build them
	@sudo ../tools/images.sh .

update: validate tunnel-key pull build ## Pull and build, then recreate whatever changed
	@sudo ./scripts/homarr.sh --bootstrap
	@sudo ./scripts/qui-account.sh
	@sudo ./scripts/autobrr-account.sh
	@sudo ./scripts/aurral.sh --onboard
	@sudo ./scripts/audiobookshelf.sh --init
	@sudo ./scripts/dispatcharr-db.sh
	$(STACK) up

# gluetun reads its key from the file host-prep.sh writes, and keeps its
# server list in the folder it makes, which the host step of make setup and
# make reload makes and these targets skip. Missing, Podman would fail to
# create gluetun, the tunnel down until then. The folder's parent may be
# root's alone, hence sudo.
tunnel-key:
	@test -f /etc/selfhost-media/wireguard_private_key || { echo "/etc/selfhost-media/wireguard_private_key, gluetun's key, is missing: make reload writes it from .env" >&2; exit 1; }
	@test -f /etc/selfhost-media/wireguard_preshared_key || { echo "/etc/selfhost-media/wireguard_preshared_key, gluetun's preshared key, empty without one, is missing: make reload writes it from .env" >&2; exit 1; }
	@sudo test -d /var/lib/selfhost-media/gluetun || { echo "/var/lib/selfhost-media/gluetun, where gluetun keeps its server list, is missing: make reload makes it" >&2; exit 1; }

logs: ## Follow every container's logs in the journal
	@$(STACK) logs

ps: ## Each unit's state and its container's, health included
	@$(STACK) ps

smoke: ## Prove the running stack works and does not leak
	@sudo ./scripts/smoke.sh

heal: ## Rejoin namespace members stranded by a gluetun restart
	@sudo ./scripts/heal.sh

# backup.sh creates BACKUP_DEST root-owned at 0700, so the drill needs root to
# read what the nightly timer writes.
backup: ## Back up CONFIG_ROOT now
	@sudo ./scripts/backup.sh

backup-push: ## Copy each new backup off the VM, encrypted (needs BACKUP_OFFBOX_REMOTE)
	@sudo ./scripts/backup-push.sh

backup-verify: ## Read the newest off-box copy back and check it is what left
	@test -x ../tools/offbox-verify.sh || { echo "tools/ is not checked out beside this directory: git sparse-checkout add tools" >&2; exit 1; }
	@sudo ../tools/offbox-verify.sh .

drill: ## Prove the newest backup restores, touching nothing live
	@sudo ./scripts/restore.sh --drill

restore: ## Restore ARCHIVE=/path/to/media-*.tar.gz over CONFIG_ROOT
	@test -n "$(ARCHIVE)" || { echo "usage: make restore ARCHIVE=..."; exit 2; }
	@sudo ./scripts/restore.sh "$(ARCHIVE)"

firewall: ## Re-render and apply the VM firewall (reverts unless kept)
	@sudo ./scripts/firewall.sh

firewall-check: ## Compare the firewall loaded now and at the next boot with what .env renders
	@sudo ./scripts/firewall.sh --check

proxmox-firewall: ## Print the firewall Proxmox keeps around this VM, for /etc/pve/firewall/<vmid>.fw
	@./scripts/proxmox-firewall.sh

downloads: ## Converge the download side's wiring to config/static/downloads/downloads.yaml (CHECK=1 compares only)
	@./scripts/downloads.sh $(if $(filter 1,$(CHECK)),--check)

seeding: ## Converge qBittorrent's share limit and queue: by default, no seeding
	@./scripts/qbittorrent-seeding.sh

storage: ## Partition a blank library disk, or take one labelled media, and mount it for DATA_ROOT and BACKUP_DEST
	@sudo ./scripts/storage.sh

gpu: ## Install the passed-through card's driver, NVIDIA's toolkit or the firmware, and set GPU and COMPOSE_FILE
	@sudo ./scripts/gpu.sh

jellyfin: ## Jellyfin's first run: its wizard, administrator, libraries, JELLYFIN_API_KEY and Janitorr's account
	@sudo ./scripts/jellyfin-setup.sh

firstrun: ## Seerr's, Jellystat's, Tdarr's and Dispatcharr's first runs, the keys Seerr, Bazarr and Jellystat make, then Janitorr
	@sudo ./scripts/firstrun.sh

plugins: ## Install and converge Jellyfin's pinned plugins: Intro Skipper
	@sudo ./scripts/jellyfin-plugins.sh

sso: ## Install and converge Jellyfin's sign-in through Authentik
	@sudo ./scripts/jellyfin-sso.sh

aurral: ## Converge Aurral's sources, its security and its Lidarr plugin (scripts/aurral.sh)
	@sudo ./scripts/aurral.sh

audiobooks: ## Converge Audiobookshelf's sign-in through Authentik and its library (scripts/audiobookshelf.sh)
	@sudo ./scripts/audiobookshelf.sh

dashboard: ## Converge Homarr on config/static/homarr/dashboard.yaml
	@sudo ./scripts/homarr.sh

transcode: ## Prove the NVIDIA card inside Jellyfin, then transcode on it
	@sudo ./scripts/jellyfin-transcode.sh

ollama: ## Pull the pinned model for Inbox Zero, make inbox-zero of it and prove it on the card
	@sudo ./scripts/ollama.sh

check-tags: ## Report pinned images that have moved on upstream
	@./scripts/check-tags.sh

# The install removed and made again, as the gateway's make purge and make
# reinstall do for the Pi (../tools/reinstall.sh).
purge: ## Stop, then remove what the install made, CONFIG_ROOT included, keeping .env and the backups (YES=1)
	@../tools/reinstall.sh . purge $(if $(filter 1,$(YES)),--yes)

reinstall: ## Back up, drill it, purge, install again: RESTORE=1 puts the data back (FROM=archive, NO_BACKUP=1, YES=1)
	@../tools/reinstall.sh . reinstall $(if $(filter 1,$(RESTORE)),--restore) $(if $(FROM),--from $(FROM)) \
	  $(if $(filter 1,$(NO_BACKUP)),--no-backup) $(if $(filter 1,$(YES)),--yes)
