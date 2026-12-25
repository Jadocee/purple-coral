SHELL := /bin/bash
# The stack's units under its account's rootless Podman, through the
# estate's one tool for them, which asks for sudo itself (../tools/stack.sh).
STACK := ../tools/stack.sh .

.PHONY: help setup env-import purge reinstall packages reload validate up down restart pull build update logs ps smoke storage \
        backup backup-push backup-verify drill restore firewall firewall-check proxmox-firewall \
        check-tags household household-check settle mirror feeds rent bills bills-calendar inbox \
        inbox-google circle nutrition places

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

# Setup's stack step, which is where all that comes before the units and after
# them is said.
up: validate ## Start everything COMPOSE_PROFILES enables, stop what it no longer does, restart what changed
	@./scripts/setup.sh --only stack

down: ## Stop the stack, keeping all state
	$(STACK) down

restart: validate ## Recreate every container
	$(STACK) install
	$(STACK) restart

pull: ## Pull the pinned images
	$(STACK) pull

build: ## Pull the images made here, Wallos's and the household job's when jobs is on, from the estate's registry, or build them
	@sudo ../tools/images.sh .

update: up ## Pull and build what the checkout now pins, recreate whatever changed, then remove the images it replaced
	$(STACK) prune

logs: ## Follow every container's logs in the journal
	@$(STACK) logs

ps: ## Each unit's state and its container's, health included
	@$(STACK) ps

smoke: ## Prove the running stack works and does not leak
	@sudo ./scripts/smoke.sh

storage: ## Partition a blank data disk, or take one labelled podman, and mount it for the account's images and BACKUP_DEST
	@sudo ../tools/data-disk.sh .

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

restore: ## Restore ARCHIVE=/path/to/personal-*.tar.gz over CONFIG_ROOT
	@test -n "$(ARCHIVE)" || { echo "usage: make restore ARCHIVE=..."; exit 2; }
	@sudo ./scripts/restore.sh "$(ARCHIVE)"

firewall: ## Re-render and apply the VM firewall (reverts unless kept)
	@sudo ./scripts/firewall.sh

firewall-check: ## Compare the firewall loaded now and at the next boot with what .env renders
	@sudo ./scripts/firewall.sh --check

proxmox-firewall: ## Print the firewall Proxmox keeps around this VM, for /etc/pve/firewall/<vmid>.fw
	@./scripts/proxmox-firewall.sh

check-tags: ## Report pinned images that have moved on upstream
	@./scripts/check-tags.sh

# The household job runs as the stack's account, in its Podman, from root,
# which hands it its environment in a file only that account reads.
# Building is cheap once the layers are cached, and makes converge run on
# the image the lock file describes.
household: ## Make the job's own account in Actual and the budgets .env names, then converge them on the shared model
	@sudo ./scripts/household.sh build
	@sudo ./scripts/household.sh converge

household-check: ## Report where either budget has drifted from the shared model, changing nothing
	@sudo ./scripts/household.sh check

settle: ## Say who owes whom, from both IOU accounts, and whether they agree
	@sudo ./scripts/household.sh balance

# DRY_RUN=1 reports what the run would add, change and delete, and writes
# nothing.
mirror: ## Split what the rules left whole, then mirror each partner's shares into the other's IOU account, now
	@sudo ./scripts/household.sh mirror $(if $(DRY_RUN),--dry-run)

# Up's feed alone: fetch each fed partner's settled Up transactions, then
# import them. DRY_RUN=1 fetches, says what the import would add, and imports
# nothing, leaving the files for the next run.
feeds: ## Fetch each fed partner's Up transactions and import them into their budget, now
	@sudo ./scripts/household.sh feeds $(if $(DRY_RUN),--dry-run)

# The rent book now, printed whole, amounts and all: where rent stands, the
# ways to catch up and the history. It keeps the schedule and the page in
# Actual as the timer's run does, and sends no notice, which the timer's run
# does (scripts/rent.sh). DRY_RUN=1 changes nothing in Actual or rent.json.
# A run builds the job's image only when it is missing, so this builds first,
# as household does: an image from before the rent book has no rent command,
# and the timer's runs use the image this leaves.
rent: ## Say where rent stands, from the last statement and the payments since, and keep its schedule and page
	@sudo ./scripts/household.sh build
	@sudo ./scripts/household.sh rent --show $(if $(DRY_RUN),--dry-run)

# The bills now, printed with their amounts: each due within a month, each
# past its date with no payment linked, and each account that may be short.
# It writes bills.json and the calendar as the morning's run does, and sends
# no notice, which personal-bills.timer does (scripts/bills.sh). DRY_RUN=1
# writes nothing.
bills: ## List the bills scheduled in Actual, those past their date and the accounts that may be short
	@sudo ./scripts/household.sh build
	@sudo ./scripts/household.sh bills --show $(if $(DRY_RUN),--dry-run)

bills-calendar: ## Print the bills' calendar's address, to subscribe to on each phone
	@sudo ./scripts/bills.sh --address

# Inbox Zero is an install of its own: off, nothing of it is generated, built
# or started. This asks on the terminal for each value .env lacks, a secret
# without echo, adds the profile, then reloads. OFF=1 removes its containers
# and keeps its data, FROM takes values from a file such as make inbox-google
# writes.
inbox: ## Turn Inbox Zero on, asking for what .env lacks, then reload (OFF=1 turns it off, FROM=file)
	@./scripts/inbox.sh $(if $(filter 1,$(OFF)),--off) $(if $(FROM),--from "$(FROM)")

# Nametag is an install of its own as well, though it needs nothing from you:
# its sign-in secret is derived from SSO_SEED, which make reload asks for on
# a terminal while .env holds neither. OFF=1 removes its containers and
# keeps its data.
circle: ## Turn Nametag on and reload, its sign-in secret derived from SSO_SEED (OFF=1 turns it off)
	@./scripts/circle.sh $(if $(filter 1,$(OFF)),--off)

# openNutrition needs nothing from you either: its accounts are its own,
# behind forward auth, and its food data is loaded once its database is up.
# OFF=1 removes its containers and keeps its data.
nutrition: ## Turn openNutrition on and reload, which loads its food data (OFF=1 turns it off)
	@./scripts/nutrition.sh $(if $(filter 1,$(OFF)),--off)

# Dawarich needs nothing from you, as Nametag does. It has no administrator
# until ADMIN names one, by the address that person signs in with, and one can
# open the other's key, and so all their phone has recorded. ADMIN=none takes
# it back. OFF=1 removes its containers and keeps its data.
places: ## Turn Dawarich on and reload, its sign-in secret derived from SSO_SEED (OFF=1 turns it off, ADMIN=address names its administrator)
	@./scripts/places.sh $(if $(filter 1,$(OFF)),--off,$(if $(ADMIN),--admin "$(ADMIN)"))

# Inbox Zero's Pub/Sub topic, subscription and the relay's service account,
# made with gcloud in the household's Google project. Run where gcloud is
# signed in as its owner, a computer of your own or Cloud Shell: the VM has
# no gcloud. OUT names the file the .env lines go to.
inbox-google: ## Make Inbox Zero's Pub/Sub half in your Google project with gcloud (PROJECT=<id>, OUT=file)
	@test -n "$(PROJECT)" || { echo "usage: make inbox-google PROJECT=<project id> [OUT=file]"; exit 2; }
	@./scripts/inbox-google.sh "$(PROJECT)" $(OUT)

# The install removed and made again, as the gateway's make purge and make
# reinstall do for the Pi (../tools/reinstall.sh).
purge: ## Stop, then remove what the install made, CONFIG_ROOT included, keeping .env and the backups (YES=1)
	@../tools/reinstall.sh . purge $(if $(filter 1,$(YES)),--yes)

reinstall: ## Back up, drill it, purge, install again: RESTORE=1 puts the data back (FROM=archive, NO_BACKUP=1, YES=1)
	@../tools/reinstall.sh . reinstall $(if $(filter 1,$(RESTORE)),--restore) $(if $(FROM),--from $(FROM)) \
	  $(if $(filter 1,$(NO_BACKUP)),--no-backup) $(if $(filter 1,$(YES)),--yes)
