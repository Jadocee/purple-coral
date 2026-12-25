# shellcheck shell=bash
# Shared helpers for the host-side scripts. Sourced, never executed.

# Every substitution goes through scripts/render.sh, so firewall.sh and
# validate.sh cannot drift apart on what a variable means. Renders the named
# trees of config/templates into OUT. Exits non-zero when a template does not
# render, render.sh having said which and why. PERSONAL_PORTS, the ports the
# firewall admits the Pi to, comes from the stacks themselves.
#   render_trees ROOT OUT TREE...
render_trees() {
  local root="${1:?}" out="${2:?}" ports
  shift 2
  ports="$(published_ports)" || return 1
  RENDER_SRC="${root}/config/templates" RENDER_OUT="${out}" RENDER_TREES="$*" PERSONAL_PORTS="${ports}" \
    sh "${root}/scripts/render.sh"
}

# The stacks run rootless, as the account PUID names, in its own session:
# each service a unit Quadlet makes from the one tools/quadlet.py renders,
# its environment kept apart, and each unit with a network applying
# STACK_NETNS_NFT inside the account's network namespace as it starts
# (../tools/podman.sh).
# shellcheck disable=SC2034  # read by ../tools/podman.sh
STACK_PROJECT=personal STACK_ROOTLESS=1 STACK_ACCOUNT=personal STACK_ENV_DIR=/etc/selfhost-personal/env STACK_STATIC=1
# shellcheck disable=SC2034  # read by ../tools/podman.sh
STACK_NETNS_NFT=/etc/selfhost-personal/netns.nft
# The account's home, where its images and containers are kept: on the data
# disk where the VM has one (../tools/data-disk.sh).
# shellcheck disable=SC2034  # read by host-prep.sh and ../tools/data-disk.sh
STACK_HOME=/var/lib/selfhost-personal/podman
# shellcheck source=../../tools/host-lib.sh
source "${ROOT}/../tools/host-lib.sh" 2>/dev/null || {
  echo "tools/ is not checked out beside this directory, and the stacks run through it:" >&2
  echo "  git -C ${ROOT}/.. sparse-checkout add tools" >&2
  exit 1
}

# The TCP ports the stacks publish, comma-separated, from the model with
# COMPOSE_PROFILES as .env has it. Rootless Podman's published ports are the
# account's own listeners, so the Pi meets them in the input chain, and the
# firewall admits it to these and to nothing else.
published_ports() {
  python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --format json | python3 -I -c '
import json, sys
m = json.load(sys.stdin)
ports = sorted({int(p["published"]) for s in m["services"].values() for p in s.get("ports") or []
                if p.get("protocol", "tcp") == "tcp" and p.get("published")})
print(", ".join(map(str, ports)))'
}

# The address space of the stack's own networks, every PERSONAL_NETWORKS
# subnet inside it. One VM's kernel holds it, so it may repeat another VM's.
# 172.29.0.0/16 keeps it apart from the media VM's 172.30.0.0/16 all the
# same, so that an address read in a log or a rule says which VM it is. No LAN
# address may fall inside it: the account's namespace would route that
# address to a bridge rather than to the LAN.
# shellcheck disable=SC2034  # read by validate.sh
PERSONAL_RANGE=172.29.0.0/16

# The values render.sh writes into table inet personal as they stand, and nft
# -c takes a range or a second address where one belongs: another host
# admitted to every published port and to SSH, another resolver every
# container may reach. Their rules are in ../tools/vmfirewall.py and here, so
# validate.sh, which fails each line printed, and firewall.sh and
# proxmox-firewall.sh, which refuse to render while there is one, cannot
# drift apart. Reads the environment load_env exported. Prints one reason per
# line, and nothing when all four hold.
firewall_values() {
  STACK_TOOLS="${STACK_TOOLS}" RANGE="${PERSONAL_RANGE}" python3 -I -B -c '
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from vmfirewall import values
print("\n".join(values(os.environ, os.environ["RANGE"])))'
}

# The firewall Proxmox keeps around this VM, /etc/pve/firewall/<vmid>.fw on
# the host (docs/01-proxmox.md, section 6). The host enforces it at the VM's
# network device, where nothing the VM runs, root included, can rewrite it.
# The LAN this VM may open is the resolvers' 53 and the Pi's 443 and 3128,
# and the internet is the public IPv4 space, listed: Proxmox skips a rule it
# cannot parse, which then takes reach away and never grants it. An option it
# cannot parse falls back to its default, and policy_out's is ACCEPT, so the
# rules end in a drop each way as well as both policies saying so. IPv6 has
# no accept at all. Reads the environment load_env exported, once
# firewall_values passed. Prints the file on stdout, or the reason on stderr
# and fails on a value it cannot use.
proxmox_firewall() {
  STACK_TOOLS="${STACK_TOOLS}" python3 -I -B -c '
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from vmfirewall import proxmox
print(proxmox(os.environ, "VM_PERSONAL_HOST", "# the Pi: Traefik, Uptime Kuma and SSH", "Authentik through Traefik"))'
}

# The declared networks: name | subnet | dynamic range | internal | bridge |
# icc. Each is made in the account's Podman, so its bridge is in the
# account's network namespace, not the VM's.
#
# The bridge name is pinned because the table inside that namespace
# (config/templates/nftables/personal-netns.nft.tmpl) accepts and drops
# container traffic by interface name, and Podman's own podman<n> follows the
# order networks are made in. The dynamic range leaves the bottom of each
# subnet for fixed addresses, so no container Podman addresses itself can
# inherit one (PERSONAL_FIXED and PERSONAL_NAMED below). Names stay under 15
# characters, the kernel's limit: personal-ingress would be 16, hence the
# pers- prefix.
#
# None has a name service of its own. Podman's, aardvark-dns, would answer
# every lookup itself, from its own address, where the firewall cannot tell
# one container's from another's, and on an internal network it answers
# every name outside it as one that does not exist, Nametag's mail server and
# Ghostfolio's quotes among them. So each container asks DNS_SERVERS from its
# own address, which the namespace's table admits per network and address,
# and an app finds its backend by the backend's fixed address, named in its
# extra_hosts (PERSONAL_NAMED below).
#
# icc false is for the two networks that reach out of the VM, where nothing
# needs its neighbour: each container there talks to the Pi, the internet or
# its own backend network, never to the next app. Wallos serves php-fpm on
# 9000 to anything beside it, and a compromised linkding would otherwise be
# one hop from it. Podman has no such option, so the namespace's table drops
# the bridge's traffic to itself. The internal networks keep icc on: each
# joins an app to its own database or to the job that reads it.
#
# validate.sh compares this list with the stacks, with each network Podman
# holds and with both firewall templates. smoke.sh probes each by its class.
# shellcheck disable=SC2034  # read by every script that sources this file
PERSONAL_NETWORKS=(
  "personal_direct|172.29.1.0/24|172.29.1.128/25|false|pers-direct|false"
  "personal_ingress|172.29.2.0/24|172.29.2.128/25|false|pers-ingress|false"
  "personal_apps|172.29.3.0/24|172.29.3.128/25|true|pers-apps|true"
  "personal_folio|172.29.4.0/24|172.29.4.128/25|true|pers-folio|true"
  "personal_gym|172.29.6.0/24|172.29.6.128/25|true|pers-gym|true"
  "personal_inbox|172.29.7.0/24|172.29.7.128/25|true|pers-inbox|true"
  "personal_circle|172.29.8.0/24|172.29.8.128/25|true|pers-circle|true"
  "personal_nutrition|172.29.9.0/24|172.29.9.128/25|true|pers-nutrition|true"
  "personal_places|172.29.10.0/24|172.29.10.128/25|true|pers-places|true"
)

# The fixed addresses: service | network | address. Each is below its
# network's dynamic range, set by the service's ipv4_address, and named in
# config/templates/nftables/personal.nft.tmpl, where it keys an exception no
# other container may inherit:
#   actual, linkding, wallos, ghostfolio,  their single sign-on, the code
#   opengym-api                            exchange with Authentik on the
#                                          Pi's 443
#   nametag                                its single sign-on, and its mail:
#                                          SMTP submission on 465 and 587
#                                          and the DNS to find the server
#   dawarich                               its single sign-on
#   opennutrition                          openGym's server on its port,
#                                          and nothing else on personal_gym
#   inbox-zero                             Ollama, the media VM's model,
#                                          through Traefik on the Pi's 443
# validate.sh ties this list to the stacks and to the namespace's template
# both ways. An address the template names that no service fixes is an
# exception waiting for whichever container gets it next.
# shellcheck disable=SC2034  # read by validate.sh and smoke.sh
PERSONAL_FIXED=(
  "actual|personal_ingress|172.29.2.10"
  "linkding|personal_direct|172.29.1.11"
  "wallos|personal_direct|172.29.1.12"
  "ghostfolio|personal_direct|172.29.1.13"
  "nametag|personal_ingress|172.29.2.16"
  "opengym-api|personal_ingress|172.29.2.17"
  "dawarich|personal_ingress|172.29.2.18"
  "opennutrition|personal_gym|172.29.6.11"
  "inbox-zero|personal_direct|172.29.1.14"
)

# The backends, fixed below their networks' dynamic ranges so that each app
# finds its own by address, with no name service: service | network |
# address. Each app that uses one names it in its extra_hosts, as the stack
# names it. They key no exception in the firewall, which names none of them.
# validate.sh ties this list to the stacks, and each extra_hosts entry to it.
# shellcheck disable=SC2034  # read by validate.sh
PERSONAL_NAMED=(
  "actual|personal_apps|172.29.3.10"
  "ghostfolio-db|personal_folio|172.29.4.10"
  "ghostfolio-cache|personal_folio|172.29.4.11"
  "opengym-api|personal_gym|172.29.6.10"
  "inbox-zero-db|personal_inbox|172.29.7.10"
  "inbox-zero-cache|personal_inbox|172.29.7.11"
  "inbox-zero-kv|personal_inbox|172.29.7.12"
  "inbox-zero|personal_inbox|172.29.7.13"
  "nametag-db|personal_circle|172.29.8.10"
  "opennutrition-db|personal_nutrition|172.29.9.10"
  "dawarich-db|personal_places|172.29.10.10"
  "dawarich-cache|personal_places|172.29.10.11"
)

# Every Compose profile a service carries. validate.sh refuses any other name
# in COMPOSE_PROFILES, where a typo starts nothing and says nothing, and holds
# the invariants to the model with all of these on.
# shellcheck disable=SC2034  # read by validate.sh
KNOWN_PROFILES="gym inbox circle nutrition places bills jobs"

# The profiles whose services are never started by `up`: each is a one-shot
# that scripts/household.sh and its timer run once each time, as the
# account, with tools/podman.sh's stack_run. validate.sh refuses one in
# COMPOSE_PROFILES, where `up` would render the job a unit of its own, start
# it with no subcommand, and wait in vain for it to stay up.
# shellcheck disable=SC2034  # read by validate.sh
RUN_ONLY_PROFILES="jobs"

# The databases backup.sh dumps rather than tars, and restore.sh and its
# drill load: container | engine | user | database | dump name | profile.
# A database server whose profile is on, or that has none, and that is not
# running fails the backup: its data directory is excluded from the archive,
# so the archive would hold nothing of it. Postgres trusts its own socket,
# so no password reaches a command line on the host.
# shellcheck disable=SC2034  # read by backup.sh and restore.sh
PERSONAL_DATABASES=(
  "personal-ghostfolio-db|postgres|ghostfolio|ghostfolio|ghostfolio|"
  "personal-inbox-zero-db|postgres|inboxzero|inboxzero|inbox-zero|inbox"
  "personal-nametag-db|postgres|nametag|nametag|nametag|circle"
  "personal-opennutrition-db|postgres|opennutrition|opennutrition|opennutrition|nutrition"
  "personal-dawarich-db|postgres|dawarich|dawarich|dawarich|places"
)

# The trees every container expects to find, owned by PUID:PGID. Podman
# refuses a bind-mount source that does not exist, so host-prep.sh makes
# each. Each database's data directory is here too:
# it is dumped, never archived, so after a restore only host-prep.sh makes it
# again, and a database running as PUID cannot initialise one root owns.
# Prints one absolute path per line, a parent before what it holds. An
# optional app's only while its profile is on: an install of its own makes
# nothing while it is off. Dawarich looks into imports/watched every hour for
# files left there to import, and the job fails without the directory.
# validate.sh asks with every profile on.
personal_dirs() {
  local app
  for app in actual ghostfolio-db wallos opengym household household/feeds household/calendar; do
    printf '%s\n' "${CONFIG_ROOT}/${app}"
  done
  if profile_on inbox; then printf '%s\n' "${CONFIG_ROOT}/inbox-zero-db"; fi
  if profile_on circle; then
    printf '%s\n' "${CONFIG_ROOT}/nametag" "${CONFIG_ROOT}/nametag/photos" "${CONFIG_ROOT}/nametag-db"
  fi
  if profile_on nutrition; then
    printf '%s\n' "${CONFIG_ROOT}/opennutrition" "${CONFIG_ROOT}/opennutrition/uploads" "${CONFIG_ROOT}/opennutrition-db"
  fi
  if profile_on places; then
    printf '%s\n' "${CONFIG_ROOT}/dawarich" "${CONFIG_ROOT}/dawarich/storage" "${CONFIG_ROOT}/dawarich/tmp" \
      "${CONFIG_ROOT}/dawarich/tmp/imports" "${CONFIG_ROOT}/dawarich/tmp/imports/watched" \
      "${CONFIG_ROOT}/dawarich-db" "${CONFIG_ROOT}/dawarich-cache"
  fi
}

# The trees a container writes as an account other than the one it runs
# as, so as an ID other than PUID:PGID on the VM: dir under CONFIG_ROOT |
# uid:gid as the container sees them. Kept apart from personal_dirs, whose
# owner a restore and host-prep.sh impose, because handing these to PUID
# would lock their container out of its own state:
#   linkding   runs as root, which rootless Podman makes the stack's account
#              outside the container, and its bootstrap chowns its data to
#              www-data (33) at every start, as which uWSGI and the task
#              worker then write. The image reads no PUID (bootstrap.sh at
#              1.47.0), and its 33 is the account's subordinate ID 32 above
#              its first on the VM (tools/podman.sh, stack_mapped_id)
#   wallos/db and wallos/logos
#              Wallos runs as root the same way, and its startup.sh chowns
#              both to www-data at every start, as which PHP then writes. It
#              would renumber www-data to a PUID, which the stack leaves out:
#              www-data keeps its image's 82 (startup.sh at 6.2.0)
# host-prep.sh creates each at 0750 with the VM's owner, a parent before
# what it holds. A restore puts every file back with the owner it was
# archived with (tar --same-owner, and OWNERS for the SQLite snapshots),
# never a chown to PUID, then runs host-prep.sh, which puts each of these
# tops back.
# shellcheck disable=SC2034  # read by host-prep.sh and validate.sh
PERSONAL_IMAGE_OWNED=(
  "linkding|33:33"
  "wallos/db|82:82"
  "wallos/logos|82:82"
)

# COMPOSE_PROFILES with one profile added at the end (+NAME) or taken out
# (-NAME), the rest kept in their order: what make inbox, make circle, make
# nutrition and make places write to .env.
#   profiles_with +NAME|-NAME
profiles_with() {
  python3 -I - "${1:?+NAME or -NAME}" "${COMPOSE_PROFILES:-}" <<'PROFILES'
import sys
want, have = sys.argv[1], [p.strip() for p in sys.argv[2].split(",") if p.strip()]
name = want[1:]
have = [p for p in have if p != name] + ([name] if want.startswith("+") else [])
print(",".join(have))
PROFILES
}

# setup.sh's reload, for a script that has more to say once it is through. A 3
# is a reload that went on without what it has named, so the rest is still said,
# and the caller ends with that status.
reloaded=0
setup_reload() {
  "${ROOT}/scripts/setup.sh" --reload || reloaded=$?
  (( reloaded == 0 || reloaded == 3 )) || exit "${reloaded}"
}
