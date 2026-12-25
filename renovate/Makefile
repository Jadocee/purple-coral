SHELL := /bin/bash

.PHONY: help setup env-import purge reinstall packages reload validate run scan findings status logs pull smoke firewall firewall-check proxmox-firewall

help:
	@grep -E '^[a-z-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

setup: ## Install or resume everything (scripts/setup.sh --list for the steps)
	@./scripts/setup.sh

env-import: ## Read the Pi's make vm-env from a pipe into .env, made from .env.example where there is none
	@python3 -I ../tools/vm-env.py import

packages: ## Podman and Debian's other packages at their floors
	@./scripts/setup.sh --only packages

reload: ## Apply a changed .env or checkout: host, firewall, image, timers
	@./scripts/setup.sh --reload

validate: ## Pre-flight checks: .env, the firewall, compose.yaml, the schedule
	@./scripts/validate.sh

# The unit the timer starts, so a run by hand is the weekly run: the same
# environment, one at a time, and its failure reported the same way. Never
# beside a scan, as the two together would want more memory than the VM has.
run: ## Run Renovate now, as the Monday timer does, and show its log
	@if [[ "$$(systemctl show -p ActiveState --value renovate-scan.service)" == activating ]]; then \
	  echo "The image scan is running, and Renovate beside it would leave the VM short of memory." >&2; \
	  echo "Wait for it to end (make status), or stop it: sudo systemctl stop renovate-scan.service" >&2; exit 1; fi
	@sudo systemctl start renovate-run.service; rc=$$?; \
	  sudo journalctl -u renovate-run.service -o cat --no-pager \
	    _SYSTEMD_INVOCATION_ID="$$(systemctl show -p InvocationID --value renovate-run.service)" | tail -n 60; \
	  exit $$rc

# The scan's unit, as make run starts the run's. A first scan reads every
# layer of every image, which may take an hour or more: Ctrl-C leaves it
# running, and make findings shows what it found once it ends.
scan: ## Scan the estate's images now, as the Monday timer does, and show how it ended
	@sudo systemctl start renovate-scan.service; rc=$$?; \
	  sudo journalctl -u renovate-scan.service -o cat --no-pager \
	    _SYSTEMD_INVOCATION_ID="$$(systemctl show -p InvocationID --value renovate-scan.service)" | tail -n 25; \
	  exit $$rc

findings: ## What the last scan found, by image. IMAGE=<word> for each finding of the images it names
	@sudo python3 -I scripts/findings.py show /var/lib/selfhost-renovate/scan $(if $(IMAGE),"$(IMAGE)")

status: ## When Renovate and the scan run next, and how each last ended
	@systemctl list-timers 'renovate-*' --no-pager
	@systemctl status renovate-run.service --no-pager --lines=0 || true
	@systemctl status renovate-scan.service --no-pager --lines=0 || true

logs: ## Renovate's last run, whole
	@sudo journalctl -u renovate-run.service -o cat --no-pager \
	  _SYSTEMD_INVOCATION_ID="$$(systemctl show -p InvocationID --value renovate-run.service)"

pull: ## Pull Renovate's and Trivy's images as compose.yaml pins them, as the account renovate
	@./scripts/setup.sh --only pull

smoke: ## Prove the VM is ready for its next run and scan
	@sudo ./scripts/smoke.sh

firewall: ## Re-render and apply the VM firewall (reverts unless kept)
	@sudo ./scripts/firewall.sh

firewall-check: ## Compare the firewall loaded now and at the next boot with what .env renders
	@sudo ./scripts/firewall.sh --check

proxmox-firewall: ## Print the firewall Proxmox keeps around this VM, for /etc/pve/firewall/<vmid>.fw
	@./scripts/proxmox-firewall.sh

# The install removed and made again, as the gateway's make purge and make
# reinstall do for the Pi (../tools/reinstall.sh). Renovate's cache goes, and
# Trivy's record of the layers it has read, and the next run and scan fill
# them again.
purge: ## Stop, then remove what the install made, keeping .env (YES=1)
	@../tools/reinstall.sh . purge $(if $(filter 1,$(YES)),--yes)

reinstall: ## Purge, then install again from nothing (YES=1)
	@../tools/reinstall.sh . reinstall $(if $(filter 1,$(YES)),--yes)
