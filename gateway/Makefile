SHELL := /bin/bash
# The stack's units under root's Podman, through the estate's one tool for
# them, which asks for sudo itself (../tools/stack.sh).
STACK := ../tools/stack.sh .

.PHONY: help setup packages reload validate up down stop start purge reinstall restart render logs ps pull build update backup restore drill try \
        backup-push backup-verify check-tags cache-report schedule adguard adguard-filters vacuum-report smoke client-env \
        inventory inventory-baseline wan vm-env \
        ban unban decisions crowdsec crowdsec-enrol dmz bouncer clean invite authentik-password wg-easy-totp dozzle-pair monitors \
        failover handover reclaim failover-status standby-sync geo secret-files pg-upgrade renovate-key nametag nutrition places wake proxmox-host proxmox-vm ntfy registry age-key \
        email aliases alias alias-burn test-mail

help:
	@grep -E '^[a-z-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

setup: ## Install or resume the whole gateway (scripts/setup.sh --list for steps)
	@./scripts/setup.sh

packages: ## Podman and Debian's other packages at their floors, and age and age-keygen built at their pin
	@./scripts/setup.sh --only packages

# setup.sh's own order with the install-only steps left out, so the order stays
# in one place. RENUMBER=1 also moves wg-easy's peers to WG_SUBNET, which breaks
# every configuration they imported.
reload: ## Apply a changed .env or a new checkout to the running gateway: containers, wg-easy, firewall, host units
	@./scripts/setup.sh --reload $(if $(filter 1,$(RENUMBER)),--renumber)

validate: ## Pre-flight checks: variables, rendering, the stacks, nftables, invariants
	@./scripts/validate.sh

up: validate ## Start the full stack, stop what COMPOSE_PROFILES no longer enables, restart what changed
	$(STACK) up

# Each of these applies configuration too, re-rendering it or installing units
# from .env, so each passes the same gate as up.
render restart update schedule: validate

# Authentik, its Postgres and Traefik read their secrets from files made from
# .env, so each target that starts them writes those first: without its
# directory a container is not created at all, and on a file older than .env
# it starts on the value .env used to hold (scripts/secret-files.sh).
up render restart update: secret-files

# Each of these can start a newly pinned Postgres, which refuses to run beside
# an older major's cluster, so each carries the data across first. Nothing is
# done when no older major holds it (scripts/pg-upgrade.sh).
up restart update: pg-upgrade

secret-files:
	@sudo ./scripts/secret-files.sh

pg-upgrade: ## Carry Authentik's database to the pinned Postgres major (DROP_OLD=1 removes what an upgrade kept)
	@sudo ./scripts/pg-upgrade.sh $(if $(filter 1,$(DROP_OLD)),--drop-old)

down: ## Stop the containers alone, leaving volumes intact (make stop stops everything)
	$(STACK) down

# scripts/gateway-ctl.sh calls sudo for each part that needs root, as setup.sh
# does, and refuses a WireGuard session, which ends with wg-easy, unless FORCE=1.
stop: ## Stop everything, through reboots, until make start: DNS_VIP to the standby first (FORCE=1 overrides a refusal)
	@./scripts/gateway-ctl.sh stop $(if $(filter 1,$(FORCE)),--force)

start: ## Bring everything back after make stop: make reload, then make reclaim
	@./scripts/gateway-ctl.sh start

purge: ## Stop, then remove what the install made, keeping .env, the backups and the certificate (ACME=1, YES=1, FORCE=1)
	@./scripts/gateway-ctl.sh purge $(if $(filter 1,$(ACME)),--acme) $(if $(filter 1,$(YES)),--yes) $(if $(filter 1,$(FORCE)),--force)

reinstall: ## Back up, drill it, purge, install again: RESTORE=1 puts the data back (FROM=dir, NO_BACKUP=1, ACME=1, YES=1, FORCE=1)
	@./scripts/gateway-ctl.sh reinstall $(if $(filter 1,$(RESTORE)),--restore) $(if $(FROM),--from $(FROM)) \
	  $(if $(filter 1,$(NO_BACKUP)),--no-backup) $(if $(filter 1,$(ACME)),--acme) \
	  $(if $(filter 1,$(YES)),--yes) $(if $(filter 1,$(FORCE)),--force)

# DNS_VIP moves to the standby first when it answers, so recreating AdGuard
# costs the LAN nothing. A refused handover is printed and the restart goes on.
# The reclaim is an EXIT trap in the same shell, so the flag is cleared when the
# restart fails, is interrupted, or loses its terminal, or this Pi would stay
# demoted after it recovered. With failover off both calls say so and return.
RECLAIM_ON_EXIT := trap 'trap "" INT TERM HUP; sudo ./scripts/failover-ctl.sh reclaim || echo "The handover flag may still be 1: make reclaim" >&2' EXIT; trap 'exit 130' INT TERM HUP
restart: ## Recreate every service, DNS moving to a healthy standby meanwhile if failover is on
	@$(RECLAIM_ON_EXIT); sudo ./scripts/failover-ctl.sh handover || true; \
	$(STACK) install && $(STACK) restart

render: ## Re-render configuration after editing a template
	$(STACK) install
	$(STACK) restart config-render traefik squid vector crowdsec

logs: ## Follow every container's logs in the journal
	@$(STACK) logs

ps: ## Each unit's state and its container's, health included
	@$(STACK) ps

adguard: ## Complete AdGuard's wizard if open, and hold its upstream, rate limit, cache, rewrite and look (CHECK=1 compares only)
	@sudo ./scripts/adguard-setup.sh $(if $(filter 1,$(CHECK)),--check)

adguard-filters: ## Apply the default blocklists to AdGuard Home (idempotent), ADGUARD_BLOCK's topics, and the rules for the vacuum, the television, the Quest, the work network and the media VM
	@./scripts/adguard-filters.sh

vacuum-report: ## What the robot vacuum asked AdGuard, name by name, against vacuum.txt: make vacuum-report [DAYS=7]
	@$(if $(DAYS),DAYS='$(DAYS)') ./scripts/adguard-filters.sh --report

cache-report: ## Show who is using Squid and what the cache is actually saving
	@sudo ./scripts/cache-report.sh

smoke: ## Prove the running deployment works: containers, DNS, certs, bouncer (not chains: see client-env)
	@sudo ./scripts/smoke.sh

invite: ## A one-use link that adds someone to the household: make invite [FOR=name] [DAYS=7] [GROUPS=a,b]
	@sudo ./scripts/invite.sh $(if $(FOR),--for $(FOR)) $(if $(DAYS),--days $(DAYS)) $(if $(GROUPS),--groups $(GROUPS))

authentik-password: ## A new random password for akadmin, shown once, and one in .env that opens nothing
	@sudo ./scripts/authentik-password.sh

test-mail: ## Authentik's test message to EMAIL_FORWARD_TO through Cloudflare, the route a password reset takes
	@sudo ./scripts/recovery-mail.sh test

wg-easy-totp: ## TOTP on for wg-easy's admin, its key shown as a QR code, and a new password shown once
	@sudo ./scripts/wg-easy-totp.sh

monitors: ## Make Uptime Kuma hold exactly the monitors and status page in config/templates/uptime-kuma (CHECK=1 compares only)
	@sudo ./scripts/uptime-kuma.sh $(if $(filter 1,$(CHECK)),--check)

vm-env: ## What VM=media, apps, personal or renovate shares with this .env, for a pipe into its make env-import (SHOW=1 prints it)
	@SHOW='$(SHOW)' python3 -I ../tools/vm-env.py export '$(VM)'

wan: ## This connection's WAN address, whether a forward can reach the Pi through it, and the record WG_HOST needs [ROUTER_WAN=address]
	@./scripts/wan.sh $(if $(ROUTER_WAN),--router-wan '$(ROUTER_WAN)')

client-env: ## Print the addressing a LAN client needs to run scripts/client-check.sh (nothing secret)
	@./scripts/client-check.sh --print-env

inventory: ## Who is on the LAN, what it grants them, and what has appeared since the baseline
	@sudo ./scripts/lan-inventory.sh

inventory-baseline: ## Record the current LAN membership as the baseline (FORCE=1 records it with a source down)
	@sudo ./scripts/lan-inventory.sh --baseline $(if $(filter 1,$(FORCE)),--force)

ntfy: ## The Pi's ntfy: its passwords where .env holds none, and ALERT_URL and HOUSEHOLD_ALERT_URL pointed at it where each is empty
	@./scripts/setup.sh --only ntfy

registry: ## GHCR_USER and GHCR_TOKEN asked for and checked with GitHub, or kept unless the token has changed. None is needed while the packages are public
	@./scripts/setup.sh --only registry

age-key: ## BACKUP_AGE_RECIPIENT, which the backups are encrypted to, asked for or its key pair made and the private half shown once. Nothing while .env holds one
	@./scripts/age-key.sh

# The email aliases on Cloudflare Email Routing (../tools/email-aliases.py).
# NAME and NOTE are read from the command line alone, so a NAME the login
# shell exports is never taken for an alias. Each reaches the tool as typed:
# make's own value, unexpanded, in single quotes with each quote in it
# escaped, so a $ is kept and a quote is never shell syntax. Never exported,
# since make expands a value it puts in the environment.
typed = $(if $(findstring command line,$(origin $(1))),$(subst ','\'',$(value $(1))))
unexport NAME NOTE
email: ## Email Routing for EMAIL_ALIAS_DOMAIN as .env says: mailbox, catch-all, the gateway's own addresses, and Email Sending while EMAIL_SEND_FROM is set (MOVE=1 moves aliases on another mailbox to it)
	@EMAIL_MOVE='$(filter 1,$(MOVE))' ./scripts/setup.sh --only email

aliases: ## Every email alias at EMAIL_ALIAS_DOMAIN, what each does, and what becomes of an address with none
	@python3 -I ../tools/email-aliases.py .env list

alias: ## An email alias forwarding to EMAIL_FORWARD_TO, or a burnt one put back: make alias [NAME=shop] [NOTE='the shop']
	@python3 -I ../tools/email-aliases.py .env add '$(call typed,NAME)' '$(call typed,NOTE)'

alias-burn: ## Drop an email alias's mail from now on, whatever the catch-all does: make alias-burn NAME=shop
	@python3 -I ../tools/email-aliases.py .env burn '$(call typed,NAME)'

dozzle-pair: ## Make the pair Dozzle and its agents authenticate with, where .env holds none (RENEW=1 replaces it)
	@./scripts/dozzle-pair.sh $(if $(filter 1,$(RENEW)),--renew)

renovate-key: ## Make the key the dashboard reads the Renovate VM with, where .env holds none (SHOW=1 prints its public half, RENEW=1 replaces it)
	@./scripts/renovate-key.sh $(if $(filter 1,$(SHOW)),--show,$(if $(filter 1,$(RENEW)),--renew))

nametag: ## Nametag's client and monitor: add circle to PERSONAL_PROFILES and reload, which derives its secret (OFF=1 takes circle out)
	@./scripts/personal-profile.sh circle $(if $(filter 1,$(OFF)),--off)

nutrition: ## openNutrition's monitor: add nutrition to PERSONAL_PROFILES and reload (OFF=1 takes it out)
	@./scripts/personal-profile.sh nutrition $(if $(filter 1,$(OFF)),--off)

places: ## Dawarich's client and monitor: add places to PERSONAL_PROFILES and reload, which derives its secret (OFF=1 takes places out)
	@./scripts/personal-profile.sh places $(if $(filter 1,$(OFF)),--off)

check-tags: ## Report which pinned images have moved on upstream
	@./scripts/check-tags.sh

# The sync service sits behind a profile, so a plain pull would leave its
# image to be fetched inside the timer's five-minute window. A profile named
# replaces COMPOSE_PROFILES rather than adding to it, so the DDNS updater's is
# named too.
pull: ## Fetch newer images without applying them
	$(STACK) pull standby-sync ddns

# Uptime Kuma's image is built here (images/uptime-kuma). No registry holds
# it, so the pull passes over it. A build that nothing changed takes seconds.
build: ## Pull the image made here, Uptime Kuma's (images/uptime-kuma), from the estate's registry, or build it
	@sudo ../tools/images.sh .

update: pull build ## Pull and build, then apply newer images and prune, DNS moving to a healthy standby meanwhile if failover is on
	@$(RECLAIM_ON_EXIT); sudo ./scripts/failover-ctl.sh handover || true; \
	$(STACK) up
	$(STACK) prune

backup: ## Snapshot volumes, Postgres and a checksummed manifest
	@sudo ./scripts/backup.sh

backup-push: ## Copy each new backup off the device, encrypted (needs BACKUP_OFFBOX_REMOTE)
	@sudo ./scripts/backup-push.sh

backup-verify: ## Read the newest off-box copy back and check it is what left
	@test -x ../tools/offbox-verify.sh || { echo "tools/ is not checked out beside this directory: git sparse-checkout add tools" >&2; exit 1; }
	@sudo ../tools/offbox-verify.sh .

drill: ## Prove the newest backup restores, without touching the gateway
	@sudo ./scripts/restore.sh --drill

restore: ## Restore a backup: make restore FROM=/srv/backup/gateway/20260101-030000
	@sudo ./scripts/restore.sh --from $(FROM)

dmz: ## Apply VLAN and firewall policy (auto-reverts after 120s)
	@sudo ./scripts/dmz-setup.sh

geo: ## Load GEO_ALLOW's countries into the WireGuard geoblock now [FILE=dbip-country-lite-YYYY-MM.csv.gz] [FORCE=1]
	@sudo ./scripts/geo-allow.sh $(if $(FILE),--file $(FILE)) $(if $(filter 1,$(FORCE)),--force)

bouncer: ## Install the host CrowdSec firewall bouncer (nftables)
	@sudo ./scripts/bouncer-setup.sh

failover: ## Install keepalived if DNS_VIP and STANDBY_LAN_IP are set, or remove it if they are empty
	@sudo ./scripts/failover-setup.sh

handover: ## Hand DNS_VIP to the standby for maintenance, if it answers (FORCE=1 overrides)
	@sudo $(if $(FORCE),FORCE=$(FORCE)) ./scripts/failover-ctl.sh handover

reclaim: ## Take DNS_VIP back from the standby after maintenance
	@sudo ./scripts/failover-ctl.sh reclaim

failover-status: ## Who holds DNS_VIP, the handover flag, and whether the standby answers
	@sudo ./scripts/failover-ctl.sh status

standby-sync: ## Push AdGuard settings to the standby now and verify (FORCE=1 overrides standby-side edits)
	@if [ "$(FORCE)" = "1" ]; then \
	  sudo FORCE=1 ./scripts/standby-sync.sh; \
	else \
	  sudo systemctl start gateway-standby-sync.service || \
	    { echo "Failed, or not installed. See: journalctl -u gateway-standby-sync.service -n 60" >&2; exit 1; }; \
	fi

schedule: ## Install log rotation, pruning, the nightly backup and its off-box copy, weekly drill, daily smoke test, CrowdSec's daily upkeep, the dashboard's CrowdSec and updates summaries, host health, Unbound's recursion probe, standby sync, heartbeat, geoblock list and weekly reboot
	@sudo ./scripts/schedule.sh

wake: ## Wake the Proxmox host by its magic packet, unless it answers already (PROXMOX_MAC, docs/08-proxmox.md §14)
	@sudo ./scripts/wake.sh

# ARGS, the script's options, and REBOOT are read from the command line
# alone, so a variable the shell exports neither restarts the host nor adds an
# option. ARGS reaches the script as typed, as NAME and NOTE do above.
unexport ARGS REBOOT
proxmox-host: ## The Proxmox host's setup over SSH with ALERT_URL, its resolvers and its firewall from .env, then this account's ssh held to its post-quantum host key (CHECK=1 compares, ARGS='--gpu auto', REBOOT=1 restarts the host, waits for it and checks it)
	@./scripts/proxmox-ssh.sh $(if $(filter 1,$(call typed,REBOOT)),--reboot) $(if $(filter 1,$(CHECK)),--check) '$(call typed,ARGS)'

# VM is read from the command line alone here, as ARGS is above.
proxmox-vm: ## Make and install the LAN VMs on the Proxmox host from here, asking first for what only the operator knows (VM='media apps' names them, docs/08-proxmox.md §10)
	@./scripts/vm-install.sh '$(call typed,VM)'

decisions: ## List active CrowdSec bans
	$(STACK) exec crowdsec cscli decisions list

crowdsec: ## Bring CrowdSec's Central API, console and allowlist to .env now (HUB=1 moves its hub items too)
	@sudo ./scripts/crowdsec-setup.sh $(if $(filter 1,$(HUB)),--hub)

crowdsec-enrol: ## Enrol CrowdSec in a console now, by CROWDSEC_ENROL_KEY or else a link [NAME=pi-gateway]
	@sudo ./scripts/crowdsec-setup.sh --enrol $(NAME)

# The engine's whitelist spares a source in the logs CrowdSec reads, never a
# decision added here, and the host bouncer would drop a whitelisted address's
# DNS, SSH and WireGuard in the kernel (AGENTS.md §5): one is refused. Read from
# the rendered whitelist, not restated.
define BAN_GUARD
import ipaddress, sys
try:
    import yaml
    ip = ipaddress.ip_address(sys.argv[1])
    wl = (yaml.safe_load(open(sys.argv[2])) or {}).get("whitelist") or {}
    nets = [ipaddress.ip_network(str(c), strict=False) for c in wl.get("cidr") or []]
    nets += [ipaddress.ip_network(str(a)) for a in wl.get("ip") or []]
except OSError as exc:
    sys.exit("make ban: cannot read the rendered whitelist (%s). make reload renders it" % exc)
except Exception as exc:
    sys.exit("make ban: %s" % exc)
if not nets:
    sys.exit("make ban: the rendered whitelist names no network, so nothing can be judged. make reload renders it")
# The host bouncer bans an IPv4-mapped address as plain IPv4 (nftables.go:184-235
# at v0.0.36), so it is judged in that form, and must be given in it for
# make unban and the restart below to find it.
plain = getattr(ip, "ipv4_mapped", None) or ip
hit = [str(n) for n in nets if plain in n]
if hit:
    sys.exit("make ban: %s is whitelisted (%s), and the host bouncer would still drop its DNS, SSH and WireGuard. Refusing" % (ip, hit[0]))
if plain != ip:
    sys.exit("make ban: %s is IPv4-mapped, and the host bouncer bans it as %s. Give it in that form" % (ip, plain))
endef
export BAN_GUARD

# The host bouncer adds nothing for an address already in one of its sets, so
# a longer ban keeps the earlier timeout in the kernel, and the LAPI never sends
# it again (nftables.go at v0.0.36). Restarting it re-applies every decision at
# its longest from its first pull, at the cost of a second without kernel bans.
ban: ## Ban an address: make ban IP=203.0.113.10 [DURATION=24h]
	@python3 -c "$$BAN_GUARD" "$(IP)" config/rendered/crowdsec/whitelists.yaml
	$(STACK) exec crowdsec cscli decisions add --ip $(IP) --duration $(or $(DURATION),24h)
	@if systemctl is-active --quiet crowdsec-firewall-bouncer 2>/dev/null && \
	    sudo nft list table ip crowdsec 2>/dev/null | grep -Fqw -- "$(IP)"; then \
	  echo "$(IP) was already in the host bouncer's sets, which keep the earlier timeout: restarting it"; \
	  sudo systemctl restart crowdsec-firewall-bouncer; \
	fi

unban: ## Remove a ban: make unban IP=203.0.113.10
	$(STACK) exec crowdsec cscli decisions delete --ip $(IP)

clean: ## Remove stopped containers and dangling images
	sudo podman container prune -f
	$(STACK) prune
