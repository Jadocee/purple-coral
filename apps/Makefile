SHELL := /bin/bash
# The stack's units under its account's rootless Podman, through the
# estate's one tool for them, which asks for sudo itself (../tools/stack.sh).
STACK := ../tools/stack.sh .

.PHONY: help setup env-import purge reinstall packages reload validate up down restart pull build update logs ps smoke storage \
        backup backup-push backup-verify drill restore firewall firewall-check proxmox-firewall check-tags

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
	@./scripts/convertx-account.sh

pull: ## Pull the pinned images
	$(STACK) pull

build: ## Pull the images made here (images/) from the estate's registry, or build them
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

# backup.sh creates BACKUP_DEST root-owned at 0700, so the drill and the push
# need root to read what the nightly timer writes.
backup: ## Back up CONFIG_ROOT now
	@sudo ./scripts/backup.sh

backup-push: ## Copy each new backup off the VM, encrypted (needs BACKUP_OFFBOX_REMOTE)
	@sudo ./scripts/backup-push.sh

backup-verify: ## Read the newest off-box copy back and check it is what left
	@test -x ../tools/offbox-verify.sh || { echo "tools/ is not checked out beside this directory: git sparse-checkout add tools" >&2; exit 1; }
	@sudo ../tools/offbox-verify.sh .

drill: ## Prove the newest backup restores, touching nothing live
	@sudo ./scripts/restore.sh --drill

restore: ## Restore ARCHIVE=/path/to/apps-*.tar.gz over CONFIG_ROOT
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

# The install removed and made again, as the gateway's make purge and make
# reinstall do for the Pi (../tools/reinstall.sh).
purge: ## Stop, then remove what the install made, CONFIG_ROOT included, keeping .env and the backups (YES=1)
	@../tools/reinstall.sh . purge $(if $(filter 1,$(YES)),--yes)

reinstall: ## Back up, drill it, purge, install again: RESTORE=1 puts the data back (FROM=archive, NO_BACKUP=1, YES=1)
	@../tools/reinstall.sh . reinstall $(if $(filter 1,$(RESTORE)),--restore) $(if $(FROM),--from $(FROM)) \
	  $(if $(filter 1,$(NO_BACKUP)),--no-backup) $(if $(filter 1,$(YES)),--yes)
