SHELL := /bin/bash
# The stacks' units under root's Podman, through the estate's one tool for
# them, which asks for sudo itself (../tools/stack.sh).
STACK := ../tools/stack.sh .

.PHONY: help setup purge reinstall packages validate up down restart logs ps smoke firewall failover schedule adguard \
        status pull update

help:
	@grep -E '^[a-z-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

setup: ## Install or resume the whole standby (scripts/setup.sh --list for steps)
	@./scripts/setup.sh

packages: ## Podman and Debian's other packages at their floors
	@./scripts/setup.sh --only packages

validate: ## Pre-flight checks: variables, addresses, rendering, the stacks, nftables, keepalived
	@./scripts/validate.sh

# Firewall before the stack, as setup.sh orders it. AdGuard's first start on a
# fresh sb_adguard_conf volume serves its setup wizard, unauthenticated, to
# anyone who reaches :3000, and without table inet standby netavark's own chains
# admit the whole LAN there. A guard that cannot look (no passwordless sudo)
# refuses too. FORCE=1 overrides.
FIREWALL_GUARD = if [ "$(FORCE)" != 1 ]; then \
	  if [ "$$(id -u)" -eq 0 ]; then nft_q=nft; else nft_q="sudo -n nft"; fi; \
	  if ! $$nft_q list table inet standby >/dev/null 2>&1; then \
	    echo "Refusing: table inet standby is not loaded, or could not be checked (passwordless sudo is unavailable, sudo -v first)." >&2; \
	    echo "Run make firewall first. FORCE=1 overrides." >&2; \
	    exit 1; \
	  fi; \
	fi

up: validate ## Start the containers, and restart any whose settings or configuration files changed (refuses without the firewall loaded, which FORCE=1 overrides)
	@$(FIREWALL_GUARD)
	$(STACK) up

# While this standby holds DNS_VIP it is the LAN's only resolver: the Pi 4 is
# down, unhealthy or handed over, so there is nothing to fail over to. Stopping
# or recreating AdGuard then is an outage for every DHCP client, which is why
# these refuse unless FORCE=1. .env is read literally, never sourced, after
# dropping a trailing CR or space, which ip would refuse. A DNS_VIP that is
# still not a dotted quad, or that ip cannot look up, refuses too: a guard that
# cannot look must not wave the restart through.
VIP_GUARD = if [ "$(FORCE)" != 1 ]; then \
	  vip="$$(sed -n 's/^[[:space:]]*DNS_VIP=//p' .env 2>/dev/null | tail -n1 | sed 's/[[:space:]]*$$//')"; \
	  if ! printf '%s\n' "$$vip" | grep -Eqx '((0|[1-9][0-9]{0,2})\.){3}(0|[1-9][0-9]{0,2})' || \
	     ! command -v ip >/dev/null || ! held="$$(ip -4 -o addr show to "$$vip" 2>/dev/null)"; then \
	    echo "Refusing: cannot tell whether this standby holds DNS_VIP (no dotted-quad DNS_VIP in .env, or ip could not look it up). FORCE=1 overrides." >&2; \
	    exit 1; \
	  fi; \
	  if [ -n "$$held" ]; then \
	    echo "Refusing: this standby holds DNS_VIP ($$vip) and is the LAN's only resolver right now." >&2; \
	    echo "Stopping or recreating AdGuard is an outage. Bring the Pi 4 back first (make status), or FORCE=1." >&2; \
	    exit 1; \
	  fi; \
	fi

down: ## Stop the containers, leaving volumes intact (refuses while holding DNS_VIP, which FORCE=1 overrides)
	@$(VIP_GUARD)
	$(STACK) down

restart: ## Recreate the containers (refuses without the firewall or while holding DNS_VIP, which FORCE=1 overrides)
	@$(FIREWALL_GUARD)
	@$(VIP_GUARD)
	$(STACK) install
	$(STACK) restart

logs: ## Follow both containers' logs in the journal
	@$(STACK) logs

ps: ## Show each unit's state and its container's, health included
	@$(STACK) ps

smoke: ## Prove the standby works and could take over now (sudo make smoke checks more)
	@./scripts/smoke.sh

firewall: ## Apply the static address and default-drop policy (auto-reverts after 120s)
	@sudo ./scripts/firewall-setup.sh

failover: ## Install keepalived: take DNS_VIP whenever the Pi 4 cannot hold it
	@sudo ./scripts/failover-setup.sh

schedule: ## Install the takeover watch, the resource check, the daily smoke test, alerts and the heartbeat
	@sudo ./scripts/schedule.sh

adguard: ## Close AdGuard's setup wizard, apply the standby's own settings and certificate (idempotent, and RENEW=1 replaces the certificate)
	@./scripts/adguard-setup.sh

status: ## keepalived's state, whether this standby holds DNS_VIP, and the containers
	@vip="$$(sed -n 's/^[[:space:]]*DNS_VIP=//p' .env 2>/dev/null | tail -n1 | sed 's/[[:space:]]*$$//')"; \
	if systemctl is-active --quiet keepalived 2>/dev/null; then \
	  last="$$(journalctl -q -u keepalived -b --no-pager -o cat 2>/dev/null | grep -E 'Entering [A-Z]+ STATE' | tail -n1)"; \
	  echo "keepalived:  running. Last transition this boot: $${last:-none readable (try sudo make status)}"; \
	elif command -v keepalived >/dev/null 2>&1; then \
	  echo "keepalived:  installed but NOT running. This standby cannot take DNS_VIP (make failover)"; \
	else \
	  echo "keepalived:  not installed. This standby never takes DNS_VIP (make failover)"; \
	fi; \
	if [ -z "$$vip" ]; then \
	  echo "DNS_VIP:     not set in .env"; \
	elif ip -4 -o addr show to "$$vip" 2>/dev/null | grep -q .; then \
	  echo "DNS_VIP:     $$vip is held HERE. This standby is the LAN's resolver. The Pi 4 is down, unhealthy or handed over"; \
	else \
	  echo "DNS_VIP:     $$vip is not held here (the Pi 4 holds it while healthy)"; \
	fi; \
	echo; \
	$(STACK) ps

pull: ## Fetch the pinned images without applying them
	$(STACK) pull

# Pins move on the standby first, then on the gateway, while the Pi 4 holds
# DNS_VIP (docs/07-standby.md in the gateway repository). A moved pin changes
# its unit, which up restarts.
update: ## Pull and apply the pinned images, then prune (refuses without the firewall or while holding DNS_VIP, which FORCE=1 overrides)
	@$(FIREWALL_GUARD)
	@$(VIP_GUARD)
	$(STACK) pull
	$(STACK) up
	$(STACK) prune

# The install removed and made again, as the gateway's make purge and make
# reinstall do for the Pi (../tools/reinstall.sh). The Pi's sync then pushes
# its settings here again.
purge: ## Stop, then remove what the install made, keeping .env and the certificate in tls/ (YES=1, and refuses while holding DNS_VIP, which FORCE=1 overrides)
	@$(VIP_GUARD)
	@../tools/reinstall.sh . purge $(if $(filter 1,$(YES)),--yes)

reinstall: ## Purge, then install again from nothing (YES=1, and refuses while holding DNS_VIP, which FORCE=1 overrides)
	@$(VIP_GUARD)
	@../tools/reinstall.sh . reinstall $(if $(filter 1,$(YES)),--yes)
