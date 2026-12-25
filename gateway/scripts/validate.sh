#!/usr/bin/env bash
# Pre-flight checks. Run before every change, not just the first.
#
# Everything here has either caught a real failure or enforces an invariant
# recorded in AGENTS.md. Do not disable a check to make a change pass. Change
# the check, and say why in AGENTS.md.
#
# Podman is asked to read, with one exception: where the socket proxy's image
# is already pulled, one short container runs from it, with no network and
# --rm, to hash the template the image carries.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
fail=0

# make setup and make reload pass --install: this host's .env and what it
# makes are checked, and a check that passes is not printed. The tests of
# the repository itself that need no .env, which CI runs on a release
# candidate, are left out. make validate runs everything.
INSTALL=0
[[ "${1:-}" == --install ]] && INSTALL=1

pass() { ((INSTALL)) || printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }

# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/trusted-admin.sh
source "${ROOT}/scripts/trusted-admin.sh"
load_env "${ROOT}/.env"
# Keys a .env made before them leaves out take .env.example's values, as the
# scripts that read them do (scripts/lib.sh, env_default), and are noted with
# the weekly reboot's check.
left_out=()
for key in WEEKLY_REBOOT ROUTER_REBOOT; do
  [[ -v "${key}" ]] || left_out+=("${key}")
  env_default "${ROOT}" "${key}"
done

# Without it every check below that reads YAML is a note, and the authentik
# and monitors steps fail at their first comparison.
if ! python3 -c 'import yaml' 2>/dev/null; then
  bad "PyYAML is missing: sudo apt install python3-yaml. The checks below that read YAML cannot run, and the authentik and monitors steps fail without it"
fi

# Every secret here is in .env. The env step makes it 600, but a restore
# decrypted with a redirect, or a copy, leaves it at the umask: readable by
# every local account, for the life of the install.
envmode="$(stat -L -c %a .env 2>/dev/null)"
if [[ -z "${envmode}" ]]; then
  bad "could not read the mode of .env"
elif (( 8#${envmode} & 8#077 )); then
  bad ".env is mode ${envmode}, so other local accounts can read every secret in it: chmod 600 .env"
else
  pass ".env is readable by its owner alone (mode ${envmode})"
fi

# Each OpenID client's secret, by the name access.yaml has the worker read it
# under, so a client added there is held to every rule below on its secret.
# The sso step fills in no name but those tools/sso-secret.py derives, so a
# client it leaves out would stop every install at the first check below.
mapfile -t oidc_secrets < <(sed -nE 's/^[[:space:]]+client_secret:[[:space:]]+!Env[[:space:]]+([A-Z0-9_]+)$/\1/p' \
                              config/static/authentik/blueprints/access.yaml)
derived="$(python3 - <<'PY'
import runpy
for clients in runpy.run_path("../tools/sso-secret.py")["CLIENTS"].values():
    print("\n".join(client.upper() + "_OIDC_CLIENT_SECRET" for client in clients))
PY
)"
if ((${#oidc_secrets[@]} == 0)); then
  bad "found no client_secret: !Env NAME in access.yaml, so no OpenID client's secret is checked: the pattern this check reads has changed"
elif underived="$(comm -3 <(printf '%s\n' "${oidc_secrets[@]}" | sort -u) <(sort -u <<<"${derived}") | tr -d '\t' | xargs)"; [[ -n "${underived}" ]]; then
  bad "access.yaml's OpenID clients and the ones ../tools/sso-secret.py derives secrets for differ on ${underived}: a client on one side alone has no secret made for it, or a secret nothing reads"
else
  pass "each of the ${#oidc_secrets[@]} OpenID clients' secrets is one the sso step derives from its VM's seed"
fi

required=(
  TZ DOMAIN ACME_EMAIL CF_DNS_API_TOKEN
  LAN_IF LAN_SUBNET PI_LAN_IP ROUTER_IP WG_SUBNET DOCKER_SUBNET ADMIN_SUBNET
  DMZ_VLAN_ID DMZ_IF DMZ_SUBNET DMZ_PI_IP
  SQUID_CACHE_MB SQUID_MAX_OBJECT_MB
  WG_HOST WG_PORT WG_ADMIN_PASSWORD
  CROWDSEC_BOUNCER_KEY CROWDSEC_FIREWALL_BOUNCER_KEY
  LOG_RETENTION_DAYS
  AUTHENTIK_SECRET_KEY PG_PASS AUTHENTIK_BOOTSTRAP_PASSWORD UPTIME_KUMA_PASSWORD
  "${oidc_secrets[@]}" SECURITY_CONTACT SECURITY_EXPIRES
)

# Tested against the FILE, not the environment: an exported value would
# otherwise satisfy this check while .env, the thing the stacks read, lacks
# it. The value is load_env's, from the key's last line, as the stacks' is too.
for var in "${required[@]}"; do
  if ! grep -qE "^${var}=" .env || [[ -z "${!var:-}" ]]; then
    bad "${var} is missing or empty in .env"
  fi
done
dupes="$(sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' .env | sort | uniq -d | tr '\n' ' ')"
if [[ -n "${dupes}" ]]; then
  bad ".env defines ${dupes% } more than once: the stacks and the scripts read the last line alone, so an earlier one changes nothing. Keep one"
fi

# Authentik's pin is stacks/identity.yaml's, as every other image's is.
authentik_pins="$(sed -nE 's#^[[:space:]]+image:[[:space:]]+ghcr\.io/goauthentik/server:([^@[:space:]]+).*#\1#p' \
                  stacks/identity.yaml | sort -u)"
if [[ -z "${authentik_pins}" || "${authentik_pins}" == *$'\n'* ]]; then
  bad "Authentik's server and worker run different pins, or stacks/identity.yaml names none: ${authentik_pins//$'\n'/, }"
else
  pass "Authentik's server and worker run one pin, ${authentik_pins}, which backup.sh records and restore.sh holds a dump to"
fi

# Every image pulled is pinned by its tag and by the digest of the index that
# tag named when it was chosen: the tag says which release, the digest that
# every host runs the same bytes of it, whatever the registry later does with
# the tag. An image built here, Uptime Kuma's, whose Dockerfile's upstream stage has both, has no registry and no digest.
undigested="$(grep -hE '^[[:space:]]+image:' stacks/*.yaml |
              sed -E 's/^[[:space:]]+image:[[:space:]]*//; s/[[:space:]]+#.*$//' |
              grep -vE '^gw-[a-z0-9-]+:' | grep -vE '@sha256:[0-9a-f]{64}$' | sort -u | xargs)"
if [[ -n "${undigested}" ]]; then
  bad "pulled with no digest: ${undigested}. Pin each as name:tag@sha256:<index digest>, as skopeo inspect --format '{{.Digest}}' docker://name:tag gives it"
else
  pass "every image pulled is pinned by its tag and its index digest"
fi

# The VMs on the LAN this gateway fronts or watches, each named by the address
# variable its own directory's .env shares with this one: the three it proxies
# to, and Renovate's, which serves nothing but runs what reads the registries,
# and so is dropped and refused as they are. Every check below that judges the
# VMs: the firewall's drops, the recovery tools' refusal, the address and
# range checks: reads this list, so a VM missing from it is one whose drops
# and refusals nobody proves, while every check still passes. Each VM_*_HOST
# that .env.example defines must therefore be here. dmz-setup.sh holds its own
# list, the VMs whose addresses it insists are dotted quads before it loads
# the drops that name them, since nft reads a leading zero as octal and
# resolves a name. One missing there is loaded unchecked.
vms=(VM_MEDIA_HOST VM_APPS_HOST VM_PERSONAL_HOST VM_RENOVATE_HOST)
vm_env=()
for var in "${vms[@]}"; do
  vm_env+=("${var}=${!var:-}")
done
example_vms="$(sed -n 's/^\(VM_[A-Z0-9_]*_HOST\)=.*/\1/p' .env.example 2>/dev/null | sort -u | xargs)"
listed_vms="$(printf '%s\n' "${vms[@]}" | sort -u | xargs)"
dmz_vms="$(sed -n 's/^[[:space:]]*for vm in \([A-Z0-9_ ]*\); do.*/\1/p' scripts/dmz-setup.sh 2>/dev/null |
           tr ' ' '\n' | sed '/^$/d' | sort -u | xargs)"
render_vms="$(sed -n 's/^for v in \(VM_[A-Z0-9_ ]*\); do.*/\1/p' scripts/render.sh 2>/dev/null |
              tr ' ' '\n' | sed '/^$/d' | sort -u | xargs)"
if [[ -z "${example_vms}" ]]; then
  bad ".env.example defines no VM_*_HOST, so which VMs the checks below must judge cannot be read from it"
elif [[ "${example_vms}" != "${listed_vms}" ]]; then
  bad "the VMs validate.sh judges (${listed_vms}) are not the ones .env.example defines (${example_vms}): a VM left out of either is one whose drops and refusals nothing proves"
elif [[ "${dmz_vms}" != "${listed_vms}" ]]; then
  bad "dmz-setup.sh checks ${dmz_vms:-no VM address} before loading the firewall, not ${listed_vms}: a VM it leaves out has its drop loaded with whatever nft makes of its address"
elif [[ "${render_vms}" != "${listed_vms}" ]]; then
  bad "render.sh derives VM_HOSTS and VM_CLIENT_IPS from ${render_vms:-no VM}, not ${listed_vms}: a VM it leaves out is in neither the firewall's vm_hosts nor recovery-refused"
else
  pass "validate.sh, dmz-setup.sh and render.sh's VM_HOSTS judge the same VMs .env.example defines: ${listed_vms}"
fi

# The Proxmox host, each VM and each of the DMZ's hosts, its guests too, are
# optional, so the Pi can be installed first and the Proxmox host set up later
# (docs/08-proxmox.md §13). An empty address leaves out what names it: its
# routes, monitors, tiles, its place in the firewall's vm_hosts and
# recovery-refused, and the parity with its directory. One that is set is held
# to an address by the checks below.
proxmox_absent=()
for var in PROXMOX_HOST "${vms[@]}" DMZ_WEB_HOST DMZ_API_HOST; do
  [[ -n "${!var:-}" ]] || proxmox_absent+=("${var}")
done
if ((${#proxmox_absent[@]} == 0)); then
  pass "the Proxmox host, every VM and both DMZ hosts have an address"
elif ((${#proxmox_absent[@]} == ${#vms[@]} + 3)); then
  note "no Proxmox host yet: PROXMOX_HOST, every VM_*_HOST and both DMZ hosts are empty, so nothing here routes to, watches or names one until each is set (docs/08-proxmox.md §13)"
else
  absent_list="$(printf '%s, ' "${proxmox_absent[@]}")"
  note "${absent_list%, } empty, so nothing here routes to, watches or names each until it is set (docs/08-proxmox.md §13)"
fi

# The host's own CA, as make proxmox-host stores it. Traefik trusts nobody
# through a transport whose CA it cannot read, so pve. would answer an error.
if [[ -n "${PROXMOX_CA:-}" ]]; then
  if ! command -v openssl >/dev/null; then
    note "openssl absent: whether PROXMOX_CA is a CA's certificate was not checked"
  elif ! grep -q 'CA:TRUE' < <(printf -- '-----BEGIN CERTIFICATE-----\n%s\n-----END CERTIFICATE-----\n' "${PROXMOX_CA}" |
         openssl x509 -noout -ext basicConstraints 2>/dev/null); then
    bad "PROXMOX_CA is not a CA's certificate, the Proxmox host's /etc/pve/pve-root-ca.pem without its BEGIN and END lines, on one line: make proxmox-host writes it again"
  fi
fi

# Renovate's tiles read its VM over SSH (docs/04-services.md, "Renovate on the
# dashboard"): with VM_RENOVATE_HOST set, the VM's host key, the one ssh
# trusts there, and this Pi's own key, which renovate-key.sh reads without
# ssh-keygen. Its public half must be the one the VM's .env gives
# renovate-status, where that checkout is beside this one with a .env.
renovate_dir="${RENOVATE_REPO:-${ROOT}/../renovate}"
renovate_public=""
if [[ -n "${RENOVATE_STATUS_KEY:-}" ]] && ! renovate_public="$(scripts/renovate-key.sh --show 2>&1)"; then
  bad "${renovate_public}: make renovate-key RENEW=1 makes one"
  renovate_public=""
fi
if [[ -n "${RENOVATE_HOST_KEY:-}" ]] &&
   [[ ! "${RENOVATE_HOST_KEY}" =~ ^ssh-mldsa44-ed25519\ AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVA[A-Za-z0-9+/]{1792}(\ [^[:space:]]+)?$ ]]; then
  bad "RENOVATE_HOST_KEY is not one host key of ML-DSA-44 with Ed25519, as the Renovate VM's /etc/ssh/ssh_host_mldsa44_ed25519_key.pub begins: ssh-mldsa44-ed25519 AAAA..."
fi
if [[ -z "${VM_RENOVATE_HOST:-}" ]]; then
  [[ -z "${RENOVATE_HOST_KEY:-}${RENOVATE_STATUS_KEY:-}" ]] ||
    note "RENOVATE_HOST_KEY or RENOVATE_STATUS_KEY is set and VM_RENOVATE_HOST is empty, so the dashboard reads no Renovate VM until it is set"
elif [[ -z "${RENOVATE_HOST_KEY:-}" || -z "${RENOVATE_STATUS_KEY:-}" ]]; then
  bad "VM_RENOVATE_HOST is set without RENOVATE_HOST_KEY and RENOVATE_STATUS_KEY, so the dashboard's Renovate tiles say not read: make renovate-key makes the second, and .env.example says where the first comes from"
elif [[ -n "${renovate_public}" ]]; then
  theirs="$( [[ -f "${renovate_dir}/.env" ]] && sed -n 's/^GATEWAY_STATUS_KEY=//p' "${renovate_dir}/.env" | tail -n 1)"
  their_host="$( [[ -f "${renovate_dir}/.env" ]] && sed -n 's/^VM_RENOVATE_HOST=//p' "${renovate_dir}/.env" | tail -n 1)"
  if [[ ! -f "${renovate_dir}/.env" ]]; then
    note "renovate/.env is not beside this checkout, so whether the Renovate VM holds this Pi's key is read by make smoke, from the tile, instead"
  elif [[ "$(cut -d' ' -f1,2 <<<"${theirs}")" != "$(cut -d' ' -f1,2 <<<"${renovate_public}")" ]]; then
    bad "renovate/.env's GATEWAY_STATUS_KEY is not RENOVATE_STATUS_KEY's public half, so the VM refuses this Pi: make renovate-key SHOW=1 prints the one to give it"
  elif [[ "${their_host}" != "${VM_RENOVATE_HOST}" ]]; then
    bad "VM_RENOVATE_HOST differs between this .env and renovate/'s: ${VM_RENOVATE_HOST} here, ${their_host:-nothing} there"
  else
    pass "the Renovate VM holds this Pi's key, and both .env files give it ${VM_RENOVATE_HOST}"
  fi
fi

# A value still as .env.example ships it is a placeholder, whatever it looks
# like: the example once carried a real-looking DOMAIN and WG_HOST that no
# pattern here matched, so an unedited copy passed and every peer configuration
# made from it dialled someone else's host.
placeholders=(DOMAIN ACME_EMAIL CF_DNS_API_TOKEN CF_DDNS_API_TOKEN WG_HOST WG_ADMIN_PASSWORD
              AUTHENTIK_SECRET_KEY PG_PASS CROWDSEC_BOUNCER_KEY CROWDSEC_FIREWALL_BOUNCER_KEY
              AUTHENTIK_BOOTSTRAP_PASSWORD "${oidc_secrets[@]}" UPTIME_KUMA_PASSWORD SECURITY_CONTACT
              EMAIL_ALIAS_DOMAIN EMAIL_FORWARD_TO CF_EMAIL_API_TOKEN EMAIL_SEND_FROM CF_EMAIL_SEND_TOKEN)
example_value() { grep -m1 -E "^${1}=" .env.example 2>/dev/null | cut -d= -f2-; }
# The reserved names only as a whole name or a parent of one, so a real zone
# such as counterexample.net is not taken for a placeholder.
looks_placeholder() {
  [[ "${1,,}" =~ (^|[.@])example\.(com|net|org)$ ]] && return 0
  case "${1,,}" in
    *generate-with*|*replace-with*|*cloudflare-scoped-token*) return 0 ;;
  esac
  return 1
}
for var in "${placeholders[@]}"; do
  example="$(example_value "${var}")"
  if [[ -n "${!var:-}" ]] && { looks_placeholder "${!var}" || [[ "${!var}" == "${example}" ]]; }; then
    bad "${var} still holds a placeholder"
  fi
done
# The comparison above catches an unedited copy of today's example. The
# patterns catch one made from an older example. So the example itself must
# ship only what the patterns recognise, or the second half stops working the
# day it is edited.
unrecognised=""
for var in "${placeholders[@]}"; do
  example="$(example_value "${var}")"
  [[ -z "${example}" ]] || looks_placeholder "${example}" || unrecognised+="${var} "
done
if [[ ! -f .env.example ]]; then
  bad ".env.example is missing, so an unedited copy of it cannot be recognised"
elif [[ -n "${unrecognised}" ]]; then
  bad ".env.example ships values the placeholder patterns do not recognise: ${unrecognised% }"
  printf '      use example.com, example.net or generate-with-… there, never a real name or secret\n'
fi

# DOMAIN is the private zone: AdGuard answers every name in it, and publicly
# it holds no address records at all. The WireGuard endpoint is the one name
# the internet must find, so a WG_HOST inside DOMAIN would need the public
# record the private zone exists not to have. The DDNS updater publishes the
# name as UTS #46 maps it (favonia 1.18.0, internal/domain/domain.go, as at
# 1.17.1, where it was observed): case folded, a full-width letter or dot made
# ASCII, a final dot or an empty final xn-- label dropped without a word, and
# leading or further final dots with a notice. So WG_HOST is held to labels of
# ASCII letters, digits and inner hyphens, a final dot at most, which the
# mapping changes only in case, and the test reads it folded.
wg_host="${WG_HOST:-}"; zone="${DOMAIN:-}"
if [[ -n "${wg_host}" ]] &&
   ! LC_ALL=C grep -qxE '([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)*[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.?' <<<"${wg_host}"; then
  bad "WG_HOST ${wg_host} is not a host name: labels of letters, digits and inner hyphens, none empty, a final dot at most. Write an IDN in its xn-- form"
fi
wg_host="$(sed 's/^\.*//; s/\.*$//' <<<"${wg_host,,}")"; zone="$(sed 's/^\.*//; s/\.*$//' <<<"${zone,,}")"
if [[ -n "${wg_host}" && -n "${zone}" && ( "${wg_host}" == "${zone}" || "${wg_host}" == *".${zone}" ) ]]; then
  bad "WG_HOST ${WG_HOST} is inside DOMAIN, the private zone, which publishes no records: give it a name in the public zone"
fi

if [[ -n "${CROWDSEC_BOUNCER_KEY:-}" &&
      "${CROWDSEC_BOUNCER_KEY:-}" == "${CROWDSEC_FIREWALL_BOUNCER_KEY:-}" ]]; then
  bad "CROWDSEC_BOUNCER_KEY and CROWDSEC_FIREWALL_BOUNCER_KEY must differ: one key per bouncer"
fi
# CrowdSec registers each key as the stacks interpolate it, '$' included, and
# bouncer-setup.sh holds each as load_env reads it, literally. Traefik's key
# file is rendered in config-render from the interpolated value, so
# bouncer-setup.sh finds the literal key refused and registers it in place of
# the one Traefik holds. The host bouncer's configuration is rendered on the
# host, literally, so it is refused until bouncer-setup.sh registers the literal
# key again. Even then the bouncer expands '$NAME' in it once more, from its
# own environment (csstring.StrictExpand in its Execute, at v0.0.36), and
# presents another key whenever that name is set there.
if [[ "${CROWDSEC_BOUNCER_KEY:-}" == *'$'* ]]; then
  bad "CROWDSEC_BOUNCER_KEY contains '\$': the stacks interpolate it into the key CrowdSec registers and the one Traefik reads, and load_env does not, so bouncer-setup.sh would register a key Traefik does not hold"
fi
if [[ "${CROWDSEC_FIREWALL_BOUNCER_KEY:-}" == *'$'* ]]; then
  bad "CROWDSEC_FIREWALL_BOUNCER_KEY contains '\$': the stacks interpolate it into the key CrowdSec registers, and the host bouncer expands it from its own environment"
fi
# Traefik's plugin checks its key against a header-token pattern when it builds
# the middleware (validateParamsAPIKey, configuration.go:401-407 at v1.8.5):
# letters, digits, space and ! # $ % & ' * + , - . / = ^ _ ` | ~, so ( ) : ; < >
# ? @ [ \ ] { } and '"' are refused. CrowdSec registers any string, so such a
# key is accepted by the LAPI while every router on chain-identity and
# chain-authenticated is left unbuilt, auth.DOMAIN and the outpost path
# included. The key is held to what openssl writes, narrower than that: '$'
# and quotes are kept out because the stacks rewrite them and load_env, which
# bouncer-setup.sh registers from, does not, and the rest with them. A '$' the
# plugin would take is left to the check above, which says what it does here.
csbkey="${CROWDSEC_BOUNCER_KEY:-}"
plugin_key=$'^[A-Za-z0-9 !#$%&\'*+,./=^_`|~-]*$'
if [[ -n "${csbkey}" && "${csbkey}" != generate-with* && ! "${csbkey}" =~ ^[A-Za-z0-9._~+/=-]+$ ]]; then
  if [[ ! "${csbkey}" =~ ${plugin_key} ]]; then
    bad "CROWDSEC_BOUNCER_KEY holds a character Traefik's CrowdSec plugin refuses, and the plugin takes auth.${DOMAIN:-DOMAIN} down with it: use A-Z a-z 0-9 . _ ~ + / = - alone (openssl rand -hex 32)"
  elif [[ "${csbkey}" != *'$'* ]]; then
    bad "CROWDSEC_BOUNCER_KEY must use only A-Z a-z 0-9 . _ ~ + / = - (openssl rand -hex 32): the plugin admits more, but this repository holds the key to what openssl writes, since the stacks rewrite '\$' and quotes and load_env does not"
  fi
fi

# wg-easy takes the password once, on its first start, and INIT bypasses the
# login form's own length rule, so a short one creates an account that can
# never log in. The form requires 12.
if [[ -n "${WG_ADMIN_PASSWORD:-}" && ${#WG_ADMIN_PASSWORD} -lt 12 ]]; then
  bad "WG_ADMIN_PASSWORD is ${#WG_ADMIN_PASSWORD} characters. Wg-easy's login requires at least 12"
fi
# The stacks interpolate '$' in .env (and read '$$' as '$'). load_env, which
# feeds wg-easy-config.sh and the check above, does not. No spelling containing
# '$' gives wg-easy and the script the same password, and the account is seeded
# only once.
if [[ "${WG_ADMIN_PASSWORD:-}" == *'$'* ]]; then
  bad "WG_ADMIN_PASSWORD contains '\$': the stacks interpolate it and load_env does not, so wg-easy and wg-easy-config.sh would get different passwords"
fi
# Authentik's key, its database password and the ACME token reach their
# containers as files secret-files.sh writes from load_env's reading of .env.
# Compose, which carried them until 2026-11-06, reads '$$' as '$' and expands
# any other '$' (observed on Compose 5.6.0), so a value with one reaches its
# file as other bytes than its container was given, and Postgres keeps the
# password its role was made with. What else the stacks read otherwise, the
# syntax check below fails in any key.
for var in AUTHENTIK_SECRET_KEY PG_PASS CF_DNS_API_TOKEN; do
  if [[ "${!var:-}" == *'$'* ]]; then
    bad "${var} contains '\$': Compose expanded it and its file holds it as written, so its container would be given another value than before. Give it a new one, as docs/secrets.md rotates it"
  fi
done
# Each OpenID client's secret crosses three parsers: the stacks into the worker,
# the blueprint into Authentik, and a form-encoded token request from the
# client, and must match its copy in the media or the personal VM's .env byte
# for byte, so each is kept to characters none of them treats specially. Each
# VM's seed reaches its .env the same way, by hand, so it is held to the same.
for var in "${oidc_secrets[@]}" PERSONAL_SSO_SEED MEDIA_SSO_SEED; do
  value="${!var:-}"
  if [[ -n "${value}" && "${value}" != generate-with* && ! "${value}" =~ ^[A-Za-z0-9._~-]{32,}$ ]]; then
    bad "${var} must be at least 32 of A-Z a-z 0-9 . _ ~ - (openssl rand -hex 32)"
  fi
done
# Read by Authentik on a database it has not set up, where empty would leave
# its initial-setup flow open to the first visitor. The admin account it makes
# is the one that administers everything else.
akpw="${AUTHENTIK_BOOTSTRAP_PASSWORD:-}"
if [[ -n "${akpw}" && ${#akpw} -lt 16 ]]; then
  bad "AUTHENTIK_BOOTSTRAP_PASSWORD is ${#akpw} characters. akadmin administers everything, so use at least 16"
fi
if [[ "${akpw}" == *'$'* ]]; then
  bad "AUTHENTIK_BOOTSTRAP_PASSWORD contains '\$': the stacks interpolate it, so akadmin's password would not be this value"
fi
# Uptime Kuma's admin password also seeds every push token. Kuma refuses one
# it rates too weak, which takes two kinds of character. The stacks never pass
# it on, but tools/quadlet.py reads every line of .env, as Compose did, and
# warns at each run about a '$' it cannot interpolate.
kumapw="${UPTIME_KUMA_PASSWORD:-}"
if [[ -n "${kumapw}" && ${#kumapw} -lt 16 ]]; then
  bad "UPTIME_KUMA_PASSWORD is ${#kumapw} characters. It seeds the push tokens too, so use at least 16"
fi
kinds=0
for class in '[a-z]' '[A-Z]' '[0-9]' '[^A-Za-z0-9]'; do
  [[ "${kumapw}" =~ ${class} ]] && kinds=$((kinds + 1))
done
if [[ -n "${kumapw}" && ${kinds} -lt 2 ]]; then
  bad "UPTIME_KUMA_PASSWORD uses one kind of character, which Uptime Kuma refuses as too weak"
fi
if [[ "${kumapw}" == *'$'* ]]; then
  bad "UPTIME_KUMA_PASSWORD contains '\$': tools/quadlet.py reads every line of .env and warns about it at every run"
fi
# Uptime Kuma watches a VM's optional service only while its profile is in
# that VM's variable here, each read for its own monitor group alone
# (uptime-kuma.sh). Absent, none of that VM's optional services is watched.
for pair in MEDIA_PROFILES:media APPS_PROFILES:apps PERSONAL_PROFILES:personal; do
  if ! grep -qE "^[[:space:]]*${pair%%:*}=" .env; then
    note "${pair%%:*} is not in .env, so Uptime Kuma watches no optional ${pair#*:} service: copy COMPOSE_PROFILES from ${pair#*:}/.env on that VM, or set it here and make vm-env carries it there"
  fi
done
# Sign in with Google, with Apple and with GitHub, each applied only while
# all of its values are set (sources.yaml), so a value left out switches its
# provider off without a word from Authentik. Each value crosses the worker's
# environment and a blueprint into Authentik, and each is held to the form
# its provider gives it: Apple's three IDs are joined by ';' into one field.
given=0
for var in GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET; do [[ -n "${!var:-}" ]] && given=$((given + 1)); done
if [[ ${given} -eq 1 ]]; then
  bad "Sign in with Google takes GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET together, and one is empty, so Authentik does not offer it: set the other, or empty both"
elif [[ ${given} -eq 2 ]]; then
  if [[ ! "${GOOGLE_CLIENT_ID}" =~ ^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$ ]]; then
    bad "GOOGLE_CLIENT_ID is not a Google client ID, which reads <digits>-<letters and digits>.apps.googleusercontent.com"
  elif [[ ! "${GOOGLE_CLIENT_SECRET}" =~ ^[A-Za-z0-9._~-]+$ ]]; then
    bad "GOOGLE_CLIENT_SECRET holds a character other than A-Z a-z 0-9 . _ ~ -, which no Google client secret does: copy it again from the client's page"
  else
    pass "Sign in with Google is configured: its client ID and secret are both set and well formed"
  fi
fi
given=0
for var in APPLE_SERVICES_ID APPLE_TEAM_ID APPLE_KEY_ID APPLE_PRIVATE_KEY; do [[ -n "${!var:-}" ]] && given=$((given + 1)); done
if [[ ${given} -gt 0 && ${given} -lt 4 ]]; then
  bad "Sign in with Apple takes APPLE_SERVICES_ID, APPLE_TEAM_ID, APPLE_KEY_ID and APPLE_PRIVATE_KEY together, and not all four are set, so Authentik does not offer it: set the rest, or empty them all"
elif [[ ${given} -eq 4 ]]; then
  apple_bad=0
  if [[ ! "${APPLE_SERVICES_ID}" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
    bad "APPLE_SERVICES_ID is not a Services ID, which reads as a domain reversed, such as com.example.auth"
    apple_bad=1
  fi
  for var in APPLE_TEAM_ID APPLE_KEY_ID; do
    if [[ ! "${!var}" =~ ^[A-Z0-9]{10}$ ]]; then
      bad "${var} is not ten capital letters and digits, as Apple's team and key IDs are"
      apple_bad=1
    fi
  done
  if [[ ! "${APPLE_PRIVATE_KEY}" =~ ^[A-Za-z0-9+/]+={0,2}$ ]]; then
    bad "APPLE_PRIVATE_KEY is not the .p8 file's lines between its BEGIN and END lines, joined into one"
    apple_bad=1
  elif command -v openssl >/dev/null &&
       ! grep -q prime256v1 < <(printf -- '-----BEGIN PRIVATE KEY-----\n%s\n-----END PRIVATE KEY-----\n' "${APPLE_PRIVATE_KEY}" |
         openssl pkey -pubout 2>/dev/null | openssl pkey -pubin -noout -text 2>/dev/null); then
    bad "APPLE_PRIVATE_KEY is not a P-256 private key, as a key for Sign in with Apple is: copy the .p8 file's lines between its BEGIN and END lines again"
    apple_bad=1
  fi
  [[ ${apple_bad} -eq 0 ]] && pass "Sign in with Apple is configured: its Services ID, team ID, key ID and P-256 key are all set and well formed"
fi
# An OAuth App's client ID is 20 letters and digits, 20 hex digits for an
# older app. A GitHub App's begins Iv, and asks for permissions where
# Authentik asks for scopes, so it is refused rather than half working.
given=0
for var in GITHUB_CLIENT_ID GITHUB_CLIENT_SECRET; do [[ -n "${!var:-}" ]] && given=$((given + 1)); done
if [[ ${given} -eq 1 ]]; then
  bad "Sign in with GitHub takes GITHUB_CLIENT_ID and GITHUB_CLIENT_SECRET together, and one is empty, so Authentik does not offer it: set the other, or empty both"
elif [[ ${given} -eq 2 ]]; then
  if [[ "${GITHUB_CLIENT_ID}" == Iv* ]]; then
    bad "GITHUB_CLIENT_ID is a GitHub App's, which begins Iv, and Sign in with GitHub takes an OAuth App's (docs/01-install.md, Sign in with Apple, Google or GitHub)"
  elif [[ ! "${GITHUB_CLIENT_ID}" =~ ^[A-Za-z0-9]{20}$ ]]; then
    bad "GITHUB_CLIENT_ID is not an OAuth App's client ID, which is 20 letters and digits"
  elif [[ ! "${GITHUB_CLIENT_SECRET}" =~ ^[A-Za-z0-9_]+$ ]]; then
    bad "GITHUB_CLIENT_SECRET holds a character other than A-Z a-z 0-9 _, which no GitHub client secret does: copy it again, or generate another on the OAuth App's page"
  else
    pass "Sign in with GitHub is configured: its client ID and secret are both set and well formed"
  fi
fi
# The same split for AdGuard's user names: the standby sync receives these
# through the stacks, while adguard-filters.sh, standby-sync.sh and smoke.sh
# read them literally. The sync tool exits 0 on a refused login, so the
# mismatch would be silent. Its passwords are files, which hold them as .env does.
for var in ADGUARD_USER STANDBY_ADGUARD_USER; do
  if [[ "${!var:-}" == *'$'* ]]; then
    bad "${var} contains '\$': the stacks interpolate it into the standby sync and load_env does not, so the sync and the scripts would log in with different values"
  fi
done
# The stacks read .env as Compose did (tools/quadlet.py), more than KEY=value,
# and load_env reads nothing else. A quoted value, whitespace around it or
# around '=', a ' #' comment after it, a carriage return or an 'export' in front
# is one value in every container and another, or none at all, in every script:
# the password wg-easy was seeded with and the one wg-easy-config.sh sends, a
# bouncer key the LAPI registered and the one the host bouncer presents. Each
# spelling was compared with Compose 5.1.1. '$' is checked above, for the
# variables where it bites.
if command -v python3 >/dev/null; then
  if ! envsyntax="$(python3 - .env 2>&1 <<'ENVPY'
import re, sys
out = []
for n, raw in enumerate(open(sys.argv[1], newline=""), 1):
    line = raw.rstrip("\n")
    if line.endswith("\r"):
        out.append("line %d ends in a carriage return (CRLF): the stacks drop it, the scripts keep it" % n)
        line = line[:-1]
    if re.match(r"\s*(#|$)", line):
        continue
    m = re.match(r"(\s*)(export\s+)?([A-Za-z_][A-Za-z0-9_]*)(\s*)=(.*)$", line)
    if not m:
        out.append("line %d is not KEY=value, so the scripts skip it" % n)
        continue
    lead, export, key, gap, value = m.groups()
    skipped = [why for wrong, why in ((lead, "is indented"), (export, "starts with 'export'"),
                                      (gap, "has a space before '='")) if wrong]
    if skipped:
        out.append("%s (line %d) %s: the stacks read it, the scripts skip the line"
                   % (key, n, " and ".join(skipped)))
    elif value[:1] in ('"', "'"):
        out.append("%s (line %d) is quoted: the stacks strip the quotes, the scripts keep them" % (key, n))
    elif value != value.strip():
        out.append("%s (line %d) has whitespace around its value: the stacks trim it, the scripts keep it" % (key, n))
    elif " #" in value:
        out.append("%s (line %d) has ' #' in it: the stacks read the rest as a comment, the scripts as the value" % (key, n))
print("\n".join(out) if out else "CLEAN")
ENVPY
)"; then
    bad "the .env syntax check did not run to completion: unverified, not passed:"
    printf '%s\n' "${envsyntax}" | sed 's/^/      /' | head -n 20
  elif [[ "${envsyntax}" == CLEAN ]]; then
    pass ".env is plain KEY=value throughout, so the stacks and the scripts read the same values"
  elif [[ -z "${envsyntax//[[:space:]]/}" ]]; then
    bad "the .env syntax check did not run to completion: unverified, not passed"
  else
    bad ".env has lines the stacks and the scripts read differently: write each as KEY=value, unquoted:"
    printf '%s\n' "${envsyntax}" | sed 's/^/      /'
  fi
else
  note "python3 absent: .env was not checked for lines the stacks and the scripts read differently"
fi

if grep -qE '^[[:space:]]*WG_PASSWORD_HASH=' .env; then
  note "WG_PASSWORD_HASH is still in .env: wg-easy 15 does not read it. WG_ADMIN_PASSWORD replaces it"
fi

if [[ -n "${LOG_REMOTE_URL:-}" && -z "${LOG_REMOTE_TOKEN:-}" ]] ||
   [[ -z "${LOG_REMOTE_URL:-}" && -n "${LOG_REMOTE_TOKEN:-}" ]]; then
  bad "LOG_REMOTE_URL and LOG_REMOTE_TOKEN must be set together or not at all"
elif [[ -n "${LOG_REMOTE_URL:-}" && "${LOG_REMOTE_URL,,}" != https://* ]]; then
  # The sink sends the token as a header on every batch, beside every access
  # log line and container log: internal names, client addresses and paths.
  bad "LOG_REMOTE_URL is not https: Vector would send LOG_REMOTE_TOKEN and every shipped log in clear"
fi

# Failover is one feature with two addresses. Half of it renders no keepalived
# and no standby rules, while the other half tells the router, the sync and
# every check that there is a standby.
FAILOVER=0
if [[ -n "${DNS_VIP:-}" && -n "${STANDBY_LAN_IP:-}" ]]; then
  FAILOVER=1
elif [[ -n "${DNS_VIP:-}" || -n "${STANDBY_LAN_IP:-}" ]]; then
  bad "DNS_VIP and STANDBY_LAN_IP must be set together or not at all: failover needs both"
else
  note "failover is off (DNS_VIP and STANDBY_LAN_IP are empty): the router advertises PI_LAN_IP, and nothing takes DNS over while AdGuard is down"
fi

# trusted_admin, what sshd and wg-easy's API on 51821 admit, is the whole LAN
# until TRUSTED_ADMIN_NARROW=1 narrows it to ADMIN_SUBNET (AGENTS.md §5).
# trusted-admin.sh derives its LAN half for every script that renders nftables,
# so the rendering below is what dmz-setup.sh would load, and the checks of the
# rendered set hold it to what the switch asks for. A second derivation would
# go unseen: render.sh fails a rendering that lacks the value, not one given it
# from somewhere else.
NARROW=0
[[ "${TRUSTED_ADMIN_NARROW:-}" == 1 ]] && NARROW=1
trusted_admin_lan 2>/dev/null ||
  bad "TRUSTED_ADMIN_NARROW is '${TRUSTED_ADMIN_NARROW}': 1 narrows trusted_admin to ADMIN_SUBNET, 0 or nothing leaves it the LAN, and dmz-setup.sh refuses the rest"
derived="$(grep -nE '\bTRUSTED_ADMIN_LAN(\+|:)?=|-v +TRUSTED_ADMIN_LAN\b' scripts/*.sh Makefile 2>/dev/null |
           grep -v '^scripts/trusted-admin\.sh:')"
if [[ -n "${derived}" ]]; then
  bad "TRUSTED_ADMIN_LAN is set outside scripts/trusted-admin.sh, so what renders there can differ from what dmz-setup.sh loads:"
  sed 's/^/      /' <<<"${derived}"
else
  pass "trusted_admin's LAN half is derived in scripts/trusted-admin.sh alone"
fi

# WG_ADMIN_SUBNET, the administrators' WireGuard devices, is admin-only's second
# range, and an address there is the credential chain-admin takes from a peer
# (AGENTS.md §5). wg-easy 15.5.0 gives each new peer the lowest free address
# from the second of WG_SUBNET (src/server/utils/ip.ts,
# nextIPFromUsedAddresses), so a range in its upper half is reached only once
# the lower half is full. Anywhere lower, the next household peer could be
# given an administrator's address. Empty, no peer administers.
admin_peers
if [[ -n "${WG_ADMIN_SUBNET:-}" ]]; then
  if wgadmin="$(WG_SUBNET="${WG_SUBNET:-}" WG_ADMIN_SUBNET="${WG_ADMIN_SUBNET}" python3 -c '
import ipaddress, os, re, sys
raw = os.environ["WG_ADMIN_SUBNET"]
try:
    wg = ipaddress.IPv4Network(os.environ["WG_SUBNET"], strict=False)
except ValueError:
    sys.exit(print("WG_SUBNET is not an IPv4 range, so WG_ADMIN_SUBNET cannot be judged"))
if not re.fullmatch(r"[0-9.]+/[0-9]{1,2}", raw):
    sys.exit(print("WG_ADMIN_SUBNET %r is not an IPv4 range written address/prefix" % raw))
try:
    net = ipaddress.IPv4Network(raw)
except ValueError as exc:
    sys.exit(print("WG_ADMIN_SUBNET %r is not a range: %s" % (raw, exc)))
half = wg.network_address + wg.num_addresses // 2
if not net.subnet_of(wg) or net == wg:
    print("WG_ADMIN_SUBNET %s is not a range strictly inside WG_SUBNET %s, the addresses peers are given" % (net, wg))
elif net.network_address < half:
    print("WG_ADMIN_SUBNET %s reaches below %s, the upper half of WG_SUBNET %s: wg-easy gives new peers the lowest "
          "free address, so a household peer could be given one of these" % (net, half, wg))
')" && [[ -z "${wgadmin}" ]]; then
    pass "WG_ADMIN_SUBNET ${WG_ADMIN_SUBNET} is in WG_SUBNET's upper half, which wg-easy fills last: peers there reach chain-admin, behind Authentik"
  else
    bad "${wgadmin:-the WG_ADMIN_SUBNET check did not run}"
  fi
else
  note "WG_ADMIN_SUBNET is empty: no WireGuard peer reaches chain-admin, so the *arrs, Proxmox, Dozzle and Kuma are administered from ADMIN_SUBNET alone"
fi

# Half a pair installs no sync timer, and the standby then serves whatever it
# was set up with while the operator believes it mirrors the Pi. The sync logs
# in to both AdGuards, so the standby's pair is useless without the Pi's.
if [[ -n "${STANDBY_ADGUARD_USER:-}" && -z "${STANDBY_ADGUARD_PASSWORD:-}" ]] ||
   [[ -z "${STANDBY_ADGUARD_USER:-}" && -n "${STANDBY_ADGUARD_PASSWORD:-}" ]]; then
  bad "STANDBY_ADGUARD_USER and STANDBY_ADGUARD_PASSWORD must be set together or not at all"
elif [[ -n "${STANDBY_ADGUARD_USER:-}" && -z "${STANDBY_LAN_IP:-}" ]]; then
  bad "STANDBY_ADGUARD_* is set but STANDBY_LAN_IP is empty: the sync has no standby to push to"
elif [[ -n "${STANDBY_ADGUARD_USER:-}" ]] &&
     [[ -z "${ADGUARD_USER:-}" || -z "${ADGUARD_PASSWORD:-}" ]]; then
  bad "STANDBY_ADGUARD_* is set but ADGUARD_USER/ADGUARD_PASSWORD are not: the sync reads"
  printf '      the Pi'"'"'s own AdGuard with them, so schedule.sh installs nothing\n'
fi
# The standby holds its own password, on a lesser box. The Pi's own must never
# be there with it.
if [[ -n "${STANDBY_ADGUARD_PASSWORD:-}" &&
      "${STANDBY_ADGUARD_PASSWORD}" == "${ADGUARD_PASSWORD:-}" ]]; then
  bad "STANDBY_ADGUARD_PASSWORD equals ADGUARD_PASSWORD: the standby holds its password, so reusing"
  printf '      it puts the Pi'"'"'s AdGuard login on the Zero\n'
fi

# The sync reaches the standby over HTTPS alone, trusting the certificate its
# adguard-setup.sh made and nothing else, so the file named here is the whole
# of that trust. A CA would admit whatever it signs for the standby's address,
# a second certificate would be trusted too, and a key has no business on
# this Pi. The sync reads the file as its image's USER 1001, not as root
# (adguardhome-sync v0.10.4 Dockerfile L61). Expiry fails every sync, which
# alerts. Here it is only a note, so a lapse on the optional standby never
# holds up this Pi's make up, restart or update.
sb_cert="${STANDBY_ADGUARD_CERT:-}"
if [[ -z "${STANDBY_ADGUARD_USER:-}" || -z "${STANDBY_LAN_IP:-}" ]]; then
  :
elif [[ -z "${sb_cert}" ]]; then
  bad "STANDBY_ADGUARD_CERT is unset: the sync reaches the standby only over HTTPS, trusting the"
  printf '      certificate its adguard-setup.sh made, tls/adguard.crt there (docs/07-standby.md §8)\n'
elif [[ "${sb_cert}" != /* ]]; then
  bad "STANDBY_ADGUARD_CERT is ${sb_cert}, not an absolute path: the stacks would resolve it from stacks/"
elif [[ ! -f "${sb_cert}" || ! -r "${sb_cert}" ]]; then
  bad "STANDBY_ADGUARD_CERT ${sb_cert} is missing or unreadable: copy tls/adguard.crt from the standby (docs/07-standby.md §8)"
elif sb_mode="$(stat -L -c %a "${sb_cert}")" && (( (8#${sb_mode} & 8#004) == 0 )); then
  bad "STANDBY_ADGUARD_CERT ${sb_cert} is mode ${sb_mode}, not readable by all: the sync reads it as uid 1001"
  printf '      in its container, not as root, and a public certificate needs no secrecy: chmod 644 it\n'
elif ! command -v openssl >/dev/null; then
  note "openssl absent: STANDBY_ADGUARD_CERT was not checked, so the sync's trust in the standby is unverified"
else
  sb_certs="$(grep -c -- '-----BEGIN CERTIFICATE-----' "${sb_cert}")"
  sb_names="$(openssl x509 -in "${sb_cert}" -noout -ext subjectAltName 2>/dev/null |
              grep -oE '(IP Address|DNS|email|URI):[^, ]+' | tr '\n' ' ')"
  sb_names="${sb_names% }"
  if grep -q -- 'PRIVATE KEY-----' "${sb_cert}"; then
    bad "STANDBY_ADGUARD_CERT ${sb_cert} holds a private key, only the standby's certificate belongs"
    printf '      on this Pi: delete the file and copy tls/adguard.crt alone\n'
  elif [[ "${sb_certs}" == 0 ]]; then
    bad "STANDBY_ADGUARD_CERT ${sb_cert} holds no PEM certificate: it is empty, DER or another PEM type,"
    printf '      and the sync would trust nothing: copy tls/adguard.crt from the standby as it is\n'
  elif [[ "${sb_certs}" != 1 ]]; then
    bad "STANDBY_ADGUARD_CERT holds ${sb_certs} certificates, not one: the sync would trust each of them"
  elif ! openssl x509 -in "${sb_cert}" -noout 2>/dev/null; then
    bad "STANDBY_ADGUARD_CERT ${sb_cert} is not a certificate openssl can read"
  elif grep -q 'CA:TRUE' < <(openssl x509 -in "${sb_cert}" -noout -ext basicConstraints 2>/dev/null); then
    bad "STANDBY_ADGUARD_CERT is a CA certificate: the sync would trust anything it signs for ${STANDBY_LAN_IP}"
  elif [[ "${sb_names}" != "IP Address:${STANDBY_LAN_IP}" ]]; then
    bad "STANDBY_ADGUARD_CERT names ${sb_names:-nothing}, not IP Address:${STANDBY_LAN_IP} alone. It is"
    printf '      not the certificate the standby'"'"'s adguard-setup.sh makes for STANDBY_LAN_IP\n'
  else
    sb_end="$(openssl x509 -in "${sb_cert}" -noout -enddate 2>/dev/null | cut -d= -f2)"
    sb_fp="$(openssl x509 -in "${sb_cert}" -noout -fingerprint -sha256 2>/dev/null | cut -d= -f2)"
    if ! openssl x509 -in "${sb_cert}" -noout -checkend 0 >/dev/null 2>&1; then
      note "the standby's certificate expired on ${sb_end}, so every sync fails until make adguard on the"
      printf '      standby makes a new one and its tls/adguard.crt is copied to %s (docs/07-standby.md §9.6)\n' "${sb_cert}"
    else
      pass "STANDBY_ADGUARD_CERT is one certificate, for ${STANDBY_LAN_IP} alone, with no key, until ${sb_end}. SHA-256: ${sb_fp}"
      if ! openssl x509 -in "${sb_cert}" -noout -checkend $((30 * 86400)) >/dev/null 2>&1; then
        note "the standby's certificate expires within 30 days: make adguard on the standby renews it, then copy tls/adguard.crt here"
      fi
    fi
  fi
fi

# The stacks read COMPOSE_PROFILES from .env, as Compose did, and make up starts
# what it names. Never the standby sync, which would run as a long-lived service
# outside its timer and its checks. The DDNS updater is the one profile .env
# names, and only together with its token: the profile alone starts it with
# none, and the token alone starts nothing. Read from the file as the stacks
# read it, the last line winning and an export prefix allowed, which load_env
# skips.
ddns_profile=0
compose_profiles="$(grep -E '^[[:space:]]*(export[[:space:]]+)?COMPOSE_PROFILES[[:space:]]*=' .env | tail -n1)"
IFS=',' read -ra listed <<<"${compose_profiles#*=}"
for profile in "${listed[@]}"; do
  profile="${profile//[[:space:]]/}"
  case "${profile}" in
    "") ;;
    ddns) ddns_profile=1 ;;
    standby-sync)
      bad "COMPOSE_PROFILES names standby-sync: 'make up' would start the standby sync, which runs"
      printf '      only from gateway-standby-sync.timer through scripts/standby-sync.sh\n' ;;
    *) bad "COMPOSE_PROFILES names ${profile}, which is not ddns, the one profile .env may name here" ;;
  esac
done
# The updater's token is its own, scoped to WG_HOST's zone. The ACME token
# edits the private zone. Shared, either container could rewrite the other's
# zone, and revoking one would stop both.
ddns_token="${CF_DDNS_API_TOKEN:-}"
if [[ -n "${ddns_token}" && "${ddns_token}" == "${CF_DNS_API_TOKEN:-}" ]]; then
  bad "CF_DDNS_API_TOKEN equals CF_DNS_API_TOKEN: the DDNS updater needs a token of its own, on WG_HOST's zone alone"
fi
if [[ -n "${ddns_token}" && ${ddns_profile} -eq 0 ]]; then
  bad "CF_DDNS_API_TOKEN is set but COMPOSE_PROFILES does not name ddns: 'make up' would not start the updater"
elif [[ -z "${ddns_token}" && ${ddns_profile} -eq 1 ]]; then
  bad "COMPOSE_PROFILES names ddns but CF_DDNS_API_TOKEN is empty: the updater would start with no token"
fi

# The email aliases (../tools/email-aliases.py). Their token is a third
# Cloudflare token, on EMAIL_ALIAS_DOMAIN's zone and its account's addresses
# alone, so revoking it costs neither the certificates nor WG_HOST's record.
# The mailbox lies outside the domain, or Cloudflare would forward its mail back
# to itself. Whether the domain is a zone the token sees, Cloudflare alone can
# say, and make email asks it.
alias_domain="${EMAIL_ALIAS_DOMAIN:-}"
alias_domain="${alias_domain,,}"
alias_domain="${alias_domain%.}"
alias_mailbox="${EMAIL_FORWARD_TO:-}"
alias_mailbox="${alias_mailbox,,}"
email_token="${CF_EMAIL_API_TOKEN:-}"
domain_shape='^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.])+[a-z]([a-z0-9-]{0,61}[a-z0-9])?$'
mailbox_shape='^[^@[:space:],;<>]{1,64}@([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.])+[a-z]([a-z0-9-]{0,61}[a-z0-9])?$'
if [[ -z "${alias_domain}" ]]; then
  if [[ -n "${alias_mailbox}" || -n "${email_token}" ]]; then
    bad "EMAIL_ALIAS_DOMAIN is empty, so EMAIL_FORWARD_TO and CF_EMAIL_API_TOKEN do nothing: set it to turn the email aliases on, or empty both"
  else
    pass "the email aliases are off: EMAIL_ALIAS_DOMAIN is empty"
  fi
else
  email_ok=1
  if [[ ! "${alias_domain}" =~ ${domain_shape} ]]; then
    bad "EMAIL_ALIAS_DOMAIN is not a domain name: it is a zone's own name on Cloudflare, such as DOMAIN's or WG_HOST's"
    email_ok=0
  fi
  if [[ ! "${alias_mailbox}" =~ ${mailbox_shape} ]]; then
    bad "EMAIL_FORWARD_TO is not one mailbox's address, which every email alias forwards to"
    email_ok=0
  elif [[ "${alias_mailbox#*@}" == "${alias_domain}" || "${alias_mailbox#*@}" == *".${alias_domain}" ]]; then
    bad "EMAIL_FORWARD_TO is at EMAIL_ALIAS_DOMAIN, so Cloudflare would forward its mail back to itself: give a mailbox elsewhere"
    email_ok=0
  fi
  case "${EMAIL_CATCH_ALL:-}" in
    forward|drop|reject) ;;
    *) bad "EMAIL_CATCH_ALL is '${EMAIL_CATCH_ALL:-}', not forward, drop or reject (.env.example says what each does)"
       email_ok=0 ;;
  esac
  if [[ -z "${email_token}" || "${email_token}" =~ [[:space:]] ]]; then
    bad "CF_EMAIL_API_TOKEN is empty or holds a space while EMAIL_ALIAS_DOMAIN is set: make one as docs/secrets.md says"
    email_ok=0
  elif [[ "${email_token}" == "${CF_DNS_API_TOKEN:-}" || "${email_token}" == "${CF_DDNS_API_TOKEN:-}" ]]; then
    bad "CF_EMAIL_API_TOKEN equals another Cloudflare token in .env: the email aliases need one of their own, on EMAIL_ALIAS_DOMAIN's zone alone"
    email_ok=0
  fi
  (( email_ok == 0 )) ||
    pass "the email aliases at ${alias_domain} have a mailbox outside it, a catch-all and a token of their own, which make email keeps Cloudflare to"
fi

# Password recovery by email (docs/decisions.md, Password recovery by email
# through Cloudflare). Authentik sends from an address at the aliases' domain,
# which Cloudflare signs for and whose replies an alias forwards, through
# Cloudflare's relay with a fourth token as its password. That token lives in
# a file Authentik's worker reads, so it holds Email Sending alone and is
# never one of the others.
send_from="${EMAIL_SEND_FROM:-}"
send_from="${send_from,,}"
send_token="${CF_EMAIL_SEND_TOKEN:-}"
if [[ -z "${send_from}" ]]; then
  if [[ -n "${send_token}" ]]; then
    bad "CF_EMAIL_SEND_TOKEN is set while EMAIL_SEND_FROM is empty, so it does nothing: set EMAIL_SEND_FROM to turn password recovery on, or empty the token"
  else
    pass "password recovery by email is off: EMAIL_SEND_FROM is empty"
  fi
else
  send_ok=1
  send_local="${send_from%%@*}"
  if [[ -z "${alias_domain}" ]]; then
    bad "EMAIL_SEND_FROM is set while EMAIL_ALIAS_DOMAIN is empty: Authentik sends from the aliases' domain, so turn them on as well, or empty it"
    send_ok=0
  elif [[ "${send_from#*@}" != "${alias_domain}" || ! "${send_local}" =~ ^[a-z0-9]([a-z0-9._+-]{0,62}[a-z0-9])?$ || "${send_local}" == *..* ]]; then
    bad "EMAIL_SEND_FROM is not an address at EMAIL_ALIAS_DOMAIN, such as recovery at that domain: Cloudflare sends for that domain alone"
    send_ok=0
  fi
  if [[ -z "${send_token}" || "${send_token}" =~ [[:space:]] ]]; then
    bad "CF_EMAIL_SEND_TOKEN is empty or holds a space while EMAIL_SEND_FROM is set: make one as docs/secrets.md says"
    send_ok=0
  elif [[ "${send_token}" == "${email_token}" || "${send_token}" == "${CF_DNS_API_TOKEN:-}" || "${send_token}" == "${CF_DDNS_API_TOKEN:-}" ]]; then
    bad "CF_EMAIL_SEND_TOKEN equals another Cloudflare token in .env: Authentik's worker holds it, so it needs one of its own, with Email Sending alone"
    send_ok=0
  fi
  (( send_ok == 0 )) ||
    pass "password recovery mails from ${send_from} through Cloudflare, with a token of its own, which make email keeps Email Sending to"
fi
# smtplib verifies no certificate unless it is given a context.
if [[ -n "$(grep -hE 'SMTP_SSL\(|\.starttls\(' "${ROOT}"/scripts/*.sh | grep -v 'context=ssl.create_default_context()')" ]]; then
  bad "a script reaches a mail server without ssl.create_default_context(), so it would send CF_EMAIL_SEND_TOKEN to whatever answers for Cloudflare's relay"
fi

if [[ ! "${LOG_RETENTION_DAYS:-}" =~ ^[0-9]+$ ]]; then
  bad "LOG_RETENTION_DAYS must be a whole number of days"
fi

# Squid evicts an object it cannot fit, so a limit at or above the cache size
# means the largest downloads are fetched every time and never stored.
if [[ "${SQUID_CACHE_MB:-}" =~ ^[0-9]+$ && "${SQUID_MAX_OBJECT_MB:-}" =~ ^[0-9]+$ ]]; then
  if (( SQUID_MAX_OBJECT_MB * 4 > SQUID_CACHE_MB )); then
    bad "SQUID_MAX_OBJECT_MB (${SQUID_MAX_OBJECT_MB}) should be at most a quarter of SQUID_CACHE_MB (${SQUID_CACHE_MB})"
  fi
else
  bad "SQUID_CACHE_MB and SQUID_MAX_OBJECT_MB must be whole numbers of megabytes"
fi

# ---------------------------------------------------------------------------
# PI_LAN_IP and ROUTER_IP are what 12-lan.network is written from. A gateway
# outside the /24 is one the kernel will not route through: SSH from the LAN
# still answers, so the change looks fine, while the Pi has lost everything
# beyond the LAN and the next image pull fails on its first lookup of the
# registry. dmz-setup.sh refuses one too. This says so before anything runs.
#
# DNS_VIP and STANDBY_LAN_IP, when failover is configured. Both are layer-2
# neighbours of every client, so a collision with a host that already exists
# is an ARP fight, not an error, and the router's DHCP pool cannot be read from
# here: docs/05-router.md excludes them from it. What can be proved is proved:
# that they are real, distinct LAN addresses outside the ranges that carry
# trust of their own.
# ---------------------------------------------------------------------------
if ! addrs="$(LAN_SUBNET="${LAN_SUBNET:-}" DNS_VIP="${DNS_VIP:-}" STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" \
               PI_LAN_IP="${PI_LAN_IP:-}" ROUTER_IP="${ROUTER_IP:-}" PROXMOX_HOST="${PROXMOX_HOST:-}" \
               ADMIN_SUBNET="${ADMIN_SUBNET:-}" DMZ_SUBNET="${DMZ_SUBNET:-}" \
               WG_SUBNET="${WG_SUBNET:-}" DOCKER_SUBNET="${DOCKER_SUBNET:-}" NARROW="${NARROW}" \
               IOT_SUBNET="${IOT_SUBNET:-}" WORK_SUBNET="${WORK_SUBNET:-}" env "${vm_env[@]}" VMS="${vms[*]}" python3 - <<'ADDRPY'
import ipaddress, os, re

env = os.environ
out = []

def network(name):
    try:
        return ipaddress.ip_network(env.get(name, ""), strict=False)
    except ValueError:
        return None

lan = network("LAN_SUBNET")
if lan is None:
    out.append("FAIL LAN_SUBNET %r is not a network" % env.get("LAN_SUBNET", ""))
elif lan.version != 4 or lan.prefixlen != 24:
    # 12-lan.network gives PI_LAN_IP a /24 and keepalived adds DNS_VIP as a /24.
    # Only inside the interface's own prefix is the VIP a secondary address,
    # which is what keeps it from becoming this Pi's source address.
    out.append("FAIL LAN_SUBNET is %s, not a /24: 12-lan.network and keepalived.conf write /24 "
               "for PI_LAN_IP and DNS_VIP, and the VIP is a secondary only inside that prefix" % lan)
    lan = None

vms = tuple(env["VMS"].split())
others = ("PI_LAN_IP", "ROUTER_IP", "PROXMOX_HOST") + vms
admin, dmz = network("ADMIN_SUBNET"), network("DMZ_SUBNET")

def same(a, b):
    try:
        return ipaddress.ip_address(a) == ipaddress.ip_address(b)
    except ValueError:
        return a == b

for name in ("PI_LAN_IP", "ROUTER_IP"):
    raw = env.get(name, "")
    try:
        addr = ipaddress.ip_address(raw)
    except ValueError:
        out.append("FAIL %s %r is not an address" % (name, raw))
        continue
    if addr.version != 4:
        out.append("FAIL %s is %s: IPv6 is disabled end to end (AGENTS.md 7.2)" % (name, addr))
    elif lan is not None and (addr not in lan or addr in (lan.network_address, lan.broadcast_address)):
        out.append("FAIL %s %s is not a host on LAN_SUBNET %s: 12-lan.network gives this Pi "
                   "PI_LAN_IP/24 and routes through ROUTER_IP, so both must be on that /24" % (name, addr, lan))

if env.get("PI_LAN_IP") and same(env["PI_LAN_IP"], env.get("ROUTER_IP", "")):
    out.append("FAIL PI_LAN_IP and ROUTER_IP are the same address: the Pi would be its own gateway")

for name in ("DNS_VIP", "STANDBY_LAN_IP"):
    raw = env.get(name, "")
    if not raw:
        continue
    try:
        addr = ipaddress.ip_address(raw)
    except ValueError:
        out.append("FAIL %s %r is not an address" % (name, raw))
        continue
    if addr.version != 4:
        out.append("FAIL %s is %s: IPv6 is disabled end to end (AGENTS.md 7.2)" % (name, addr))
        continue
    if lan is not None:
        if addr not in lan:
            out.append("FAIL %s %s is outside LAN_SUBNET %s: clients must reach it on the link, "
                       "with no router in the path" % (name, addr, lan))
        elif addr in (lan.network_address, lan.broadcast_address):
            out.append("FAIL %s %s is the network or broadcast address of %s" % (name, addr, lan))
    for other in others:
        if env.get(other) and same(raw, env[other]):
            out.append("FAIL %s is the same address as %s (%s): two hosts answering ARP for one "
                       "address is an outage, not an error" % (name, other, raw))
    if admin is not None and addr in admin:
        out.append("FAIL %s %s is inside ADMIN_SUBNET %s: membership of that range is the credential "
                   "chain-admin accepts, and neither node is an administrator" % (name, addr, admin))
    if dmz is not None and addr in dmz:
        out.append("FAIL %s %s is inside DMZ_SUBNET %s" % (name, addr, dmz))

# gateway.nft drops the VMs from sshd and wg-easy's API by address, and nft
# reads a leading zero as octal and resolves a name (nftables 1.0.9, observed:
# 192.168.0.022 loads as 192.168.0.18), so the drop would fall on another host.
#
# Each is a host on the LAN with an address of its own, too. gateway.nft drops
# a VM as a sender on LAN_IF, recovery-refused tells it from the rest of the
# LAN by address, and a VM's sign-ins reach Authentik through lan-only, so a
# VM elsewhere is judged by rules that never meet its traffic. The sibling
# checks below find each VM's routes and monitors by its address alone, so two
# VMs on one address would each be judged against the other's checkout,
# besides fighting over ARP with each other or with the Pi, the router or
# Proxmox.
for name in vms:
    raw = env.get(name, "")
    # Not there yet (docs/08-proxmox.md §13): nothing names it.
    if not raw:
        continue
    try:
        addr = ipaddress.ip_address(raw)
    except ValueError:
        out.append("FAIL %s %r is not an address: gateway.nft drops that VM from sshd and wg-easy's API by it, "
                   "and nft would read it as another host" % (name, raw))
        continue
    if addr.version != 4:
        out.append("FAIL %s is %s: IPv6 is disabled end to end (AGENTS.md 7.2)" % (name, addr))
    elif lan is not None and (addr not in lan or addr in (lan.network_address, lan.broadcast_address)):
        out.append("FAIL %s %s is not a host on LAN_SUBNET %s: the firewall's drops, recovery-refused and "
                   "lan-only meet a VM there and nowhere else" % (name, addr, lan))
    for other in others[:others.index(name)]:
        if env.get(other) and same(raw, env[other]):
            out.append("FAIL %s is the same address as %s (%s), each VM needs its own, or the checks that tell "
                       "the VMs apart by address judge one against another's repository, and two hosts answer "
                       "ARP for it" % (name, other, raw))

# Narrowed, trusted_admin is ADMIN_SUBNET alone: an ADMIN_SUBNET apart from the
# LAN shuts every LAN address out of sshd, and one holding the whole LAN
# narrows nothing.
if env["NARROW"] == "1":
    if admin is None or admin.version != 4:
        out.append("FAIL TRUSTED_ADMIN_NARROW=1 narrows sshd and wg-easy's API to ADMIN_SUBNET %r, which is "
                   "not an IPv4 network" % env.get("ADMIN_SUBNET", ""))
    elif lan is not None and admin.supernet_of(lan):
        out.append("FAIL TRUSTED_ADMIN_NARROW=1 with ADMIN_SUBNET %s, which holds the whole of LAN_SUBNET %s, "
                   "narrows nothing" % (admin, lan))
    elif lan is not None and not admin.subnet_of(lan):
        out.append("FAIL TRUSTED_ADMIN_NARROW=1 narrows sshd and wg-easy's API to ADMIN_SUBNET %s, outside "
                   "LAN_SUBNET %s, so no LAN address would reach either" % (admin, lan))

if env.get("DNS_VIP") and same(env["DNS_VIP"], env.get("STANDBY_LAN_IP", "")):
    out.append("FAIL DNS_VIP and STANDBY_LAN_IP are the same address: the standby needs its own, "
               "or it can never hand the VIP back")

# Each segment is a trust class of its own, matched by address everywhere: the
# allowlists, the CrowdSec whitelist, Squid's ACLs, the firewall's sets. Two
# that overlap put one segment's hosts inside the other's grants: a DMZ host
# inside lan-only, or the DMZ's container grants admitting it to LAN hosts.
segments = {}
for name in ("LAN_SUBNET", "WG_SUBNET", "DMZ_SUBNET", "DOCKER_SUBNET"):
    net = network(name)
    if net is None or net.version != 4:
        out.append("FAIL %s %r is not an IPv4 network" % (name, env.get(name, "")))
    else:
        segments[name] = net
# The IoT network and the work network, when there are, are segments like the
# others: iot.nft drops the first by its range from everything the Pi
# forwards but AdGuard, and AdGuard's rules and client name the second by
# its, so a range that is not the router's segment confines or excuses the
# wrong hosts. Python and nft read each alike only as plain dotted quads,
# which ip_network insists on.
for name, example, reader, room in (
        ("IOT_SUBNET", "192.168.30.0/24", "iot.nft drops the IoT network by it", "an appliance"),
        ("WORK_SUBNET", "192.168.40.0/24", "AdGuard's rules and client name the work network by it",
         "a work device")):
    value = env.get(name, "")
    if not value:
        continue
    try:
        net = ipaddress.ip_network(value)
    except ValueError:
        out.append("FAIL %s %r is not a network with its host bits clear, such as %s: %s"
                   % (name, value, example, reader))
        continue
    rfc1918 = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
    if net.version != 4:
        out.append("FAIL %s is %s: IPv6 is disabled end to end (AGENTS.md 7.2)" % (name, net))
    elif not any(net.subnet_of(r) for r in rfc1918):
        out.append("FAIL %s %s is not inside 10.0.0.0/8, 172.16.0.0/12 or 192.168.0.0/16: the "
                   "router's segment is private, and a public range is somebody's internet" % (name, net))
    elif net.prefixlen > 30:
        out.append("FAIL %s %s holds no room for the router, an access point and %s" % (name, net, room))
    else:
        segments[name] = net
names = sorted(segments)
for i, a in enumerate(names):
    for b in names[i + 1:]:
        if segments[a].overlaps(segments[b]):
            out.append("FAIL %s %s overlaps %s %s, each is a trust class matched by address, and "
                       "one inside the other inherits its grants" % (a, segments[a], b, segments[b]))

# DOCKER_SUBNET is what Squid's internal_dst deny, the firewall's docker_nets
# and the CrowdSec whitelist call "the containers", and host-prep.sh fixes the
# networks themselves. A network outside it is a container Squid proxies to by
# address, past every chain.
docker = segments.get("DOCKER_SUBNET")
block = re.search(r"^NETWORKS=\((.*?)^\)", open("scripts/host-prep.sh").read(), re.S | re.M)
rows = [l.strip().strip('"').split("|") for l in (block.group(1).splitlines() if block else [])]
rows = [r for r in rows if len(r) == 5]
if not rows:
    out.append("FAIL could not read the networks from host-prep.sh's NETWORKS")
for name, subnet, _, _, _ in rows:
    try:
        net = ipaddress.ip_network(subnet)
    except ValueError:
        out.append("FAIL host-prep.sh gives %s the subnet %r, which is not a network" % (name, subnet))
        continue
    if docker is not None and not (net.version == docker.version and net.subnet_of(docker)):
        out.append("FAIL host-prep.sh puts %s on %s, outside DOCKER_SUBNET %s: Squid's internal_dst deny "
                   "and the firewall's docker_nets miss its containers" % (name, net, docker))

print("\n".join(out + ["DONE"]))
ADDRPY
  )" || [[ "${addrs}" != *DONE ]]; then
  addrs="FAIL the LAN address check did not run to completion: unverified, not passed"
else
  addrs="${addrs%DONE}"
fi
if [[ -z "${addrs//[[:space:]]/}" && ${FAILOVER} -eq 1 ]]; then
  pass "PI_LAN_IP, ROUTER_IP and the VMs are hosts on LAN_SUBNET, each VM at an address of its own. DNS_VIP and STANDBY_LAN_IP are distinct LAN addresses outside ADMIN_SUBNET and the DMZ"
elif [[ -z "${addrs//[[:space:]]/}" ]]; then
  pass "PI_LAN_IP, ROUTER_IP and the VMs are hosts on LAN_SUBNET, each VM at an address of its own"
fi
if [[ -z "${addrs//[[:space:]]/}" ]]; then
  pass "the LAN, WireGuard, DMZ${IOT_SUBNET:+, IoT}${WORK_SUBNET:+, work} and container subnets are disjoint, and DOCKER_SUBNET holds every network host-prep.sh makes"
else
  while IFS= read -r line; do
    [[ -n "${line}" ]] && bad "${line#FAIL }"
  done <<<"${addrs}"
fi

# ---------------------------------------------------------------------------
# The DMZ's own values. 10-dmz.netdev tags DMZ_VLAN_ID on LAN_IF as DMZ_IF,
# 11-dmz.network gives that link DMZ_PI_IP/24, and docs/05-router.md's static
# route names 255.255.255.0, while the firewall matches DMZ_SUBNET as written.
# VLAN 1 is the LAN's, untagged on every port of the router and the switch,
# and a link tagged with it joins the LAN's broadcast domain: DMZ hosts on it
# would reach the LAN without crossing this Pi, and nothing would fail to say
# so. 0 and 4095 are reserved in 802.1Q, and the kernel refuses 4095.
# ---------------------------------------------------------------------------
if ! dmzvals="$(DMZ_VLAN_ID="${DMZ_VLAN_ID:-}" DMZ_IF="${DMZ_IF:-}" LAN_IF="${LAN_IF:-}" \
                 DMZ_SUBNET="${DMZ_SUBNET:-}" DMZ_PI_IP="${DMZ_PI_IP:-}" \
                 DMZ_WEB_HOST="${DMZ_WEB_HOST:-}" DMZ_API_HOST="${DMZ_API_HOST:-}" python3 - <<'DMZPY'
import ipaddress, os, re

env = os.environ
out = []
vid = env.get("DMZ_VLAN_ID", "")
if not re.fullmatch(r"[1-9][0-9]{0,3}", vid) or not 2 <= int(vid) <= 4094:
    out.append("FAIL DMZ_VLAN_ID %r is not a VLAN ID from 2 to 4094: VLAN 1 is the LAN's, so a DMZ on it shares "
               "the LAN's broadcast domain and its hosts bypass this Pi, and 0 and 4095 are reserved" % vid)
name, lan_if = env.get("DMZ_IF", ""), env.get("LAN_IF", "")
if not re.fullmatch(r"[A-Za-z0-9_.-]{1,15}", name) or name in (".", ".."):
    out.append("FAIL DMZ_IF %r is not an interface name of at most 15 letters, digits, dots, hyphens and "
               "underscores: the kernel refuses a longer one, and the DMZ's link never comes up" % name)
elif name == lan_if:
    out.append("FAIL DMZ_IF is LAN_IF (%s): the DMZ is a VLAN link on it, never the link itself" % name)
try:
    dmz = ipaddress.ip_network(env.get("DMZ_SUBNET", ""), strict=False)
except ValueError:
    dmz = None
if dmz is None or dmz.version != 4 or dmz.prefixlen != 24:
    out.append("FAIL DMZ_SUBNET %r is not an IPv4 /24: 11-dmz.network gives DMZ_PI_IP a /24 and the router's "
               "static route names 255.255.255.0, so another size leaves this Pi, the router and the firewall "
               "disagreeing about which hosts are the DMZ's" % env.get("DMZ_SUBNET", ""))
    dmz = None
seen = {}
for key, role in (("DMZ_PI_IP", "the DMZ's gateway, this Pi's address on DMZ_IF"),
                  ("DMZ_WEB_HOST", "reached by Traefik through DMZ_IF"),
                  ("DMZ_API_HOST", "reached by Traefik through DMZ_IF")):
    raw = env.get(key, "")
    # The DMZ's hosts, Proxmox guests, are each optional (docs/08-proxmox.md
    # §13). Its gateway, this Pi's own address there, is not.
    if not raw and key != "DMZ_PI_IP":
        continue
    try:
        addr = ipaddress.ip_address(raw)
    except ValueError:
        out.append("FAIL %s %r is not an address: it is %s" % (key, raw, role))
        continue
    if dmz is not None and (addr not in dmz or addr in (dmz.network_address, dmz.broadcast_address)):
        out.append("FAIL %s %s is not a host on DMZ_SUBNET %s: it is %s, and the firewall admits nothing "
                   "from DMZ_IF but DMZ_SUBNET" % (key, addr, dmz, role))
    if addr in seen:
        out.append("FAIL %s is the same address as %s (%s): two hosts would answer ARP for it" % (key, seen[addr], addr))
    seen.setdefault(addr, key)
print("\n".join(out + ["DONE"]))
DMZPY
  )" || [[ "${dmzvals}" != *DONE ]]; then
  dmzvals="FAIL the DMZ value check did not run to completion: unverified, not passed"
else
  dmzvals="${dmzvals%DONE}"
fi
if [[ -z "${dmzvals//[[:space:]]/}" ]]; then
  pass "DMZ_VLAN_ID ${DMZ_VLAN_ID:-} is a VLAN apart from the LAN's, DMZ_IF a valid name on LAN_IF, and DMZ_SUBNET a /24 holding DMZ_PI_IP and each DMZ host set"
else
  while IFS= read -r line; do
    [[ -n "${line}" ]] && bad "${line#FAIL }"
  done <<<"${dmzvals}"
fi

# ip_nonlocal_bind is what lets AdGuard publish DNS_VIP while the standby holds
# it: Podman binds every published address, and a failed bind stops the whole
# container. PI_LAN_IP:53 with it. Only this host's kernel can answer that, so
# it is asked only on the gateway itself.
if [[ ${FAILOVER} -eq 0 ]]; then
  note "ip_nonlocal_bind not checked, with failover off AdGuard publishes PI_LAN_IP alone, which is always local"
elif [[ -n "${LAN_IF:-}" && -e "/sys/class/net/${LAN_IF}" ]] && command -v ip >/dev/null &&
   [[ -n "${PI_LAN_IP:-}" && -n "$(ip -4 -o addr show to "${PI_LAN_IP}" 2>/dev/null)" ]]; then
  nonlocal="$(cat /proc/sys/net/ipv4/ip_nonlocal_bind 2>/dev/null)"
  if [[ "${nonlocal}" == 1 ]]; then
    pass "net.ipv4.ip_nonlocal_bind is 1, so AdGuard can publish DNS_VIP while the standby holds it"
  elif [[ -n "$(ip -4 -o addr show to "${DNS_VIP:-}" 2>/dev/null)" ]]; then
    note "this Pi holds DNS_VIP now, but net.ipv4.ip_nonlocal_bind is ${nonlocal:-unreadable}:"
    printf '      AdGuard will fail to start while the standby holds it. Run scripts/host-prep.sh\n'
  else
    bad "net.ipv4.ip_nonlocal_bind is ${nonlocal:-unreadable} and DNS_VIP is not on this host:"
    printf '      the next start of gw-adguardhome fails to bind it and takes %s:53 down too.\n' "${PI_LAN_IP}"
    printf '      Run scripts/host-prep.sh before make up\n'
  fi
else
  note "ip_nonlocal_bind not checked: this is not the gateway (${PI_LAN_IP:-PI_LAN_IP} is not on ${LAN_IF:-LAN_IF} here)"
fi

# The stacks strip a trailing ' # comment' and surrounding quotes from an
# unquoted value, as Compose did. load_env deliberately does not, so that
# secrets survive intact. A value where the two would disagree is rejected
# rather than silently meaning different things to the validator and to the
# containers.
while IFS= read -r line; do
  [[ "${line}" =~ ^[[:space:]]*(#|$) ]] && continue
  [[ "${line}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || continue
  value="${line#*=}"
  case "${value}" in
    *' #'*)  bad "${line%%=*} contains ' #': the stacks would truncate it there" ;;
    '"'*'"') bad "${line%%=*} is double-quoted: the stacks strip the quotes, the scripts do not" ;;
    "'"*"'") bad "${line%%=*} is single-quoted: the stacks strip the quotes, the scripts do not" ;;
  esac
done < .env

# The stacks' model, compose.yaml and .env as tools/quadlet.py reads them, as
# Compose did, and what the units are rendered from. Called as Compose was,
# compose [--profile P]... config [options]. It inherits the shell's
# environment, and load_env exported values the model would otherwise read and
# unescape itself, so it is given a clean one.
compose() {
  local a args=()
  for a in "$@"; do [[ "${a}" == config ]] || args+=("${a}"); done
  env -i PATH="${PATH}" HOME="${HOME}" python3 -I "${ROOT}/../tools/quadlet.py" config "${ROOT}" "${args[@]}"
}

if compose config -q >/dev/null 2>&1; then
  pass "the stacks resolve with this .env"
else
  bad "the stacks do not resolve:"
  compose config -q 2>&1 | sed 's/^/      /' | head -n 20
fi
units="$(stack_check_units)"
case "${units}" in
  "OK "*) pass "${units#OK }" ;;
  "NOTE "*) note "${units#NOTE }" ;;
  *) bad "${units#FAIL }" ;;
esac

# ---------------------------------------------------------------------------
# Rendering. Every template is rendered to a scratch directory with the real
# values, which catches a ${VAR} that render.sh does not know about, a variable
# missing from .env, and any template that stopped producing valid output.
# ---------------------------------------------------------------------------
RENDERED="$(mktemp -d)" || { echo "FAIL  cannot create a scratch directory" >&2; exit 1; }
[[ -d "${RENDERED}" ]] || { echo "FAIL  scratch directory missing" >&2; exit 1; }
trap 'rm -rf "${RENDERED}"' EXIT
# The model as JSON, rendered once a run: every check below that reads it
# whole reads this copy, empty as a failed render's output is.
compose_json() {
  [[ -e "${RENDERED}/.model.json" ]] ||
    compose config --format json >"${RENDERED}/.model.json" 2>/dev/null || : >"${RENDERED}/.model.json"
  cat "${RENDERED}/.model.json"
}

if RENDER_SRC="${ROOT}/config/templates" RENDER_OUT="${RENDERED}" \
   RENDER_TREES="traefik squid vector crowdsec security-txt homepage ntfy nftables network bouncer keepalived uptime-kuma" \
   sh "${ROOT}/scripts/render.sh" >/dev/null 2>"${RENDERED}/.err"; then
  pass "every template renders with no unsubstituted variables"
else
  bad "template rendering failed:"
  sed 's/^/      /' "${RENDERED}/.err"
fi

# Both failover templates open with `# requires: DNS_VIP STANDBY_LAN_IP`, so
# they render together or not at all. One rendered with failover off has lost
# that line and would load with its addresses blank.
failover_renders=""
for f in nftables/standby.nft keepalived/keepalived.conf; do
  if [[ ${FAILOVER} -eq 1 && ! -f "${RENDERED}/${f}" ]]; then
    bad "${f} did not render although failover is configured"
  elif [[ ${FAILOVER} -eq 0 && -f "${RENDERED}/${f}" ]]; then
    bad "${f} rendered although failover is off: its template has lost its '# requires:' line"
  else
    failover_renders+="${f} "
  fi
done
if [[ "${failover_renders}" == "nftables/standby.nft keepalived/keepalived.conf " ]]; then
  pass "the standby's firewall rules and keepalived.conf render $( ((FAILOVER)) && echo "with failover on" || echo "only when failover is on, so neither exists now")"
fi

# iot.nft opens with `# requires: IOT_SUBNET` in the same way. One rendered
# while it is empty has lost that line and would load with its range blank.
if [[ -n "${IOT_SUBNET:-}" && ! -f "${RENDERED}/nftables/iot.nft" ]]; then
  bad "nftables/iot.nft did not render although IOT_SUBNET is set"
elif [[ -z "${IOT_SUBNET:-}" && -f "${RENDERED}/nftables/iot.nft" ]]; then
  bad "nftables/iot.nft rendered although IOT_SUBNET is empty: its template has lost its '# requires:' line"
else
  pass "the IoT network's firewall rules render $([[ -n "${IOT_SUBNET:-}" ]] && echo "for ${IOT_SUBNET}" || echo "only when IOT_SUBNET is set, so none exist now")"
fi

# geo.nft opens with `# requires: GEO_ALLOW` likewise, and GEO_ALLOW is what
# geo-allow.sh takes: two-letter ISO 3166 codes, which it refuses otherwise.
read -ra geo_codes <<<"$(tr ',' ' ' <<<"${GEO_ALLOW:-}")"
geo_bad=""
for code in "${geo_codes[@]}"; do
  [[ "${code^^}" =~ ^[A-Z]{2}$ ]] || geo_bad+=" '${code}'"
done
if [[ -n "${geo_bad}" ]]; then
  bad "GEO_ALLOW holds${geo_bad}, not a two-letter ISO 3166 country code such as AU, which geo-allow.sh refuses"
fi
if [[ -n "${GEO_ALLOW:-}" && ! -f "${RENDERED}/nftables/geo.nft" ]]; then
  bad "nftables/geo.nft did not render although GEO_ALLOW is set"
elif [[ -z "${GEO_ALLOW:-}" && -f "${RENDERED}/nftables/geo.nft" ]]; then
  bad "nftables/geo.nft rendered although GEO_ALLOW is empty: its template has lost its '# requires:' line"
else
  pass "the WireGuard geoblock renders $([[ -n "${GEO_ALLOW:-}" ]] && echo "for ${GEO_ALLOW}" || echo "only when GEO_ALLOW is set, so none exists now")"
fi

# Squid shares gw_edge with every admin UI and answers the LAN, the containers
# and the media VM, so internal_dst holds every segment .env declares, the IoT
# network's included, and every private range, where any other segment at
# home sits, and is denied ahead of every allow: a range it misses is proxied
# to past every chain and firewall rule (observed with Squid 7.2).
# Read as Squid reads conf.d (src/cache_cf.cc parseOneConfigFile at
# SQUID_7_2): files in glob order, a line ended at a \r, a leading # a
# comment, a trailing backslash joining the next line.
if ! squid="$(LAN_SUBNET="${LAN_SUBNET:-}" WG_SUBNET="${WG_SUBNET:-}" DMZ_SUBNET="${DMZ_SUBNET:-}" \
              DOCKER_SUBNET="${DOCKER_SUBNET:-}" IOT_SUBNET="${IOT_SUBNET:-}" WORK_SUBNET="${WORK_SUBNET:-}" \
              python3 - "${RENDERED}/squid" 2>&1 <<'SQUIDPY'
import glob, ipaddress, os, sys

out, lines, held = [], [], ""
paths = sorted(glob.glob(os.path.join(sys.argv[1], "*.conf")))
if not paths:
    out.append("FAIL no Squid configuration rendered, so what Squid refuses is unverified")
for path in paths:
    for raw in open(path, "rb").read().decode("utf-8", "replace").split("\n"):
        line = raw.split("\r", 1)[0].lstrip()
        if not line or line.startswith("#"):
            continue
        held += line
        if held.endswith("\\"):
            held = held[:-1]
            continue
        lines.append(held.split())
        held = ""
odd = sorted({w[0] for w in lines if w[0] in ("if", "else", "endif", "include")})
if odd:
    out.append("FAIL the rendered Squid configuration holds %s, which this check does not follow, so what Squid "
               "refuses is unverified" % ", ".join(odd))

nets = []
for w in lines:
    if w[:3] != ["acl", "internal_dst", "dst"]:
        continue
    # A form read here as no range at all can only fail the check below.
    for value in w[3:]:
        try:
            nets.append(ipaddress.ip_network(value, strict=False))
        except ValueError:
            pass

rules = [w[1:] for w in lines if w[0] == "http_access"]
deny = next((i for i, r in enumerate(rules) if r == ["deny", "internal_dst"]), None)
allow = next((i for i, r in enumerate(rules) if r[:1] == ["allow"]), None)
if deny is None or (allow is not None and allow < deny):
    out.append("FAIL Squid does not deny internal_dst ahead of every http_access allow, so each source it allows is "
               "proxied to every private destination")

def uncovered(target, nets):
    remaining = [target]
    for net in nets:
        keep = []
        for part in remaining:
            if net.version != part.version:
                keep.append(part)
            elif part.subnet_of(net):
                pass
            elif net.subnet_of(part):
                keep.extend(part.address_exclude(net))
            else:
                keep.append(part)
        remaining = keep
    return remaining

for name in ("LAN_SUBNET", "WG_SUBNET", "DMZ_SUBNET", "DOCKER_SUBNET", "IOT_SUBNET", "WORK_SUBNET"):
    try:
        target = ipaddress.ip_network(os.environ[name], strict=False)
    except ValueError:
        continue
    left = uncovered(target, nets)
    if left:
        out.append("FAIL Squid's internal_dst leaves %s of %s %s out, so a LAN client, a container or the media VM "
                   "reaches it through 3128" % (", ".join(map(str, left)), name, target))
for target in map(ipaddress.ip_network, ("10.0.0.0/8", "100.64.0.0/10", "172.16.0.0/12", "192.168.0.0/16")):
    left = uncovered(target, nets)
    if left:
        out.append("FAIL Squid's internal_dst leaves the private range %s out%s, so Squid proxies there for a LAN "
                   "client, a container or the media VM" % (target, "" if left == [target] else
                                                           ", but for what the declared ranges hold of it"))
print("\n".join(out + ["DONE"]))
SQUIDPY
  )" || [[ "${squid}" != *DONE ]]; then
  squid="FAIL the Squid internal_dst check did not run to completion: unverified, not passed"
else
  squid="${squid%DONE}"
fi
if [[ -z "${squid//[[:space:]]/}" ]]; then
  pass "Squid denies every private range ahead of every allow, and with them the LAN, WireGuard, DMZ$([[ -n "${IOT_SUBNET:-}" ]] && echo ", container and IoT" || echo " and container") subnets"
else
  while IFS= read -r line; do
    [[ -n "${line}" ]] && bad "${line#FAIL }"
  done <<<"${squid}"
fi

# security.txt as it is served (RFC 9116 §2.5): one Contact, a URI that is
# mailto:, tel: or https:, one Expires, an RFC 3339 date-time after which a
# reader takes the file as stale, and no field the RFC does not name. Expires
# under a year ahead is RFC 9116's advice, so beyond that is a note. One passed
# fails, and one within 30 days is the renewal coming due.
if [[ ! -f "${RENDERED}/security-txt/security.txt" ]]; then
  bad "security-txt/security.txt did not render"
elif sectxt="$(python3 - "${RENDERED}/security-txt/security.txt" <<'SECTXTPY' 2>&1
import re, sys
from datetime import datetime, timedelta, timezone

FIELDS = {"acknowledgments", "canonical", "contact", "csaf", "encryption", "expires", "hiring", "policy",
          "preferred-languages"}
try:
    text = open(sys.argv[1], "rb").read().decode("utf-8")
except UnicodeDecodeError as e:
    sys.exit(print("FAIL security.txt is not UTF-8: %s" % e))
problems, notes, seen = [], [], {}
for n, line in enumerate(text.split("\n"), 1):
    line = line.rstrip("\r")
    if not line or line.startswith("#"):
        continue
    m = re.fullmatch(r"([A-Za-z0-9-]+):[ \t]+(\S.*?)[ \t]*", line)
    if not m:
        problems.append("security.txt line %d, %r, is not 'Field: value'" % (n, line))
        continue
    name = m.group(1).lower()
    if name not in FIELDS:
        problems.append("security.txt names %s, a field RFC 9116 does not define" % m.group(1))
    seen.setdefault(name, []).append(m.group(2))
contacts, expires = seen.get("contact", []), seen.get("expires", [])
if not contacts:
    problems.append("security.txt has no Contact, which RFC 9116 requires: set SECURITY_CONTACT")
for c in contacts:
    if not re.fullmatch(r"mailto:[^@\s<>]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|tel:\+?[0-9][0-9 .()-]*[0-9]|"
                        r"https://[A-Za-z0-9.-]+\.[A-Za-z]{2,}(:[0-9]+)?(/\S*)?", c):
        problems.append("security.txt's Contact %r is not a mailto:, tel: or https:// URI" % c)
if len(expires) != 1:
    problems.append("security.txt has %d Expires fields, not the one RFC 9116 requires: set SECURITY_EXPIRES"
                    % len(expires))
else:
    raw = expires[0]
    when = None
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})", raw):
        try:
            when = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        except ValueError:
            pass
    now = datetime.now(timezone.utc)
    if when is None:
        problems.append("SECURITY_EXPIRES %r is not an RFC 3339 date-time with its offset, such as "
                        "2027-06-30T00:00:00Z" % raw)
    elif when <= now:
        problems.append("SECURITY_EXPIRES %s has passed: readers take the file as stale, so set a date under a "
                        "year ahead and make reload" % raw)
    else:
        left = (when - now).days
        if when - now > timedelta(days=366):
            notes.append("SECURITY_EXPIRES is %d days ahead. RFC 9116 advises under a year, so a reader is not "
                         "relying on a contact long since changed" % left)
        elif left < 30:
            notes.append("SECURITY_EXPIRES passes in %d days: set the next date and make reload" % left)
for p in problems:
    print("FAIL " + p)
for n in notes:
    print("NOTE " + n)
if not problems:
    print("OK security.txt names %s and expires %s, as RFC 9116 asks" % (", ".join(contacts), expires[0]))
SECTXTPY
)"; then
  while IFS= read -r line; do
    case "${line}" in
      OK*) pass "${line#OK }" ;;
      NOTE*) note "${line#NOTE }" ;;
      FAIL*) bad "${line#FAIL }" ;;
    esac
  done <<<"${sectxt}"
else
  bad "the security.txt check did not run to completion: unverified, not passed:"
  printf '%s\n' "${sectxt}" | sed 's/^/      /'
fi
# Served, the file is config-render's: its tree must be one config-render
# renders, into the directory security-txt mounts, read-only, and reads at
# each request. The server mounts nothing else, runs as nobody with no
# capabilities, and publishes no port: Traefik is its only way in.
if command -v python3 >/dev/null; then
  sectxt_model="$(compose_json | ROOT="${ROOT}" python3 -c '
import json, os, sys
try:
    services = json.load(sys.stdin)["services"]
except (ValueError, KeyError):
    sys.exit(print("UNREADABLE"))
want = os.path.realpath(os.path.join(os.environ["ROOT"], "config/rendered/security-txt"))
render, srv = services.get("config-render") or {}, services.get("security-txt")
if srv is None:
    sys.exit(print("FAIL no security-txt service serves security.txt"))
problems = []
bound = lambda svc, target: [v for v in svc.get("volumes") or [] if v.get("target") == target]
if "security-txt" not in str((render.get("environment") or {}).get("RENDER_TREES") or "").split():
    problems.append("config-render does not render the security-txt tree, so what is served is whatever it last "
                    "rendered there, or nothing")
out = bound(render, "/out/security-txt")
if len(out) != 1 or out[0].get("type") != "bind" or os.path.realpath(out[0].get("source") or "") != want:
    problems.append("config-render does not write the security-txt tree to config/rendered/security-txt")
www = bound(srv, "/www/.well-known")
if len(www) != 1 or www[0].get("type") != "bind" or os.path.realpath(www[0].get("source") or "") != want \
        or not www[0].get("read_only"):
    problems.append("security-txt does not mount config/rendered/security-txt read-only at /www/.well-known, "
                    "the directory it serves")
if len(srv.get("volumes") or []) != 1:
    problems.append("security-txt mounts %d paths, where the rendered directory is all it needs"
                    % len(srv.get("volumes") or []))
if str(srv.get("user") or "0").split(":")[0] in ("0", "root"):
    problems.append("security-txt runs as root")
if srv.get("read_only") is not True:
    problems.append("security-txt has a writable root")
if "ALL" not in [str(c).upper() for c in srv.get("cap_drop") or []] or srv.get("cap_add") or srv.get("privileged"):
    problems.append("security-txt keeps capabilities")
if "no-new-privileges:true" not in (srv.get("security_opt") or []):
    problems.append("security-txt lacks no-new-privileges:true")
if srv.get("ports"):
    problems.append("security-txt publishes a port, beside Traefik")
print("\n".join("FAIL " + p for p in problems) or "OK")
')"
  case "${sectxt_model}" in
    OK) pass "config-render renders security.txt into the directory security-txt serves read-only, as nobody, with no capabilities and no port of its own" ;;
    UNREADABLE|"") bad "could not read security-txt from the stacks' model: unverified, not passed" ;;
    *) while IFS= read -r line; do [[ "${line}" == FAIL* ]] && bad "${line#FAIL }"; done <<<"${sectxt_model}" ;;
  esac
else
  note "python3 absent: how security.txt reaches its server was not checked"
fi

# The admin dashboard's configuration is config-render's too, and Homepage
# hands whoever passes chain-admin each tile and setting it reads, so the tree
# holds no credential: no provider, cluster or Proxmox token, no widget but
# Uptime Kuma's tally, which reads Kuma's public status page, no HOMEPAGE_VAR_
# or HOMEPAGE_FILE_ to fill one in, and no key named for one. It copies its
# skeleton to any file missing at start, which the read-only mount refuses, and
# then never answers, so all nine must render. It answers the Host values
# Traefik and Uptime Kuma send and no other, which is what stops a name
# rebound to the Pi reaching it from a browser elsewhere. Its header is a file
# of config/static/homepage it serves itself, and its stylesheet asks the
# browser for nothing else. Its Security group reads a summary of CrowdSec,
# its Updates group one of the pins and its Hardware group one of the Pi's
# temperature and throttling, which the host writes into
# gw_dashboard_security, gw_dashboard_updates and gw_dashboard_hardware and
# Homepage serves itself, so those widgets ask Homepage's own address and
# hold nothing. Where each
# tile leads is checked with the routes, and the server its tiles read and
# their containers with the stacks, below.
if python3 -c 'import yaml' 2>/dev/null; then
  compose_json >"${RENDERED}/homepage.json"
  homepage="$(DOMAIN="${DOMAIN}" python3 - "${RENDERED}/homepage.json" "${ROOT}" "${RENDERED}" 2>&1 <<'HOMEPAGEPY'
import glob, json, os, re, sys, yaml
from urllib.parse import urlsplit

compose, root, rendered = sys.argv[1:4]
domain = os.environ["DOMAIN"]
try:
    model = json.load(open(compose))
    services = model["services"]
except (OSError, ValueError, KeyError):
    sys.exit(print("UNREADABLE"))
volumes = model.get("volumes") or {}
srv, render = services.get("homepage"), services.get("config-render") or {}
if srv is None:
    sys.exit(print("FAIL no homepage service serves the admin dashboard"))
problems = []
want = os.path.realpath(os.path.join(root, "config/rendered/homepage"))
bound = lambda svc, target: [v for v in svc.get("volumes") or [] if v.get("target") == target]
if "homepage" not in str((render.get("environment") or {}).get("RENDER_TREES") or "").split():
    problems.append("config-render does not render the homepage tree, so the dashboard reads whatever it last "
                    "rendered there, or nothing")
out = bound(render, "/out/homepage")
if len(out) != 1 or out[0].get("type") != "bind" or os.path.realpath(out[0].get("source") or "") != want:
    problems.append("config-render does not write the homepage tree to config/rendered/homepage")
conf = bound(srv, "/app/config")
if len(conf) != 1 or conf[0].get("type") != "bind" or os.path.realpath(conf[0].get("source") or "") != want \
        or not conf[0].get("read_only"):
    problems.append("homepage does not mount config/rendered/homepage read-only at /app/config")
# Beside its configuration: dashboard-socket-proxy's socket volume, read-only.
# The images custom.css draws, each one file of config/static/homepage,
# read-only, at its own name in /app/public/images, which Homepage serves at
# /images/, since a directory mounted there would hide the files the image
# ships in it, and the summaries, the Security group's of CrowdSec, the
# Hardware group's of the Pi's temperature and throttling and the Updates
# group's of the pins, each a volume, read-only at its directory of
# /app/public, which Homepage serves and the host alone writes.
art = os.path.realpath(os.path.join(root, "config/static/homepage")) + os.sep
# Each summary: where Homepage serves it from, the volume, its address, what it
# is, and the script and timer that write it.
SUMMARIES = {
    "/app/public/security": ("gw_dashboard_security", "http://homepage:3000/security/crowdsec.json",
                             "the Security group's summary of CrowdSec", "crowdsec-summary.sh",
                             "gateway-crowdsec-summary.timer"),
    "/app/public/hardware": ("gw_dashboard_hardware", "http://homepage:3000/hardware/hardware.json",
                             "the Hardware group's summary of the Pi's temperature and throttling",
                             "hardware-summary.sh", "gateway-hardware-summary.timer"),
    "/app/public/updates": ("gw_dashboard_updates", "http://homepage:3000/updates/updates.json",
                            "the Updates group's summary of the pins", "updates-summary.sh",
                            "gateway-updates-summary.timer"),
}
URLS = {url: target for target, (_, url, _, _, _) in SUMMARIES.items()}
served, others, summary = {}, [], set()
for v in srv.get("volumes") or []:
    target = str(v.get("target") or "")
    if target == "/app/config":
        continue
    if target in SUMMARIES:
        vol, _, what, _, _ = SUMMARIES[target]
        name = (volumes.get(str(v.get("source") or "")) or {}).get("name")
        if v.get("type") != "volume" or not v.get("read_only") or name != vol:
            problems.append("homepage mounts %s at %s: %s is the volume %s, read-only, which the host alone writes"
                            % (name or v.get("source") or "nothing", target, what, vol))
        else:
            summary.add(target)
        continue
    if os.path.dirname(target) != "/app/public/images":
        others.append(v)
        continue
    src = os.path.realpath(str(v.get("source") or ""))
    if v.get("type") != "bind" or not v.get("read_only") or not src.startswith(art) or not os.path.isfile(src) \
            or os.path.basename(src) != os.path.basename(target):
        problems.append("homepage mounts %s at %s: an image it serves is one file of config/static/homepage, "
                        "mounted read-only at its own name" % (v.get("source") or "nothing", target))
    else:
        served[os.path.basename(target)] = src
if len(others) != 1 or others[0].get("type") != "volume" or not others[0].get("read_only"):
    problems.append("homepage mounts %s beside its configuration, its images and its summaries, where "
                    "dashboard-socket-proxy's socket volume, read-only, is all it needs"
                    % (", ".join(str(v.get("target")) for v in others) or "nothing"))
if srv.get("volumes_from"):
    problems.append("homepage takes the mounts of %s by volumes_from, beside its configuration and "
                    "dashboard-socket-proxy's socket volume, which are all it needs" % ", ".join(srv["volumes_from"]))
if str(srv.get("user") or "0").split(":")[0] in ("0", "root"):
    problems.append("homepage runs as root")
if srv.get("read_only") is not True:
    problems.append("homepage has a writable root")
if "ALL" not in [str(c).upper() for c in srv.get("cap_drop") or []] or srv.get("cap_add") or srv.get("privileged"):
    problems.append("homepage keeps capabilities")
if "no-new-privileges:true" not in (srv.get("security_opt") or []):
    problems.append("homepage lacks no-new-privileges:true")
if srv.get("ports"):
    problems.append("homepage publishes a port, beside Traefik")
if sorted(srv.get("networks") or {}) != ["edge"]:
    problems.append("homepage is on %s, not gw_edge alone: on gw_socket it could read every container's environment"
                    % ", ".join(sorted(srv.get("networks") or {})))
if not any(str(t).split(":")[0] == "/app/.next/cache" for t in srv.get("tmpfs") or []):
    problems.append("homepage has no tmpfs at /app/.next/cache: the first image it serves ends the process")
env = srv.get("environment") or {}
hosts = [h.strip() for h in str(env.get("HOMEPAGE_ALLOWED_HOSTS") or "").split(",")]
if sorted(hosts) != sorted(["admin." + domain, "homepage:3000"]):
    problems.append("HOMEPAGE_ALLOWED_HOSTS is %r, not admin.%s,homepage:3000: its API answers any Host it names, "
                    "and refuses Traefik's or Uptime Kuma's without it" % (env.get("HOMEPAGE_ALLOWED_HOSTS"), domain))
if env.get("LOG_TARGETS") != "stdout":
    problems.append("homepage's LOG_TARGETS is not stdout: it would write logs/ into the read-only configuration")
fills = sorted(k for k in env if k.startswith(("HOMEPAGE_VAR_", "HOMEPAGE_FILE_")))
if fills:
    problems.append("homepage is given %s: HOMEPAGE_VAR_ and HOMEPAGE_FILE_ exist to fill a credential into its "
                    "configuration" % ", ".join(fills))

tree = os.path.join(rendered, "homepage")
FILES = ("bookmarks.yaml", "custom.css", "custom.js", "docker.yaml", "kubernetes.yaml", "proxmox.yaml",
         "services.yaml", "settings.yaml", "widgets.yaml")
missing = [f for f in FILES if not os.path.isfile(os.path.join(tree, f))]
if missing:
    problems.append("the homepage tree does not render %s: Homepage copies its skeleton there at start, the "
                    "read-only mount refuses, and it never answers" % ", ".join(missing))
docs = {}
for f in FILES:
    if f.endswith(".yaml") and f not in missing:
        try:
            docs[f] = yaml.safe_load(open(os.path.join(tree, f)))
        except yaml.YAMLError as exc:
            problems.append("homepage/%s is not YAML: %s" % (f, str(exc).splitlines()[0]))
for f in ("kubernetes.yaml", "proxmox.yaml"):
    if docs.get(f):
        problems.append("homepage/%s is not empty: a cluster's or a Proxmox token would be the dashboard's" % f)
settings = docs.get("settings.yaml") or {}
if not isinstance(settings, dict) or settings.get("providers"):
    problems.append("homepage/settings.yaml holds providers, whose keys are a widget's credentials")
elif settings.get("disableUpdateCheck") is not True:
    problems.append("homepage/settings.yaml leaves disableUpdateCheck off, so page loads ask api.github.com for "
                    "Homepage's releases, at most every five minutes")
secretish = re.compile(r"(?i)(pass(word)?|secret|token|key|username)$")


def keys(node, path=""):
    if isinstance(node, dict):
        for k, v in node.items():
            yield "%s.%s" % (path, k) if path else str(k), k
            yield from keys(v, "%s.%s" % (path, k) if path else str(k))
    elif isinstance(node, list):
        for i, v in enumerate(node):
            yield from keys(v, "%s[%d]" % (path, i))


for f, doc in sorted(docs.items()):
    named = sorted(p for p, k in keys(doc) if secretish.search(str(k)))
    if named:
        problems.append("homepage/%s holds %s, named for a credential" % (f, ", ".join(named)))
    # Homepage turns an icon's name, mdi-, si-, sh- or a dashboard-icons file,
    # into a cdn.jsdelivr.net address the browser fetches (the resolved-icon
    # bases in .next/static/chunks/pages/index-*.js at v2.11.0), and no browser
    # here reaches jsDelivr.
    icons = sorted(p for p, k in keys(doc) if str(k).lower() == "icon")
    if icons:
        problems.append("homepage/%s gives %s: Homepage fetches an icon's name from cdn.jsdelivr.net, which no "
                        "browser here reaches" % (f, ", ".join(icons)))

# custom.css asks the browser for nothing but those images: any other address
# it names is fetched by every administrator's browser at each visit, and one
# Homepage does not serve leaves the header empty. CSS reads function and
# at-rule names in any case, needs no space between @import and its string,
# takes bare strings in image-set() (a type() there names a format, not an
# address), and decodes a backslash escape anywhere, so u\72l( is url(: an
# escape is refused outright.
if "custom.css" not in missing:
    css = re.sub(r"/\*.*?\*/", "", open(os.path.join(tree, "custom.css"), encoding="utf-8", errors="replace").read(),
                 flags=re.S)
    if "\\" in css:
        problems.append("homepage/custom.css carries a backslash escape, which can spell url( or an address this check "
                        "cannot read: write it out")
    refs = ["".join(m) for m in re.findall(r"""url\(\s*(?:"([^"]*)"|'([^']*)'|([^)\s]*))\s*\)""", css, re.I)]
    refs += ["".join(m) for m in re.findall(r"""@import\s*(?:"([^"]*)"|'([^']*)')""", css, re.I)]
    for m in re.finditer(r"image-set\(", css, re.I):
        depth, end = 1, m.end()
        while end < len(css) and depth:
            depth += {"(": 1, ")": -1}.get(css[end], 0)
            end += 1
        refs += ["".join(q) for q in re.findall(r""""([^"]*)"|'([^']*)'""", re.sub(r"(?i)(?:url|type)\([^)]*\)", "",
                                                                                css[m.end():end]))]
    for ref in refs:
        if ref.startswith(("data:", "#")):
            continue
        name = re.split(r"[?#]", ref[len("/images/"):])[0] if ref.startswith("/images/") else None
        if name not in served:
            problems.append("homepage/custom.css names %r, not an image homepage mounts from config/static/homepage "
                            "(%s): every administrator's browser would ask another address for it, or find nothing"
                            % (ref, ", ".join(sorted(served)) or "none"))

# The one widget for a tool: Uptime Kuma's tally, which reads the status page
# the monitors step declares, from no other address than its tile's own status
# asks, and holds nothing but where to look. Beside it, the Security,
# Hardware and Updates groups', which read the summaries Homepage serves
# itself, and hold nothing but how to show them.
page = None
for path in sorted(glob.glob(os.path.join(rendered, "uptime-kuma", "*.yaml"))):
    page = ((yaml.safe_load(open(path)) or {}).get("status_page") or {}).get("slug") or page


def origin(url):
    u = urlsplit(str(url or ""))
    try:
        return "%s://%s:%s" % (u.scheme, (u.hostname or "").lower(), u.port or {"http": 80, "https": 443}.get(u.scheme))
    except ValueError:
        return None


# Homepage makes each row of a customapi mapping with a target a link to that
# address, the row's fields put in it.
def targets(node):
    if isinstance(node, dict):
        return "target" in node or any(targets(v) for v in node.values())
    return isinstance(node, list) and any(targets(v) for v in node)


tiles = 0
summaries = {target: 0 for target in SUMMARIES}
groups = docs.get("services.yaml") or []
for group in groups if isinstance(groups, list) else [groups]:
    for gname, entries in (group or {}).items() if isinstance(group, dict) else []:
        for entry in entries or []:
            for name, tile in (entry or {}).items() if isinstance(entry, dict) else []:
                tile = tile if isinstance(tile, dict) else {}
                tiles += 1
                widgets = ([tile["widget"]] if "widget" in tile else []) + list(tile.get("widgets") or [])
                # A tile of a summary alone links nowhere, so the route check
                # leaves it out, and a status there would ask what nothing
                # holds: it carries none.
                if not tile.get("href") and widgets and all(
                        isinstance(w, dict) and w.get("type") == "customapi" for w in widgets):
                    for k in ("siteMonitor", "ping"):
                        if k in tile:
                            problems.append("homepage tile %s shows a summary alone, links nowhere, and its %s "
                                            "asks %s: a tile that links nowhere carries no status"
                                            % (name, k, tile[k]))
                for w in widgets:
                    w = w if isinstance(w, dict) else {}
                    if w.get("type") == "customapi":
                        if w.get("url") not in URLS \
                                or not set(w) <= {"type", "url", "refreshInterval", "display", "mappings"}:
                            problems.append("homepage tile %s carries a customapi widget asking %s, with %s: one "
                                            "here reads a summary Homepage serves itself, %s, with type, url, "
                                            "refreshInterval, display and mappings alone, and holds nothing"
                                            % (name, w.get("url") or "nothing", ", ".join(sorted(w)),
                                               " or ".join(sorted(URLS))))
                        elif targets(w.get("mappings")):
                            problems.append("homepage tile %s's customapi widget gives its mappings a target, which "
                                            "makes each row a link to that address, the row's fields in it: a "
                                            "summary's tiles link nowhere" % name)
                        else:
                            summaries[URLS[w["url"]]] += 1
                        continue
                    if w.get("type") != "uptimekuma" or sorted(w) != ["slug", "type", "url"]:
                        problems.append("homepage tile %s carries the widget %s, with %s: the one widget here "
                                        "is Uptime Kuma's tally, with type, url and slug alone, and every other "
                                        "one for a tool here wants that tool's admin password or a token"
                                        % (name, w.get("type") or "typeless", ", ".join(sorted(w)) or "nothing"))
                    elif w["slug"] != page:
                        problems.append("homepage tile %s's widget reads the status page %r, and "
                                        "config/templates/uptime-kuma declares %s" % (name, w["slug"],
                                                                                     repr(page) if page else "none"))
                    elif origin(w["url"]) != origin(tile.get("siteMonitor")):
                        problems.append("homepage tile %s's widget asks %s, not %s, where the tile's own "
                                        "status asks" % (name, w["url"], tile.get("siteMonitor") or "nothing"))
if not tiles:
    problems.append("homepage/services.yaml holds no tile")
# A summary exists only where the host writes it: host-prep.sh makes its
# volume and a placeholder before the stack starts, since Homepage serves no
# file written after its own start, and schedule.sh installs the timer that
# replaces it.
# A line commented out is not there. bash ends a line at a # that starts a
# word. Systemd reads only a whole line as a comment, and hands a later #
# and what follows to the command, so a unit's line must match whole.
def lines(path):
    return [l.strip() for l in open(os.path.join(root, path)).read().splitlines()]


def bash(path):
    return [re.sub(r"(?:^|[ \t])#.*", "", l).strip() for l in lines(path)]


for target, count in summaries.items():
    if not count:
        continue
    vol, url, what, script, timer = SUMMARIES[target]
    if target not in summary:
        problems.append("%d widgets read %s, and homepage mounts no %s at %s, so each answers 404"
                        % (count, url, vol, target))
    prep = bash("scripts/host-prep.sh")
    if vol not in prep or not any('scripts/%s" --seed' % script in l for l in prep):
        problems.append("host-prep.sh does not make %s and seed it with %s --seed, so Homepage starts with no "
                        "summary to serve, and answers 404 until it restarts" % (vol, script))
    if "ExecStart=${ROOT}/scripts/%s" % script not in lines("scripts/schedule.sh") \
            or not any("enable --now %s" % timer in l for l in bash("scripts/schedule.sh")):
        problems.append("schedule.sh installs no %s running %s, so %s shows the placeholder for ever"
                        % (timer, script, what))
print("\n".join("FAIL " + p for p in problems) or "OK %d %s %d %d %d" % (
    tiles, ",".join(sorted(served)) or "-", summaries["/app/public/security"], summaries["/app/public/hardware"],
    summaries["/app/public/updates"]))
HOMEPAGEPY
  )"
  case "${homepage}" in
    OK*) read -r _ hp_tiles hp_art hp_security hp_hardware hp_updates <<<"${homepage}"
         pass "config-render renders the admin dashboard's ${hp_tiles} tiles, with no credential among them and no widget but Uptime Kuma's tally from its declared status page, ${hp_security} reading the summary of CrowdSec, ${hp_hardware} the summary of the Pi's temperature and throttling and ${hp_updates} the summary of the pins, which it serves itself from gw_dashboard_security, gw_dashboard_hardware and gw_dashboard_updates, read-only, into the directory Homepage reads read-only, as nobody, on gw_edge alone, its API answering admin.${DOMAIN} and Uptime Kuma alone. Its stylesheet asks for $([[ "${hp_art}" == - ]] && echo "no image" || echo "${hp_art//,/, } alone, one file of config/static/homepage mounted read-only")" ;;
    UNREADABLE|"") bad "could not read homepage from the stacks' model: unverified, not passed" ;;
    *) while IFS= read -r line; do
         case "${line}" in
           "FAIL "*) bad "${line#FAIL }" ;;
           *) bad "the Homepage check itself failed: ${line}" ;;
         esac
       done <<<"${homepage}" ;;
  esac
else
  note "PyYAML absent: the admin dashboard's configuration was not checked"
fi

# api@internal serves every plugin option to the LAN and WireGuard peers, so the
# bouncer key reaches Traefik as a file outside the directory its file provider
# reads (AGENTS.md §5). The key is handed to grep on a descriptor, not argv. A
# short one can occur in the templates by chance, and is weak besides.
if [[ -d "${RENDERED}/traefik/dynamic" && -n "${CROWDSEC_BOUNCER_KEY:-}" ]]; then
  if (( ${#CROWDSEC_BOUNCER_KEY} < 32 )); then
    bad "CROWDSEC_BOUNCER_KEY is ${#CROWDSEC_BOUNCER_KEY} characters, under 32 (openssl rand -hex 32 writes 64): whether the rendered traefik/dynamic carries it cannot be told"
  elif grep -rqF -f <(printf '%s\n' "${CROWDSEC_BOUNCER_KEY}") "${RENDERED}/traefik/dynamic"; then
    bad "the rendered traefik/dynamic carries CROWDSEC_BOUNCER_KEY, which api@internal publishes to every LAN and WireGuard client: the plugin reads it through crowdsecLapiKeyFile"
  else
    pass "CROWDSEC_BOUNCER_KEY is in no file Traefik's file provider reads"
  fi
fi

# config-render passes an explicit subset of variables. Rendering the
# container-side trees with exactly that subset means a template that starts
# using a new variable fails here, rather than silently blanking it in
# production: an empty ipAllowList or ACL is not a visible failure.
if command -v python3 >/dev/null; then
  mapfile -t render_env < <(
    compose_json |
    python3 -c '
import json, sys
try:
    doc = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
env = doc.get("services", {}).get("config-render", {}).get("environment", {}) or {}
for k, v in env.items():
    print("%s=%s" % (k, "" if v is None else v))
print("DONE")
'
  )
  # DONE is the last line only when the listing ran to its end.
  if [[ ${#render_env[@]} -gt 0 && "${render_env[-1]}" == DONE ]]; then
    unset 'render_env[-1]'
  else
    render_env=()
  fi
  if [[ ${#render_env[@]} -eq 0 ]]; then
    bad "could not read config-render's environment from the stacks' model:"
    printf '      invariant 4 is unverified. Do not treat this run as a pass\n'
  else
    # Exported in a subshell emptied of every other variable, not handed to
    # env(1): an argument list is readable in /proc by every local account, and
    # this one carries CROWDSEC_BOUNCER_KEY and LOG_REMOTE_TOKEN.
    if (
         render_env+=(RENDER_SRC="${ROOT}/config/templates" RENDER_OUT="${RENDERED}/scoped")
         render_sh="${ROOT}/scripts/render.sh"
         while IFS= read -r v; do
           [[ "${v}" == PATH ]] || unset "${v}" 2>/dev/null
         done < <(compgen -e)
         export "${render_env[@]}"
         exec sh "${render_sh}"
       ) >/dev/null 2>"${RENDERED}/.scoped-err"; then
      # Every other check reads the host's own rendering above. A variable
      # only a guard or a block names fails no rendering, and admin-only's
      # second range is derived by the stacks here and by trusted-admin.sh
      # there, so the two are compared.
      scoped_differ="$(cd "${RENDERED}" && for tree in traefik squid vector crowdsec security-txt homepage ntfy; do
        diff -rq "scoped/${tree}" "${tree}"; done 2>&1)"
      if [[ -z "${scoped_differ}" ]]; then
        pass "config-render passes every variable its templates use, and renders the files judged here"
      else
        bad "config-render does not render the files judged here: stacks/core.yaml passes it a variable otherwise than .env and scripts/trusted-admin.sh have it, or not at all:"
        sed 's/^/      /' <<<"${scoped_differ}"
      fi
    else
      bad "config-render is missing a variable used by a container-side template:"
      sed 's/^/      /' "${RENDERED}/.scoped-err"
    fi
  fi
else
  note "python3 absent: skipping the config-render variable coverage check"
fi

# CrowdSec's loopback, whitelist and start facts (AGENTS.md §5). The host
# bouncer runs as root and enforces whatever answers at its api_url, so the LAPI
# must be published there, on loopback alone and below 1024, where no local
# account but root can take the port while CrowdSec is down. The DMZ must stay
# bannable: neither the rendered whitelist nor the image's
# crowdsecurity/whitelists, which spares every RFC 1918 address, may cover
# DMZ_SUBNET, and no caller may spare itself by naming a crawler in its own PTR
# record (seo-bots-whitelist). And CrowdSec must start through start.sh,
# mounted read-only, which then runs the image's own entrypoint, or a start
# without the internet ends at the hub branch's lookup or the Central API's
# login (config/static/crowdsec/start.sh).
if command -v python3 >/dev/null; then
  crowdsec_problems="$(
    compose_json |
    DMZ_SUBNET="${DMZ_SUBNET:-}" python3 -c '
import ipaddress, json, os, re, sys
rendered, tmpl, root = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    svc = json.load(sys.stdin)["services"]["crowdsec"]
except (ValueError, KeyError):
    sys.exit(print("UNREADABLE"))
problems = []
want = ["/bin/bash", "/estate/start.sh"]
if svc.get("entrypoint") != want:
    problems.append("crowdsec starts with %s, not %s, so a start without the internet ends at the hub branch\x27s "
                    "lookup or the Central API\x27s login" % (json.dumps(svc.get("entrypoint")), json.dumps(want)))
start = os.path.realpath(os.path.join(root, "config/static/crowdsec/start.sh"))
mounts = [v for v in svc.get("volumes") or [] if v.get("target") == "/estate/start.sh"]
if len(mounts) != 1 or mounts[0].get("type") != "bind" or os.path.realpath(mounts[0].get("source") or "") != start:
    problems.append("crowdsec does not mount config/static/crowdsec/start.sh at /estate/start.sh, which its "
                    "entrypoint runs")
elif not mounts[0].get("read_only"):
    problems.append("crowdsec mounts /estate/start.sh writable, and whatever is written there runs as its "
                    "entrypoint at the next start")
try:
    m = re.search(r"^exec /bin/bash (/\S+) \"\$@\"$", open(start).read(), re.M)
except OSError as exc:
    m = None
    problems.append("config/static/crowdsec/start.sh cannot be read: %s" % exc)
else:
    if not m:
        problems.append("config/static/crowdsec/start.sh does not end by running the image\x27s own entrypoint "
                        "with exec /bin/bash")
    else:
        print("image %s" % svc.get("image"))
        print("entry %s" % m.group(1))
m = re.search(r"^api_url: http://127\.0\.0\.1:(\d+)/$", open(tmpl).read(), re.M)
api_port = int(m.group(1)) if m else None
lapi = [p for p in svc.get("ports") or [] if str(p.get("target")) == "8080"]
loop = [p for p in lapi if p.get("host_ip") == "127.0.0.1"]
if api_port is None:
    problems.append("the bouncer template names no api_url on 127.0.0.1")
elif api_port >= 1024:
    problems.append("the bouncer looks for the LAPI on 127.0.0.1:%d, a port any local account may take while CrowdSec is down" % api_port)
if len(loop) != 1 or str(loop[0].get("published")) != str(api_port):
    problems.append("stacks/security.yaml publishes the LAPI on %s, not on 127.0.0.1:%s where the bouncer looks"
                    % (", ".join("%s:%s" % (p.get("host_ip") or "0.0.0.0", p.get("published")) for p in loop) or "no loopback port", api_port))
for p in lapi:
    if p.get("host_ip") != "127.0.0.1":
        problems.append("stacks/security.yaml publishes the LAPI on %s:%s. Anyone who reaches it may add and delete decisions"
                        % (p.get("host_ip") or "every address", p.get("published")))
if "crowdsecurity/whitelists" not in ((svc.get("environment") or {}).get("DISABLE_PARSERS") or "").split():
    problems.append("crowdsec does not disable crowdsecurity/whitelists, which spares every RFC 1918 source, the DMZ included")
if "crowdsecurity/seo-bots-whitelist" not in ((svc.get("environment") or {}).get("DISABLE_POSTOVERFLOWS") or "").split():
    problems.append("crowdsec does not disable crowdsecurity/seo-bots-whitelist, which spares any source whose own PTR names a search-engine crawler")
# Read as CrowdSec reads it, as YAML: every document, and every node nested
# under one, may carry a whitelist. A line pattern missed an entry with a
# trailing comment, a quoted one and a flow list, and read a file it found
# nothing in as clean.
try:
    import yaml
    dmz = ipaddress.ip_network(os.environ["DMZ_SUBNET"], strict=False)
    with open(os.path.join(rendered, "crowdsec", "whitelists.yaml")) as f:
        docs = list(yaml.safe_load_all(f))
except ImportError:
    problems.append("PyYAML is missing, so the CrowdSec whitelist was NOT compared with DMZ_SUBNET")
except (OSError, ValueError, yaml.YAMLError) as exc:
    problems.append("could not compare the CrowdSec whitelist with DMZ_SUBNET: %s" % exc)
else:
    found = []
    def sections(node):
        if isinstance(node, dict):
            for key, value in node.items():
                if key == "whitelist":
                    found.append(value)
                else:
                    sections(value)
        elif isinstance(node, list):
            for value in node:
                sections(value)
    for doc in docs:
        sections(doc)
    if not found:
        problems.append("the rendered CrowdSec whitelist holds no whitelist section, so what it spares was NOT read")
    for wl in found:
        if not isinstance(wl, dict):
            problems.append("a CrowdSec whitelist section is %r, not a mapping, so what it spares was NOT read" % (wl,))
            continue
        for key in sorted(set(wl) - {"reason", "ip", "cidr", "expression"}):
            problems.append("the CrowdSec whitelist has a key %r this check does not read, so what it spares was NOT read" % key)
        # An expression can spare the DMZ in a way no address comparison sees.
        if wl.get("expression"):
            problems.append("the CrowdSec whitelist has an expression, which may spare DMZ_SUBNET where no address shows it: %r"
                            % (wl["expression"],))
        for key in ("ip", "cidr"):
            entries = wl.get(key)
            if entries is None:
                continue
            if not isinstance(entries, list):
                problems.append("the CrowdSec whitelist gives %s as %r, not a list" % (key, entries))
                continue
            for entry in entries:
                try:
                    if not isinstance(entry, str):
                        raise ValueError
                    if ipaddress.ip_network(entry.strip(), strict=False).overlaps(dmz):
                        problems.append("the CrowdSec whitelist entry %s covers DMZ_SUBNET, so no DMZ host can be banned" % entry)
                except ValueError:
                    problems.append("the CrowdSec whitelist entry %r is not an address range" % (entry,))
print("\n".join(problems) or "CLEAN")
' "${RENDERED}" "${ROOT}/config/templates/bouncer/firewall-bouncer.yaml.tmpl" "${ROOT}"
  )"
  cs_image="$(sed -n 's/^image //p' <<<"${crowdsec_problems}")"
  cs_entry="$(sed -n 's/^entry //p' <<<"${crowdsec_problems}")"
  crowdsec_problems="$(sed '/^image /d; /^entry /d' <<<"${crowdsec_problems}")"
  case "${crowdsec_problems}" in
    CLEAN) pass "the LAPI is published on loopback alone, below 1024, where the bouncer looks, the DMZ can earn a CrowdSec decision, whatever its reverse DNS says, and CrowdSec starts through start.sh, mounted read-only, so a start without the internet still serves its bans" ;;
    UNREADABLE|"") bad "could not read crowdsec from the stacks' model: the LAPI's port, the DMZ's CrowdSec standing and CrowdSec's start are unverified" ;;
    *) while IFS= read -r line; do bad "${line}"; done <<<"${crowdsec_problems}" ;;
  esac
  # start.sh ends by running the image's entrypoint by name. Where the image is
  # at hand, ask it, so a release that renames its entrypoint fails here and
  # not as a container that cannot start. Not pulled is said, not passed.
  # A test of the repository against the image, which make setup leaves out.
  if ((INSTALL)) || [[ -z "${cs_image}" || -z "${cs_entry}" ]]; then
    :
  elif ! timeout 20 podman image exists "${cs_image}" </dev/null >/dev/null 2>&1; then
    note "start.sh's last step was not compared with ${cs_image}'s entrypoint: not pulled into this user's storage, or Podman is not here"
  elif cs_ep="$(timeout 20 podman image inspect -f '{{json .Config.Entrypoint}}' "${cs_image}" </dev/null 2>/dev/null)"; then
    if [[ "${cs_ep}" == "[\"/bin/bash\",\"${cs_entry}\"]" ]]; then
      pass "start.sh ends by running ${cs_entry}, the entrypoint of ${cs_image%%@*} itself"
    else
      bad "${cs_image%%@*} starts with ${cs_ep}, not /bin/bash ${cs_entry}, which start.sh runs: read the release's entrypoint and change start.sh's last line to match"
    fi
  else
    note "could not read ${cs_image}'s entrypoint, so start.sh's last step was not compared with it"
  fi
else
  note "python3 absent: skipping the LAPI port, CrowdSec whitelist and CrowdSec start checks"
fi

# The LAPI allowlist crowdsec-setup.sh keeps: the rendered whitelist's ranges
# and CROWDSEC_ALLOWLIST's, of which it refuses a value that will not do
# before it changes anything (its --want, which needs no root). Judged here
# too, so a value written wrong stops make validate rather than the crowdsec
# step of a reload.
if command -v python3 >/dev/null && python3 -c 'import yaml' 2>/dev/null; then
  if allow="$("${ROOT}/scripts/crowdsec-setup.sh" --want "${RENDERED}/crowdsec/whitelists.yaml" 2>"${RENDERED}/.allow.err")"; then
    pass "CrowdSec's allowlist would hold $(grep -c . <<<"${allow}") addresses and ranges, from the whitelist${CROWDSEC_ALLOWLIST:+ and CROWDSEC_ALLOWLIST}"
  else
    while IFS= read -r line; do bad "${line}"; done <"${RENDERED}/.allow.err"
  fi
else
  note "python3 or PyYAML absent: CROWDSEC_ALLOWLIST was NOT judged"
fi

# The host bouncer reads its configuration into fixed structs with yaml.v2 and
# drops any key they lack without a word, so a misspelt option is its default:
# the package's own example still carries log_compression and log_max_backups,
# which nothing reads. These are the keys v0.0.36 parses (pkg/cfg/config.go
# and logging.go, and go-cs-bouncer v0.0.21's StreamBouncer). A key added here
# is checked against the installed version's source first, and smoke.sh fails
# an installed version the audit has not read.
if python3 -c 'import yaml' 2>/dev/null; then
  bouncer_rc=0
  bouncer_keys="$(python3 - "${RENDERED}/bouncer/firewall-bouncer.yaml" 2>&1 <<'BOUNCERPY'
import sys, yaml
top = {"mode", "pid_dir", "update_frequency", "daemonize", "disable_ipv6", "disable_ipv4",
       "deny_action", "deny_log", "deny_log_prefix", "blacklists_ipv4", "blacklists_ipv6",
       "ipset_type", "ipset_size", "ipset_disable_timeouts", "iptables_chains",
       "iptables_v4_chains", "iptables_v6_chains", "iptables_add_rule_comments",
       "supported_decisions_types", "nftables", "nftables_hooks", "pf", "prometheus",
       "log_level", "log_mode", "log_dir", "log_max_size", "log_max_files", "log_max_age",
       "compress_logs", "api_key", "api_url", "insecure_skip_verify", "cert_path", "key_path",
       "ca_cert_path", "retry_initial_connect", "scopes", "scenarios_containing",
       "scenarios_not_containing", "origins"}
family = {"enabled", "set-only", "table", "chain", "priority"}
nested = {"nftables": {"ipv4", "ipv6"}, "pf": {"anchor_name", "batch_size"},
          "prometheus": {"enabled", "listen_addr", "listen_port"}}
try:
    conf = yaml.safe_load(open(sys.argv[1]))
except (OSError, yaml.YAMLError) as exc:
    sys.exit(f"could not read the rendered firewall-bouncer.yaml: {exc}")
if not isinstance(conf, dict):
    sys.exit("the rendered firewall-bouncer.yaml is not a mapping")
def unknown(found, known):
    return sorted(str(k) for k in set(found) - known)
unread = unknown(conf, top)
for key, known in nested.items():
    if isinstance(conf.get(key), dict):
        unread += ["%s.%s" % (key, k) for k in unknown(conf[key], known)]
        if key == "nftables":
            for fam in ("ipv4", "ipv6"):
                if isinstance(conf[key].get(fam), dict):
                    unread += ["nftables.%s.%s" % (fam, k) for k in unknown(conf[key][fam], family)]
if unread:
    print("UNREAD " + " ".join(unread))
BOUNCERPY
)" || bouncer_rc=$?
  # Only a run that exits 0 is a verdict, so neither an error message nor a
  # key that happens to spell one is mistaken for a list of keys.
  case "${bouncer_rc}:${bouncer_keys}" in
    0:) pass "every key in the host bouncer's configuration is one crowdsec-firewall-bouncer v0.0.36 reads" ;;
    "0:UNREAD "*) bad "the host bouncer ignores these keys, so each is silently its default: ${bouncer_keys#UNREAD }" ;;
    *) bad "the host bouncer's key check did not run to completion: unverified, not passed:"
       printf '%s\n' "${bouncer_keys}" | sed 's/^/      /' ;;
  esac
else
  note "PyYAML absent: the host bouncer's keys were not checked"
fi

# Dozzle's setup wizard opens, with no login, for 15 minutes after a start that
# finds /data empty, and /data is a tmpfs. In that window it writes any setting
# not fixed by environment and, from v11.3, attaches remote agents, dialling
# whatever address it is given, and mints an agent certificate, which no
# variable locks. So config/static/dozzle/dozzle.yml, comments alone, is
# mounted read-only at /data/dozzle.yml: /data is then never empty, and the
# window never opens (FreshDataDir in internal/config/file.go at v11.6.6). The
# six locks stay, for a start without the file. Each restates a default but
# UPDATE_CONTAINERS, which is exactly why one gets deleted in a tidy-up. The
# lock is the point.
if command -v python3 >/dev/null; then
  compose_json >"${RENDERED}/dozzle.json"
  dozzle_setup="$(python3 - "${RENDERED}/dozzle.json" "${ROOT}" 2>&1 <<'DOZZLEPY'
import json, os, sys

compose, root = sys.argv[1:3]
try:
    svc = json.load(open(compose))["services"]["dozzle"]
except (OSError, ValueError, KeyError):
    sys.exit(print("UNREADABLE"))
env = svc.get("environment") or {}
problems = []
want = ("DOZZLE_AUTH_PROVIDER", "DOZZLE_ENABLE_ACTIONS", "DOZZLE_ENABLE_SHELL", "DOZZLE_AUTO_UPDATE",
        "DOZZLE_UPDATE_CONTAINERS", "DOZZLE_AUTO_CLEANUP")
missing = [k for k in want if k not in env]
if missing:
    problems.append("its setup wizard could write, unauthenticated, what these would lock were the mounted "
                    "dozzle.yml to go: %s" % " ".join(missing))
# The none provider gives every caller every role (userRoles in
# internal/web/cloud_chat.go at v11.6.6), so each switch is everyone's. With
# the shell on, inspect shows every variable's value, the Pi's secrets and
# each agent VM's, to a request by address, by a name of one label, as
# Uptime Kuma's on gw_logs, by a name under a local domain such as .lan or
# by one DOZZLE_SHELL_ALLOWED_HOSTS lists (inspectContainer in
# internal/web/inspect.go, shellAllowedOnHost in terminal.go). With actions
# on, Uptime Kuma and every administrator Traefik admits stop and start what
# the proxies allow.
for k, then in (("DOZZLE_ENABLE_SHELL", "inspect shows every variable's value, the Pi's secrets and each agent "
                                        "VM's"),
                ("DOZZLE_ENABLE_ACTIONS", "it stops, starts and restarts what the socket proxies allow")):
    if k in env and env[k] != "false":
        problems.append("%s is %r, not \"false\": with the none provider every caller holds every role, Uptime "
                        "Kuma and every administrator among them, and with it on %s" % (k, env[k], then))
# Anything else stops it at start (internal/cli/config_file.go at v11.6.6).
mode = env.get("DOZZLE_UPDATE_CONTAINERS")
if mode is not None and mode not in ("off", "labelled", "all"):
    problems.append("DOZZLE_UPDATE_CONTAINERS is %r, and it exits at start for anything but off, labelled or all"
                    % mode)
mode = env.get("DOZZLE_AUTO_CLEANUP")
if mode is not None and mode not in ("off", "daily", "weekly"):
    problems.append("DOZZLE_AUTO_CLEANUP is %r, and it exits at start for anything but off, daily or weekly"
                    % mode)
# The stacks' model may give a symlinked checkout as its real path, as Compose
# did: compare where the two lead, not how they are spelt.
marker = os.path.realpath(os.path.join(root, "config/static/dozzle/dozzle.yml"))
mounts = [v for v in svc.get("volumes") or [] if v.get("target") == "/data/dozzle.yml"]
if len(mounts) != 1 or mounts[0].get("type") != "bind" or \
        os.path.realpath(mounts[0].get("source") or "") != marker:
    problems.append("it does not mount config/static/dozzle/dozzle.yml at /data/dozzle.yml, so every start finds "
                    "/data empty and opens the setup wizard for 15 minutes to anyone who reaches it")
elif not mounts[0].get("read_only"):
    problems.append("it mounts /data/dozzle.yml writable: whatever is written there, into the checkout, it "
                    "applies at its next start")
if not os.path.isfile(marker):
    problems.append("config/static/dozzle/dozzle.yml is not a file")
else:
    try:
        lines = open(marker, encoding="utf-8").read().splitlines()
    except (OSError, UnicodeDecodeError) as exc:
        lines = []
        problems.append("config/static/dozzle/dozzle.yml cannot be read: %s" % exc)
    settings = [str(n) for n, line in enumerate(lines, 1) if line.strip() and not line.lstrip().startswith("#")]
    if settings:
        problems.append("config/static/dozzle/dozzle.yml holds more than comments, at line%s %s: Dozzle applies "
                        "every setting there the environment does not lock, and dials every agent it lists"
                        % ("s" if len(settings) > 1 else "", ", ".join(settings)))
# Its agents' pair, as host-prep.sh writes it from .env: root's files in a
# directory bound read-only, never the environment, where every reader of
# container inspect would see the key. A new pair changes the label, so the
# next up recreates Dozzle to read it, and DOZZLE_REMOTE_AGENT is the agent
# list .env holds.
for k, v in (("DOZZLE_CERT", "/run/dozzle-pair/cert.pem"), ("DOZZLE_KEY", "/run/dozzle-pair/key.pem")):
    if env.get(k) != v:
        problems.append("its %s is %r, not %r, where the pair host-prep.sh writes is bound" % (k, env.get(k), v))
for k in ("DOZZLE_CERT_PEM", "DOZZLE_KEY_PEM", "DOZZLE_CERT_PEM_FILE", "DOZZLE_KEY_PEM_FILE"):
    if k in env:
        problems.append("it sets %s: the pair goes in as root's files, never through the environment, which "
                        "Vector and Dozzle read through container inspect" % k)
pair = [v for v in svc.get("volumes") or [] if v.get("target") == "/run/dozzle-pair"]
if len(pair) != 1 or pair[0].get("type") != "bind" or pair[0].get("source") != "/etc/selfhost-gateway/dozzle-pair" \
        or not pair[0].get("read_only") or (pair[0].get("bind") or {}).get("create_host_path") is not False:
    problems.append("it does not bind /etc/selfhost-gateway/dozzle-pair read-only at /run/dozzle-pair with "
                    "create_host_path false, where host-prep.sh writes the pair its agents accept")
if str((svc.get("labels") or {}).get("selfhost.dozzle-pair", "")) != os.environ.get("DOZZLE_AGENT_CERT", ""):
    problems.append("its selfhost.dozzle-pair label is not DOZZLE_AGENT_CERT, which is what recreates it on a "
                    "new pair")
if str(env.get("DOZZLE_REMOTE_AGENT", "")) != os.environ.get("DOZZLE_REMOTE_AGENTS", ""):
    problems.append("its DOZZLE_REMOTE_AGENT is not .env's DOZZLE_REMOTE_AGENTS")
print("\n".join("FAIL " + p for p in problems) or "CLEAN")
DOZZLEPY
  )"
  case "${dozzle_setup}" in
    CLEAN) pass "Dozzle's setup wizard never opens: /data/dozzle.yml is mounted read-only, comments alone, and every setting it could write is locked by environment too, the shell and actions off. Its agents' pair is bound from root's files, never its environment" ;;
    UNREADABLE|"") bad "could not read the dozzle service from the stacks' model: its setup window is unverified" ;;
    *) while IFS= read -r line; do
         case "${line}" in
           "FAIL "*) bad "Dozzle: ${line#FAIL }" ;;
           *) bad "the Dozzle setup check itself failed: ${line}" ;;
         esac
       done <<<"${dozzle_setup}" ;;
  esac
else
  note "python3 absent: Dozzle's setup window was not checked"
fi

# Dozzle's agents and the pair it and they authenticate each other with
# (scripts/dozzle-pair.sh). Each end presents the pair and trusts its
# certificate alone, so the pair is held to what both ends ask of it: a
# certificate and its key, each authenticating itself to the other over TLS,
# as agent and as hub, and valid by this host's clock, which is tested first,
# since a pair outside its dates fails the handshake for that alone.
# DOZZLE_REMOTE_AGENTS needs it, and each entry is an address and a port, then
# a name and a group after each '|' (agent.ParseEndpoint,
# internal/container/agent/client.go at v11.6.6). Dozzle reads the variable as
# one CSV record with Go's encoding/csv (go-arg v1.6.1), which refuses a quote
# Python's csv takes and smoke.sh splits on bare commas, so a name or group is
# held to characters all three read alike, and no quote at all. Dozzle's own
# bridge reaches the VMs alone, an agent on 7007 and a VM's socket proxy on
# 2375 (gateway.nft), so each agent and each DOZZLE_REMOTE_HOSTS entry is held
# to a VM's address, as .env writes it, on that port.
# The pair from the environment load_env exported, which only this user can
# read in /proc, never an argument, which every local user can.
if command -v python3 >/dev/null; then
  dozzle_pair="$(DOZZLE_REMOTE_AGENTS="${DOZZLE_REMOTE_AGENTS:-}" DOZZLE_AGENT_CERT="${DOZZLE_AGENT_CERT:-}" \
    DOZZLE_AGENT_KEY="${DOZZLE_AGENT_KEY:-}" DOZZLE_REMOTE_HOSTS="${DOZZLE_REMOTE_HOSTS:-}" \
    env "${vm_env[@]}" VMS="${vms[*]}" python3 -I - 2>&1 <<'PAIRPY'
import base64, binascii, csv, os, re, socket, ssl, sys, tempfile, threading, time

cert, key = os.environ["DOZZLE_AGENT_CERT"], os.environ["DOZZLE_AGENT_KEY"]
out = []
agents = [e.strip() for e in next(csv.reader([os.environ["DOZZLE_REMOTE_AGENTS"]]), []) if e.strip()]
if '"' in os.environ["DOZZLE_REMOTE_AGENTS"]:
    out.append("FAIL DOZZLE_REMOTE_AGENTS holds a double quote, which Dozzle's CSV reading, this check's and smoke.sh's "
               "each take otherwise: name agents with letters, digits, spaces, dots, hyphens and underscores alone")
for entry in agents:
    parts = entry.split("|")
    m = re.fullmatch(r"([A-Za-z0-9.-]+):([0-9]{1,5})", parts[0])
    if len(parts) > 3 or not m or not 0 < int(m.group(2)) < 65536 or \
            not all(re.fullmatch(r"[A-Za-z0-9 ._-]+", part) for part in parts[1:]):
        out.append("FAIL DOZZLE_REMOTE_AGENTS entry %r is not host:port, then an optional |name and |group, each of "
                   "letters, digits, spaces, dots, hyphens and underscores" % entry)
if len({e.split("|")[0] for e in agents}) != len(agents):
    out.append("FAIL DOZZLE_REMOTE_AGENTS names an agent twice")
vms = {os.environ.get(v, ""): v for v in os.environ["VMS"].split() if os.environ.get(v)}
for entry in agents:
    host, _, port = entry.split("|")[0].rpartition(":")
    if host not in vms or port != "7007":
        out.append("FAIL DOZZLE_REMOTE_AGENTS names %s, and gateway.nft lets Dozzle's bridge reach an agent at a VM's "
                   "address on 7007 alone (%s)" % (entry.split("|")[0], ", ".join("%s:7007" % a for a in sorted(vms))))
for entry in (e.strip() for e in next(csv.reader([os.environ["DOZZLE_REMOTE_HOSTS"]]), []) if e.strip()):
    m = re.fullmatch(r"tcp://([^/:|]+):([0-9]+)", entry.split("|")[0])
    if not m or m.group(1) not in vms or m.group(2) != "2375":
        out.append("FAIL DOZZLE_REMOTE_HOSTS names %s, and gateway.nft lets Dozzle's bridge reach a remote host at a "
                   "VM's address on 2375 alone, as tcp://address:2375" % entry.split("|")[0])
if agents and not (cert and key):
    out.append("FAIL DOZZLE_REMOTE_AGENTS names agents, and .env holds no pair to present to them: "
               "./scripts/dozzle-pair.sh (make dozzle-pair) makes one, to copy into each agent VM's .env")
problem, until, start = None, None, None
if bool(cert) != bool(key):
    problem = "is half a pair"
elif cert:
    try:
        der = [base64.b64decode(v, validate=True) for v in (cert, key)]
    except (binascii.Error, ValueError):
        der, problem = None, "is not the base64 of two DER files, each on one line"
    if der:
        def pem(data, kind):
            body = base64.b64encode(data).decode()
            return "-----BEGIN %s-----\n%s\n-----END %s-----\n" % (
                kind, "\n".join(body[i:i + 64] for i in range(0, len(body), 64)), kind)
        with tempfile.TemporaryDirectory() as tmp:
            cpath, kpath = os.path.join(tmp, "cert.pem"), os.path.join(tmp, "key.pem")
            with open(cpath, "w") as fh:
                fh.write(pem(der[0], "CERTIFICATE"))
            with os.fdopen(os.open(kpath, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as fh:
                fh.write(pem(der[1], "PRIVATE KEY"))
            try:
                dates = ssl._ssl._test_decode_cert(cpath)
                until, start = (ssl.cert_time_to_seconds(dates[k]) for k in ("notAfter", "notBefore"))
                server, client = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER), ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
                client.check_hostname = False
                for ctx in (server, client):
                    ctx.load_cert_chain(cpath, kpath)
                    ctx.load_verify_locations(cpath)
                server.verify_mode = ssl.CERT_REQUIRED
            except (ssl.SSLError, ValueError, KeyError) as exc:
                problem = "is not a certificate and its key (%s)" % (getattr(exc, "reason", None) or exc)
            if not problem and start <= time.time() <= until:
                ends, got, why = socket.socketpair(), [], []
                for end in ends:
                    end.settimeout(10)
                def agent_end():
                    try:
                        with server.wrap_socket(ends[0], server_side=True) as s:
                            got.append(s.recv(1))
                    except (OSError, ssl.SSLError) as exc:
                        why.append("as the agent: %s" % (getattr(exc, "reason", None) or exc))
                t = threading.Thread(target=agent_end)
                t.start()
                try:
                    with client.wrap_socket(ends[1]) as c:
                        c.sendall(b"x")
                        c.recv(1)
                except ssl.SSLError as exc:
                    why.append("as the hub: %s" % (exc.reason or exc))
                except OSError:
                    pass
                t.join()
                if got != [b"x"]:
                    problem = "does not authenticate itself both ways, as Dozzle's hub and agent each require it to (%s)" % (
                        "; ".join(why) or "no answer")
if problem:
    out.append("FAIL DOZZLE_AGENT_CERT and DOZZLE_AGENT_KEY: the pair %s - ./scripts/dozzle-pair.sh --renew makes a new one" % problem)
elif until is not None and until < time.time():
    out.append("FAIL the Dozzle pair expired on %s - ./scripts/dozzle-pair.sh --renew makes a new one, to copy into each "
               "agent VM's .env" % time.strftime("%Y-%m-%d", time.gmtime(until)))
elif start is not None and start > time.time():
    out.append("FAIL the Dozzle pair is valid only from %s UTC, and this host's clock reads %s UTC: until then each end "
               "refuses it: timedatectl shows whether this clock or the one that made the pair is wrong" % (
                   time.strftime("%Y-%m-%d %H:%M", time.gmtime(start)), time.strftime("%Y-%m-%d %H:%M", time.gmtime())))
elif until is not None and until < time.time() + 60 * 86400:
    out.append("NOTE the Dozzle pair expires on %s - ./scripts/dozzle-pair.sh --renew makes a new one, to copy into each "
               "agent VM's .env before then" % time.strftime("%Y-%m-%d", time.gmtime(until)))
if not [l for l in out if l.startswith("FAIL")]:
    out.append("OK   %s" % ("the Dozzle pair authenticates itself both ways, as hub and as agent, until %s, and "
                            "DOZZLE_REMOTE_AGENTS names %d agent%s" % (
                                time.strftime("%Y-%m-%d", time.gmtime(until)), len(agents), "" if len(agents) == 1 else "s")
                            if until else "no Dozzle pair and no agents"))
print("\n".join(out))
PAIRPY
  )"
  while IFS= read -r line; do
    case "${line}" in
      "OK   "*) pass "${line#OK   }" ;;
      "FAIL "*) bad "${line#FAIL }" ;;
      "NOTE "*) note "${line#NOTE }" ;;
      *) bad "the Dozzle pair check itself failed: ${line}" ;;
    esac
  done <<<"${dozzle_pair}"
else
  note "python3 absent: the Dozzle pair and DOZZLE_REMOTE_AGENTS were not checked"
fi

# CONTAINERS=1 on the socket proxy also serves archive, export and attach/ws:
# any file in any container, volumes included, and a stdin into one. The
# mounted template refuses every container path but the list, json and logs,
# and is otherwise upstream's own, byte for byte, at the pinned tag. A
# bump copies haproxy.cfg from the new tag, puts the marked block back, and
# records both values here.
SOCKET_PROXY_TAG=v0.5.0
SOCKET_PROXY_TEMPLATE_SHA256=2de85de4cac6c8ae93de8be68d69b655533a77e1f5170b625e0eed4b126e8b4d
if command -v python3 >/dev/null; then
  compose_json >"${RENDERED}/socket-proxy.json"
  proxycheck="$(python3 - "${RENDERED}/socket-proxy.json" config/static/socket-proxy/haproxy.cfg.template \
                "${ROOT}" "${SOCKET_PROXY_TAG}" "${SOCKET_PROXY_TEMPLATE_SHA256}" 2>&1 <<'PROXYPY'
import hashlib, json, os, re, sys

compose, template, root, want_tag, want_sum = sys.argv[1:6]
try:
    svc = json.load(open(compose))["services"]["docker-socket-proxy"]
except (OSError, ValueError, KeyError):
    sys.exit(print("UNREADABLE"))
image = svc.get("image") or ""
print("image " + image)
problems = []
if image.partition("@")[0].rpartition(":")[2] != want_tag:
    problems.append("the stack pins %s, but the template was taken from %s: copy that tag's haproxy.cfg, "
                    "put the marked block back, and record the tag and its hash in validate.sh" % (image, want_tag))
target = "/usr/local/etc/haproxy/haproxy.cfg.template"
mounts = [v for v in svc.get("volumes") or [] if v.get("target") == target]
# The stacks' model may give a symlinked checkout as its real path, as Compose
# did: compare where the two lead, not how they are spelt.
source = os.path.realpath(os.path.join(root, template))
if not mounts:
    problems.append("docker-socket-proxy does not mount %s at %s, so the image's own template runs and "
                    "CONTAINERS=1 serves every container's files" % (template, target))
elif os.path.realpath(mounts[0].get("source") or "") != source or not mounts[0].get("read_only"):
    problems.append("%s is mounted from %s (read-only: %s), not from this checkout's %s, read-only"
                    % (target, mounts[0].get("source"), bool(mounts[0].get("read_only")), template))
try:
    raw = open(template, "rb").read()
except OSError as exc:
    sys.exit(print("\n".join(problems + ["cannot read %s: %s" % (template, exc)])))
# HAProxy splits its configuration at \n alone (3.4.0 src/tools.c:7636), then
# ends a line early at a \r as at a `#` (src/tools.c:6655-6661), where Python's
# splitlines also breaks at \r, \v, \f, \x1c-\x1e, \x85, U+2028 and U+2029. A
# rule after `# off` and a \f or a \r was a comment to HAProxy and a rule here,
# kept the hash, and archive was served (observed on 3.4.2). So the template
# holds printable ASCII, tabs and newlines alone, is split at \n, and is hashed
# as the bytes it is.
raw_lines = re.findall(rb"[^\n]*\n|[^\n]+\Z", raw)
stray = [n for n, l in enumerate(raw_lines, 1) if re.search(rb"[^\t\n -~]", l)]
if stray:
    problems.append("%s holds a byte other than printable ASCII, a tab or a newline on line %s%s, which "
                    "HAProxy may read otherwise than this check, so what it serves is unverified"
                    % (template, ", ".join(map(str, stray[:5])),
                       " and %d more" % (len(stray) - 5) if len(stray) > 5 else ""))
lines = [l.decode("utf-8", "replace") for l in raw_lines]
begins = [i for i, l in enumerate(lines) if l.strip().startswith("# BEGIN selfhost-gateway")]
ends = [i for i, l in enumerate(lines) if l.strip() == "# END selfhost-gateway"]
if len(begins) != 1 or len(ends) != 1 or ends[0] < begins[0]:
    problems.append("%s must hold one '# BEGIN selfhost-gateway' ... '# END selfhost-gateway' block, "
                    "but it holds %d BEGIN and %d END" % (template, len(begins), len(ends)))
else:
    b, e = begins[0], ends[0]
    got = hashlib.sha256(b"".join(raw_lines[:b] + raw_lines[e + 1:])).hexdigest()
    if got != want_sum:
        problems.append("outside its marked block %s is no longer upstream's %s haproxy.cfg (sha256 %s, want %s)"
                        % (template, want_tag, got, want_sum))
    # The hash above cannot see where the block sits. Its rule judges only what
    # reaches its own section: moved into backend docker-events, it stops
    # nothing but /events, and archive is served again (observed on 3.4.2).
    # Sections as HAProxy 3.4.0 registers them (REGISTER_CONFIG_SECTION and
    # flt_spoe.c), by first word, whatever the indentation.
    heads = [i for i, l in enumerate(lines) if re.match(
        r"\s*(global|defaults|frontend|backend|listen|userlist|peers|mailers|resolvers|namespace_list|"
        r"traces|fcgi-app|log-forward|log-profile|http-errors|crt-store|healthcheck|ring|acme|cache|"
        r"spoe-agent|spoe-group|spoe-message)(\s|$)", l)]
    head = max((i for i in heads if i < b), default=None)
    section = lines[head].split() if head is not None else []
    if section[:2] != ["frontend", "dockerfrontend"]:
        problems.append("the marked block sits in '%s', not in frontend dockerfrontend, which every request "
                        "passes. There it judges only what reaches that section" % " ".join(section or ["no section"]))
    else:
        end = min((i for i in heads if i > head), default=len(lines))
        frontend = range(head + 1, end)
        gets = [i for i in frontend if re.match(r"\s*http-request\s+deny\s+unless\s+METH_GET\b", lines[i])]
        allows = [i for i in frontend if re.match(r"\s*http-request\s+allow\b", lines[i])]
        if not gets or not allows or not gets[0] < b or not e < allows[0]:
            problems.append("the marked block does not sit between frontend dockerfrontend's 'http-request deny "
                            "unless METH_GET' and its first http-request allow, which HAProxy applies first")
    # Anything else in the block may undo the rule unseen: a `.if` that is
    # never true around it, or an allow whose keyword is quoted, kept the hash
    # and served archive (observed on 3.4.2). So the block holds the rule and
    # comments alone.
    body = [l.strip() for l in lines[b + 1:e] if l.strip() and not l.lstrip().startswith("#")]
    form = re.compile(r"http-request deny if \{ path,url_dec -m reg -i (\S+) \} "
                      r"!\{ path,url_dec -m reg -i (\S+) \}")
    rules = [m for m in map(form.fullmatch, body) if m]
    others = [l for l in body if not form.fullmatch(l)]
    rule = rules[0] if len(rules) == 1 and not others else None
    # HAProxy reads each word before it compiles one: `\x2e` is a bare dot to
    # it, `\\`, `\t`, `\n`, `\r`, `\#`, `\'`, `\"` and `\ ` are escapes, a quote
    # or a `#` changes the word, and a `$` counts only between double quotes
    # (3.4.0 src/tools.c parse_line, opts at src/cfgparse.c:1489-1490). The
    # entrypoint's sed rewrites `${BIND_CONFIG}` first (docker-socket-proxy
    # v0.5.0 docker-entrypoint.sh). A regex `|\x2e\x2a` kept the hash and every
    # test below, and served archive (observed on 3.4.2). PCRE2 then compiles
    # bytes: HAProxy asks for neither UTF nor UCP (3.4.0 src/regex.c:345-351),
    # so -i folds ASCII letters alone (PCRE2 10.47 pcre2_chartables.c.dist),
    # where Python's re.I folds ſ to s and ı to i. `containerſ` passed every
    # test, and archive was served (observed). So a word holds printable ASCII
    # alone, no POSIX class, and a backslash only before \d, \w, \s, \b, their
    # capitals, or a punctuation mark but another backslash, which both read
    # alike.
    unread = [x for x in rule.groups()
              if re.search(r"[^!-~]|['\"#]|\$\{|\[[:.=]|\\(?![dDwWsSbB])([A-Za-z0-9\\]|$)", x)] if rule else []
    if others:
        problems.append("the marked block holds what this check reads as neither its rule nor a comment, "
                        "and any of it may undo the rule unseen: %s" % ", ".join("'%s'" % l for l in others))
    elif not rule:
        problems.append("the marked block does not hold the single 'http-request deny if { ... } !{ ... }' "
                        "rule this check reads, so what it refuses is unverified")
    elif unread:
        problems.append("the marked rule's regex %s holds a character other than printable ASCII, an escape, "
                        "a quote, a '#', a '${' or a POSIX class that HAProxy, PCRE2 or the entrypoint reads "
                        "otherwise than this check would, so what it refuses is unverified"
                        % " and ".join("'%s'" % x for x in unread))
    else:
        # HAProxy's -m reg searches unanchored, and -i ignores case, in ASCII.
        scope, keep = (re.compile(x, re.ASCII | re.I) for x in rule.groups())
        cid = "0123456789ab" * 5 + "cdef"
        must_refuse = ["/containers/gw-wg-easy/archive", "/v1.47/containers/gw-wg-easy/archive",
                       "/containers/%s/export" % cid, "/containers/gw-wg-easy/changes",
                       "/containers/gw-wg-easy/top", "/containers/gw-wg-easy/attach/ws",
                       "/CONTAINERS/gw-wg-easy/ARCHIVE", "/containers/gw-wg-easy/json/../archive",
                       "/containers/gw-wg-easy/logs/x", "/containers/gw-wg-easy",
                       "/v1.55/containers/gw-traefik/stats"]
        must_pass = ["/containers/json", "/v1.55/containers/json", "/containers/gw-traefik/json",
                     "/v1.54/containers/%s/json" % cid, "/containers/gw-traefik/logs",
                     "/_ping", "/version", "/events"]
        refused = lambda p: bool(scope.search(p)) and not keep.search(p)
        let_through = [p for p in must_refuse if not refused(p)]
        broken = [p for p in must_pass if refused(p)]
        if let_through:
            problems.append("the marked rule lets through: %s" % " ".join(let_through))
        if broken:
            problems.append("the marked rule refuses what Vector or a probe calls: %s" % " ".join(broken))
# Each env() the template reads opens part of Podman's API to every member of
# gw_socket, and POST opens every method on it: with POST=1 one created a
# network and joined a container to it (observed on v0.5.0). Only what Vector
# calls may be on, with the ping and the version, which tell nothing of a
# container, and the image sets the rest to 0. INFO was Dozzle's, which has a
# proxy of its own. HAProxy reads a value as true when it starts with a nonzero
# integer, so "true" is off and "1 " is on (3.4.0 src/sample.c c_str2int,
# observed on 3.4.2).
CALLED = {"EVENTS", "PING", "VERSION", "CONTAINERS"}
env = svc.get("environment") or {}
for name in sorted(set(re.findall(r"\benv\(([A-Za-z0-9_]+)\)", raw.decode("ascii", "replace"))) - CALLED):
    value = env.get(name)
    if value is None or not int(re.match(r"[-+]?([0-9]*)", str(value)).group(1) or 0):
        continue
    if name == "POST":
        problems.append("docker-socket-proxy sets POST to %r, which HAProxy reads as true, so every member of "
                        "gw_socket may write to Podman through it as well as read: create a network and join "
                        "a container to it, among the rest" % value)
    else:
        problems.append("docker-socket-proxy sets %s to %r, which HAProxy reads as true, so every member of "
                        "gw_socket is served what it opens, which Vector never calls"
                        % (name, value))
print("\n".join(problems) if problems else "CLEAN")
PROXYPY
  )"
  proxy_image="$(sed -n 's/^image //p' <<<"${proxycheck}")"
  proxycheck="$(sed '/^image /d' <<<"${proxycheck}")"
  if [[ "${proxycheck}" == CLEAN ]]; then
    pass "the socket proxy runs upstream's ${SOCKET_PROXY_TAG} template with only the container list, json and logs left under /containers, and opens only what its readers call, for GET alone"
  elif [[ "${proxycheck}" == UNREADABLE ]]; then
    bad "could not read docker-socket-proxy from the stacks' model: what CONTAINERS=1 serves is unverified"
  else
    bad "the socket proxy's template or environment serves more than its readers call, or the check itself failed:"
    printf '%s\n' "${proxycheck}" | sed 's/^/      /'
  fi
  # The recorded hash is only as good as the copy it was taken from. Where the
  # image is at hand, ask it. Not pulled is said, not passed. A test of the
  # repository against the image, which make setup leaves out.
  if ((INSTALL)) || [[ -z "${proxy_image}" ]]; then
    :
  elif ! timeout 20 podman image exists "${proxy_image}" </dev/null >/dev/null 2>&1; then
    note "the socket proxy's template was not compared with ${proxy_image} itself: not pulled into this user's storage, or Podman is not here"
  elif image_sum="$(timeout 60 podman run --rm --pull never --network none --entrypoint sha256sum \
                      "${proxy_image}" /usr/local/etc/haproxy/haproxy.cfg.template </dev/null 2>/dev/null)" &&
       [[ "${image_sum%% *}" =~ ^[0-9a-f]{64}$ ]]; then
    if [[ "${image_sum%% *}" == "${SOCKET_PROXY_TEMPLATE_SHA256}" ]]; then
      pass "${proxy_image} carries the template the mounted copy was taken from"
    else
      bad "${proxy_image} carries a template with sha256 ${image_sum%% *}, not the ${SOCKET_PROXY_TEMPLATE_SHA256} recorded here:"
      printf '      the tag was re-published or the copy taken elsewhere. Copy it from the image again\n'
    fi
  else
    note "could not read the template out of ${proxy_image}, so it was not compared with the mounted copy"
  fi
else
  note "python3 absent: what the socket proxy serves under /containers was not checked"
fi

# The off-box sink is the one copy of the access log that leaves the house,
# and remote_redacted is all that blanks the credentials in it. Where Vector's
# image is at hand, the remap is run on a line for each credential it must
# blank and on look-alikes it must leave, so a regex that compiles but misses
# fails here rather than in a provider's search box. Not pulled is said.
if command -v python3 >/dev/null; then
  redact_dir="${RENDERED}/.redact"
  mkdir -p "${redact_dir}"
  vector_image="$(compose_json | python3 -c 'import json, sys
try:
    print((json.load(sys.stdin)["services"]["vector"] or {}).get("image") or "")
except Exception:
    print("")' 2>/dev/null)"
  if ! python3 - "${ROOT}/config/templates/vector/remote.yaml.tmpl" "${redact_dir}" <<'REDACTPY'
import json, sys, yaml
template, out = sys.argv[1], sys.argv[2]
source = yaml.safe_load(open(template))["transforms"]["remote_redacted"]["source"]
open(out + "/prog.vrl", "w").write(source)
J = "/auth/eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl"
CASES = [
    ("/rest/stream.view?u=anna\\u0026p=enc:736563726574\\u0026v=1.16.1\\u0026c=Symfonium",
     "/rest/stream.view?u=anna\\u0026p=REDACTED\\u0026v=1.16.1\\u0026c=Symfonium"),
    ("/rest/getCoverArt.view?id=al-1\\u0026u=anna\\u0026p=hunter2",
     "/rest/getCoverArt.view?id=al-1\\u0026u=anna\\u0026p=REDACTED"),
    ("/rest/ping.view?u=anna\\u0026t=26719a1196d2a940705a59634eb18eab\\u0026s=c19b2d\\u0026f=json",
     "/rest/ping.view?u=anna\\u0026t=REDACTED\\u0026s=c19b2d\\u0026f=json"),
    ("/rest/ping.view?apiKey=abc123\\u0026v=1.16.1", "/rest/ping.view?apiKey=REDACTED\\u0026v=1.16.1"),
    ("/socket?api_key=deadbeef\\u0026deviceId=1", "/socket?api_key=REDACTED\\u0026deviceId=1"),
    ("/if/flow/enrol/?itoken=0f1e2d", "/if/flow/enrol/?itoken=REDACTED"),
    ("/api/v3/flows/executor/enrol/?query=itoken%3D0f1e2d", "/api/v3/flows/executor/enrol/?query=REDACTED"),
    ("/api/v3/flows/executor/recover/?lang=en\\u0026query=flow_token%3DT0k3n",
     "/api/v3/flows/executor/recover/?lang=en\\u0026query=REDACTED"),
    ("/if/flow/sign-in/?client_id=web\\u0026next=%2Fsearch%3Fq%3Dprivate",
     "/if/flow/sign-in/?client_id=web\\u0026next=REDACTED"),
    ("/callback?code=abc\\u0026state=xyz", "/callback?code=REDACTED\\u0026state=REDACTED"),
    ("/openid-cb?token=s3ss10n", "/openid-cb?token=REDACTED"),
    ("/alerts/ws?since=1\\u0026auth=QmFzaWMgWDpZ", "/alerts/ws?since=1\\u0026auth=REDACTED"),
    ("/alerts/json?authorization=Bearer%20tk_abc", "/alerts/json?authorization=REDACTED"),
    ("/logout?id_token_hint=eyJx.eyJy.z", "/logout?id_token_hint=REDACTED"),
    ("/outpost.goauthentik.io/start?rd=https://search.example.org/search?q=private",
     "/outpost.goauthentik.io/start?rd=REDACTED"),
    ("/en-GB" + J, "/en-GB/auth/REDACTED"),
    ("/search?q=hello\\u0026p=2\\u0026t=week", "/search?q=hello\\u0026p=2\\u0026t=week"),
    ("/web/index.html?p=3\\u0026theme=dark", "/web/index.html?p=3\\u0026theme=dark"),
    ("/search?q=tokenomics\\u0026ard=1", "/search?q=tokenomics\\u0026ard=1"),
    ("/search?q=a\\u0026author=knuth", "/search?q=a\\u0026author=knuth"),
    ("/api/graph?query=itoken%3Dhow", "/api/graph?query=itoken%3Dhow"),
    ("/api/v1/auth/anonymous", "/api/v1/auth/anonymous"),
]
line = '{"RequestHost":"music.example.org","RequestPath":"%s","DownstreamStatus":200}'
with open(out + "/in.ndjson", "w") as f:
    for given, _ in CASES:
        f.write(json.dumps({"message": line % given}) + "\n")
with open(out + "/want.json", "w") as f:
    json.dump([line % want for _, want in CASES], f)
REDACTPY
  then
    bad "could not read remote_redacted out of vector/remote.yaml.tmpl, so what the off-box sink blanks is unverified"
  elif ((INSTALL)); then
    :
  elif [[ -z "${vector_image}" ]]; then
    note "Vector's image is not in the stacks' model, so remote_redacted was not run on sample lines"
  elif ! timeout 20 podman image exists "${vector_image}" </dev/null >/dev/null 2>&1; then
    note "remote_redacted was not run on sample lines: ${vector_image} is not pulled into this user's storage, or Podman is not here"
  elif redacted="$(timeout 120 podman run --rm --pull never --network none -v "${redact_dir}:/t:ro,Z" \
                     --entrypoint /usr/local/bin/vector "${vector_image}" \
                     vrl --input /t/in.ndjson --program /t/prog.vrl --print-object </dev/null 2>/dev/null)"; then
    redactcheck="$(python3 -c '
import json, sys
want = json.load(open(sys.argv[1]))
got = []
for raw in sys.stdin:
    raw = raw.strip()
    if raw.startswith("{"):
        got.append(str(json.loads(raw).get("message")))
if len(got) != len(want):
    print("the remap returned %d events for %d lines" % (len(got), len(want)))
for g, w in zip(got, want):
    if g != w:
        print("gave %s" % g)
        print("  not %s" % w)
' "${redact_dir}/want.json" <<<"${redacted}")"
    if [[ -z "${redactcheck}" ]]; then
      pass "remote_redacted blanks each credential the access log can carry on sample lines in ${vector_image}, and leaves their look-alikes"
    else
      bad "remote_redacted ships a credential off the box, or blanks what it should leave, in ${vector_image}:"
      printf '%s\n' "${redactcheck}" | sed 's/^/      /'
    fi
  else
    bad "${vector_image} refused remote_redacted's program, so the off-box sink would not start:"
    printf '      run vector vrl on it to see why\n'
  fi
else
  note "python3 absent: what the off-box sink blanks was not run on sample lines"
fi

# wg-easy 15 is configured once, from INIT_*, and several ways of getting that
# wrong fail silently or worse, each of these was observed against 15.4.0: an
# incomplete group 1 leaves the setup wizard open, and an anonymous request to
# it created the administrator. INIT_IPV4_CIDR without its IPv6 pair was
# ignored and 10.8.0.0/24 kept. PASSWORD_HASH stops the container at start,
# and the booleans count only as the exact string "true".
if command -v python3 >/dev/null; then
  wgeasy="$(
    compose_json |
    WG_SUBNET="${WG_SUBNET:-}" python3 -c '
import json, os, re, sys
try:
    svc = json.load(sys.stdin)["services"]["wg-easy"]
except (ValueError, KeyError):
    print("UNREADABLE")
    sys.exit(0)
env = svc.get("environment") or {}
problems = []
for key in ("PASSWORD", "PASSWORD_HASH"):
    if key in env:
        problems.append("%s is set: wg-easy 15 refuses to start with it" % key)
if env.get("DISABLE_IPV6") != "true":
    problems.append("DISABLE_IPV6 is not the string true: peers would get IPv6 and a v6 masquerade")
if env.get("INSECURE") == "true":
    problems.append("INSECURE is true: the session cookie on vpn.DOMAIN loses its Secure flag")
# From 15.5.0 WG_INTERFACE names the interface, and wg-easy renames its rows to
# it at every start (renameInterface, src/server/database/sqlite.ts at v15.5.0).
if env.get("WG_INTERFACE", "wg0") != "wg0":
    problems.append("WG_INTERFACE is %r, not wg0: gateway.nft holds peers to their own addresses on wg0, and "
                    "wg-easy-config.sh reads the rows named wg0" % env["WG_INTERFACE"])
if env.get("INIT_ENABLED") != "true":
    problems.append("INIT_ENABLED is not the string true: the first start would open the setup wizard")
missing = [k for k in ("INIT_USERNAME", "INIT_PASSWORD", "INIT_HOST", "INIT_PORT") if not env.get(k)]
if missing:
    problems.append("%s empty: setup is never marked done and the wizard stays open" % ", ".join(missing))
if bool(env.get("INIT_IPV4_CIDR")) != bool(env.get("INIT_IPV6_CIDR")):
    problems.append("INIT_IPV4_CIDR and INIT_IPV6_CIDR must be set together, or neither is applied")
if env.get("INIT_IPV4_CIDR") and env.get("INIT_IPV4_CIDR") != os.environ["WG_SUBNET"]:
    problems.append("INIT_IPV4_CIDR is not WG_SUBNET: lan-only, CrowdSec and the firewall would not match the tunnel")
tag = (svc.get("image") or "").partition("@")[0].rpartition(":")[2]
if not re.fullmatch(r"\d+\.\d+\.\d+", tag):
    problems.append("image tag %r is not an exact x.y.z: the options here were verified against one release" % tag)
print("\n".join(problems) if problems else "CLEAN")
' 2>&1
  )"
  # CLEAN is printed only when the check ran to the end, so a crash in it: a
  # syntax error, a changed schema: reads as a failure, never as a pass.
  if [[ "${wgeasy}" == CLEAN ]]; then
    pass "wg-easy seeds a complete, IPv4-only configuration on its first start"
  elif [[ "${wgeasy}" == UNREADABLE ]]; then
    bad "could not read the wg-easy service from the stacks' model: its first-start settings are unverified"
  else
    bad "wg-easy's first start would go wrong, or the check itself failed:"
    printf '%s\n' "${wgeasy}" | sed 's/^/      /'
  fi
else
  note "python3 absent: wg-easy's first-start settings were not checked"
fi

# A port entry with no host address publishes on every address the Pi has, wg0
# and the DMZ's included, and the stacks' model renders an empty
# `${DNS_VIP:-}:53:53/udp` exactly that way, as Compose did, so a missing
# value would widen DNS silently rather than fail. Unbound is AdGuard's
# upstream by address, the same address on both hosts, because AdGuard
# resolves an upstream NAME through its public bootstrap servers, never
# through its container's resolvers. keepalived probes it there too. AdGuard's
# own address on gw_edge is fixed for Squid, which resolves there.
# AdGuard's work volume is mounted nocopy, or the 0700 it asks for is lost. And
# its setup wizard suggests the admin port Traefik routes to, since the wizard's
# own default, 80, leaves dns.DOMAIN answering 502 and the container unhealthy.
if command -v python3 >/dev/null; then
  compose_json >"${RENDERED}/.compose.json"
  dnsnet="$(python3 - "${RENDERED}/.compose.json" "${RENDERED}/traefik/dynamic/adguard.yaml" 2>&1 <<'DNSNETPY'
import ipaddress, json, os, re, sys

UNBOUND = "172.28.1.53"
ADGUARD_EDGE = "172.28.0.12"
try:
    services = json.load(open(sys.argv[1]))["services"]
    agh, unbound = services["adguardhome"], services["unbound"]
except (OSError, ValueError, KeyError):
    print("UNREADABLE")
    sys.exit(0)
problems = []
ports = agh.get("ports") or []
if not ports:
    problems.append("adguardhome publishes no ports at all")
for p in ports:
    if (p.get("host_ip") or "") in ("", "0.0.0.0", "::"):
        problems.append("adguardhome publishes %s/%s on every host address, each entry must name "
                        "PI_LAN_IP or DNS_VIP" % (p.get("published"), p.get("protocol")))
# With failover off the DNS_VIP entries fall back to PI_LAN_IP, and only
# tools/quadlet.py's merging of identical entries, as Compose merged them,
# stops Podman being asked to bind the same address twice.
seen = [(p.get("host_ip"), str(p.get("published")), p.get("protocol") or "tcp") for p in ports]
want = {(ip, "53", proto) for ip in {os.environ.get("PI_LAN_IP", ""), os.environ.get("DNS_VIP", "")} - {""}
        for proto in ("udp", "tcp")}
if len(seen) != len(set(seen)):
    problems.append("adguardhome publishes the same address twice: %s, which Podman would bind twice. "
                    "tools/quadlet.py has stopped merging identical entries" % sorted(seen))
elif set(seen) != want:
    problems.append("adguardhome publishes %s, not port 53 over UDP and TCP on exactly %s"
                    % (sorted(seen), " and ".join(sorted({w[0] for w in want}))))
work = [v for v in agh.get("volumes") or [] if v.get("target") == "/opt/adguardhome/work"]
if not work or not (work[0].get("volume") or {}).get("nocopy"):
    problems.append("adguardhome mounts /opt/adguardhome/work without nocopy: on a fresh volume Podman "
                    "copies the image's 0755 directory over the 0700 host-prep.sh sets, and AdGuard warns "
                    "about it at every start")
web = str((agh.get("environment") or {}).get("ADGUARD_HOME_DEFAULT_WEB_PORT") or "")
try:
    routed = (re.findall(r"http://adguardhome:(\d+)", open(sys.argv[2]).read()) or [""])[0]
except OSError:
    routed = ""
if not web or web != routed:
    problems.append("adguardhome's setup wizard suggests admin port %s while Traefik routes to %s: "
                    "accepting the suggestion leaves dns.DOMAIN answering 502 and the container unhealthy"
                    % (web or "80 (ADGUARD_HOME_DEFAULT_WEB_PORT is unset)", routed or "no port"))
got = ((unbound.get("networks") or {}).get("dns") or {}).get("ipv4_address")
if got != UNBOUND:
    problems.append("unbound's address on gw_dns is %r, not %s: AdGuard's upstream (%s:53), the "
                    "standby's and keepalived's probe all name that address" % (got, UNBOUND, UNBOUND))
m = re.search(r'"gw_dns\|([^|]+)\|', open("scripts/host-prep.sh").read())
try:
    subnet = ipaddress.ip_network(m.group(1)) if m else None
except ValueError:
    subnet = None
if subnet is None:
    problems.append("could not read gw_dns's subnet from host-prep.sh's NETWORKS")
elif ipaddress.ip_address(UNBOUND) not in subnet:
    problems.append("%s is outside gw_dns (%s in host-prep.sh), so Podman cannot assign it" % (UNBOUND, subnet))
got = ((agh.get("networks") or {}).get("edge") or {}).get("ipv4_address")
if got != ADGUARD_EDGE:
    problems.append("adguardhome's address on gw_edge is %r, not %s: Squid's dns_nameservers, Traefik's "
                    "route to its admin port and the hosts lines all name that address" % (got, ADGUARD_EDGE))
try:
    squid = open("config/templates/squid/gateway.conf.tmpl").read()
except OSError:
    squid = ""
if not re.search(r"^dns_nameservers %s$" % re.escape(ADGUARD_EDGE), squid, re.M):
    problems.append("Squid's template does not resolve at %s, AdGuard on gw_edge: any other address "
                    "either leaves the bridge and comes back through NAT, or is not AdGuard"
                    % ADGUARD_EDGE)
print("\n".join(problems) if problems else "CLEAN")
DNSNETPY
)"
  if [[ "${dnsnet}" == CLEAN ]]; then
    pass "AdGuard publishes 53 on PI_LAN_IP$( ((FAILOVER)) && printf ' and DNS_VIP') alone, its work volume keeps 0700, its wizard suggests the port Traefik routes to, Squid resolves at its 172.28.0.12 on gw_edge and Unbound sits at 172.28.1.53 on gw_dns"
  elif [[ "${dnsnet}" == UNREADABLE ]]; then
    bad "could not read adguardhome and unbound from the stacks' model: their addresses are unverified"
  else
    bad "AdGuard's, Unbound's or Squid's resolver settings are wrong, or the check failed:"
    printf '%s\n' "${dnsnet}" | sed 's/^/      /'
  fi
else
  note "python3 absent: AdGuard's published addresses, Unbound's address and Squid's resolver were not checked"
fi

# Authentik keeps uploads below /data/media, which its image links to /media,
# outside the volume. Copied onto a fresh gw_authentik_media, the link puts
# every upload in the container's own layer, lost at a recreate and never
# backed up, so both services mount the volume nocopy.
# The secrets that left the environment for files (docs/secrets.md): no
# service's environment carries their values, each consumer names its file,
# and binds the directory secret-files.sh writes it in, read-only and never
# made by Podman, as the group the script gives that directory to. Container
# inspect shows an environment to whatever reads the socket through a proxy,
# Vector and Dozzle here. The DDNS updater and the standby sync are read with
# their profiles on, whether or not .env turns them on.
if command -v python3 >/dev/null; then
  compose --profile ddns --profile standby-sync config --format json >"${RENDERED}/.compose-profiled.json" 2>/dev/null
  secretfiles="$(python3 - "${RENDERED}/.compose-profiled.json" 2>&1 <<'SECRETSPY'
import json, os, re, sys

try:
    services = json.load(open(sys.argv[1]))["services"]
except (OSError, ValueError, KeyError):
    print("UNREADABLE")
    sys.exit(0)
problems = []
values = {key: os.environ.get(key, "") for key in ("AUTHENTIK_SECRET_KEY", "PG_PASS", "CF_DNS_API_TOKEN",
                                                    "CF_EMAIL_SEND_TOKEN", "NTFY_PASSWORD", "NTFY_READER_PASSWORD",
                                                    "CF_DDNS_API_TOKEN", "ADGUARD_PASSWORD", "STANDBY_ADGUARD_PASSWORD")}
groups = dict(re.findall(r'\("(\w+)", (\d+), \[', open("scripts/secret-files.sh").read()))
for name, svc in sorted(services.items()):
    for key, value in sorted((svc.get("environment") or {}).items()):
        for secret, have in values.items():
            if have and value and have in str(value):
                problems.append("%s's %s carries %s from .env, which container inspect shows to whatever reads "
                                "Podman's socket" % (name, key, secret))
authentik = {"AUTHENTIK_SECRET_KEY": "file:///run/secrets/secret_key",
             "AUTHENTIK_POSTGRESQL__PASSWORD": "file:///run/secrets/pg_pass"}
want = {"authentik-server": ("authentik", authentik),
        "authentik-worker": ("authentik", dict(authentik, AUTHENTIK_EMAIL__PASSWORD="file:///run/secrets/email_token")),
        "authentik-postgres": ("postgres", {"POSTGRES_PASSWORD_FILE": "/run/secrets/pg_pass"}),
        "traefik": ("traefik", {"CF_DNS_API_TOKEN_FILE": "/run/secrets/cf_dns_api_token"}),
        "ntfy": ("ntfy", {}),
        "cloudflare-ddns": ("ddns", {"CLOUDFLARE_API_TOKEN_FILE": "/run/secrets/api_token"}),
        "adguardhome-sync": ("sync", {"ORIGIN_PASSWORD_FILE": "/run/secrets/origin_password",
                                      "REPLICA1_PASSWORD_FILE": "/run/secrets/replica1_password"})}
for name, (folder, keys) in sorted(want.items()):
    svc = services.get(name) or {}
    env = svc.get("environment") or {}
    for key, value in sorted(keys.items()):
        if env.get(key) != value:
            problems.append("%s's %s is %r, not %r" % (name, key, env.get(key), value))
    for key in ("POSTGRES_PASSWORD", "CF_DNS_API_TOKEN", "CLOUDFLARE_API_TOKEN", "ORIGIN_PASSWORD", "REPLICA1_PASSWORD"):
        if key in env:
            problems.append("%s is given %s as well" % (name, key))
    uid, _, gid = str(svc.get("user") or "").partition(":")
    if uid and gid != groups.get(folder):
        problems.append("%s runs as %s, and secret-files.sh gives secrets/%s to group %s: it could not read its files"
                        % (name, svc["user"], folder, groups.get(folder)))
    binds = [v for v in svc.get("volumes") or [] if v.get("target") == "/run/secrets"]
    if len(binds) != 1 or binds[0].get("type") != "bind" or \
            binds[0].get("source") != "/etc/selfhost-gateway/secrets/" + folder or \
            not binds[0].get("read_only") or (binds[0].get("bind") or {}).get("create_host_path") is not False:
        problems.append("%s does not bind /etc/selfhost-gateway/secrets/%s read-only at /run/secrets with "
                        "create_host_path false, where secret-files.sh writes its secrets" % (name, folder))
print("\n".join(problems) if problems else "CLEAN")
SECRETSPY
)"
  if [[ "${secretfiles}" == CLEAN ]]; then
    pass "Authentik's key, database password and mail token, the ACME and DDNS tokens, ntfy's passwords and the standby sync's reach their containers as files under /run/secrets, in no environment"
  elif [[ "${secretfiles}" == UNREADABLE ]]; then
    bad "could not read the services from the stacks' model, where the secrets reach their containers is unverified"
  else
    bad "a secret would reach a container's environment, or not its file:"
    printf '%s\n' "${secretfiles}" | sed 's/^/      /'
  fi
fi

# Every service drops ALL and adds back exactly what HELD names, each set
# found by a run of its start with every other capability gone
# (docs/decisions.md, its row). A new service adds none until a run shows it
# needs one. wg-easy's NET_ADMIN holds without NET_RAW because its hooks are
# empty: the seeded ones run legacy iptables, which opens a raw socket. Every
# service has a PID limit, at most 2048, so a fork bomb or a thread leak in one
# stops there rather than at the Pi's own (docs/decisions.md, its row). And
# every service's root is read-only, but for those WRITABLE names.
if command -v python3 >/dev/null; then
  capabilities="$(python3 - "${RENDERED}/.compose.json" 2>&1 <<'CAPSPY'
import json, sys

try:
    services = json.load(open(sys.argv[1]))["services"]
except (OSError, ValueError, KeyError):
    print("UNREADABLE")
    sys.exit(0)
HELD = {
    "adguardhome": {"NET_BIND_SERVICE"},
    "authentik-postgres": {"CHOWN", "DAC_OVERRIDE", "FOWNER", "SETGID", "SETUID"},
    "config-render": {"DAC_OVERRIDE"},
    "traefik": {"NET_BIND_SERVICE"},
    "unbound": {"NET_BIND_SERVICE", "SETGID", "SETUID"},
    "wg-easy": {"NET_ADMIN"},
}
# Not yet run on a read-only root.
WRITABLE = {"adguardhome", "authentik-postgres", "authentik-server", "authentik-worker", "crowdsec", "squid", "unbound",
            "wg-easy"}
problems = []
for name, svc in sorted(services.items()):
    caps = {key: {str(c).upper().removeprefix("CAP_") for c in svc.get(key) or []} for key in ("cap_drop", "cap_add")}
    if "ALL" not in caps["cap_drop"]:
        problems.append("%s keeps its runtime's default capabilities: drop ALL, and add back what a run of its start"
                        " shows it needs" % name)
    for cap in sorted(caps["cap_add"] - HELD.get(name, set())):
        problems.append("%s adds %s, which no run of its start has needed" % (name, cap))
    for cap in sorted(HELD.get(name, set()) - caps["cap_add"]):
        problems.append("%s does not add %s, which its start needs" % (name, cap))
    if "no-new-privileges:true" not in (svc.get("security_opt") or []):
        problems.append("%s lacks no-new-privileges:true" % name)
    if svc.get("privileged"):
        problems.append("%s is privileged" % name)
    limit = svc.get("pids_limit")
    if not isinstance(limit, int) or isinstance(limit, bool) or not 0 < limit <= 2048:
        problems.append("%s has no PID limit from 1 to 2048, so a fork bomb or a thread leak in it could take every"
                        " process the Pi can start" % name)
    if svc.get("read_only") is not True and name not in WRITABLE:
        problems.append("%s has a writable root, where whatever gets into it can replace its program: read_only, with"
                        " a tmpfs where it writes" % name)
print("\n".join(problems) if problems else "CLEAN")
CAPSPY
)"
  if [[ "${capabilities}" == CLEAN ]]; then
    pass "every service drops ALL and adds back only what its start needs, wg-easy NET_ADMIN alone, each has no-new-privileges and a PID limit of at most 2048, and all but those not yet run on one have a read-only root"
  elif [[ "${capabilities}" == UNREADABLE ]]; then
    bad "could not read the services from the stacks' model: their capabilities are unverified"
  else
    bad "a service holds more than its start needs:"
    printf '%s\n' "${capabilities}" | sed 's/^/      /'
  fi
fi

if command -v python3 >/dev/null; then
  akmedia="$(python3 - "${RENDERED}/.compose.json" 2>&1 <<'AKMEDIAPY'
import json, sys

try:
    services = json.load(open(sys.argv[1]))["services"]
    pair = [(name, services[name]) for name in ("authentik-server", "authentik-worker")]
except (OSError, ValueError, KeyError):
    print("UNREADABLE")
    sys.exit(0)
problems = []
for name, svc in pair:
    data = [v for v in svc.get("volumes") or [] if v.get("target") == "/data"]
    if not data or data[0].get("type") != "volume" or data[0].get("source") != "authentik-media":
        problems.append("%s does not mount gw_authentik_media at /data, where Authentik keeps its uploads" % name)
    elif not (data[0].get("volume") or {}).get("nocopy"):
        problems.append("%s mounts gw_authentik_media at /data without nocopy: on a fresh volume Podman copies "
                        "the image's /data/media link to /media into it, and every upload lands in the "
                        "container's own layer, lost at a recreate and never backed up" % name)
print("\n".join(problems) if problems else "CLEAN")
AKMEDIAPY
)"
  if [[ "${akmedia}" == CLEAN ]]; then
    pass "Authentik's server and worker mount gw_authentik_media at /data nocopy, so uploads stay in the volume backup.sh archives"
  elif [[ "${akmedia}" == UNREADABLE ]]; then
    bad "could not read authentik-server and authentik-worker from the stacks' model, where Authentik's uploads land is unverified"
  else
    bad "Authentik's uploads would not stay in gw_authentik_media, or the check failed:"
    printf '%s\n' "${akmedia}" | sed 's/^/      /'
  fi
else
  note "python3 absent: Authentik's media volume was not checked"
fi

# WG_PORT is the port the router forwards here, and wg-easy, on the host's
# network, binds it on every address. A UDP port another service publishes on
# every address, PI_LAN_IP or DNS_VIP (Traefik's 443 for HTTP/3, AdGuard's 53)
# cannot be it as well: whichever of the two starts second cannot bind it.
if command -v python3 >/dev/null; then
  wgport="$(WG_PORT="${WG_PORT:-}" PI_LAN_IP="${PI_LAN_IP:-}" DNS_VIP="${DNS_VIP:-}" \
            python3 - "${RENDERED}/.compose.json" 2>&1 <<'WGPORTPY'
import json, os, re, sys

port = os.environ["WG_PORT"]
if not re.fullmatch(r"[1-9][0-9]{0,4}", port) or int(port) > 65535:
    print("FAIL WG_PORT %r is not a port from 1 to 65535, so WireGuard cannot listen where the router "
          "forwards" % port)
    sys.exit(0)
try:
    services = json.load(open(sys.argv[1]))["services"]
except (OSError, ValueError, KeyError):
    print("UNREADABLE")
    sys.exit(0)
here = {"", "0.0.0.0", "::", os.environ["PI_LAN_IP"], os.environ["DNS_VIP"]}
clash = set()
for name, svc in services.items():
    for p in svc.get("ports") or []:
        span = str(p.get("published") or "").partition("-")
        if name == "wg-easy" or (p.get("protocol") or "tcp") != "udp" or (p.get("host_ip") or "") not in here \
                or not span[0]:
            continue
        if int(span[0]) <= int(port) <= int(span[2] or span[0]):
            clash.add(name)
print("FAIL WG_PORT %s is a UDP port %s publishes on this host too, so it and wg-easy cannot both bind it"
      % (port, " and ".join(sorted(clash))) if clash else "CLEAN")
WGPORTPY
)"
  if [[ "${wgport}" == CLEAN ]]; then
    pass "WG_PORT ${WG_PORT} is a port, and no service publishes it over UDP where wg-easy binds it"
  elif [[ "${wgport}" == UNREADABLE ]]; then
    bad "could not read the published ports from the stacks' model: whether WG_PORT collides with one is unverified"
  elif [[ "${wgport}" == FAIL* && "${wgport}" != *$'\n'* ]]; then
    bad "${wgport#FAIL }"
  else
    bad "the WG_PORT check did not run to completion: unverified, not passed:"
    printf '%s\n' "${wgport}" | sed 's/^/      /' | head -n 20
  fi
else
  note "python3 absent: WG_PORT was not checked against the ports the stacks publish"
fi

# adguardhome-sync v0.10.4 exits 0 whatever happens and, at its defaults, never
# exits at all. Its feature switches count only as the literal string, and any
# per-replica switch turns every feature back on for that replica, blocklists
# included. It also reads NAME_FILE, the content of the file named, as NAME for
# every setting it knows (internal/config/env_file.go, new in v0.9.4), so each
# rule below on a name would miss that spelling of it. The profiled service is
# invisible to a plain `compose config`, so it is read with its profile. Each
# rule below is a way the sync goes wrong quietly.
if command -v python3 >/dev/null; then
  syncsvc="$(STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" STANDBY_ADGUARD_CERT="${STANDBY_ADGUARD_CERT:-}" \
             python3 - "${RENDERED}/.compose-profiled.json" 2>&1 <<'SYNCPY'
import json, os, re, sys

try:
    svc = json.load(open(sys.argv[1]))["services"]["adguardhome-sync"]
except (OSError, ValueError, KeyError):
    print("UNREADABLE")
    sys.exit(0)
env = svc.get("environment") or {}
problems = []

image = svc.get("image") or ""
if not re.fullmatch(r"ghcr\.io/bakito/adguardhome-sync:v\d+\.\d+\.\d+@sha256:[0-9a-f]{64}", image):
    problems.append("image %r is not ghcr.io/bakito/adguardhome-sync:vX.Y.Z@sha256:<digest> - its behaviour was "
                    "verified against one release" % image)
if svc.get("profiles") != ["standby-sync"]:
    problems.append("profiles is %r, not ['standby-sync'] - make up would start it" % svc.get("profiles"))
if env.get("API_PORT") != "0":
    problems.append("API_PORT is %r, not \"0\": the tool then serves on 8080 and never exits, so every "
                    "run hits the unit's timeout" % env.get("API_PORT"))
if "CRON" in env:
    problems.append("CRON is set: the tool would schedule itself instead of syncing once and exiting")
if env.get("RUN_ON_START") != "true":
    problems.append("RUN_ON_START is %r, not \"true\", with API_PORT 0 and no CRON the run does nothing "
                    "and exits 0" % env.get("RUN_ON_START"))
if env.get("LOG_FORMAT") != "json":
    problems.append("LOG_FORMAT is %r, not json: standby-sync.sh judges the run from JSON log lines"
                    % env.get("LOG_FORMAT"))
switches = {
    "FEATURES_FILTERS_BLACKLIST": "the Pi's blocklists would be pushed to a 512 MB standby",
    "FEATURES_QUERY_LOG_CONFIG": "the standby owns its query log",
    "FEATURES_STATS_CONFIG": "the standby owns its statistics",
    "FEATURES_DHCP_SERVER_CONFIG": "neither AdGuard serves DHCP",
    "FEATURES_DHCP_STATIC_LEASES": "neither AdGuard serves DHCP",
    "FEATURES_TLS_CONFIG": "the Pi's TLS settings do not belong on the standby",
}
for key, why in switches.items():
    if env.get(key) != "false":
        problems.append("%s is %r, not \"false\" - %s" % (key, env.get(key), why))
for key in sorted(env):
    if re.match(r"REPLICA[0-9]*_FEATURES_", key) or "FEATURES_FILTERS_FEATURES_" in key:
        problems.append("%s is set: a per-replica switch turns every feature back on for that "
                        "replica, and the README's doubled names are never read" % key)
if "PRINT_CONFIG_ONLY" in env or str(env.get("LOG_LEVEL", "")).lower() == "debug":
    problems.append("PRINT_CONFIG_ONLY or LOG_LEVEL=debug is set, both write the passwords to the journal")
# HTTPS to the standby, trusting its own certificate alone. Go 1.27 reads
# SSL_CERT_FILE in place of the system bundle but still reads every file in
# /etc/ssl/certs, where this image keeps the public roots, unless SSL_CERT_DIR
# names another directory (crypto/x509 root.go L153-L204).
want_url = "https://%s:3443" % os.environ.get("STANDBY_LAN_IP", "")
if env.get("REPLICA1_URL") != want_url:
    problems.append("REPLICA1_URL is %r, not %r: the standby's API is HTTPS on 3443, its firewall admits "
                    "nothing else, and plain HTTP would carry its password in clear" % (env.get("REPLICA1_URL"), want_url))
pin_dir = "/etc/standby-adguard"
if env.get("SSL_CERT_FILE") != pin_dir + "/adguard.crt" or env.get("SSL_CERT_DIR") != pin_dir:
    problems.append("SSL_CERT_FILE is %r and SSL_CERT_DIR %r, not %s/adguard.crt and %s: Go would trust "
                    "the image's public roots as well as the standby's certificate"
                    % (env.get("SSL_CERT_FILE"), env.get("SSL_CERT_DIR"), pin_dir, pin_dir))
# The image's CMD reads /config/adguardhome-sync.yaml when it exists, and that
# file or a flag (--replica-insecure-skip-verify) switches verification off
# where nothing above would see it (v0.10.4 Dockerfile L56-L57,
# internal/config/file.go L12-L25, flags.go L78-L83). Go reads every file in
# SSL_CERT_DIR. So the service runs the image's CMD and mounts the pin and its
# passwords' directory alone, which the check of the secret files above holds.
for key in ("command", "entrypoint"):
    if svc.get(key):
        problems.append("%s is %s: the image's own CMD is the one verified, and a flag such as "
                        "--replica-insecure-skip-verify would switch the pin off unseen" % (key, svc[key]))
for key in ("volumes_from", "configs", "secrets"):
    if svc.get(key):
        problems.append("%s is set: the tool needs no file but the pin and its passwords: one at "
                        "/config/adguardhome-sync.yaml is its configuration, and one in %s is trusted"
                        % (key, pin_dir))
pins = [v for v in svc.get("volumes") or [] if v.get("target") != "/run/secrets"]
want_src = os.environ.get("STANDBY_ADGUARD_CERT") or "/dev/null"
if [v.get("target") for v in pins] != [pin_dir + "/adguard.crt"]:
    problems.append("the service mounts %s, not %s/adguard.crt alone beside /run/secrets: a file at "
                    "/config/adguardhome-sync.yaml is the tool's configuration, and whatever else is in "
                    "%s is trusted too" % ([v.get("target") for v in pins], pin_dir, pin_dir))
elif pins[0].get("type") != "bind" or not pins[0].get("read_only") or \
        (pins[0].get("bind") or {}).get("create_host_path") is not False:
    problems.append("%s/adguard.crt is not a read-only bind with create_host_path false" % pin_dir)
elif pins[0].get("source") != want_src:
    problems.append("%s/adguard.crt is mounted from %r, not STANDBY_ADGUARD_CERT (%r)"
                    % (pin_dir, pins[0].get("source"), want_src))
for key in sorted(env):
    if key.endswith("INSECURE_SKIP_VERIFY"):
        problems.append("%s is set: the tool would accept any certificate, from anyone who answers for "
                        "the standby's address" % key)
# Any file will do: REPLICA1_INSECURE_SKIP_VERIFY_FILE naming one of the /proc
# files that hold 1 switched verification off on v0.9.4, past the rule above
# (run). SSL_CERT_FILE is Go's, and names no setting of the tool's.
for key in sorted(env):
    if key.endswith("_FILE") and key not in ("SSL_CERT_FILE", "ORIGIN_PASSWORD_FILE", "REPLICA1_PASSWORD_FILE"):
        problems.append("%s is set: adguardhome-sync reads the file it names as %s, past every rule "
                        "here on that name" % (key, key[:-len("_FILE")]))
if "REDIRECT_POLICY_NO_OF_REDIRECTS" in env:
    problems.append("REDIRECT_POLICY_NO_OF_REDIRECTS is set: the tool would follow a redirect, to plain "
                    "HTTP included, where unset a redirect fails the request (internal/client/client.go:90-99)")
# The tool writes nothing and needs no capability, whatever its image holds:
# scratch at v0.10.4 (Dockerfile L43), and a shell, apk and Go's toolchain at
# v0.9.5, should a later release carry them again.
if svc.get("read_only") is not True:
    problems.append("read_only is not true: the tool writes nothing")
if "ALL" not in [str(c).upper() for c in svc.get("cap_drop") or []] or svc.get("cap_add") or svc.get("privileged"):
    problems.append("it keeps a capability: it needs none")
if "no-new-privileges:true" not in (svc.get("security_opt") or []):
    problems.append("security_opt lacks no-new-privileges:true")
if svc.get("user") != "1001:2588":
    problems.append("user is %r, not \"1001:2588\": the image's own, with the group its passwords' files are given to"
                    % svc.get("user"))
if svc.get("depends_on"):
    problems.append("depends_on is set: compose run would start, and could recreate, gw-adguardhome")
if svc.get("ports"):
    problems.append("ports are published: the run needs none")
nets = svc.get("networks") or {}
if sorted(nets) != ["dns"] or (nets["dns"] or {}).get("ipv4_address"):
    problems.append("networks are %s, not dns alone with an address of Podman's choosing: gateway.nft knows "
                    "the sync, which alone reaches the standby's admin port, by the range that comes from" % nets)
print("\n".join(problems) if problems else "CLEAN")
SYNCPY
)"
  if [[ "${syncsvc}" == CLEAN ]]; then
    pass "the standby sync runs once, exits, leaves blocklists, query log and stats to the standby, and reaches it over HTTPS trusting its certificate alone"
  elif [[ "${syncsvc}" == UNREADABLE ]]; then
    bad "could not read the adguardhome-sync service from the stacks' model with the standby-sync profile: its settings are unverified"
  else
    bad "the standby sync is misconfigured, or the check itself failed:"
    printf '%s\n' "${syncsvc}" | sed 's/^/      /'
  fi
else
  note "python3 absent: the standby sync's settings were not checked"
fi

# The DDNS updater, favonia/cloudflare-ddns 1.18.0, read from the stacks' model
# with its profile on, whether or not .env turns it on, so a Pi that turns it
# on later starts what was checked. PROXIED is a fallback at that tag: a record
# it creates takes it, while one that exists keeps its own proxy status, so a
# proxied value here would be the only thing that makes a new WG_HOST proxied,
# and nothing would put it back. WireGuard is UDP, which Cloudflare's proxy
# does not carry. The rest keep it to WG_HOST's A record, IPv4 alone, its own
# token and its own bridge, unprivileged on a read-only root.
if command -v python3 >/dev/null; then
  ddnssvc="$(HOST="${WG_HOST:-}" python3 - "${RENDERED}/.compose-profiled.json" 2>&1 <<'DDNSPY'
import json, os, re, sys

try:
    model = json.load(open(sys.argv[1]))
    svc = model["services"]["cloudflare-ddns"]
except (OSError, ValueError, KeyError):
    print("UNREADABLE")
    sys.exit(0)
env = svc.get("environment") or {}
problems = []

image = svc.get("image") or ""
if not re.fullmatch(r"docker\.io/favonia/cloudflare-ddns:\d+\.\d+\.\d+@sha256:[0-9a-f]{64}", image):
    problems.append("image %r is not docker.io/favonia/cloudflare-ddns:X.Y.Z@sha256:<digest> - its behaviour was verified "
                    "against one release" % image)
if svc.get("profiles") != ["ddns"]:
    problems.append("profiles is %r, not ['ddns'] - every Pi would start it, with a token or not"
                    % svc.get("profiles"))
for key in ("CLOUDFLARE_API_TOKEN", "CF_API_TOKEN", "CF_API_TOKEN_FILE"):
    if key in env:
        problems.append("%s is set: the token is CF_DDNS_API_TOKEN, in the file CLOUDFLARE_API_TOKEN_FILE names alone" % key)
if env.get("PROXIED") != "false":
    problems.append("PROXIED is %r, not \"false\": a record it creates would be proxied, which WireGuard "
                    "cannot cross, and it keeps an existing record's proxy status, so nothing puts it back"
                    % env.get("PROXIED"))
# A name as the updater reads it, case folded and its end dots dropped
# (internal/domain/domain.go). WG_HOST may hold nothing else it would map.
def name(s):
    return s.strip(".").lower()


if name(env.get("IP4_DOMAINS") or "") != name(os.environ["HOST"]) or not name(os.environ["HOST"]):
    problems.append("IP4_DOMAINS is %r, not WG_HOST (%s): the updater keeps that one record"
                    % (env.get("IP4_DOMAINS"), os.environ["HOST"]))
for key in ("DOMAINS", "IP6_DOMAINS", "WAF_LISTS"):
    if env.get(key):
        problems.append("%s is set: the updater keeps WG_HOST's A record and nothing else" % key)
if env.get("IP6_PROVIDER") != "none":
    problems.append("IP6_PROVIDER is %r, not none: IPv6 is off end to end (AGENTS.md §5)"
                    % env.get("IP6_PROVIDER"))
if env.get("IP4_PROVIDER") != "cloudflare.trace":
    problems.append("IP4_PROVIDER is %r, not cloudflare.trace: the address is read from the party that "
                    "holds the record, and from no one else" % env.get("IP4_PROVIDER"))
if env.get("DELETE_ON_STOP") != "false":
    problems.append("DELETE_ON_STOP is %r, not \"false\": a make down would delete WG_HOST"
                    % env.get("DELETE_ON_STOP"))
if str(env.get("QUIET", "false")).lower() not in ("false", "f", "0"):
    problems.append("QUIET is set: make smoke reads the address the updater set from its info lines")
if svc.get("read_only") is not True:
    problems.append("read_only is not true: it writes nothing")
if "ALL" not in [str(c).upper() for c in svc.get("cap_drop") or []] or svc.get("cap_add") or svc.get("privileged"):
    problems.append("it keeps a capability: it needs none")
if "no-new-privileges:true" not in (svc.get("security_opt") or []):
    problems.append("security_opt lacks no-new-privileges:true")
if svc.get("user") != "65534:2587":
    problems.append("user is %r, not \"65534:2587\". Nobody, with the group its token's file is given to: not root, "
                    "and not the image's 1000, which is the first login account on Raspberry Pi OS" % svc.get("user"))
if svc.get("ports") or [v.get("target") for v in svc.get("volumes") or []] != ["/run/secrets"] or svc.get("network_mode"):
    problems.append("it publishes a port, mounts more than its token's directory or sets network_mode: it needs none of them")
nets = sorted((svc.get("networks") or {}).keys())
named = [((model.get("networks") or {}).get(n) or {}).get("name") for n in nets]
if named != ["gw_ddns"]:
    problems.append("networks are %s, not gw_ddns alone: gateway.nft narrows gw-ddns to HTTPS and DNS, "
                    "and no other bridge" % named)
print("\n".join(problems) if problems else "CLEAN")
DDNSPY
)"
  if [[ "${ddnssvc}" == CLEAN && -n "${ddns_token}" ]]; then
    pass "the DDNS updater keeps WG_HOST's A record alone, DNS-only, IPv4 only, with its own token, unprivileged on its own bridge"
  elif [[ "${ddnssvc}" == CLEAN ]]; then
    pass "the DDNS updater is off (CF_DDNS_API_TOKEN is empty), and would keep WG_HOST's A record alone, DNS-only, if turned on"
  elif [[ "${ddnssvc}" == UNREADABLE ]]; then
    bad "could not read the cloudflare-ddns service from the stacks' model with the ddns profile: its settings are unverified"
  else
    bad "the DDNS updater is misconfigured, or the check itself failed:"
    printf '%s\n' "${ddnssvc}" | sed 's/^/      /'
  fi
else
  note "python3 absent: the DDNS updater's settings were not checked"
fi

# One dynamic file Traefik cannot decode fails collectFileConfigs for the whole
# directory (v3.8.3): a running Traefik logs it and keeps its old routes, and
# at its next start (a power cut, an image bump) every router is gone. yaml.v3,
# which it decodes with, also refuses a key given twice in one mapping, where
# PyYAML keeps the last, so a repeat is refused here, in every rendered file.
yaml_count="$(find "${RENDERED}" \( -iname '*.yaml' -o -iname '*.yml' \) -not -path '*/scoped/*' | wc -l)"
if ! python3 -c 'import yaml' 2>/dev/null; then
  note "PyYAML absent: skipping the rendered YAML syntax check"
elif [[ "${yaml_count}" -eq 0 ]]; then
  bad "no rendered YAML file was found to parse: the render is broken, not the configuration"
else
  # Each run counts the files it parsed, so one that stopped part way, or never
  # started, does not read as every file parsing.
  yaml_out="$(find "${RENDERED}" \( -iname '*.yaml' -o -iname '*.yml' \) -not -path '*/scoped/*' -print0 |
              xargs -0 -r python3 -c '
import sys, yaml

class Strict(yaml.SafeLoader):
    # As yaml.v3 compares them (decode.go:767-783 at v3.0.1): kind and text
    # as written, so 1 and "1" are the same key, and a merge key is not.
    def construct_mapping(self, node, deep=False):
        seen = set()
        for key_node, _ in node.value:
            ident = (key_node.id, key_node.value if key_node.id == "scalar" else "")
            if ident in seen:
                raise yaml.constructor.ConstructorError(
                    None, None, "mapping key %r already defined" % (ident[1],), key_node.start_mark)
            seen.add(ident)
        return super().construct_mapping(node, deep)

bad = parsed = 0
for path in sys.argv[1:]:
    try:
        list(yaml.load_all(open(path), Loader=Strict))
        parsed += 1
    except yaml.YAMLError as exc:
        mark = getattr(exc, "problem_mark", None)
        print("      %s: %s%s" % (path.rsplit("/", 2)[-1], str(exc).splitlines()[0],
                                  " (line %d)" % (mark.line + 1) if mark else ""))
        bad = 1
print("PARSED %d" % parsed)
sys.exit(bad)
' 2>&1)"; yaml_rc=$?
  parsed="$(sed -n 's/^PARSED \([0-9][0-9]*\)$/\1/p' <<<"${yaml_out}" | awk '{n += $1} END {print n + 0}')"
  yaml_bad="$(grep '^      ' <<<"${yaml_out}")"
  if [[ ${yaml_rc} -eq 0 && "${parsed}" -eq "${yaml_count}" ]]; then
    pass "all ${yaml_count} rendered YAML files parse, with no key given twice"
  elif [[ -n "${yaml_bad}" ]]; then
    bad "a rendered configuration file is not valid YAML:"
    printf '%s\n' "${yaml_bad}"
  else
    bad "the YAML syntax check did not run to completion (${parsed} of ${yaml_count} files read): unverified, not passed:"
    grep -v '^PARSED ' <<<"${yaml_out}" | sed 's/^/      /' | head -n 20
  fi
fi

# ForwardAuth overwrites only the dashed form of X-authentik-*. At Traefik's
# default a client's X_authentik_username reaches the backend beside it, and a
# WSGI, PHP or CGI backend reads both as the same variable. Removing the option
# "because it only silences a warning" reopens that, so every entry point must
# carry delete or reject. CLEAN only when the check ran to the end.
if python3 -c 'import yaml' 2>/dev/null; then
  aliasing="$(python3 - "${RENDERED}/traefik/traefik.yaml" 2>&1 <<'ALIASPY'
import sys, yaml
try:
    eps = (yaml.safe_load(open(sys.argv[1])) or {}).get("entryPoints") or {}
except (OSError, yaml.YAMLError) as exc:
    sys.exit(f"could not read the rendered traefik.yaml: {exc}")
if not eps:
    sys.exit("the rendered traefik.yaml declares no entry points")
open_eps = [name for name, ep in eps.items()
            if ((ep or {}).get("http") or {}).get("aliasHeadersStrategy") not in ("delete", "reject")]
print(" ".join(open_eps) if open_eps else "CLEAN")
ALIASPY
)"
  if [[ "${aliasing}" == CLEAN ]]; then
    pass "every Traefik entry point strips header names that alias X-authentik-*"
  elif [[ "${aliasing}" =~ ^[A-Za-z0-9_-]+( [A-Za-z0-9_-]+)*$ ]]; then
    bad "entry points forwarding aliased header names (aliasHeadersStrategy not delete or reject): ${aliasing}"
  else
    bad "the Traefik aliasHeadersStrategy check itself failed:"
    printf '%s\n' "${aliasing}" | sed 's/^/      /'
  fi
else
  note "PyYAML absent: Traefik's aliasHeadersStrategy was not checked"
fi

# No entry point may trust a caller's X-Forwarded-For. Traefik deletes it from
# every caller outside forwardedHeaders.trustedIPs, and with none set that is
# every caller, so the CrowdSec plugin judges the TCP peer as lan-only does.
# Trusted, the header reaches the plugin, which takes the client from it
# whatever the sender, since with forwardedHeadersTrustedIPs unset it trusts
# every peer's (pkg/ip/ip.go at v1.8.5): a caller naming a WG_SUBNET
# address would skip the bouncer and the WAF, and AppSec would file its alerts,
# and the bans they raise, against an address of the caller's choosing. The
# plugin's forwardedHeadersCustomName reaches the same end through a header
# Traefik leaves alone: with no forwardedHeadersTrustedIPs its pool is empty,
# and getIP takes the rightmost value whoever sent it (ip.go:32-75, 128-175).
if python3 -c 'import yaml' 2>/dev/null; then
  forwarding="$(python3 - "${RENDERED}/traefik/traefik.yaml" 2>&1 <<'FWDPY'
import sys, yaml
try:
    eps = (yaml.safe_load(open(sys.argv[1])) or {}).get("entryPoints") or {}
except (OSError, yaml.YAMLError) as exc:
    sys.exit(f"could not read the rendered traefik.yaml: {exc}")
if not eps:
    sys.exit("the rendered traefik.yaml declares no entry points")
trusting = [name for name, ep in eps.items()
            if isinstance(ep, dict) and any(str(k).lower() == "forwardedheaders" for k in ep)]
if trusting:
    print("EP " + " ".join(trusting))
print("CLEAN")
FWDPY
)"
  if [[ "${forwarding}" == CLEAN ]]; then
    pass "no Traefik entry point trusts a caller's X-Forwarded-For"
  elif [[ "${forwarding}" =~ ^(EP [A-Za-z0-9_ -]+$'\n')+CLEAN$ ]]; then
    while read -r _ what; do
      [[ -n "${what}" ]] || continue
      bad "entry points setting forwardedHeaders: ${what}, and the CrowdSec plugin would take"
      printf '      its client address from X-Forwarded-For, so a caller could name a trusted one\n'
      printf '      and skip the bouncer and the WAF (AGENTS.md §5)\n'
    done <<<"${forwarding%CLEAN}"
  else
    bad "the Traefik forwardedHeaders check itself failed:"
    printf '%s\n' "${forwarding}" | sed 's/^/      /'
  fi
else
  note "PyYAML absent: Traefik's forwardedHeaders was not checked"
fi

# The entry point that redirects to HTTPS answers every host alike, whatever
# the host's own router says of the access log. Its line would keep what a
# router that writes none was asked: a phone's key for Dawarich, a search, the
# address of the bills' calendar (docs/decisions.md, Traefik logs what it
# answers itself).
if python3 -c 'import yaml' 2>/dev/null; then
  redirecting="$(python3 - "${RENDERED}/traefik/traefik.yaml" 2>&1 <<'REDIRPY'
import sys, yaml
try:
    eps = (yaml.safe_load(open(sys.argv[1])) or {}).get("entryPoints") or {}
except (OSError, yaml.YAMLError) as exc:
    sys.exit(f"could not read the rendered traefik.yaml: {exc}")
redirects = {name: ep for name, ep in eps.items() if ((ep or {}).get("http") or {}).get("redirections")}
if not redirects:
    sys.exit("no entry point of the rendered traefik.yaml redirects to HTTPS")
logged = [name for name, ep in redirects.items() if (ep.get("observability") or {}).get("accessLogs") is not False]
print(" ".join(logged) if logged else "CLEAN")
REDIRPY
)"
  if [[ "${redirecting}" == CLEAN ]]; then
    pass "the redirect to HTTPS writes no access log, so nothing a router keeps out of the log is in it by way of port 80"
  elif [[ "${redirecting}" =~ ^[A-Za-z0-9_-]+( [A-Za-z0-9_-]+)*$ ]]; then
    bad "the redirect to HTTPS writes an access log on ${redirecting}, with what a router that keeps none was asked:"
    printf '      give the entry point observability.accessLogs: false (docs/decisions.md, Traefik logs what it answers itself)\n'
  else
    bad "the check of the redirect to HTTPS itself failed:"
    printf '%s\n' "${redirecting}" | sed 's/^/      /'
  fi
else
  note "PyYAML absent: whether the redirect to HTTPS writes an access log was not checked"
fi

# What dmz-setup.sh loads: gateway.nft, then standby.nft when failover is
# configured, iot.nft when IOT_SUBNET is set and geo.nft when GEO_ALLOW is,
# into the chains it declares empty. Checked as that one file.
NFT_LOADED="${RENDERED}/nftables/.loaded.nft"
if [[ -f "${RENDERED}/nftables/gateway.nft" ]]; then
  cat "${RENDERED}/nftables/gateway.nft" >"${NFT_LOADED}"
  for part in standby iot geo; do
    if [[ -f "${RENDERED}/nftables/${part}.nft" ]]; then
      cat "${RENDERED}/nftables/${part}.nft" >>"${NFT_LOADED}"
    fi
  done
fi

# `nft -c` opens a netlink socket, so it needs root even to parse. setup.sh
# runs this script as the checkout owner, so treating "could not check" as
# "invalid" failed the documented install on a permission error. Three
# outcomes, not two, and "not checked" must never masquerade as "checked".
if command -v nft >/dev/null; then
  nft_out=""
  if [[ $EUID -eq 0 ]]; then
    nft_out="$(nft -c -f "${NFT_LOADED}" 2>&1)"; nft_rc=$?
  elif sudo -n true 2>/dev/null; then
    nft_out="$(sudo -n nft -c -f "${NFT_LOADED}" 2>&1)"; nft_rc=$?
  else
    nft_rc=200
  fi
  case "${nft_rc}" in
    0)   pass "nftables ruleset parses" ;;
    200) note "nftables syntax NOT checked: nft -c needs root and passwordless sudo is unavailable. Run 'sudo ./scripts/validate.sh' to include it" ;;
    *)   bad "nftables ruleset invalid:"; printf '%s\n' "${nft_out}" | sed 's/^/      /' ;;
  esac
else
  note "nft absent: skipping the firewall syntax check"
fi

# keepalived -t resolves the interface and runs the script-security checks, so
# its answer is about the machine it runs on: without this host's LAN_IF and the
# installed probe script it would fail for reasons that say nothing about the
# file. failover-setup.sh runs it again on the staged copy before installing.
# It never writes the handover file in test mode, so a handover in progress is
# safe from a `make up`.
KA_CONF="${RENDERED}/keepalived/keepalived.conf"
if [[ ${FAILOVER} -eq 0 || ! -f "${KA_CONF}" ]]; then
  :  # nothing to test; the render check above has said which
elif ! command -v keepalived >/dev/null; then
  note "keepalived.conf NOT checked: keepalived is not installed here (make failover installs it)"
elif [[ ! -e "/sys/class/net/${LAN_IF}" || ! -f /etc/keepalived/dns-health.sh ]]; then
  note "keepalived.conf NOT checked: keepalived -t needs ${LAN_IF} and /etc/keepalived/dns-health.sh on this host"
else
  ka_out=""
  if [[ $EUID -eq 0 ]]; then
    ka_out="$(keepalived --config-test -f "${KA_CONF}" 2>&1)"; ka_rc=$?
  elif sudo -n true 2>/dev/null; then
    ka_out="$(sudo -n keepalived --config-test -f "${KA_CONF}" 2>&1)"; ka_rc=$?
  else
    ka_rc=200
  fi
  case "${ka_rc}" in
    0)   pass "keepalived accepts the rendered keepalived.conf, interface and script security included" ;;
    200) note "keepalived.conf NOT checked: its script-security test needs root and passwordless sudo is unavailable" ;;
    *)   bad "keepalived rejects the rendered keepalived.conf (exit ${ka_rc}):"
         printf '%s\n' "${ka_out}" | sed 's/^/      /' | head -n 20 ;;
  esac
fi

# ---------------------------------------------------------------------------
# The firewall's rule order, read as nft would read the rendered ruleset.
# ---------------------------------------------------------------------------
if [[ -f "${RENDERED}/nftables/gateway.nft" ]]; then
  # Order is the whole of these rules. Below `ct state established` the
  # standby's adverts ride this Pi's own outbound ones back in and skip the
  # source and TTL tests. Above their accept, a VRRP drop takes them all and
  # both nodes claim DNS_VIP. Below the wg0 and bridge accepts, VPN peers and
  # the gw-* containers: all masqueraded to PI_LAN_IP, so indistinguishable
  # from the Pi to the standby: reach its SSH (at DNS_VIP too, while it holds
  # that) and admin API, and forwarded VRRP, and the standby reaches wg-easy
  # through Traefik. The standby's rules live in chains of their own, so each
  # jump is read as its target's rules in its place, and the jumps are checked
  # with failover off too: a misplaced one would pass until the day it is on.
  #
  # Each drop is checked against the traffic it exists to stop, not against
  # one spelling of the accept it guards: the file is read as nft's scanner
  # reads it, the chain is walked as the kernel walks it, standby chains are
  # read in place of their jumps, nested ones too, and any accept that could
  # admit that traffic first fails the check. A rule it cannot read: a
  # verdict map, a `$variable`, a word it does not know, such as `ct reply`,
  # and all that follows it, or a protocol, state or interface pattern it does
  # not recognise: counts as one that may admit. A file it cannot read: a
  # rule added from outside its chain, an include, a DNAT of its own: leaves
  # every result below unverified, which fails too.
  if ! order="$(STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" DNS_VIP="${DNS_VIP:-}" FAILOVER="${FAILOVER}" \
                ROUTER_IP="${ROUTER_IP:-}" LAN_IF="${LAN_IF:-}" PI_LAN_IP="${PI_LAN_IP:-}" \
                LAN_SUBNET="${LAN_SUBNET:-}" WG_SUBNET="${WG_SUBNET:-}" DOCKER_SUBNET="${DOCKER_SUBNET:-}" \
                DMZ_IF="${DMZ_IF:-}" DMZ_SUBNET="${DMZ_SUBNET:-}" \
                ADMIN_SUBNET="${ADMIN_SUBNET:-}" NARROW="${NARROW}" WG_PORT="${WG_PORT:-}" \
                IOT_SUBNET="${IOT_SUBNET:-}" GEO_ALLOW="${GEO_ALLOW:-}" \
                env "${vm_env[@]}" VMS="${vms[*]}" python3 - "${NFT_LOADED}" 2>&1 <<'ORDERPY'
import contextlib, functools, ipaddress, os, re, sys
from fnmatch import fnmatchcase

env = os.environ
standby, vip = env["STANDBY_LAN_IP"], env["DNS_VIP"]
router = env["ROUTER_IP"]
failover = env["FAILOVER"] == "1"
out = []


# --- The file, read as nft reads it ------------------------------------------
# As nftables 1.0.9 reads it (src/scanner.l:126-129, 893-907, parser_bison.y
# stmt_separator, set_list_expr): a quoted string runs to the next double
# quote, newlines included. `#` outside one comments to the end of the line. A
# backslash before a newline joins two lines. A newline or `;` ends a
# statement, except inside braces, where a set or an anonymous chain may run
# over several lines. A statement this does not model: a rule added, inserted
# or replaced from outside its chain block, an include, a second base chain on
# the same hook, a nat chain on prerouting: stops the check, which then
# reports every rule-order result as unverified, never as passed.
class Unread(Exception):
    pass


class Group(list):
    """A braced block: its statements, each a list of words and Groups."""


class Rule(str):
    """A rule's text, for messages, with its words for judge()."""


def scan(text):
    pattern = r'"[^"]*"|#[^\n]*|\\\n|\n|;|\{|\}|(?:[^\s{};"#\\]|\\(?!\n))+|\s'
    return [t for t in re.findall(pattern, text)
            if not (t.startswith("#") or t == "\\\n" or (t.isspace() and t != "\n"))]


def parse(toks, i=0, depth=0):
    stmts, cur = Group(), []
    while i < len(toks):
        t, i = toks[i], i + 1
        if t == "{":
            grp, i = parse(toks, i, depth + 1)
            cur.append(grp)
        elif t == "}":
            if not depth:
                raise Unread("closes a brace it never opened")
            break
        elif t in ("\n", ";"):
            if cur:
                stmts.append(cur)
            cur = []
        else:
            cur.append(t)
    else:
        if depth:
            raise Unread("leaves a brace open")
    if cur:
        stmts.append(cur)
    return stmts, i


def words(group):
    return [w for st in group for x in st for w in (words(x) if isinstance(x, Group) else [x])]


def render(items):
    def group(g):
        # A set's members run on after a comma. An anonymous chain's rules do not.
        sep = " " if all(str(st[-1]).endswith(",") for st in g[:-1]) else "; "
        return "{ %s }" % sep.join(render(st) for st in g)
    return " ".join(group(x) if isinstance(x, Group) else x for x in items).replace(" ,", ",")


def elements(group):
    # A set's members, comma-separated. One with more than a value (a
    # concatenation, a per-element timeout) stays whole and fails to parse.
    return [e.strip().strip('"') for e in " ".join(words(group)).replace(" ,", ",").split(",")
            if e.strip()]


def name_of(word):
    return word.strip('"')


TABLES = {}
BASE = ("type", "policy", "flags", "comment", "devices", "define", "redefine", "undefine")
OBJECTS = ("map", "flowtable", "counter", "quota", "limit", "secmark", "synproxy", "ct")


def read_chain(c, group):
    for st in group:
        head = st[0]
        if head == "include":
            raise Unread("includes %s inside chain %s" % (render(st[1:]), c["name"]))
        if head in BASE:
            if head == "type" and "hook" in st[:-1]:
                c["type"], c["hook"] = st[1], st[st.index("hook") + 1]
            if head == "policy":
                c["policy"] = st[1] if len(st) == 2 else None
            continue
        # A rule's comment is the last thing in it, and changes nothing.
        if len(st) > 2 and st[-2] == "comment" and isinstance(st[-1], str):
            st = st[:-2]
        rule = Rule(render(st))
        rule.items = st
        c["rules"].append(rule)


def read_set(s, group):
    for st in group:
        if st[0] == "elements" and len(st) == 3 and st[1] == "=" and isinstance(st[2], Group):
            s["elements"].extend(elements(st[2]))
        elif st[0] == "flags" and re.search(r"\b(dynamic|timeout)\b", " ".join(map(str, st))):
            s["filled"] = True
        elif st[0] == "timeout":
            s["filled"] = True


def read_table(t, group):
    for st in group:
        head = st[0]
        if head == "include":
            raise Unread("includes %s inside a table" % render(st[1:]))
        if head in ("chain", "set") and len(st) == 3 and isinstance(st[2], Group):
            name = name_of(st[1])
            if head == "chain":
                fresh = dict(name=name, type=None, hook=None, policy="accept", rules=[])
                read_chain(t["chains"].setdefault(name, fresh), st[2])
            else:
                read_set(t["sets"].setdefault(name, dict(elements=[], filled=False)), st[2])
        elif head == "flags":
            t["flags"].update(w.strip(",") for w in st[1:] if isinstance(w, str))
        elif head in ("comment", "define", "redefine", "undefine") or \
                head in OBJECTS and isinstance(st[-1], Group):
            continue
        else:
            raise Unread("holds '%s' in a table, which this check does not model" % render(st))


FAMILIES = ("ip", "ip6", "inet", "arp", "bridge", "netdev")


def spec(parts):
    names = [name_of(p) for p in parts if isinstance(p, str)]
    if len(names) == 1:
        return ("ip", names[0])
    if len(names) == 2 and names[0] in FAMILIES:
        return tuple(names)
    raise Unread("names a table as '%s'" % " ".join(names))


def read(path):
    stmts, _ = parse(scan(open(path).read()))
    for st in stmts:
        head = st[0]
        if head in ("define", "redefine", "undefine"):
            continue
        cmd = st[1:] if head in ("add", "create") and len(st) > 1 and st[1] == "table" else st
        if cmd[0] == "table":
            block = cmd[-1] if isinstance(cmd[-1], Group) else None
            key = spec(cmd[1:-1] if block is not None else cmd[1:])
            table = TABLES.setdefault(key, dict(chains={}, sets={}, flags=set()))
            if block is not None:
                read_table(table, block)
        elif head in ("delete", "destroy") and len(st) > 2 and st[1] == "table":
            TABLES.pop(spec(st[2:]), None)
        else:
            raise Unread("runs '%s' outside a table block, which this check does not model" % render(st))


try:
    read(sys.argv[1])
    gateway = TABLES.get(("inet", "gateway"))
    if gateway is None:
        raise Unread("ends with no table inet gateway")
    # An accept in another base chain on the same hook is not final, but a
    # drop there is, and nothing here reads it.
    for hook, own in (("input", "input"), ("forward", "forward")):
        for (family, tname), table in TABLES.items():
            for cname, c in table["chains"].items():
                if family in ("ip", "inet") and c["hook"] == hook and \
                        (family, tname, cname) != ("inet", "gateway", own):
                    raise Unread("hooks %s %s's chain %s at %s as well, and this check reads only "
                                 "inet gateway's %s" % (family, tname, cname, hook, own))
    # Every DNAT'd packet below is one netavark translated for a published port.
    # A translation of this ruleset's own would pass as one, the LAPI's port
    # forwarded from PI_LAN_IP included.
    for (family, tname), table in TABLES.items():
        for cname, c in table["chains"].items():
            if family in ("ip", "inet") and c["type"] == "nat" and c["hook"] == "prerouting":
                raise Unread("translates destinations in %s %s's chain %s, which this check would read "
                             "as ports Podman published" % (family, tname, cname))
except Unread as e:
    sys.exit("the rendered ruleset %s" % e)
except (IndexError, OSError) as e:
    sys.exit("the rendered ruleset could not be read: %s" % e)

CHAINS = gateway["chains"]
# A set's elements as the file declares them, or None where the file cannot
# say: one with no elements here, or a dynamic or timeout one, is filled at
# run time, so a rule naming it may or may not match. vm_hosts is the
# exception: render.sh writes it whole, the VMs whose addresses are set, and
# nothing adds to it at run time, so with none set it is empty, matching
# nothing (docs/08-proxmox.md §13).
WHOLE = {"vm_hosts"}
SETS = {n: (None if s["filled"] or (not s["elements"] and n not in WHOLE) or
            any(e.startswith("$") for e in s["elements"]) else s["elements"])
        for n, s in gateway["sets"].items()}


class Rules(list):
    policy = hook = None


def body(name):
    c = CHAINS.get(name)
    if c is None:
        out.append("FAIL chain %s not found in the rendered ruleset" % name)
        return Rules()
    rules = Rules(c["rules"])
    rules.policy, rules.hook = c["policy"] if c["hook"] else None, c["hook"]
    return rules


def chain(name):
    # A standby, IoT or geo chain holds only accepts, drops and jumps to other
    # such chains: the first two are final for the chain that jumped, and what falls
    # through a nested jump comes back to the rule after it, so reading each
    # chain's rules in place of its jump, all the way down, is exact. A jump
    # back into a chain already being read, or one more than 16 chains deep,
    # stays a rule, which walk() judges as one that may accept.
    def inline(rules, seen):
        found = []
        for r in rules:
            m = re.fullmatch(r"jump ((?:standby|iot|geo)_\w+)", r)
            if m and (m.group(1) in seen or len(seen) > 16):
                out.append("FAIL %s jumps to %s, which this check does not read in place: %s"
                           % (seen[-1], m.group(1), "a chain it is already inside, " + " -> ".join(
                               seen + (m.group(1),)) if m.group(1) in seen else "more than 16 chains deep"))
                found.append(r)
            elif m:
                found.extend(inline(body(m.group(1)), seen + (m.group(1),)))
            else:
                found.append(r)
        return found

    top = body(name)
    rules = Rules(inline(top, (name,)))
    rules.policy, rules.hook = top.policy, top.hook
    return rules


def first(rules, pred):
    return next((i for i, r in enumerate(rules) if pred(r)), None)


def vrrp(r):
    # A protocol match that takes 112 as field() reads one: decimal, hex,
    # octal, the name, or a member of a set. A negated match is not one.
    toks = r.items
    for i in range(len(toks) - 2):
        if (toks[i], toks[i + 1]) in (("ip", "protocol"), ("meta", "l4proto")):
            value = toks[i + 3] if toks[i + 2] in EQ and i + 3 < len(toks) else toks[i + 2]
            if field(("ip", "protocol"), items(value), dict(proto=112)):
                return True
    return False


# --- What a rule would do to a class of packets -----------------------------
# Each check below names the traffic a drop exists to stop, or a grant to let
# through, and walks the chain as the kernel does: the first verdict that can
# apply decides. A match or a statement this does not read, a verdict map, a
# `$variable` or an interface by number, is taken to perhaps match and its
# verdict to perhaps be accept, which can only fail a check, never pass one,
# so is every match after a word it does not read, which may be that word's
# operand, and every value it does not recognise.
PROTOS = {"icmp": 1, "tcp": 6, "udp": 17, "vrrp": 112}
CT_STATES = {"new", "established", "related", "invalid", "untracked"}
# nft reads a trailing * in an interface name as a prefix match and nothing
# else as a pattern. Fnmatch would read ?, [ and an inner * as patterns.
NOT_A_GLOB = re.compile(r"[?\[\]\\]|\*.")
VERDICTS = ("accept", "drop", "reject", "jump", "goto", "return", "queue")
EQ, NE = ("==", "eq"), ("!=", "ne")
# A comparison other than equality, a bitwise operation, a concatenation, or
# a payload statement's `set`: what follows is not a value matched as listed.
OPS = ("<", ">", "<=", ">=", "lt", "gt", "le", "ge", "&", "|", "^", "and", "or", "xor", ".", "set")
IFACES = ("iifname", "oifname", "iif", "oif")
LOG = ("prefix", "level", "flags", "group", "snaplen", "queue-threshold")


def items(value):
    if isinstance(value, Group):
        return elements(value)
    return [v.strip().strip('"') for v in value.split(",") if v.strip()]


def expand(values):
    # Named sets in place of their elements. None when one cannot be known.
    found = []
    for v in values:
        if v.startswith("$"):
            return None
        if v.startswith("@"):
            if SETS.get(v[1:]) is None:
                return None
            found.extend(SETS[v[1:]])
        else:
            found.append(v)
    return found


def nets(values):
    return _nets(tuple(values))


@functools.lru_cache(maxsize=None)
def _nets(values):
    # A range is valid nft. A concatenation or anything else raises, and
    # judge() reads that as a rule that may match. Each rule's values are
    # read once, however many packets ask about them.
    found = []
    for v in values:
        lo, dash, hi = v.partition("-")
        if dash:
            found.extend(ipaddress.summarize_address_range(ipaddress.ip_address(lo.strip()),
                                                           ipaddress.ip_address(hi.strip())))
        else:
            found.append(ipaddress.ip_network(v, strict=False))
    return tuple(found)


def cover(have, of, overlaps, subtract):
    # True when all of `have` lies in `of`, False when none of it does, else None.
    if not any(overlaps(h, o) for h in have for o in of):
        return False
    rest = list(have)
    for o in of:
        rest = [piece for h in rest for piece in subtract(h, o)]
    return True if not rest else None


@functools.lru_cache(maxsize=None)
def addr_cover(have, of):
    return cover(have, of, lambda h, o: h.overlaps(o), addr_cut)


@functools.lru_cache(maxsize=None)
def port_cover(have, of):
    return cover(have, of, lambda h, o: h[0] <= o[1] and o[0] <= h[1], port_cut)


def addr_cut(h, o):
    return [h] if not h.overlaps(o) else [] if h.subnet_of(o) else list(h.address_exclude(o))


def port_cut(h, o):
    (a, b), (c, d) = h, o
    if d < a or c > b:
        return [h]
    return ([(a, c - 1)] if a < c else []) + ([(d + 1, b)] if d < b else [])


def number(v):
    # As nftables 1.1.3's scanner reads one (src/scanner.l:854-875): hex after
    # 0x, octal after any other leading 0, so `0160` is 112, and decimal else.
    # A leading 0 before an 8 or 9 is a name to nft, never a number.
    v = v.strip()
    if re.fullmatch(r"0[xX][0-9a-fA-F]+", v):
        return int(v, 16)
    if re.fullmatch(r"0[0-7]*|[1-9][0-9]*", v):
        return int(v, 8 if v.startswith("0") else 10)
    raise ValueError("not a number: %s" % v)


def spans(values):
    return _spans(tuple(values))


@functools.lru_cache(maxsize=None)
def _spans(values):
    found = []
    for v in values:
        lo, _, hi = str(v).partition("-")
        found.append((number(lo), number(hi or lo)))
    return tuple(found)


class Besides(tuple):
    """Any interface but these, as a packet's iif."""


SELECTORS = {("ip", "saddr"), ("ip", "daddr"), ("ip", "protocol"), ("meta", "l4proto"), ("tcp", "dport"),
             ("udp", "dport"), ("th", "dport"), ("ip", "ttl"), ("ct", "state"), ("ct", "status"),
             ("meta", "nfproto")}
# Selectors whose value is not modelled but whose shape is known: one operand,
# so what follows is a match of its own. Each may match.
UNMODELLED = {("icmp", "type"), ("icmp", "code")}
KNOWN = SELECTORS | UNMODELLED
# Where the flow was addressed before any DNAT.
ORIGINAL = ("ct", "original", "ip", "daddr")


def field(sel, values, pkt):
    """True, False, or None where a value is one this does not recognise."""
    values = expand(values)
    if values is None or sel in UNMODELLED:
        return None
    if sel[0] in IFACES:
        name = pkt["iif" if sel[0].startswith("i") else "oif"]
        # None is any interface at all, which a name or a pattern may or may
        # not take. Besides is any but those it holds, which a match naming
        # only those, spelt out, never takes.
        if isinstance(name, Besides) and set(values) <= set(name):
            return False
        if name is None or isinstance(name, Besides):
            return None
        if sel[0] in ("iif", "oif") and any(v.isdigit() for v in values):
            return None
        if any(NOT_A_GLOB.search(v) for v in values):
            return None
        return any(fnmatchcase(name, v) for v in values)
    if sel in (("ip", "saddr"), ("ip", "daddr")):
        return addr_cover(tuple(pkt[sel[1]]), nets(values))
    if sel == ORIGINAL:
        # None where the packet may or may not have been DNAT'd, and so may
        # have been addressed anywhere.
        return None if pkt["orig"] is None else addr_cover(tuple(pkt["orig"]), nets(values))
    if sel in (("ip", "protocol"), ("meta", "l4proto")):
        # A number as number() reads one, or a name this knows. Any other name
        # comes from the host's /etc/protocols, which this does not read.
        protos = set()
        for v in values:
            try:
                protos.add(number(v))
            except ValueError:
                if v not in PROTOS:
                    return None
                protos.add(PROTOS[v])
        return pkt["proto"] in protos
    if sel[1] in ("dport", "ttl"):
        return port_cover(tuple(pkt[sel[1]]), spans(values))
    if sel == ("ct", "state"):
        if not set(values) <= CT_STATES:
            return None
        # The states this packet could be in: all of them listed, none, or some.
        listed = set(values) & pkt["ct"]
        return True if listed == pkt["ct"] else False if not listed else None
    if sel == ("ct", "status"):
        # Whether netavark DNAT'd the flow, the one status read here. None where
        # the packet may or may not have been.
        return pkt["dnat"] if values == ["dnat"] else None
    if sel == ("meta", "nfproto"):
        # A family given by number is not read.
        return pkt["family"] in values if set(values) <= {"ipv4", "ipv6"} else None
    return None


def judge(rule, pkt):
    """(verdict, match): match True, False, or None for 'perhaps'."""
    toks, i, result, unread = rule.items, 0, True, False
    plain = [t for t in toks if isinstance(t, str)]
    if "vmap" in plain:
        # The verdict is chosen per packet from the map: any of them, here.
        return "vmap", None
    # Around a data map or a concatenation the words are a statement's or a
    # tuple's, not matches of their own.
    opaque = "map" in plain or "." in plain
    while i < len(toks):
        t, nxt = toks[i], toks[i + 1] if i + 1 < len(toks) else ""
        if t in VERDICTS:
            rest = toks[i + 1:]
            if t in ("jump", "goto"):
                verdict = "%s %s" % (t, render(rest)) if len(rest) == 1 else t
            else:
                verdict = t
            # A verdict ends a rule. Whatever follows it is unread.
            if len(rest) > (1 if t in ("jump", "goto") else 0) and not (t == "reject" and rest[0] == "with"):
                result = None
            return verdict, None if opaque else result
        if t == "counter" or t == "meta" and nxt in IFACES:
            i += 1
            continue
        if t == "log":
            # Logging changes nothing. Its options are not matches.
            i += 1
            while i + 1 < len(toks) and toks[i] in LOG:
                i += 2
            continue
        if isinstance(t, Group):
            sel = None
        elif t in IFACES:
            sel = (t,)
        elif toks[i:i + len(ORIGINAL)] == list(ORIGINAL):
            sel = ORIGINAL
        elif isinstance(nxt, str) and (t, nxt) in KNOWN:
            sel = (t, nxt)
        else:
            sel = None
        j = i + len(sel or ())
        op = None
        if sel is not None and j < len(toks) and toks[j] in EQ + NE:
            op, j = toks[j], j + 1
        neg = op in NE
        if sel is None or j >= len(toks):
            # Something this does not read: it may or may not match, and what
            # follows may be its operand rather than a match of its own. In
            # `ct reply ip saddr X`, the address is the reply's, not the one
            # the packet carries now, so from here on nothing can rule the
            # rule out.
            got, i, unread = None, i + 1, True
        elif toks[j] in OPS:
            got, i = None, j + 1
        else:
            try:
                got = field(sel, items(toks[j]), pkt)
            except ValueError:
                got = None
            if sel == ("ct", "status") and (op or isinstance(toks[j], Group)):
                # nft tests the bit only for a flag standing alone. With `==`,
                # `!=` or braces it compares the whole status word (nftables
                # 1.0.9 and 1.1.3, --debug=netlink), which on a DNAT'd flow holds
                # other bits besides: `!= dnat` matches it, `== dnat` never does.
                got = None
            elif got is not None and neg:
                got = not got
            # `tcp dport != 22` still means tcp: the protocol is not negated.
            # `th` carries no protocol of its own, and in another protocol's
            # header the same two bytes may hold anything.
            if len(sel) == 2 and sel[1] == "dport" and sel[0] != "th" and pkt["proto"] != PROTOS[sel[0]]:
                got = False
            elif sel == ("th", "dport") and pkt["proto"] not in (6, 17):
                got = None
            # So with a family: `ip saddr != X` still means IPv4.
            if pkt["family"] == "ipv6" and (sel[0] == "ip" or sel == ORIGINAL):
                got = False
            i = j + 1
        if got is False and unread:
            got = None
        if got is False and not opaque:
            result = False
        elif got is not True and result is True:
            result = None
    return None, None if opaque else result


def at_hook(rules, pkt):
    # In the input hook a packet has no output device: oifname reads "" and
    # oif 0 (Linux v6.12 net/ipv4/ip_input.c:254-256, net/netfilter/
    # nft_meta.c:201-209), so `oifname X` matches nothing there.
    return dict(pkt, oif="") if rules.hook == "input" else pkt


def walk(rules, pkt, grant=False, raw=False, whole=False):
    """What decides first: ('drop', i), ('accept', i), ('maybe', i) for a
    rule that might admit it, or ('policy', None) when the chain's policy
    drops it. Asking whether a drop stops the traffic, only a drop that
    surely matches counts. Asking whether a grant admits it, one that may
    match decides too, as 'maybe'. In a raw chain, where the question is
    where its standby, IoT and geo jumps sit, those jumps are passed over. In a chain()
    every one has been read in place, and one left is judged like any rule.
    Asking whether all of it is admitted (whole), an accept that may match
    admits no more than part of it and passes the rest on."""
    pkt = at_hook(rules, pkt)
    for i, r in enumerate(rules):
        if raw and re.fullmatch(r"jump (?:standby|iot|geo)_\w+", r):
            continue
        verdict, match = judge(r, pkt)
        if verdict is None or match is False:
            continue
        if verdict in ("drop", "reject"):
            if match is True:
                return "drop", i
            if grant:
                return "maybe", i
            continue
        if whole and verdict == "accept" and match is None:
            continue
        return ("accept" if match is True and verdict == "accept" else "maybe"), i
    # A base chain with no policy accepts what reaches its end.
    return {"drop": "policy", "accept": "accept"}.get(rules.policy, "maybe"), None


lan = ipaddress.ip_network(env["LAN_SUBNET"], strict=False)
docker = [ipaddress.ip_network(env["DOCKER_SUBNET"], strict=False)]
peers = [("wg0", [ipaddress.ip_network(env["WG_SUBNET"], strict=False)])]
bridges, pools = [], {}
block = re.search(r"^NETWORKS=\((.*?)^\)", open("scripts/host-prep.sh").read(), re.S | re.M)
for row in (block.group(1).splitlines() if block else []):
    row = row.strip().strip('"').split("|")
    if len(row) == 5:
        bridges.append((row[4], [ipaddress.ip_network(row[1], strict=False)]))
        pools[row[4]] = ipaddress.ip_network(row[2], strict=False)
if not bridges:
    out.append("FAIL could not read the container bridges from host-prep.sh's NETWORKS")
# And podman0, where an ad hoc `podman run` lands, whose subnet nothing here
# sets.
lanes = bridges + [("podman0", [ipaddress.ip_network("0.0.0.0/0")])]
host = lambda a: [ipaddress.ip_network(a + "/32")]
# With failover off the standby has no address yet. Any LAN host stands in, so
# a jump that would sit below what it must precede fails now, not on the day.
sb = host(standby) if standby else [lan]
outside = list(ipaddress.ip_network("0.0.0.0/0").address_exclude(lan))


def packets(senders, daddr, proto, dport, oif=None, ct=("new",), ttl=("0-255",), dnat=None, orig=None):
    # `orig`, where a DNAT'd flow was first addressed. What was not DNAT'd was
    # addressed where it is going.
    return [dict(family="ipv4", iif=iif, saddr=src, daddr=daddr, proto=PROTOS[proto], dport=spans(dport),
                 oif=oif or env["LAN_IF"], ct=set(ct), ttl=spans(ttl), dnat=dnat,
                 orig=daddr if dnat is False else orig)
            for iif, src in senders]


def who(pkt):
    if pkt["iif"] == "wg0":
        return "WireGuard peers"
    if pkt["iif"] in dict(bridges):
        return "containers on %s" % pkt["iif"]
    return "%s on %s" % (",".join(map(str, pkt["saddr"])), pkt["iif"])


def to(pkt):
    p = {1: "icmp", 6: "tcp", 17: "udp", 112: "VRRP"}.get(pkt["proto"], "protocol %d" % pkt["proto"])
    d = ",".join(str(a) if a == b else "%d-%d" % (a, b) for a, b in pkt["dport"])
    return "%s %s%s" % (",".join(map(str, pkt["daddr"])), p, " " + d if d else "")


def must_drop(sink, base, rules, pkts, what):
    # A drop policy at the end stops it too. What fails is an accept that may
    # come first, or a policy that does not drop.
    for pkt in pkts:
        verdict, at = walk(rules, pkt)
        if verdict in ("accept", "maybe") and at is None:
            sink.append("%s admits %s: nothing drops it, and its policy is %s"
                        % (base, what(pkt), rules.policy or "unset"))
            return
        if verdict in ("accept", "maybe"):
            sink.append("%s admits %s at '%s', before anything drops it" % (base, what(pkt), rules[at]))
            return


# --- VRRP and the standby's chains ------------------------------------------
for name in sorted({"standby_vrrp", "standby_input", "standby_forward", "iot_forward", "geo_input"} |
                   {n for n in CHAINS if n.startswith(("standby_", "iot_", "geo_"))}):
    for r in body(name):
        if not (r.endswith(("accept", "drop", "reject")) or re.fullmatch(r"jump (?:standby|iot|geo)_\w+", r)):
            out.append("FAIL %s holds '%s': a standby, IoT or geo chain holds only accepts, drops and jumps to "
                       "other such chains, which is what lets a jump to it be read as its rules in place" % (name, r))

for own in ("input", "forward"):
    if own in CHAINS and (CHAINS[own]["hook"] != own or CHAINS[own]["type"] != "filter"):
        out.append("FAIL chain %s is not a filter chain on the %s hook, so it filters nothing" % (own, own))
if "dormant" in gateway["flags"]:
    out.append("FAIL table inet gateway is dormant, so none of its chains filters anything")

raw_in, raw_fwd = body("input"), body("forward")
# VRRP may already be established to conntrack, which pairs the standby's
# adverts with this Pi's own, so a `ct state established` accept may take it.
adverts = ("new", "established")
from_sb = packets([(env["LAN_IF"], sb)], host(env["PI_LAN_IP"]), "vrrp", [], ct=adverts)
anyone = ipaddress.ip_network("0.0.0.0/0")
others = list(anyone.address_exclude(host(standby)[0])) if standby else [anyone]
# keepalived 2.3.3 binds its read socket to the instance's interface, LAN_IF
# (keepalived/vrrp/vrrp.c:2751-2760, vrrp_scheduler.c:509-513), so an advert on
# a bridge, podman0, the DMZ or wg0 never reaches it, and the drop there is
# defence in depth. One a process on the Pi sends to PI_LAN_IP does, over lo:
# the kernel gives a packet looped to a local address the device holding that
# address as its input device (Linux v6.12 net/ipv4/route.c:2780-2783,
# observed). The catch-all is held to what the text check it replaced required,
# protocol 112 dropped with no other condition. lo, the DMZ and podman0, where
# an ad-hoc `podman run` lands, deliver here rather than route, so at the TTL
# the advert was sent with (observed). Then any interface at all, a bridge
# Podman names podman<n> or one added later, to any address, in any state, at
# any TTL. Nothing checks a source on its way in, and a container given
# CAP_NET_RAW can forge one, so the standby's own address comes too: from every
# interface but LAN_IF, and on LAN_IF below TTL 255, as a sender beyond the
# router has it. What is left, that address on LAN_IF at TTL 255, is what the
# standby's accept is for. Only a catch-all that drops protocol 112 with no
# other condition, or none but sparing that, stops the rest.
forged = packets([(env["LAN_IF"], others)] + peers + bridges +
                 [(env["DMZ_IF"], [ipaddress.ip_network(env["DMZ_SUBNET"], strict=False)]),
                  ("lo", [anyone]), ("podman0", [anyone])],
                 host(env["PI_LAN_IP"]), "vrrp", [], ct=adverts) + \
    packets([(None, others)], [anyone], "vrrp", [], ct=CT_STATES)
if standby:
    forged += packets([(Besides([env["LAN_IF"]]), sb)], [anyone], "vrrp", [], ct=CT_STATES) + \
        packets([(env["LAN_IF"], sb)], [anyone], "vrrp", [], ct=CT_STATES, ttl=("0-254",))


@contextlib.contextmanager
def cleared():
    # Narrowed, trusted_admin leaves the standby out, so input's policy stops it
    # at 22 and 51821 wherever standby_input sits and whatever that holds. The
    # way back from a lockout clears the switch through `make dmz`, which checks
    # nothing (AGENTS.md §8), so what keeps the standby out is judged with the
    # whole LAN in the set, as the switch cleared renders it.
    kept = SETS.get("trusted_admin")
    SETS["trusted_admin"] = None if kept is None else kept + [env["LAN_SUBNET"]]
    try:
        yield
    finally:
        SETS["trusted_admin"] = kept


later = " (or will once TRUSTED_ADMIN_NARROW is cleared)" if env["NARROW"] == "1" else ""
# What each standby chain stops, from its own address or any LAN host's.
stops_in = packets([(env["LAN_IF"], sb)], host(env["PI_LAN_IP"]), "tcp", [22]) + \
    packets([(env["LAN_IF"], sb)], host(env["PI_LAN_IP"]), "tcp", [51821])
stops_fwd = packets(peers + bridges, sb, "tcp", [22]) + packets(peers + bridges, sb, "tcp", [3000, 3443]) + \
    packets([(env["LAN_IF"], sb)], docker, "tcp", [80, 443], "gw-edge") + \
    packets([(env["LAN_IF"], sb)], docker, "udp", [443], "gw-edge")
# What iot_forward stops: the IoT network to every published port but
# AdGuard's. With none declared, any caller from outside the LAN on LAN_IF
# stands in for it, so a jump that would sit below the accept it must precede
# fails now, not on the day IOT_SUBNET is set.
try:
    iot_net = ipaddress.ip_network(env["IOT_SUBNET"]) if env["IOT_SUBNET"] else None
except ValueError:
    iot_net = None
    out.append("FAIL IOT_SUBNET %r is not a network, so what the IoT network reaches is unverified"
               % env["IOT_SUBNET"])
published_on = list(anyone.address_exclude(ipaddress.ip_network("127.0.0.0/8")))
segment = [(env["LAN_IF"], [iot_net] if iot_net is not None else outside)]
not_dns = ["1-52", "54-65535"]
stops_iot = [p for oif in [b[0] for b in bridges] + ["podman0"] for p in
             packets(segment, docker, "tcp", not_dns, oif, dnat=True, orig=published_on) +
             packets(segment, docker, "udp", not_dns, oif, dnat=True, orig=published_on)]
# What geo_input stops: a new handshake on WireGuard's port from outside the
# countries, which any caller from outside the LAN stands in for here, so a
# jump below the port's accept fails whether or not GEO_ALLOW is set.
wg_dport = [env["WG_PORT"]] if env["WG_PORT"].isdigit() else ["0"]
wg_from = lambda srcs: packets([(env["LAN_IF"], srcs)], host(env["PI_LAN_IP"]), "udp", wg_dport)
stops_geo = wg_from(outside)
for target, rules, stops, what in (
        ("standby_vrrp", raw_in, None, "which decides the standby's adverts first"),
        ("standby_input", raw_in, stops_in, "which admits the standby's SSH or wg-easy first" + later),
        ("standby_forward", raw_fwd, stops_fwd, "which admits what its drops exist to stop first"),
        ("iot_forward", raw_fwd, stops_iot, "which admits the IoT network to what its drop exists to stop first"),
        ("geo_input", raw_in, stops_geo, "which admits a WireGuard handshake from outside GEO_ALLOW's countries "
                                         "first")):
    base = "input" if rules is raw_in else "forward"
    jumps = [i for i, r in enumerate(rules) if r == "jump " + target]
    if stops is None:
        # Any verdict at all: before its accept, a drop takes the adverts too.
        guard = min((at for pkt in from_sb for verdict, at in [walk(rules, pkt, grant=True, raw=True)]
                     if at is not None), default=None)
    else:
        with cleared():
            guard = min((at for pkt in stops for verdict, at in [walk(rules, pkt, raw=True)]
                         if verdict in ("accept", "maybe") and at is not None), default=None)
    if len(jumps) != 1:
        out.append("FAIL %s jumps to %s %d times, not once" % (base, target, len(jumps)))
    elif guard is not None and guard < jumps[0]:
        out.append("FAIL %s jumps to %s below '%s', %s" % (base, target, rules[guard], what))

inp = chain("input")
accept = first(inp, lambda r: vrrp(r) and "ip saddr %s " % standby in r + " "
               and "ip ttl 255" in r and r.endswith("accept"))
if failover:
    verdict, at = walk(inp, from_sb[0], grant=True)
    if accept is None:
        out.append("FAIL input has no VRRP accept for ip saddr %s with ip ttl 255" % standby)
    elif at is None or at > accept:
        out.append("FAIL the standby's VRRP accept in input does not match its adverts: %s" % inp[accept])
    elif at < accept and verdict == "drop":
        out.append("FAIL '%s' comes before the standby's VRRP accept in input, so every advert from %s "
                   "is dropped and both nodes claim DNS_VIP" % (inp[at], standby))
    elif at < accept:
        out.append("FAIL the standby's adverts meet '%s' before its VRRP accept in input, which may "
                   "admit them, as replies, without the source and TTL tests" % inp[at])
for r in inp:
    if not (vrrp(r) and r.endswith("accept")):
        continue
    if not failover:
        out.append("FAIL input accepts VRRP although failover is off: %s" % r)
    elif "ip saddr %s " % standby not in r + " " or "ip ttl 255" not in r:
        out.append("FAIL input accepts VRRP without both the standby's source and TTL 255: %s" % r)


def forger(p):
    if p["iif"] is None:
        return "any host but the standby, on any interface, to any address, in any conntrack state"
    if isinstance(p["iif"], Besides):
        return ("the standby's address on any interface but %s, to any address, in any conntrack state"
                % env["LAN_IF"])
    if p["iif"] == env["LAN_IF"] and p["saddr"] == sb:
        return "the standby's address on %s below TTL 255" % p["iif"]
    if p["iif"] == env["LAN_IF"]:
        return "any host on %s but the standby" % p["iif"]
    return who(p)


# The catch-all is what keeps every later accept (established, lo, wg0) from
# admitting protocol 112 from anyone else. It is judged by what it stops, not by
# how it is spelt.
order = []
must_drop(order, "input", inp, forged, lambda p: "VRRP from " + forger(p))

fwd = chain("forward")
must_drop(order, "forward", fwd, packets(peers + bridges, [lan], "vrrp", []), lambda p: "VRRP from %s" % who(p))
# Every container reaches the router as PI_LAN_IP, which the router cannot
# tell from the host. None has business with the router itself, at its LAN
# address or, under CGNAT, at its WAN one.
for at_router in (host(router), [ipaddress.ip_network("100.64.0.0/10")]):
    must_drop(order, "forward", fwd, packets(lanes, at_router, "tcp", ["1-65535"]) +
              packets(lanes, at_router, "udp", ["1-65535"]) + packets(lanes, at_router, "icmp", []),
              lambda p: "%s to the router, %s" % (who(p), to(p)))
if failover:
    # The standby takes PI_LAN_IP for the Pi, and everything forwarded here
    # leaves as PI_LAN_IP: peers and containers alike.
    with cleared():
        must_drop(order, "input", inp, stops_in, lambda p: "the standby to %s%s" % (to(p), later))
    # Plain HTTP to the standby's AdGuard from anything forwarded, gw_dns
    # included: the sync speaks HTTPS on 3443. Whether it alone of gw_dns may is
    # asked with the rest of what that bridge reaches, below.
    must_drop(order, "forward", fwd, packets(peers + bridges, host(standby), "tcp", [22]) +
              packets(peers + bridges, host(vip), "tcp", [22]) +
              packets(peers + bridges, host(standby), "tcp", [3000]) +
              packets(peers + [b for b in bridges if b[0] != "gw-dns"], host(standby), "tcp", [3443]),
              lambda p: "%s to %s" % (who(p), to(p)))
    must_drop(order, "forward", fwd, [p for p in stops_fwd if p["iif"] == env["LAN_IF"]],
              lambda p: "the standby to %s, and so wg-easy's login through Traefik" % to(p))
out.extend("FAIL " + o for o in order)
print("\n".join(dict.fromkeys("ORDER " + o for o in out)))

# Peers leave wg0 masqueraded to PI_LAN_IP, the address each proxied VM admits
# for Traefik, so only this Pi can tell a peer from a route. SSH too: a key on
# a phone carries no second factor.
media = []
for vm in [v for v in env["VMS"].split() if env.get(v)]:
    must_drop(media, "forward", fwd, packets(peers, host(env[vm]), "tcp", ["1-65535"]) +
              packets(peers, host(env[vm]), "udp", ["1-65535"]),
              lambda p: "%s to %s, around Traefik and chain-admin" % (who(p), to(p)))
print("\n".join("MEDIA " + m for m in media))

# Nothing is published, so a caller from outside the LAN on LAN_IF can only
# have come through a forward put back on the router.
public = []
must_drop(public, "forward", fwd, packets([(env["LAN_IF"], outside)], docker, "tcp", [80, 443], "gw-edge") +
          packets([(env["LAN_IF"], outside)], docker, "udp", [443], "gw-edge"),
          lambda p: "callers from outside the LAN to Traefik's %s" % to(p).split(" ", 1)[1])
print("\n".join("PUBLIC %s, so a forward put back on the router publishes every route" % m for m in public))
# Nor Squid's 3128, whose own rules are then the only refusal.
proxy = []
must_drop(proxy, "forward", fwd, packets([(env["LAN_IF"], outside)], docker, "tcp", [3128], "gw-edge"),
          lambda p: "callers from outside the LAN to Squid's %s" % to(p).split(" ", 1)[1])
print("\n".join("PUBLIC %s, so a forward of 3128 on the router leaves Squid's own rules alone in the way" % m
                 for m in proxy))
# Nor a DMZ host: the router reaches the DMZ through its static route via this
# Pi and keeps the source, so a port forward to a DMZ address arrives on LAN_IF
# from outside the LAN, a DMZ address worn from that side included, and only
# the LAN's own addresses may pass.
dmz_net = [ipaddress.ip_network(env["DMZ_SUBNET"], strict=False)]
published = []
must_drop(published, "forward", fwd, packets([(env["LAN_IF"], outside)], dmz_net, "tcp", ["1-65535"], env["DMZ_IF"]) +
          packets([(env["LAN_IF"], outside)], dmz_net, "udp", ["1-65535"], env["DMZ_IF"]),
          lambda p: "callers from outside the LAN to the DMZ's %s" % to(p).split(" ", 1)[1])
print("\n".join("PUBLIC %s, so a port forward on the router publishes a DMZ host" % m for m in published))
# Nor AdGuard's 53, which a forward of 53 put on the router by mistake would
# open to the internet. A routed segment asks it from outside the LAN too, the
# IoT network while IOT_SUBNET is unset (docs/09-iot.md), but from a private
# range, and must still be answered with nothing changed here.
rfc1918 = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
internet = [anyone]
for n in rfc1918:
    internet = [piece for h in internet for piece in addr_cut(h, n)]
resolver = []
must_drop(resolver, "forward", fwd, packets([(env["LAN_IF"], internet)], docker, "udp", [53], "gw-dns", dnat=True,
                                            orig=published_on) +
          packets([(env["LAN_IF"], internet)], docker, "tcp", [53], "gw-dns", dnat=True, orig=published_on),
          lambda p: "callers from outside every private range to AdGuard's %s" % to(p).split(" ", 1)[1])
print("\n".join("PUBLIC %s, so a forward of 53 on the router makes AdGuard an open resolver" % m for m in resolver))
# The IoT network is left out while IOT_SUBNET is set. iot_forward grants its
# 53 and then drops the rest of it, and the IoT check below asks for that
# grant. What is left must be admitted whole, so an accept that holds only
# part of it decides nothing.
routed = [piece for n in rfc1918 for piece in addr_cut(n, lan)]
if iot_net is not None:
    routed = [piece for h in routed for piece in addr_cut(h, iot_net)]
for pkt in packets([(env["LAN_IF"], routed)], docker, "udp", [53], "gw-dns", dnat=True, orig=published_on) + \
        packets([(env["LAN_IF"], routed)], docker, "tcp", [53], "gw-dns", dnat=True, orig=published_on):
    verdict, at = walk(fwd, pkt, grant=True, whole=True)
    if verdict != "accept":
        print("PUBLIC forward %s a routed segment's %s to AdGuard%s, which docs/09-iot.md needs answered" % (
            {"drop": "drops", "maybe": "may not grant", "policy": "never grants"}[verdict],
            to(pkt).split(" ", 1)[1], " at '%s', above any grant" % fwd[at] if at is not None else ""))
        break

# The host's own services, sshd and wg-easy's API, whose admin account is root
# on the host network namespace (AGENTS.md §5). Their audience is trusted_admin
# and loopback, and gw_edge reaching wg-easy at PI_LAN_IP for Traefik's route
# and Kuma's monitor. Every other container, every caller from outside the LAN,
# every WireGuard peer and the DMZ stop, whichever of the Pi's addresses they
# ask. A container on any bridge reached the API while its accept named
# @docker_nets, and a check that read only the rules spelling 51821 passed one
# naming a range, or no port at all. Nothing on wg0 may wear another source:
# a peer given a site-to-site range in wg-easy could otherwise send as
# ADMIN_SUBNET, and nothing checks a source on its way in. Nor do the VMs,
# which administer nothing and sit inside trusted_admin while that is the whole
# LAN, so they are judged with the switch cleared, as the standby is.
services = []
wg = ipaddress.ip_network(env["WG_SUBNET"], strict=False)
edge = [b for b in bridges if b[0] == "gw-edge"]
strangers = [n for o in outside for n in addr_cut(o, wg)]
forged_wg = [("wg0", list(anyone.address_exclude(wg)))]
for label, senders, ports, daddr in (
        (None, [b for b in bridges if b[0] != "gw-edge"], (22, 51821), [anyone]),
        # An ad-hoc `podman run` lands on podman0, whose subnet nothing here
        # sets.
        ("containers on podman0", [("podman0", strangers)], (22, 51821), [anyone]),
        (None, edge, (22,), [anyone]),
        ("containers on gw-edge, at any address but PI_LAN_IP,", edge, (51821,),
         list(anyone.address_exclude(host(env["PI_LAN_IP"])[0]))),
        ("callers on %s from outside the LAN" % env["LAN_IF"], [(env["LAN_IF"], outside)], (22, 51821), [anyone]),
        (None, peers, (22, 51821), [anyone]),
        ("anything on wg0 sent from outside WG_SUBNET", forged_wg, (22, 51821), [anyone]),
        ("the DMZ", [(env["DMZ_IF"], dmz_net)], (22, 51821), [anyone])):
    for port in ports:
        must_drop(services, "input", inp, packets(senders, daddr, "tcp", [port]),
                  lambda p: "%s to the host's tcp %d" % (label or who(p), port))
with cleared():
    for vm in [v for v in env["VMS"].split() if env.get(v)]:
        for port in (22, 51821):
            must_drop(services, "input", inp, packets([(env["LAN_IF"], host(env[vm]))], [anyone], "tcp", [port]),
                      lambda p: "%s (%s) to the host's tcp %d%s" % (vm, env[vm], port, later))
# Nor any other service the host listens on, now or later: a peer reaches the
# host for ICMP and WireGuard's own port alone.
try:
    wg_port = int(env["WG_PORT"])
except ValueError:
    wg_port = None
    services.append("WG_PORT %r is not a port, so what peers reach on the host is unverified" % env["WG_PORT"])
if wg_port is not None:
    udp_rest = [r for r in ("1-%d" % (wg_port - 1) if wg_port > 1 else "", "%d-65535" % (wg_port + 1)
                            if wg_port < 65535 else "") if r]
    must_drop(services, "input", inp, packets(peers, [anyone], "tcp", ["1-65535"]) +
              packets(peers, [anyone], "udp", udp_rest),
              lambda p: "WireGuard peers to the host's %s" % to(p).split(" ", 1)[1])
print("\n".join("HOST " + m for m in services))

# trusted_admin as nft reads it: the LAN, or with TRUSTED_ADMIN_NARROW=1
# ADMIN_SUBNET alone of it, and no peer. The walks follow, since a second
# accept would undo the narrowing with the set still reading right, and a drop
# above the accepts would shut the operator out at the next login, which
# dmz-setup.sh's auto-revert cannot see. Narrowed, all of ADMIN_SUBNET must get
# in. Otherwise only its part of the LAN, for nothing else of it changes at the
# next login, and HOST above stops peers and callers from outside the LAN.
# Narrowed to a range not strictly inside the LAN, which the address check
# refuses, the walks pass without anything narrowed, and must not read as proof.
admins = []
narrow = env["NARROW"] == "1"
try:
    admin_net = ipaddress.IPv4Network(env["ADMIN_SUBNET"], strict=False)
except ValueError:
    admin_net = None
if narrow and (admin_net is None or admin_net == lan or not admin_net.subnet_of(lan)):
    admins.append("trusted_admin is unverified: ADMIN_SUBNET %r is not a range strictly inside LAN_SUBNET %s" % (
        env["ADMIN_SUBNET"], lan))
held = SETS.get("trusted_admin")
want = admin_net if narrow else lan
try:
    got = None if held is None else list(ipaddress.collapse_addresses(nets(held)))
except (TypeError, ValueError):
    got = None
if got is None:
    admins.append("trusted_admin's elements cannot be read from the rendered gateway.nft")
elif want is not None and got != [want]:
    admins.append("trusted_admin holds %s, not %s %s alone: no WireGuard peer administers the host" % (
        ", ".join(map(str, got)), "ADMIN_SUBNET" if narrow else "LAN_SUBNET", want))
callers = []
if admin_net is not None and (narrow or admin_net.overlaps(lan)):
    callers = [(env["LAN_IF"], [admin_net if narrow or admin_net.subnet_of(lan) else lan])]
for port in (22, 51821):
    for pkt in packets(callers, host(env["PI_LAN_IP"]), "tcp", [port]):
        verdict, at = walk(inp, pkt, grant=True, whole=True)
        if verdict == "accept":
            continue
        caller = "ADMIN_SUBNET"
        part = [r for r in inp[:len(inp) if at is None else at] if judge(r, at_hook(inp, pkt)) == ("accept", None)]
        admins.append("input %s %s to the host's tcp %d%s, which the next login from there needs" % (
            {"drop": "drops", "maybe": "may not admit", "policy": "never admits"}[verdict],
            "what '%s' leaves of %s" % (part[0], caller) if part else caller, port,
            " at '%s'" % inp[at] if at is not None else ""))
    if narrow and admin_net is not None:
        must_drop(admins, "input", inp, packets([(env["LAN_IF"], addr_cut(lan, admin_net))], [anyone], "tcp", [port]),
                  lambda p: "LAN hosts outside ADMIN_SUBNET to the host's %s" % to(p).split(" ", 1)[1])
print("\n".join("ADMIN " + m for m in admins))
if not admins and narrow:
    print("ADMINOK trusted_admin is ADMIN_SUBNET alone: it reaches sshd and wg-easy's API, and no other LAN host "
          "and no WireGuard peer does")
elif not admins and callers:
    print("ADMINOK trusted_admin is LAN_SUBNET alone, and ADMIN_SUBNET reaches sshd and wg-easy's API. No "
          "WireGuard peer does")
elif not admins:
    print("ADMINOK trusted_admin is LAN_SUBNET alone, and no WireGuard peer reaches sshd or wg-easy's API; "
          "ADMIN_SUBNET %r holds no LAN address, so TRUSTED_ADMIN_NARROW=1 would be refused" % env["ADMIN_SUBNET"])

# Published ports are DNAT'd in prerouting, so what reaches a container bridge
# from outside the bridges without `ct status dnat` was routed at a container's
# own address, and would reach every port it listens on. netavark accepts only
# replies into its networks and leaves the rest to the chains after its own,
# with no drop of its own as Docker had (AGENTS.md §5), so each stops here,
# over TCP, UDP and ICMP, whether it comes from the LAN, from outside it, from
# a peer or from the DMZ, and podman0 is held to the same. What netavark
# DNAT'd still passes: Traefik, AdGuard and Squid for the LAN, Traefik and
# AdGuard alone for the peers here, the DMZ's grants below.
direct = []
for label, sender in (("the LAN", (env["LAN_IF"], [lan])),
                      ("callers on %s from outside the LAN" % env["LAN_IF"], (env["LAN_IF"], outside)),
                      ("WireGuard peers", peers[0]), ("the DMZ", (env["DMZ_IF"], dmz_net))):
    sent = []
    for oif, daddr in [(b[0], docker) for b in bridges] + [("podman0", [anyone])]:
        sent += packets([sender], daddr, "tcp", ["1-65535"], oif, dnat=False) + \
            packets([sender], daddr, "udp", ["1-65535"], oif, dnat=False) + \
            packets([sender], daddr, "icmp", [], oif, dnat=False)
    must_drop(direct, "forward", fwd, sent,
              lambda p: "%s to a container's own address on %s, %s" % (label, p["oif"], to(p)))
# netavark DNATs a port published on loopback for a packet addressed to it
# from any interface, so a host that sends 127.0.0.1:8080 here reaches the LAPI
# as a DNAT'd flow. Docker kept a raw drop of its own for that, and netavark
# keeps none. From a container it takes a forged packet, which NET_RAW would
# allow.
loopback = ipaddress.ip_network("127.0.0.0/8")
for label, sender in (("the LAN", (env["LAN_IF"], [lan])),
                      ("callers on %s from outside the LAN" % env["LAN_IF"], (env["LAN_IF"], outside)),
                      ("WireGuard peers", peers[0]), ("the DMZ", (env["DMZ_IF"], dmz_net))) + \
        tuple(("containers on %s" % b[0], b) for b in bridges + [("podman0", [anyone])]):
    sent = []
    for oif in [b[0] for b in bridges] + ["podman0"]:
        sent += packets([sender], docker, "tcp", ["1-65535"], oif, dnat=True, orig=[loopback]) + \
            packets([sender], docker, "udp", ["1-65535"], oif, dnat=True, orig=[loopback])
    must_drop(direct, "forward", fwd, sent,
              lambda p: "%s to a port published on %s, the LAPI's 127.0.0.1:808 among them, DNAT'd onto %s, %s"
              % (label, loopback, p["oif"], to(p)))
# The standby's drops to Traefik are its own (standby_forward), so it is not
# one of the LAN hosts asked here. A published port is reached at one of the
# host's addresses, loopback apart. The LAN's 80 is also the media VM's
# proof of Proxmox's firewall around its VM, which alone must find it shut.
lan_hosts = list(lan.address_exclude(host(standby)[0])) if standby else [lan]
published_on = list(anyone.address_exclude(loopback))
for label, sender, edge in (("the LAN", (env["LAN_IF"], lan_hosts), [80, 443, 3128]),
                            ("WireGuard peers", peers[0], [80, 443])):
    for pkt in packets([sender], docker, "tcp", edge, "gw-edge", dnat=True, orig=published_on) + \
            packets([sender], docker, "udp", [443], "gw-edge", dnat=True, orig=published_on) + \
            packets([sender], docker, "udp", [53], "gw-dns", dnat=True, orig=published_on) + \
            packets([sender], docker, "tcp", [53], "gw-dns", dnat=True, orig=published_on):
        verdict, at = walk(fwd, pkt, grant=True)
        if verdict != "accept":
            direct.append("forward %s published %s to %s%s" % (
                {"drop": "drops", "maybe": "may not grant", "policy": "never grants"}[verdict],
                to(pkt).split(" ", 1)[1], label, " at '%s', above any grant" % fwd[at] if at is not None else ""))
# Peers reach the internet through the full tunnel, over TCP and UDP, and
# nothing at home directly: no LAN host, the router, the VMs, Proxmox and the
# standby among them, no DMZ host, no other peer, no other private address, by
# any protocol. wg-easy masquerades them to PI_LAN_IP, which the VMs and
# Proxmox admit, so what they reached there they would reach as the Pi. Nor
# does anything at home open a connection into wg0, and nothing on wg0 may
# send as an address outside WG_SUBNET, to Traefik or past it.
public = [anyone]
for n in ["0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12",
          "192.168.0.0/16", "224.0.0.0/3"]:
    public = [piece for h in public for piece in addr_cut(h, ipaddress.ip_network(n))]
for pkt in packets(peers, public, "tcp", ["1-65535"], env["LAN_IF"], dnat=False) + \
        packets(peers, public, "udp", ["1-65535"], env["LAN_IF"], dnat=False):
    verdict, at = walk(fwd, pkt, grant=True)
    if verdict != "accept":
        direct.append("forward %s WireGuard peers' %s to the internet on %s%s" % (
            {"drop": "drops", "maybe": "may not grant", "policy": "never grants"}[verdict],
            to(pkt).split(" ", 1)[1], env["LAN_IF"], " at '%s', above any grant" % fwd[at] if at is not None else ""))


def by_any(senders, daddr, oif):
    return packets(senders, daddr, "tcp", ["1-65535"], oif, dnat=False) + \
        packets(senders, daddr, "udp", ["1-65535"], oif, dnat=False) + \
        packets(senders, daddr, "icmp", [], oif, dnat=False)


# Between two networks, nothing but a published port. Docker's isolation
# chains kept one network from the next, and netavark keeps none, so what one
# bridge sends to another, routed at a container's own address there, stops
# here, over TCP, UDP and ICMP, and so does what goes between a bridge and
# podman0, where an ad hoc podman run lands. What passes within a bridge,
# which a loaded br_netfilter sends through this chain, is accepted: on every
# bridge but the DDNS updater's and Dozzle's, which hold one container each
# and meet their own drops first.
for a in lanes:
    for b in lanes:
        if a[0] != b[0]:
            must_drop(direct, "forward", fwd, by_any([a], b[1], b[0]),
                      lambda p, a=a: "containers on %s to a container's own address on %s, %s" % (a[0], p["oif"], to(p)))
for name, own in bridges:
    if name in ("gw-ddns", "gw-dozzle"):
        continue
    for pkt in packets([(name, own)], own, "tcp", ["1-65535"], name, dnat=False) + \
            packets([(name, own)], own, "udp", ["1-65535"], name, dnat=False):
        verdict, at = walk(fwd, pkt, grant=True)
        if verdict != "accept":
            direct.append("forward %s %s within %s, which br_netfilter, where it is loaded, sends through it%s" % (
                {"drop": "drops", "maybe": "may not grant", "policy": "never grants"}[verdict],
                to(pkt).split(" ", 1)[1], name, " at '%s'" % fwd[at] if at is not None else ""))
            break


home_private = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "100.64.0.0/10", "172.16.0.0/12",
                                                  "192.168.0.0/16", "169.254.0.0/16")]
at_home = addr_cut(lan, host(env["PI_LAN_IP"])[0])
for where, oif, daddr in (("the LAN", env["LAN_IF"], at_home), ("private addresses", env["LAN_IF"], home_private),
                          ("the DMZ", env["DMZ_IF"], dmz_net), ("another peer", "wg0", [wg])):
    must_drop(direct, "forward", fwd, by_any(peers, daddr, oif),
              lambda p, w=where: "WireGuard peers to %s on %s, %s" % (w, p["oif"], to(p)))
# Of the published ports, a peer reaches AdGuard's and Traefik's alone: Squid's
# 3128 sits on gw_edge beside wg-easy's login, and so would whatever is
# published next. podman0 holds none of the gateway's, so none of its ports.
off_tcp, off_udp = ["1-52", "54-79", "81-442", "444-65535"], ["1-52", "54-442", "444-65535"]
offered = []
for oif in [b[0] for b in bridges] + ["podman0"]:
    offered += packets(peers, docker, "tcp", off_tcp, oif, dnat=True, orig=published_on) + \
        packets(peers, docker, "udp", off_udp, oif, dnat=True, orig=published_on)
must_drop(direct, "forward", fwd, offered,
          lambda p: "WireGuard peers to a published port that is neither AdGuard's nor Traefik's, on %s, %s"
          % (p["oif"], to(p)))
stray = addr_cut(anyone, docker[0])
must_drop(direct, "forward", fwd,
          packets(peers, stray, "tcp", [53, 80, 443], "podman0", dnat=True, orig=published_on) +
          packets(peers, stray, "udp", [53, 443], "podman0", dnat=True, orig=published_on),
          lambda p: "WireGuard peers to a port published on podman0, outside DOCKER_SUBNET, %s" % to(p).split(" ", 1)[1])
for label, senders in (("the LAN", [(env["LAN_IF"], [lan])]), ("containers", bridges),
                       ("containers on podman0", [("podman0", [anyone])]), ("the DMZ", [(env["DMZ_IF"], dmz_net)])):
    must_drop(direct, "forward", fwd, by_any(senders, [wg], "wg0"),
              lambda p, l=label: "%s opening a connection to a peer, %s" % (l, to(p)))
must_drop(direct, "forward", fwd,
          packets(forged_wg, docker, "tcp", [80, 443], "gw-edge", dnat=True, orig=published_on) +
          packets(forged_wg, docker, "udp", [53], "gw-dns", dnat=True, orig=published_on) +
          by_any(forged_wg, [lan], env["LAN_IF"]) + by_any(forged_wg, public, env["LAN_IF"]),
          lambda p: "wg0 sending from outside WG_SUBNET, to %s" % to(p))
print("\n".join("DIRECT " + m for m in direct))

# The DMZ's DNS and Traefik are containers with published ports, DNAT'd before
# the routing decision: granted in forward or not at all, and above every drop
# that would take them.
dmz = [(env["DMZ_IF"], dmz_net)]
for pkt in packets(dmz, docker, "udp", [53], "gw-edge", dnat=True, orig=published_on) + \
        packets(dmz, docker, "tcp", [53], "gw-edge", dnat=True, orig=published_on) + \
        packets(dmz, docker, "tcp", [80, 443], "gw-edge", dnat=True, orig=published_on) + \
        packets(dmz, docker, "udp", [443], "gw-edge", dnat=True, orig=published_on):
    verdict, at = walk(fwd, pkt, grant=True)
    if verdict != "accept":
        print("DMZ forward %s the DMZ's %s to the containers%s" % (
            {"drop": "drops", "maybe": "may not grant", "policy": "never grants"}[verdict],
            to(pkt).split(" ", 1)[1], " at '%s', above any grant" % fwd[at] if at is not None else ""))

# gw-ddns holds the DDNS updater and its Cloudflare token: HTTPS and DNS to
# public addresses, and nothing else, read as the chain walks. Any accept above
# its drops (the wg0 rules, the bridge accept) admits what they exist to
# stop, and a grant below them never matches. What it must reach it addresses
# itself: it is asked of the internet less this network, loopback and
# 224.0.0.0/3, the same addresses as the peers' internet above, and not
# DNAT'd. What it must not reach is asked DNAT'd or not, since a connection to
# a port published on one of the host's addresses is DNAT'd onto another
# bridge.
egress = []
updater = [b for b in bridges if b[0] == "gw-ddns"]
private = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "100.64.0.0/10", "172.16.0.0/12",
                                             "192.168.0.0/16", "169.254.0.0/16")]
internet = [anyone]
for net in private:
    internet = [piece for h in internet for piece in addr_cut(h, net)]
routable = internet
for net in ("0.0.0.0/8", "127.0.0.0/8", "224.0.0.0/3"):
    routable = [piece for h in routable for piece in addr_cut(h, ipaddress.ip_network(net))]
if not updater:
    egress.append("host-prep.sh creates no gw-ddns bridge, so the DDNS updater's egress is unverified")


def every(daddr, oif=None, tcp=("1-65535",), udp=("1-65535",), senders=None):
    # tcp and udp on these ports, icmp, and every other protocol number, any of
    # which a rule may name. From the DDNS updater unless told otherwise.
    senders = updater if senders is None else senders
    return packets(senders, daddr, "tcp", list(tcp), oif) + packets(senders, daddr, "udp", list(udp), oif) + \
        [dict(p, proto=n) for n in range(256) if n not in (6, 17) for p in packets(senders, daddr, "icmp", [], oif)]


# IPv6 from the DMZ and from wg0 stops whole, in input and forward alike and
# in any conntrack state. Nothing gives a DMZ host an IPv6 address, nor
# wg-easy a peer, so one there came by hand or by a range given in Server
# Allowed IPs. Past the drop it meets rules written for IPv4: each segment's
# accept to the internet names no family, and the private ranges it is denied
# are IPv4's, so wherever the Pi routes IPv6 it reaches the LAN.
six = []
for name, rules in (("input", inp), ("forward", fwd)):
    for sender in peers + dmz:
        must_drop(six, name, rules, [dict(p, family="ipv6", ct=CT_STATES, oif=None)
                                     for p in every([anyone], senders=[sender])],
                  lambda p: "IPv6 from %s, where the rules are written for IPv4" % p["iif"])
print("\n".join("DIRECT " + m for m in six))

for pkts in [every([lan], env["LAN_IF"]), every(dmz_net, env["DMZ_IF"]), every([wg], "wg0"),
             every(private, env["LAN_IF"]), every(private, "podman0"),
             [p for b, _ in bridges for p in every(docker, b)]]:
    must_drop(egress, "forward", fwd, pkts, lambda p: "the DDNS updater to %s via %s" % (to(p), p["oif"]))
must_drop(egress, "forward", fwd, every(internet, tcp=("1-52", "54-442", "444-65535"), udp=("1-52", "54-65535")),
          lambda p: "the DDNS updater to public addresses over %s" % to(p).split(" ", 1)[1])
for pkt in packets(updater, routable, "tcp", [443], dnat=False) + \
        packets(updater, routable, "tcp", [53], dnat=False) + packets(updater, routable, "udp", [53], dnat=False):
    verdict, at = walk(fwd, pkt, grant=True)
    if verdict != "accept":
        egress.append("forward %s the DDNS updater's %s to public addresses%s" % (
            {"drop": "drops", "maybe": "may not grant", "policy": "never grants"}[verdict],
            to(pkt).split(" ", 1)[1], " at '%s', above any grant" % fwd[at] if at is not None else ""))
print("\n".join("DDNS " + e for e in egress))

# Unbound, AdGuard and CrowdSec read what the internet sends them, so their
# bridges reach public addresses and no private one, where the bridge accept
# would have them arrive as PI_LAN_IP, which Proxmox and every VM admit. One
# way is left through, the sync's to the standby's 3443, from the range Podman
# gives gw_dns's addresses out of: the two resolvers' lie outside it. AdGuard
# is on gw_edge too, and a process may bind its socket to that interface, so
# both its addresses are asked there as well.
inward = []
sheltered = [b for b in bridges if b[0] in ("gw-dns", "gw-security")]
block = re.search(r"^  adguardhome:\n(.*?)^  \w", open("stacks/dns.yaml").read(), re.S | re.M)
adguard = re.findall(r"^\s+ipv4_address: ([\d.]+)$", block.group(1) if block else "", re.M)
if len(sheltered) != 2 or len(adguard) != 2:
    inward.append("host-prep.sh or stacks/dns.yaml does not give gw-dns, gw-security and AdGuard's two addresses, so "
                  "what they reach is unverified")
else:
    from_adguard = [("gw-edge", [n for a in adguard for n in host(a)])]
    away = [n for p in private for n in (addr_cut(p, host(standby)[0]) if standby else [p])]
    sync = [("gw-dns", [pools["gw-dns"]])]
    rest = [("gw-dns", addr_cut(dict(sheltered)["gw-dns"][0], pools["gw-dns"]))] + \
        [b for b in sheltered if b[0] != "gw-dns"] + from_adguard
    asked = [("a private address", every(away, oif, senders=sheltered + from_adguard))
             for oif in (env["LAN_IF"], env["DMZ_IF"])]
    grants = [("public addresses", p) for proto, port in (("tcp", 443), ("tcp", 53), ("udp", 53))
              for p in packets(sheltered, routable, proto, [port], dnat=False)]
    if standby:
        asked += [("the standby", every(host(standby), env["LAN_IF"], tcp=("1-3442", "3444-65535"),
                                        senders=sheltered + from_adguard)),
                  ("the standby", packets(rest, host(standby), "tcp", [3443]))]
        grants += [("the standby", p) for p in packets(sync, host(standby), "tcp", [3443], dnat=False)]
    for where, pkts in asked:
        must_drop(inward, "forward", fwd, pkts, lambda p, w=where: "%s (%s) to %s, %s via %s" % (
            who(p), ",".join(map(str, p["saddr"])), w, to(p).split(" ", 1)[1], p["oif"]))
    for where, pkt in grants:
        verdict, at = walk(fwd, pkt, grant=True)
        if verdict != "accept":
            inward.append("forward %s %s's %s to %s%s" % (
                {"drop": "drops", "maybe": "may not grant", "policy": "never grants"}[verdict], pkt["iif"],
                to(pkt).split(" ", 1)[1], where, " at '%s', above any grant" % fwd[at] if at is not None else ""))
print("\n".join("INWARD " + m for m in inward))

# gw-dozzle holds Dozzle alone, which asks no one to sign in: its agents and
# remote hosts on the VMs, on 7007 and 2375, and nothing else, read as the
# chain walks, the DDNS updater's way. What it must reach it addresses itself.
# What it must not, DNAT'd or not.
dozzled = []
dozzle = [b for b in bridges if b[0] == "gw-dozzle"]
vm_hosts = [ipaddress.ip_network(env[v] + "/32") for v in env["VMS"].split() if env.get(v)]
others = [lan]
for vm_net in vm_hosts:
    others = [piece for h in others for piece in addr_cut(h, vm_net)]
if not dozzle:
    dozzled.append("host-prep.sh creates no gw-dozzle bridge, so Dozzle's egress is unverified")
else:
    for pkts in [every(others, env["LAN_IF"], senders=dozzle),
                 every(vm_hosts, env["LAN_IF"], tcp=("1-2374", "2376-7006", "7008-65535"), senders=dozzle),
                 every(dmz_net, env["DMZ_IF"], senders=dozzle), every([wg], "wg0", senders=dozzle),
                 every(internet, env["LAN_IF"], senders=dozzle), every(private, "podman0", senders=dozzle),
                 [p for b, _ in bridges for p in every(docker, b, senders=dozzle)]]:
        must_drop(dozzled, "forward", fwd, pkts, lambda p: "Dozzle to %s via %s" % (to(p), p["oif"]))
    # With no VM's address set there is nothing for Dozzle to dial, and
    # packets() would read the empty list as any address.
    grants = (packets(dozzle, vm_hosts, "tcp", [7007], dnat=False) + packets(dozzle, vm_hosts, "tcp", [2375], dnat=False)
              if vm_hosts else [])
    for pkt in grants:
        verdict, at = walk(fwd, pkt, grant=True)
        if verdict != "accept":
            dozzled.append("forward %s Dozzle's %s to the VMs%s" % (
                {"drop": "drops", "maybe": "may not grant", "policy": "never grants"}[verdict],
                to(pkt).split(" ", 1)[1], " at '%s', above any grant" % fwd[at] if at is not None else ""))
# Nor does this host open Dozzle's port, at its address on either bridge: its
# own processes take output, which no drop between bridges covers.
dozzle_nets = [(b, n) for b, n in bridges if b in ("gw-logs", "gw-dozzle")]
if len(dozzle_nets) != 2:
    dozzled.append("host-prep.sh does not create both gw-logs and gw-dozzle, so who on this host reaches Dozzle is "
                   "unverified")
outp = chain("output")
for name, net in dozzle_nets:
    must_drop(dozzled, "output", outp, packets([("lo", host(env["PI_LAN_IP"]))], net, "tcp", [8080], name),
              lambda p: "this host to Dozzle's port on %s, %s" % (p["oif"], to(p)))
print("\n".join("DOZZLE " + e for e in dozzled))
# And nothing else, on any bridge: Squid's 3128 among them, so a DMZ host
# cannot use the proxy even when configured to.
closed = []
for name, net in bridges:
    must_drop(closed, "forward", fwd, packets(dmz, net, "tcp", ["1-52", "54-79", "81-442", "444-65535"], name) +
              packets(dmz, net, "udp", ["1-52", "54-442", "444-65535"], name),
              lambda p: "the DMZ to the containers' %s on %s" % (to(p).split(" ", 1)[1], p["oif"]))
    if closed:
        break
# The LAN administers the DMZ, but no VM does, nor the standby, though each is
# a LAN address: they run what answers the internet, or could.
household = [lan]
for guest in vm_hosts + (host(standby) if standby else []):
    must_drop(closed, "forward", fwd, by_any([(env["LAN_IF"], [guest])], dmz_net, env["DMZ_IF"]),
              lambda p: "%s, a VM or the standby, to a DMZ host, %s" % (p["saddr"][0].network_address, to(p)))
    household = [piece for h in household for piece in addr_cut(h, guest)]
for pkt in packets([(env["LAN_IF"], household)], dmz_net, "tcp", ["1-65535"], env["DMZ_IF"], dnat=False):
    verdict, at = walk(fwd, pkt, grant=True)
    if verdict != "accept":
        closed.append("forward %s the LAN's %s to a DMZ host, which it administers%s" % (
            {"drop": "drops", "maybe": "may not grant", "policy": "never grants"}[verdict],
            to(pkt).split(" ", 1)[1], " at '%s'" % fwd[at] if at is not None else ""))
print("\n".join("DMZ " + m for m in closed))

# The IoT network, routed by the router and arriving on LAN_IF with its own
# addresses: AdGuard, DNAT'd as for the LAN, and nothing else this Pi forwards
# - no other published port, now or later, no DMZ host, no peer, nothing
# beyond, nor sshd and wg-easy's API, judged with the switch cleared as the
# VMs are. Asked only when IOT_SUBNET is set. The jump's place is checked
# either way, above.
seg = []
if iot_net is not None:
    for pkt in packets(segment, docker, "udp", [53], "gw-dns", dnat=True, orig=published_on) + \
            packets(segment, docker, "tcp", [53], "gw-dns", dnat=True, orig=published_on):
        verdict, at = walk(fwd, pkt, grant=True)
        if verdict != "accept":
            seg.append("forward %s the IoT network's %s to AdGuard%s" % (
                {"drop": "drops", "maybe": "may not grant", "policy": "never grants"}[verdict],
                to(pkt).split(" ", 1)[1], " at '%s', above any grant" % fwd[at] if at is not None else ""))
    must_drop(seg, "forward", fwd, stops_iot,
              lambda p: "the IoT network to a published port that is not AdGuard's, on %s, %s" % (p["oif"], to(p)))
    for where, oif, daddr in (("the DMZ", env["DMZ_IF"], dmz_net), ("a WireGuard peer", "wg0", [wg]),
                              ("anything beyond this Pi", env["LAN_IF"], [anyone])):
        must_drop(seg, "forward", fwd, by_any(segment, daddr, oif),
                  lambda p, w=where: "the IoT network to %s on %s, %s" % (w, p["oif"], to(p)))
    with cleared():
        for port in (22, 51821):
            must_drop(seg, "input", inp, packets(segment, [anyone], "tcp", [port]),
                      lambda p: "the IoT network to the host's tcp %d" % port)
    if not seg:
        print("IOTOK the IoT network %s reaches AdGuard alone of what this Pi forwards: no other published port, "
              "DMZ host, peer or anything beyond, and neither sshd nor wg-easy's API" % iot_net)
print("\n".join("IOT " + m for m in seg))

# The geoblock. As loaded, geo_allow holds every address, so until
# geo-allow.sh has put a list in, every country reaches WireGuard's port. With
# a list in, a stand-in country here, a new handshake from anywhere else
# stops, and the country's and the private ranges' pass. Asked only when
# GEO_ALLOW is set. The jump's place is checked either way, above.
geo = []
if env["GEO_ALLOW"]:
    private = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
    country = [ipaddress.ip_network("203.0.113.0/24")]

    def minus(have, cuts):
        for c in cuts:
            have = [piece for h in have for piece in addr_cut(h, c)]
        return have

    def admitted(srcs, what):
        for pkt in wg_from(srcs):
            verdict, at = walk(inp, pkt, grant=True)
            if verdict != "accept":
                geo.append("input %s a new WireGuard handshake from %s%s" % (
                    {"drop": "drops", "maybe": "may not admit", "policy": "never admits"}[verdict], what,
                    " at '%s'" % inp[at] if at is not None else ""))

    # The packets above are IPv4's, so IPv6's drop is read as written: its two
    # matches, in either order, and the verdict.
    def v6_drop(r):
        toks = [t for t in r.items if t != "counter"]
        return (len(toks) == 7 and toks[-1] == "drop" and all(isinstance(t, str) for t in toks) and
                {tuple(toks[0:3]), tuple(toks[3:6])} == {("udp", "dport", env["WG_PORT"]), ("meta", "nfproto", "ipv6")})

    if not any(v6_drop(r) for r in body("geo_input")):
        geo.append("geo_input does not hold 'udp dport %s meta nfproto ipv6 drop', so a handshake over IPv6, which "
                   "geo_allow cannot place, reaches WireGuard from any country" % env["WG_PORT"])
    if SETS.get("geo_allow") is None:
        geo.append("geo_allow holds nothing this check can read, so what the geoblock admits is unverified")
    else:
        admitted(outside, "outside the LAN before geo-allow.sh has loaded a list, which leaves the tunnel shut "
                          "whenever the list cannot be fetched")
        kept = SETS["geo_allow"]
        SETS["geo_allow"] = [str(n) for n in country]
        try:
            must_drop(geo, "input", inp, wg_from(minus([anyone], country + private + [lan])),
                      lambda p: "a new WireGuard handshake from outside GEO_ALLOW's countries")
            admitted(country, "the countries geo-allow.sh has loaded")
            admitted(private, "a private range, the LAN's own through the router's NAT loopback")
        finally:
            SETS["geo_allow"] = kept
    if not geo:
        print("GEOOK with GEO_ALLOW=%s, a new WireGuard handshake comes from the countries geo-allow.sh loads and the "
              "private ranges alone, never over IPv6, and from every country until it has loaded them" % env["GEO_ALLOW"])
print("\n".join("GEO " + m for m in geo))
print("DONE")
ORDERPY
  )" || [[ "${order}" != *DONE ]]; then
    bad "the firewall rule-order check did not run to completion: unverified, not passed:"
    printf '%s\n' "${order%DONE}" | sed '/^$/d;s/^/      /' | head -n 20
    order=$'DMZ the DMZ\'s grants are unverified\nMEDIA what WireGuard peers reach on the VMs is unverified'
    order+=$'\nPUBLIC the drop of outside callers to Traefik, AdGuard, Squid and the DMZ is unverified'
    order+=$'\nHOST who reaches sshd and wg-easy\'s API is unverified'
    order+=$'\nADMIN trusted_admin and who it admits are unverified'
    order+=$'\nDIRECT who reaches a container at its own address or through loopback, and where peers reach, is unverified'
    order+=$'\nORDER the VRRP, standby and router-drop rule order is unverified'
    order+=$'\nDDNS the DDNS updater\'s egress is unverified'
    order+=$'\nINWARD what gw-dns and gw-security reach is unverified'
    order+=$'\nDOZZLE Dozzle\'s egress is unverified'
    [[ -n "${IOT_SUBNET:-}" ]] && order+=$'\nIOT what the IoT network reaches on this Pi is unverified'
    [[ -n "${GEO_ALLOW:-}" ]] && order+=$'\nGEO which countries reach WireGuard\'s port is unverified'
  fi
  dmz="$(sed -n 's/^DMZ //p' <<<"${order}")"
  ddns="$(sed -n 's/^DDNS //p' <<<"${order}")"
  inward="$(sed -n 's/^INWARD //p' <<<"${order}")"
  dozzle_egress="$(sed -n 's/^DOZZLE //p' <<<"${order}")"
  media="$(sed -n 's/^MEDIA //p' <<<"${order}")"
  public="$(sed -n 's/^PUBLIC //p' <<<"${order}")"
  services="$(sed -n 's/^HOST //p' <<<"${order}")"
  direct="$(sed -n 's/^DIRECT //p' <<<"${order}")"
  admins="$(sed -n 's/^ADMIN //p' <<<"${order}")"
  adminok="$(sed -n 's/^ADMINOK //p' <<<"${order}")"
  iots="$(sed -n 's/^IOT //p' <<<"${order}")"
  iotok="$(sed -n 's/^IOTOK //p' <<<"${order}")"
  geos="$(sed -n 's/^GEO //p' <<<"${order}")"
  geook="$(sed -n 's/^GEOOK //p' <<<"${order}")"
  order="$(sed -n 's/^ORDER //p' <<<"${order}")"

  # Published container ports are DNAT'd before the routing decision, so they
  # are filtered in `forward`. Granting them in `input` instead reads as correct
  # and enforces nothing, which is exactly how the DMZ lost its DNS and Traefik
  # access while appearing to have it, and so does a grant below a drop.
  if [[ -z "${dmz}" ]]; then
    pass "the DMZ's container services are granted in the forward chain, above every drop that would take them, and no other container port is, and the LAN administers the DMZ, less the VMs and the standby"
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line}"
    done <<<"${dmz}"
  fi

  if [[ -z "${order//[[:space:]]/}" && ${FAILOVER} -eq 1 ]]; then
    pass "VRRP is judged before conntrack and admitted from the standby alone, every standby drop precedes the accept it guards, and no container reaches the router"
  elif [[ -z "${order//[[:space:]]/}" ]]; then
    pass "VRRP is dropped outright, the empty standby chains are jumped to where failover will need them, and no container reaches the router"
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line#FAIL }"
    done <<<"${order}"
  fi

  # Peers leave wg0 masqueraded to PI_LAN_IP, the address each proxied VM
  # admits for Traefik, so only this Pi can tell a peer from a route. Below the
  # internet accept a drop never matches, and every peer reaches the apps
  # unguarded. It must stop every port, SSH among them, over TCP and UDP alike:
  # any narrower drop leaves some app, or a login with no second factor,
  # reachable around Traefik.
  if [[ -n "${media}" ]]; then
    bad "${media}"
  else
    pass "WireGuard peers reach the VMs (${vms[*]}) through Traefik alone, SSH included"
  fi

  # Nothing is published, so a caller from outside the LAN on LAN_IF can only
  # have come through a forward put back on the router. Below the bridge
  # accept, which admits every published port, the drop never matches, and an
  # accept into the DMZ that does not name the LAN publishes its hosts.
  if [[ -n "${public}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line}"
    done <<<"${public}"
  else
    pass "callers from outside the LAN stop in forward before Traefik, Squid and the DMZ, and from outside every private range before AdGuard, whatever the router forwards"
  fi

  # wg-easy's admin account is root on the host network namespace, and sshd is
  # the host: whatever reaches either from a container, a VM, the DMZ, a
  # WireGuard peer or outside the LAN fails here, read as the chain walks, not
  # as a rule is spelt.
  if [[ -n "${services}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line}"
    done <<<"${services}"
  else
    pass "no container, VM, DMZ host, WireGuard peer or caller from outside the LAN reaches sshd or wg-easy's API, gw_edge's route to wg-easy at PI_LAN_IP aside, and a peer reaches no other service of the host's"
  fi

  # Who of the LAN reaches them: the whole of it, or with TRUSTED_ADMIN_NARROW=1
  # ADMIN_SUBNET alone. Either way ADMIN_SUBNET's part of the LAN must, since an
  # established session survives a reload that shuts out the next login.
  if [[ -n "${admins}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line}"
    done <<<"${admins}"
  elif [[ -n "${adminok}" ]]; then
    pass "${adminok}"
  else
    bad "trusted_admin and who it admits are unverified: the walk reported nothing"
  fi

  # A host that routes DOCKER_SUBNET via this Pi addresses the containers
  # directly, and only `ct status dnat` tells that from a published port. An
  # accept into a bridge without it, or wg0's accept naming no out-interface,
  # hands every published port at the container's own address, the LAPI's
  # among them, to whoever sends there, and without the drop of what was
  # addressed to loopback, so does 127.0.0.1:808.
  # Peers must still reach the internet through the tunnel, and nothing at
  # home but AdGuard's and Traefik's published ports.
  if [[ -n "${direct}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line}"
    done <<<"${direct}"
  else
    pass "the LAN, WireGuard peers and the DMZ reach the containers through published ports alone, never at a container's own address or through loopback. Peers reach AdGuard, Traefik and the internet, and no other published port, Squid's among them, no LAN or DMZ host, other peer or private address"
    pass "nothing at home opens a connection to a WireGuard peer, nothing on wg0 sends as an address outside WG_SUBNET, and no IPv6 passes wg0"
  fi

  # The IoT network reaches AdGuard and nothing else here (docs/09-iot.md).
  # Below the bridge accept, iot_forward's drop never matches, and every port
  # published here, now or later, answers the appliances.
  if [[ -n "${iots}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line}"
    done <<<"${iots}"
  elif [[ -n "${iotok}" ]]; then
    pass "${iotok}"
  elif [[ -n "${IOT_SUBNET:-}" ]]; then
    bad "what the IoT network reaches on this Pi is unverified: the walk reported nothing"
  else
    note "no IoT network is declared (IOT_SUBNET is empty): iot_forward stays empty, jumped to where it will need to be"
  fi

  # WireGuard's port, the one thing the router forwards, answers a handshake
  # from GEO_ALLOW's countries alone once geo-allow.sh has loaded them, and
  # from every country until then (docs/03-security.md).
  if [[ -n "${geos}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line}"
    done <<<"${geos}"
  elif [[ -n "${geook}" ]]; then
    pass "${geook}"
  elif [[ -n "${GEO_ALLOW:-}" ]]; then
    bad "which countries reach WireGuard's port is unverified: the walk reported nothing"
  else
    note "no geoblock (GEO_ALLOW is empty): WireGuard's port takes a handshake from any country, and answers only a peer's"
  fi

  # The DDNS updater holds a token that edits WG_HOST's zone and needs only
  # Cloudflare and DNS, so its bridge reaches public addresses on 443 and 53
  # and nothing else: not the LAN, the DMZ, a peer or another container.
  if [[ -n "${ddns}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line}"
    done <<<"${ddns}"
  else
    pass "gw-ddns reaches public addresses on HTTPS and DNS alone, and no private address by any protocol"
  fi

  # Unbound, AdGuard and CrowdSec read what the internet sends them, and
  # nothing they do needs a private address but the sync's push. What one of
  # them opened at home would arrive as PI_LAN_IP, which Proxmox's firewall
  # and every VM's admit.
  if [[ -n "${inward}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line}"
    done <<<"${inward}"
  else
    pass "gw-dns and gw-security reach public addresses alone$( ((FAILOVER)) && printf ', and the sync the standby on 3443'), and AdGuard no private address by gw-edge either"
  fi

  # Dozzle asks no one to sign in, so its own bridge reaches its agents and
  # remote hosts on the VMs, on 7007 and 2375, and nothing else: not the
  # internet, where it would link Dozzle Cloud for whoever reached it, nor
  # another LAN host, port or container. Nor does this host's own traffic,
  # wg-easy's among it, reach Dozzle's port.
  if [[ -n "${dozzle_egress}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line}"
    done <<<"${dozzle_egress}"
  else
    pass "forward passes gw-dozzle to the VMs on 7007 and 2375 alone, and nothing else by any protocol, and this host opens Dozzle's port on neither of its bridges"
  fi

  # Sources the Pi can vouch for. Nothing checks a source on its way in, so a
  # DMZ host can wear a LAN address unless the first rule of each chain refuses
  # it, and the LAN cannot administer the DMZ without an accept from LAN_IF.
  # The DMZ stays off the router's WAN side under CGNAT too, as far as an
  # address can say (AGENTS.md §5). Who reaches the DMZ, the router and the
  # host's services from where is walked above.
  if ! sources="$(DMZ_IF="${DMZ_IF}" DMZ_SUBNET="${DMZ_SUBNET}" LAN_IF="${LAN_IF}" \
                  python3 - "${NFT_LOADED}" <<'SOURCEPY'
import os, re, sys

text = open(sys.argv[1]).read()
dmz, dmz_net = os.environ["DMZ_IF"], os.environ["DMZ_SUBNET"]
lan = os.environ["LAN_IF"]
out = []

def chain(name):
    blocks = re.findall(r"^[ \t]*chain %s \{\n(.*?)^[ \t]*\}" % name, text, re.M | re.S)
    rules = [l.split(' comment "')[0].strip() for b in blocks for l in b.splitlines()]
    return [r for r in rules if r and not r.startswith("#") and not r.startswith("type ")]

spoof = 'iifname "%s" ip saddr != %s drop' % (dmz, dmz_net)
for name in ("input", "forward"):
    rules = chain(name)
    grant = next((i for i, r in enumerate(rules) if r.endswith("accept") or r.startswith("jump ")), None)
    if spoof not in rules:
        out.append("FAIL %s has no '%s', so a DMZ host can wear a LAN address" % (name, spoof))
    elif grant is not None and rules.index(spoof) > grant:
        out.append("FAIL '%s' comes after '%s' in %s, which judges a forged source first"
                   % (spoof, rules[grant], name))

fwd = chain("forward")
to_dmz = [r for r in fwd if r.startswith('iifname "%s" oifname "%s"' % (lan, dmz)) and r.endswith("accept")]
if not to_dmz:
    out.append("FAIL forward has no accept from %s to %s, so the LAN cannot administer the DMZ" % (lan, dmz))
for r in to_dmz:
    if "ip saddr @lan_nets" not in r:
        out.append("FAIL '%s' admits any source, so a router port forward publishes the DMZ" % r)

if not any(r.startswith('iifname "%s" ip daddr {' % dmz) and "100.64.0.0/10" in r and r.endswith("drop") for r in fwd):
    out.append("FAIL the DMZ's private-range drop leaves out 100.64.0.0/10")

print("\n".join(list(dict.fromkeys(out)) + ["DONE"]))
SOURCEPY
  )" || [[ "${sources}" != *DONE ]]; then
    sources="FAIL the source-address check did not run to completion: unverified, not passed"
  else
    sources="${sources%DONE}"
  fi
  if [[ -z "${sources//[[:space:]]/}" ]]; then
    pass "the DMZ speaks only from DMZ_SUBNET, the LAN may administer it, and it never reaches 100.64.0.0/10"
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line#FAIL }"
    done <<<"${sources}"
  fi
fi

# nftables.service stops, and so is try-restarted by every nftables upgrade,
# with Debian's `flush ruleset` unless dmz-setup.sh's drop-in replaces it. The
# stop must remove exactly the tables gateway.nft owns, and no script or
# nftables file may flush the whole ruleset: netavark's table and the bouncer's
# bans are not ours.
if ! nftstop="$(python3 - <<'STOPPY'
import pathlib, re
out = []
tmpl = pathlib.Path("config/templates/nftables/gateway.nft.tmpl").read_text()
stop = pathlib.Path("config/static/nftables/gateway-stop.nft").read_text()
dropin = pathlib.Path("config/static/nftables/nftables.service.d/gateway.conf").read_text()
setup = pathlib.Path("scripts/dmz-setup.sh").read_text()
code = lambda t: [l.split("#")[0].strip() for l in t.splitlines() if l.split("#")[0].strip()]
owned = set(re.findall(r"^table (\w+ \w+) \{", tmpl, re.M))
deleted = set(re.findall(r"^delete table (\w+ \w+)$", "\n".join(code(stop)), re.M))
if not owned or owned != deleted:
    out.append("FAIL gateway-stop.nft deletes %s, but gateway.nft owns %s"
               % (sorted(deleted) or "nothing", sorted(owned)))
if [l for l in code(stop) if not re.fullmatch(r"(delete )?table \w+ \w+", l)]:
    out.append("FAIL gateway-stop.nft does more than create and delete the gateway's tables")
# systemd 257 ends a line at a newline, a carriage return or a NUL, and takes
# a comment only as a whole line (v257.13 src/basic/fileio.c:1453-1465,
# src/shared/conf-parser.c:358-360).
unit = [l.strip(" \t") for l in re.split(r"[\n\r\0]", dropin) if l.strip(" \t")[:1] not in ("", "#", ";")]
stops = [l for l in unit if l.startswith("ExecStop=")]
if stops != ["ExecStop=", "ExecStop=-/usr/sbin/nft -f /etc/nftables-gateway-stop.nft"]:
    out.append("FAIL the nftables.service drop-in does not clear Debian's ExecStop and run "
               "/etc/nftables-gateway-stop.nft in its place: %s" % stops)
if unit != ["[Service]"] + stops:
    out.append("FAIL the nftables.service drop-in sets more than [Service]'s ExecStop, and nothing reads "
               "the rest for a flush: %s" % unit)
for src, dst in (("gateway-stop.nft", "/etc/nftables-gateway-stop.nft"),
                 ("nftables.service.d/gateway.conf", "/etc/systemd/system/nftables.service.d/gateway.conf")):
    if not re.search(r"install [^\n]*config/static/nftables/%s\"[ \\\n]*%s\b" % (re.escape(src), re.escape(dst)), setup):
        out.append("FAIL dmz-setup.sh does not install config/static/nftables/%s as %s" % (src, dst))
# What would reach nft is not knowable from the text: a variable may name it, a
# pipe, a heredoc or another shell may feed it. So `flush` and `ruleset` fail as
# words apart by nothing but whitespace, quotes, backslashes or a brace
# expansion's commas and braces, wherever a script's code holds them, a message
# included, with or without nft beside them. This is a tripwire for this
# repository's own files, not a reading of bash (AGENTS.md, invariant 9).
#
# It reads each script under `scripts/` but itself, each `*.sh` under `config/`
# and the Makefile with comments, quotes, escapes and continuations taken away.
# A quote inside a quoted string is kept, as `python3 -c '...'` and
# `sh -c "..."` hold the words quoted apart. A newline counts as whitespace in
# quotes, a heredoc body, an array's list and a subshell, but not where it ends
# a command in the script's own code. A `#` starts a comment there where it
# begins a line or follows an unescaped blank or one of `;&|()<>` other than the
# `)` closing a `$(` or `$((`, outside quotes, `${...}` and a test's pattern.
# `$(...)`, `$((...))` and `((...))` end at the `)` that balances them. A
# heredoc body, to the first line that is its delimiter with quotes and
# backslashes removed, is read whole but for its quotes, comments included,
# since nft, Python or another shell may read it. The word after a `[[ ]]`
# test's `=`, `==`, `!=` or `=~` is a pattern, not read unless it holds a `$(`.
#
# Left to review are a command built at run time (from a variable, printf or a
# `$'...'` escape) and one spelt to mislead the reader. Among them are a `case`
# pattern's `)` inside `$(...)`, a `#` straight after the `)` of a process
# substitution or an array's list, backticks, `<<` in a subscript or `$[...]`, a
# heredoc line continued onto its delimiter, a delimiter holding an escaped
# quote and a comment between the words inside a heredoc or a quoted string,
# such as one in a Python list split over lines.
flush = re.compile(r"""\bflush[\s,{}"'\\]+ruleset\b""")
HEREDOC = re.compile(r"""<<(-?)[ \t]*((?:'[^'\n]*'|"(?:[^"\\\n]|\\.)*"|\\.|[^\s;&|<>()'"\\])+)""")
WORD = re.compile(r"[^\s;&|<>()]*")
COMMAND = ("$(", "$((", "((")
CLOSE = {"'": "'", "$'": "'", '"': '"', "${": "}"}


def shell(text):
    """The script with comments, quotes, escapes and continuations gone but
    for a quote inside another, a newline that ends a command made a `;`,
    each heredoc body as it stands but for its quotes, and a [[ ]] test's
    pattern left out, with the line each character came from."""
    kept, at, heredocs, inword, line, i = [], [], [], set(), 1, 0
    # What is open, innermost last: a quote, a `${`, or a command. The script,
    # a `$(` or arithmetic, with its depth of `(`, whether a [[ ]] test is open
    # in it, and whether the test's next word is a pattern. `skip` is where the
    # pattern being left out began. `inword` holds each character that ends no
    # word: an escaped one, and the `)` that closes a `$(` or a `$((`.
    stack, skip = [["$(", 0, False, False]], None

    def keep(chars):
        if skip is None:
            kept.extend(chars)
            at.extend([line] * len(chars))

    def eol(i):
        end = text.find("\n", i)
        return len(text) if end < 0 else end

    while i < len(text):
        c, ctx = text[i], stack[-1]
        kind = ctx[0]
        if kind in COMMAND:
            j = i - 1
            while j in inword and text[j] == "\n":
                j -= 2
            if skip and (len(stack), ctx[1]) == skip and c in " \t\n;&<>)":
                skip = None
            if skip is None and not c.isspace() and (j < 0 or text[j] in " \t\n;&|()<>" and j not in inword):
                if c == "#":
                    i = eol(i)
                    continue
                word = WORD.match(text, i).group()
                if ctx[3]:
                    ctx[3], skip = False, None if c in ";&|<>" else (len(stack), ctx[1])
                elif text.startswith("((", i):
                    keep("((")
                    stack.append(["((", 0, False, False])
                    i += 2
                    continue
                elif word in ("[[", "]]"):
                    ctx[2] = word == "[["
                elif ctx[2] and word in ("=", "==", "!=", "=~"):
                    ctx[3] = True
        if c == "\\" and kind != "'":
            if text[i + 1:i + 2] == "\n":
                line += 1
            else:
                keep(text[i:i + 2] if kind == "$'" or kind == '"' and text[i + 1:i + 2] not in '$`"\\'
                     else text[i + 1:i + 2])
            inword.add(i + 1)
            i += 2
            continue
        if c == CLOSE.get(kind):
            keep(c * (kind == "${"))
            stack.pop()
            i += 1
            continue
        if kind in COMMAND + ('"', "${") and text.startswith(("$(", "${"), i):
            n = 2 + text.startswith("$((", i)
            keep(text[i:i + n])
            stack.append([text[i:i + n], 0, False, False])
            # A command substitution in a pattern runs, so it is read.
            skip = None if text[i + 1] == "(" else skip
            i += n
            continue
        if kind in ("'", "$'", '"'):
            keep(c)
            line += c == "\n"
            i += 1
            continue
        if c in "'\"":
            stack.append(["$'" if c == "'" and text[i - 1:i] == "$" and i - 1 not in inword else c])
            i += 1
            continue
        if c == ")" and kind in COMMAND and not ctx[1] and len(stack) > 1:
            n = 1 + (kind != "$(" and text.startswith("))", i))
            keep(text[i:i + n])
            stack.pop()
            if kind != "((":
                inword.add(i + n - 1)
            skip = skip if skip and skip[0] <= len(stack) else None
            i += n
            continue
        ctx[1] += (c == "(") - (c == ")" and ctx[1] > 0)
        if (kind == "$(" and text.startswith("<<", i) and not text.startswith("<<<", i)
                and (text[i - 1:i] != "<" or i - 1 in inword)):
            heredoc = HEREDOC.match(text, i)
            if heredoc:
                heredocs.append((heredoc.group(1), re.sub(r"[\"'\\]", "", heredoc.group(2))))
        # A newline in the script's own code ends the command, outside an
        # array's list or a subshell. In quotes or a heredoc body, Python or
        # another shell may read it as a blank.
        keep(";" if c == "\n" and kind in COMMAND and not ctx[1] else c)
        i += 1
        if c == "\n":
            line += 1
            for dash, delim in heredocs:
                while i < len(text):
                    end = eol(i)
                    row, i = text[i:end], end + 1
                    if (row.lstrip("\t") if dash else row) == delim:
                        line += 1
                        break
                    keep(re.sub(r"[\"']", "", row) + "\n")
                    line += 1
            heredocs = []
    return "".join(kept), at


def flushes(text):
    code, at = shell(text)
    return sorted({at[m.start()] for m in flush.finditer(code)})


scripts = [f for f in sorted(pathlib.Path("scripts").glob("*.sh")) if f.name != "validate.sh"]
for f in scripts + sorted(pathlib.Path("config").rglob("*.sh")) + [pathlib.Path("Makefile")]:
    for n in flushes(f.read_text()):
        out.append("FAIL %s:%d flushes the whole ruleset, which takes netavark's table and every ban" % (f, n))
for f in sorted(pathlib.Path("config").rglob("*.nft")) + sorted(pathlib.Path("config").rglob("*.nft.tmpl")):
    text = re.sub(r'"[^"]*"|#[^\n]*', lambda m: " " + "\n" * m.group().count("\n"), f.read_text())
    for m in flush.finditer(text):
        out.append("FAIL %s:%d flushes the whole ruleset, which takes netavark's table and every ban"
                   % (f, text.count("\n", 0, m.start()) + 1))
print("\n".join(out + ["DONE"]))
STOPPY
)" || [[ "${nftstop}" != *DONE ]]; then
  nftstop="FAIL the nftables.service stop check did not run to completion: unverified, not passed"
else
  nftstop="${nftstop%DONE}"
fi
if [[ -z "${nftstop//[[:space:]]/}" ]]; then
  pass "nftables.service stops on the gateway's own tables and its drop-in sets nothing else, and no script or nftables file spells out a flush of the whole ruleset"
else
  while IFS= read -r line; do
    [[ -n "${line}" ]] && bad "${line#FAIL }"
  done <<<"${nftstop}"
fi

# ---------------------------------------------------------------------------
# The routers Traefik will serve, read the way it reads them, once, for every
# check below that names a router. Globbing *.yaml at the top of the dynamic
# directory missed the .yml, .toml and subdirectory files Traefik loads as
# well. So files are walked as collectFileConfigs walks them at v3.8.3, the
# first definition of a name winning as ResourceStrategySkipDuplicates has it.
# Field names folded as paerser folds them. TCP and UDP routers included. No
# other provider is allowed, since this reads none (docs/decisions.md,
# Traefik's routes come from files alone).
# ---------------------------------------------------------------------------
TRAEFIK_MODEL="${RENDERED}/.traefik.json"
# Every profile on, or a profiled service's labels, networks and volumes go
# unread. A listing that fails would leave the list empty and every check that
# reads this model judging only the unprofiled services, so it fails instead.
# An empty model then makes each of them say it did not run.
profiles=()
if ! profile_list="$(compose config --profiles 2>"${RENDERED}/.profiles.err")"; then
  bad "the stacks' profiles could not be listed, so the checks that read every service are unverified:"
  sed 's/^/      /' "${RENDERED}/.profiles.err" | head -n 5
  : >"${RENDERED}/.compose-all.json"
else
  while IFS= read -r profile; do
    [[ -n "${profile}" ]] && profiles+=(--profile "${profile}")
  done <<<"${profile_list}"
  if ! compose "${profiles[@]}" config --format json >"${RENDERED}/.compose-all.json" \
       2>"${RENDERED}/.compose-all.err"; then
    bad "the stacks' model could not be read with every profile on, so the checks that read every service are unverified:"
    sed 's/^/      /' "${RENDERED}/.compose-all.err" | head -n 5
    : >"${RENDERED}/.compose-all.json"
  fi
fi
if command -v python3 >/dev/null && python3 -c 'import yaml' 2>/dev/null; then
  if ! traefik_model="$(PROXMOX_CA="${PROXMOX_CA:-}" python3 - "${RENDERED}/traefik/dynamic" "${RENDERED}/traefik/traefik.yaml" \
                         "${TRAEFIK_MODEL}" 2>&1 <<'TRAEFIKPY'
import json, os, re, sys, yaml

dynamic, static, out_path = sys.argv[1:4]
problems = []
KINDS = {"http": ("routers", "middlewares", "services", "serverstransports"), "tcp": ("routers", "middlewares", "services"),
         "udp": ("routers", "services")}
model = {proto: {kind: {} for kind in kinds} for proto, kinds in KINDS.items()}


class Strict(yaml.SafeLoader):
    # yaml.v3 refuses a mapping that repeats a key. PyYAML keeps the last.
    # Compared as yaml.v3 compares them, as the parse check above does.
    def construct_mapping(self, node, deep=False):
        seen = set()
        for key_node, _ in node.value:
            ident = (key_node.id, key_node.value if key_node.id == "scalar" else "")
            if ident in seen:
                raise yaml.constructor.ConstructorError(
                    None, None, "mapping key %r already defined" % (ident[1],), key_node.start_mark)
            seen.add(ident)
        return super().construct_mapping(node, deep)


def fold(value, where):
    # paerser matches every field name with EqualFold. Only the names of
    # routers, middlewares and services are map keys it keeps as written.
    if isinstance(value, dict):
        folded = {}
        for k, v in value.items():
            low = str(k).lower()
            if low in folded:
                problems.append("%s sets %r twice, in different case, and Traefik reads only one" % (where, low))
            folded[low] = fold(v, where)
        return folded
    if isinstance(value, list):
        return [fold(v, where) for v in value]
    return value


def section(doc, *path):
    node = doc
    for key in path:
        node = (node or {}).get(key) if isinstance(node, dict) else None
    return node if isinstance(node, dict) else {}


def files(directory):
    # os.ReadDir order, a directory read where it sorts: what
    # collectFileConfigs walks at v3.8.3. Extensions as isFileSupported.
    try:
        entries = sorted(os.scandir(directory), key=lambda e: e.name)
    except OSError as exc:
        problems.append("cannot read %s: %s" % (directory, exc))
        return
    for e in entries:
        if e.is_dir(follow_symlinks=False):
            yield from files(e.path)
        elif os.path.splitext(e.name)[1].lower() in (".yaml", ".yml", ".toml"):
            yield e.path


origin = {}
for path in files(dynamic):
    rel = os.path.relpath(path, dynamic)
    try:
        text = open(path).read()
        if path.lower().endswith(".toml"):
            import tomllib
            doc = tomllib.loads(text)
        else:
            doc = yaml.load(text, Loader=Strict)
    except Exception as exc:
        problems.append("%s cannot be read the way Traefik reads it, and one such file empties the whole file "
                        "provider at its next start: %s" % (rel, str(exc).splitlines()[0] if str(exc) else exc))
        continue
    if "{{" in text:
        problems.append("%s holds '{{', which Traefik runs as a Go template before reading it, and this check "
                        "does not" % rel)
    if doc is not None and not isinstance(doc, dict):
        problems.append("%s is not a mapping, and one such file empties the whole file provider" % rel)
    doc = {str(k).lower(): v for k, v in doc.items()} if isinstance(doc, dict) else {}
    for proto, kinds in KINDS.items():
        top = {str(k).lower(): v for k, v in section(doc, proto).items()}
        for kind in kinds:
            for name, body in (top.get(kind) or {}).items():
                key = "%s@file" % name
                if key in model[proto][kind]:
                    # ResourceStrategySkipDuplicates: the first file wins.
                    problems.append("%s %s %s is defined in %s and again in %s, and Traefik serves the first"
                                    % (proto.upper(), kind[:-1], name, origin[proto, kind, key], rel))
                    continue
                origin[proto, kind, key] = rel
                model[proto][kind][key] = dict(fold(body or {}, "%s %s %s" % (rel, kind[:-1], name)),
                                               source=rel)

# A transport with insecureSkipVerify hands what a request carries, a password
# or a session, to whatever answers at the address. Omada's controller has no
# CA to hold it to, and the Proxmox host has once PROXMOX_CA is stored.
unverified = {"omada"} | (set() if os.environ.get("PROXMOX_CA") else {"pve"})
for key, s in model["http"]["services"].items():
    name, transport = key.rsplit("@", 1)[0], str(section(s, "loadbalancer").get("serverstransport") or "")
    settings = model["http"]["serverstransports"].get(transport.split("@")[0] + "@file")
    if transport and settings is None:
        problems.append("service %s names the transport %s, which no file defines, so Traefik answers 500 for it"
                        % (name, transport))
    elif transport and settings.get("insecureskipverify") and name not in unverified:
        problems.append("service %s takes any certificate as its backend's, by the transport %s" % (name, transport))

# A label of any container, or of the image it runs, is a route to the Docker
# provider, which this would not read.
try:
    providers = sorted(fold(section(yaml.load(open(static), Loader=Strict) or {}, "providers"), "traefik.yaml"))
except Exception as exc:
    problems.append("cannot read the providers from the rendered traefik.yaml: %s" % exc)
else:
    if providers != ["file"]:
        problems.append("traefik.yaml takes routes from %s, not from files alone, and no check here reads the rest"
                        % (", ".join(providers) or "no provider"))

# wake (wake.yaml) is the page a guest's route shows while the guest does not
# answer, and it grants and refuses nothing. So it is held to its own rule
# here, then set aside, and every check below reads the chain alone: last on
# every route in the guests' files whose service is a guest's, and on no other
# route, where it would wake the Proxmox host for an outage of the Pi's own
# (docs/08-proxmox.md §14).
GUEST_FILES = {"media.yaml", "apps.yaml", "personal.yaml", "proxmox.yaml", "dmz-web.yaml", "dmz-api.yaml"}
for key, r in model["http"]["routers"].items():
    mws = [str(m) for m in r.get("middlewares") or []]
    at = [i for i, m in enumerate(mws) if m.split("@")[0] == "wake"]
    service = str(r.get("service") or "").split("@")[0]
    guest = key.endswith("@file") and r.get("source") in GUEST_FILES and service not in ("noop", "waker")
    if guest and at != [len(mws) - 1]:
        problems.append("router %s forwards to a guest of the Proxmox host without wake last: while the host "
                        "sleeps its page wakes nothing" % key.rsplit("@", 1)[0])
    elif not guest and at:
        problems.append("router %s carries wake, which belongs on a guest's route alone: here it would wake the "
                        "Proxmox host for an outage of the Pi's own" % key.rsplit("@", 1)[0])
    if at:
        r["middlewares"] = [m for i, m in enumerate(mws) if i not in at]
    counted = model["http"]["services"].get(service + "@file", {}).get("source") in GUEST_FILES
    if guest and not counted:
        problems.append("router %s forwards to %s, which no guest's file defines, so the waker counts none of its "
                        "requests and the Proxmox host may sleep while it is used" % (key.rsplit("@", 1)[0], service))
    # A route kept out of the guests' files is one whose requests are nobody's
    # use, as a phone's every few minutes are (personal-polled.yaml).
    elif key.endswith("@file") and not guest and counted:
        problems.append("router %s of %s forwards to %s, which %s defines for the pages, so the waker counts its "
                        "requests as somebody's use and the Proxmox host never sleeps: give it a service of its own"
                        % (key.rsplit("@", 1)[0], r.get("source"), service,
                           model["http"]["services"][service + "@file"]["source"]))
# The waker's cgi-bin/quiet counts the requests of the services these files
# define, so it names the same files.
try:
    named = re.search(r'^files="([^"]*)"$', open("config/static/waker/cgi-bin/quiet").read(), re.M)
except OSError:
    named = None
if not named or {f + ".yaml" for f in named.group(1).split()} != GUEST_FILES:
    problems.append("config/static/waker/cgi-bin/quiet does not name the guests' files, %s, in its files=, so the "
                    "Proxmox host's guests are not the services it counts" % ", ".join(sorted(GUEST_FILES)))

with open(out_path, "w") as f:
    json.dump(model, f, indent=1)
print("\n".join(["FAIL " + p for p in dict.fromkeys(problems)] + ["DONE"]))
TRAEFIKPY
  )" || [[ "${traefik_model}" != *DONE ]]; then
    rm -f "${TRAEFIK_MODEL}"
    bad "the routers Traefik would serve could not be read: every router check below is unverified:"
    printf '%s\n' "${traefik_model}" | sed 's/^/      /' | head -n 20
  elif traefik_model="${traefik_model%DONE}"; [[ -z "${traefik_model//[[:space:]]/}" ]]; then
    pass "Traefik takes its routes from files alone, each name defined once"
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "traefik: ${line#FAIL }"
    done <<<"${traefik_model}"
  fi
else
  note "PyYAML absent: Traefik's routers NOT read, so invariants 2, 3, 12 and 13 are NOT verified"
fi

# The key exchange every route shares. With no curvePreferences, Traefik takes
# Go's default, which since Go 1.24, and so in Traefik 3.8.1's Go 1.27.4, leads
# with X25519MLKEM768, the hybrid of X25519 and ML-KEM-768: a session recorded
# now stays unreadable once X25519 falls, the VPN's configurations among what
# such sessions carry. Run on 2026-12-01, the pinned Traefik agreed it with a
# client offering it alone, and preferred it to X25519 offered beside it
# (docs/records.md, under post-quantum TLS). A list replaces that default, so
# one must lead with the hybrid.
if [[ -f "${RENDERED}/traefik/dynamic/tls.yaml" ]] && python3 -c 'import yaml' 2>/dev/null; then
  if curves="$(python3 - "${RENDERED}/traefik/dynamic/tls.yaml" 2>&1 <<'CURVESPY'
import sys, yaml
options = ((yaml.safe_load(open(sys.argv[1])) or {}).get("tls") or {}).get("options") or {}
bad = []
for name, opt in options.items():
    curves = (opt or {}).get("curvePreferences")
    if curves is not None and (not curves or curves[0] != "X25519MLKEM768"):
        bad.append("%s lists curvePreferences %s, which does not lead with X25519MLKEM768: its sessions' keys rest on"
                   " X25519 alone, which a recording keeps for whoever breaks it" % (name, curves))
    if str((opt or {}).get("maxVersion") or "") in ("VersionTLS10", "VersionTLS11", "VersionTLS12"):
        bad.append("%s caps TLS at %s, below 1.3, the only version with a post-quantum key exchange" % (name, opt["maxVersion"]))
print("\n".join(bad))
sys.exit(1 if bad else 0)
CURVESPY
)"; then
    pass "every TLS option leaves Traefik's key exchange leading with X25519MLKEM768, post-quantum"
  else
    while IFS= read -r line; do [[ -n "${line}" ]] && bad "traefik tls: ${line}"; done <<<"${curves}"
  fi
fi

# Nor may a plugin middleware name a forwarded header:
# forwardedHeadersTrustedIPs and forwardedHeadersCustomName hand the CrowdSec
# plugin a client address of the caller's choosing (the forwardedHeaders check
# above). Judged from the model, as Traefik loads its middlewares: reading the
# .yaml and .yml files alone passed the same middleware written in a .toml.
if [[ -s "${TRAEFIK_MODEL}" ]]; then
  plugin_fwd="$(python3 - "${TRAEFIK_MODEL}" 2>&1 <<'PLUGINFWDPY'
import json, sys

# Traefik hands a plugin its options through mapstructure, which matches them
# without regard to case, and the model holds every name folded.
NAMES = {"forwardedheaderstrustedips": "forwardedHeadersTrustedIPs",
         "forwardedheaderscustomname": "forwardedHeadersCustomName"}
for key, mw in sorted(json.load(open(sys.argv[1]))["http"]["middlewares"].items()):
    plugins = mw.get("plugin") if isinstance(mw.get("plugin"), dict) else {}
    for conf in (c for c in plugins.values() if isinstance(c, dict)):
        for option in sorted(NAMES[k] for k in conf if k in NAMES):
            print("MW %s %s %s" % (key, option, mw.get("source")))
print("CLEAN")
PLUGINFWDPY
)"
  if [[ "${plugin_fwd}" == CLEAN ]]; then
    pass "no plugin middleware names a forwarded header, in any file Traefik reads"
  elif [[ "${plugin_fwd}" =~ ^(MW [^$'\n']+$'\n')+CLEAN$ ]]; then
    while read -r _ name option source; do
      [[ -n "${name}" ]] || continue
      bad "middleware ${name} sets ${option} (${source}): the CrowdSec plugin must judge the TCP peer, as lan-only"
      printf '      does. A header it took the client from would let a caller name a trusted address\n'
      printf '      and skip the bouncer and the WAF (AGENTS.md §5)\n'
    done <<<"${plugin_fwd%CLEAN}"
  else
    bad "the plugin middlewares' forwarded-header check itself failed:"
    printf '%s\n' "${plugin_fwd}" | sed 's/^/      /'
  fi
else
  note "Traefik's middlewares were not read (see above): no plugin middleware's forwarded-header options were checked"
fi

# A failover service that falls back on a response's status holds each
# request's body in memory to send it again, and by default with no limit
# (pkg/server/service/loadbalancer/failover/failover.go at v3.8.3, which says
# so in its log). Each such service names the most it holds.
if [[ -s "${TRAEFIK_MODEL}" ]]; then
  failover_body="$(python3 - "${TRAEFIK_MODEL}" 2>&1 <<'FAILOVERPY'
import json, sys

for key, svc in sorted(json.load(open(sys.argv[1]))["http"]["services"].items()):
    failover = svc.get("failover") if isinstance(svc.get("failover"), dict) else {}
    errors = failover.get("errors") if isinstance(failover.get("errors"), dict) else {}
    if not errors.get("status"):
        continue
    limit = errors.get("maxrequestbodybytes")
    if not isinstance(limit, int) or isinstance(limit, bool) or limit < 0:
        print("SVC %s %s %s" % (key, "unset" if limit is None else limit, svc.get("source")))
print("CLEAN")
FAILOVERPY
)"
  if [[ "${failover_body}" == CLEAN ]]; then
    pass "every failover that falls back on a status caps the request body it holds"
  elif [[ "${failover_body}" =~ ^(SVC [^$'\n']+$'\n')+CLEAN$ ]]; then
    while read -r _ name limit source; do
      [[ -n "${name}" ]] || continue
      bad "service ${name} (${source}) falls back on a status with maxRequestBodyBytes ${limit}: Traefik holds"
      printf '      each request body in memory, all of it, so set errors.maxRequestBodyBytes to the\n'
      printf '      most the route needs, 0 where it takes no body\n'
    done <<<"${failover_body%CLEAN}"
  else
    bad "the failover services' body check itself failed:"
    printf '%s\n' "${failover_body}" | sed 's/^/      /'
  fi
else
  note "Traefik's services were not read (see above): no failover's request body limit was checked"
fi

# ---------------------------------------------------------------------------
# Invariant 2: every router carries exactly one chain. A router with no
# middlewares is an unprotected route, whatever it points at, and one on a bare
# lan-only or admin-only has no headers and no Authentik.
#
# Invariant 3: no router is reachable from the internet. The router forwards
# the WireGuard port alone, and every route must refuse the internet by itself
# as well: each router's middlewares, chains expanded, must carry lan-only,
# home-only or admin-only. A route without one would be public the day a
# forward came back.
#
# chain-identity is Authentik's alone, by router, and chain-identity-admin
# its admin interface's page's: on anything else either serves every lan-only
# source with no session.
# ---------------------------------------------------------------------------
if [[ -s "${TRAEFIK_MODEL}" ]]; then
  if ! routes="$(python3 - "${TRAEFIK_MODEL}" 2>&1 <<'ROUTESPY'
import ipaddress, json, re, sys

model = json.load(open(sys.argv[1]))
http, tcp = model["http"], model["tcp"]
GUARDS = {"lan-only@file", "home-only@file", "admin-only@file"}
IDENTITY = {"chain-identity@file": ("authentik@file", "authentik-outpost@file"),
            "chain-identity-admin@file": ("authentik-admin@file",)}
out = []


def qualify(ref, provider):
    # A reference without @ names a middleware of the referrer's own provider.
    return ref if "@" in ref else "%s@%s" % (ref, provider)


def reach(ref, provider, seen=()):
    name = qualify(ref, provider)
    chain = (http["middlewares"].get(name) or {}).get("chain")
    if not isinstance(chain, dict) or name in seen:
        return {name}
    found = {name}
    for m in chain.get("middlewares") or []:
        found |= reach(str(m), name.rsplit("@", 1)[1], seen + (name,))
    return found


def ranges(entry):
    try:
        return {ipaddress.ip_network(str(r), strict=False)
                for r in ((entry or {}).get("ipallowlist") or {}).get("sourcerange") or []}
    except ValueError:
        return None


for key, r in sorted(http["routers"].items()):
    name, provider = key.rsplit("@", 1)
    where = "%s: router %s" % (r["source"], name)
    mws = [str(m) for m in r.get("middlewares") or []]
    carries = ", ".join(mws) or "no middleware"
    if not r.get("rule"):
        out.append("2 %s has no rule" % where)
    chains = [qualify(m, provider) for m in mws]
    if (len(chains) != 1 or not re.fullmatch(r"chain-[^@]+@file", chains[0])
            or not isinstance((http["middlewares"].get(chains[0]) or {}).get("chain"), dict)):
        out.append("2 %s carries %s, not exactly one chain-* defined by the file provider (AGENTS.md §4)"
                   % (where, carries))
    held = set().union(*(reach(m, provider) for m in mws)) if mws else set()
    if not held & GUARDS:
        out.append("3 %s would answer the internet: %s" % (where, "%s, chains expanded, holds none of lan-only, "
                                                            "home-only and admin-only" % carries
                                                            if mws else "it has no middleware"))
    for reserved, owners in sorted(IDENTITY.items()):
        if reserved in held and key not in owners:
            out.append("I %s is on %s, which only %s may use: it serves every lan-only source without a session"
                       % (where, reserved.split("@")[0], " and ".join(o.split("@")[0] for o in owners)))

# A TCP router has no chains and a UDP router no middlewares at all: one on
# the same entry points as everything else answers the LAN, wg0 and the DMZ
# with nothing of §4 in front of it.
allowed = [ranges(http["middlewares"].get(g)) for g in sorted(GUARDS)]
for key, r in sorted(tcp["routers"].items()):
    name, provider = key.rsplit("@", 1)
    held = [ranges(tcp["middlewares"].get(qualify(str(m), provider))) for m in r.get("middlewares") or []]
    if not any(h and h in allowed for h in held):
        out.append("3 %s: TCP router %s carries no ipAllowList equal to lan-only's, home-only's or admin-only's range"
                   % (r["source"], name))
for key, r in sorted(model["udp"]["routers"].items()):
    out.append("3 %s: UDP router %s can carry no middleware, so nothing can refuse the internet on it"
               % (r["source"], key.rsplit("@", 1)[0]))

print("\n".join(dict.fromkeys(out)))
print("COUNT %d %d" % (len(http["routers"]), len(tcp["routers"]) + len(model["udp"]["routers"])))
ROUTESPY
  )" || [[ "${routes}" != *"COUNT "* ]]; then
    bad "the router checks did not run to completion: invariants 2 and 3 are unverified, not passed:"
    printf '%s\n' "${routes}" | sed 's/^/      /' | head -n 20
  else
    read -r http_routers stream_routers <<<"${routes##*COUNT }"
    routes="${routes%COUNT *}"
    inv2="$(sed -n 's/^2 /      /p' <<<"${routes}")"
    inv3="$(sed -n 's/^3 /      /p' <<<"${routes}")"
    strayid="$(sed -n 's/^I /      /p' <<<"${routes}")"
    if [[ -n "${inv2}" ]]; then
      bad "a router is defined without exactly one chain (AGENTS.md invariant 2):"
      printf '%s\n' "${inv2}"
    elif [[ "${http_routers}" -eq 0 ]]; then
      bad "invariant 2 matched no routers at all: the scan is broken, not the configuration"
    else
      pass "each of the ${http_routers} HTTP routers carries exactly one chain"
    fi
    if [[ -n "${inv3}" ]]; then
      bad "a router would answer the internet (AGENTS.md invariant 3):"
      printf '%s\n' "${inv3}"
    elif [[ "${http_routers}" -gt 0 ]]; then
      pass "all $((http_routers + stream_routers)) routers carry lan-only, home-only or admin-only, chains expanded"
    fi
    if [[ -n "${strayid}" ]]; then
      bad "chain-identity and chain-identity-admin are reserved for Authentik's own routes:"
      printf '%s\n' "${strayid}"
    fi
  fi
else
  note "Traefik's routers were not read (see above): invariants 2 and 3 NOT verified"
fi

# ---------------------------------------------------------------------------
# A second factor for every login. Authentik's default flow skips its MFA
# stage for anyone without a device, so the blueprint that changes that is the
# whole of the requirement: it must say so, and be mounted where the worker
# looks. A missing host directory would mount empty and enforce nothing.
# Its threshold must be zero, or a browser that presented a factor within it
# skips the stage on a cookie.
# ---------------------------------------------------------------------------
if python3 -c 'import yaml' 2>/dev/null; then
  if ! mfa="$(python3 - config/static/authentik/blueprints/require-mfa.yaml stacks/identity.yaml 2>&1 <<'MFAPY'
import sys, yaml

class Loader(yaml.SafeLoader):
    pass

def tagged(loader, suffix, node):
    if isinstance(node, yaml.SequenceNode):
        return (suffix, loader.construct_sequence(node, deep=True))
    return (suffix, loader.construct_scalar(node))

Loader.add_multi_constructor("!", tagged)
problems = []
try:
    doc = yaml.load(open(sys.argv[1]), Loader=Loader) or {}
except (OSError, yaml.YAMLError) as exc:
    sys.exit(print("FAIL the MFA blueprint cannot be read: %s" % exc))

# Entries in a list, or grouped under names as access.yaml writes them: the
# worker and authentik-blueprints.sh read both.
entries = doc.get("entries") or []
if isinstance(entries, dict):
    entries = [e for group in entries.values() for e in (group or [])]
stage = [e for e in entries if isinstance(e, dict)
         and e.get("model") == "authentik_stages_authenticator_validate.authenticatorvalidatestage"
         and (e.get("identifiers") or {}).get("name") == "default-authentication-mfa-validation"]
if len(stage) != 1:
    problems.append("the blueprint does not set default-authentication-mfa-validation, the stage the default flow runs")
else:
    attrs = stage[0].get("attrs") or {}
    if attrs.get("not_configured_action") != "configure":
        problems.append("not_configured_action is %r, not 'configure': a login with no second factor still passes"
                        % attrs.get("not_configured_action"))
    if "last_auth_threshold" not in attrs:
        problems.append("last_auth_threshold is not set, so one set in Authentik's UI stands, and a browser that "
                        "presented a second factor within it signs in without one")
    elif attrs["last_auth_threshold"] != "seconds=0":
        problems.append("last_auth_threshold is %r, not 'seconds=0': a browser that presented a second factor "
                        "within it signs in without one" % attrs["last_auth_threshold"])
    # A stage found by name, or declared in this file and named by KeyOf.
    found = [s for s in attrs.get("configuration_stages") or [] if isinstance(s, tuple) and s[0] in ("Find", "KeyOf")]
    if not found:
        problems.append("no configuration stage is named, and Authentik refuses 'configure' without one")
    if not {"webauthn", "totp"} & set(attrs.get("device_classes") or []):
        problems.append("device_classes admits neither webauthn nor totp")

worker = ((yaml.safe_load(open(sys.argv[2])) or {}).get("services") or {}).get("authentik-worker") or {}
mounts = [str(v) for v in worker.get("volumes") or []]
if not any(v.startswith("../config/static/authentik/blueprints:/blueprints/") for v in mounts):
    problems.append("authentik-worker does not mount config/static/authentik/blueprints under /blueprints")
print("\n".join("FAIL " + p for p in problems) or "OK")
MFAPY
)" || [[ "${mfa}" != OK && "${mfa}" != FAIL* ]]; then
    bad "the second-factor check did not run to completion: unverified, not passed:"
    printf '%s\n' "${mfa}" | sed 's/^/      /' | head -n 20
  elif [[ "${mfa}" == OK ]]; then
    pass "Authentik's blueprint makes every login enrol and present a second factor, and the worker mounts it"
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "second factor: ${line#FAIL }"
    done <<<"${mfa}"
  fi
else
  note "PyYAML absent: the second-factor blueprint NOT verified"
fi

# ---------------------------------------------------------------------------
# The household's look on Authentik's pages. look.yaml gives the default brand
# PurpleCoral's name, logo, icon and reef, the user interface's settings and
# look.css, and retitles the sign-in and signing-out flows. Authentik puts a
# brand's styles in the head of every page it draws, escaped as a script's JSON
# is, which breaks a rule holding an angle bracket or an ampersand, and adopts
# them into every component's shadow root, the admin interface's too. So every
# rule must name a flow's own elements or the user interface's, by its root
# element or a shadow root only it draws, those that set the palette's custom
# properties aside, and a flow card's title is restyled only through properties
# a flow's stage sets. Every visitor's browser would fetch an address the styles
# named, so they name none but the logo's own files, as look.yaml names them,
# which a flow's page has fetched already: look.css draws the logo again from
# them under the brand's title, the name a screen reader reads. CSS decodes a
# backslash escape anywhere outside a string, where it could spell url(, so one
# is refused there. The files look.yaml names are config/static/authentik/brand,
# which the server serves to anyone at /static/dist/assets/purplecoral/. So each
# there must be one look.yaml names, and an SVG of shapes alone, since a script
# in one opened at its own address would run as Authentik, or a PNG. A flow's
# page names a reef's light file in its head and its dark one for the dark
# theme (flows/templates/if/flow.html at 2026.11.1), but the user interface
# applies its settings' addresses as they stand, so each of those is one file
# for both themes. The icon is the one the status page wears. The settings are
# those the user interface reads (web/src/common/ui/config.ts at 2026.11.1),
# where a typo is ignored without a word, and each application access.yaml lets
# the library show wears a Font Awesome icon in place of its initial.
# ---------------------------------------------------------------------------
if python3 -c 'import yaml' 2>/dev/null; then
  if ! look="$(python3 - config/static/authentik/blueprints/look.css config/static/authentik/blueprints/look.yaml \
                 stacks/identity.yaml config/static/authentik/brand config/static/authentik/blueprints/access.yaml \
                 config/static/uptime-kuma/purplecoral-icon.png config/static/authentik/blueprints 2>&1 <<'LOOKPY'
import os, re, struct, sys, yaml
import xml.etree.ElementTree as ET

class Loader(yaml.SafeLoader):
    pass

def tagged(loader, suffix, node):
    if isinstance(node, yaml.SequenceNode):
        return (suffix, loader.construct_sequence(node, deep=True))
    return (suffix, loader.construct_scalar(node))

Loader.add_multi_constructor("!", tagged)
problems = []
css_path, look_path, stack_path, brand_dir, access_path, icon_path, blueprint_dir = sys.argv[1:8]
try:
    text = open(css_path, encoding="utf-8").read()
    blueprints = {n: yaml.load(open(os.path.join(blueprint_dir, n), encoding="utf-8"), Loader=Loader) or {}
                  for n in sorted(os.listdir(blueprint_dir)) if n.endswith(".yaml")}
    doc = yaml.load(open(look_path, encoding="utf-8"), Loader=Loader) or {}
    access = yaml.load(open(access_path, encoding="utf-8"), Loader=Loader) or {}
    services = (yaml.safe_load(open(stack_path)) or {}).get("services") or {}
    held = {n: open(os.path.join(brand_dir, n), "rb").read() for n in sorted(os.listdir(brand_dir))}
    icon = open(icon_path, "rb").read()
except (OSError, UnicodeDecodeError, yaml.YAMLError) as exc:
    sys.exit(print("FAIL the look cannot be read: %s" % exc))

# What look.yaml declares, and the files it names.
PREFIX = "/static/dist/assets/purplecoral/"
FIELDS = ("branding_title", "branding_logo", "branding_favicon", "branding_default_flow_background",
          "branding_custom_css", "attributes")
named = {}

def brand_file(what, value, themed=False):
    if not isinstance(value, str) or not value.startswith(PREFIX):
        problems.append("look.yaml's %s is %r, not a file in config/static/authentik/brand by its address under "
                        "%s" % (what, value, PREFIX))
        return
    name = value[len(PREFIX):]
    if "%(theme)s" in name and not themed:
        problems.append("look.yaml's %s names %s, one file for each theme, but the user interface applies the "
                        "setting as it stands, which would ask for that name itself" % (what, name))
        return
    for one in sorted({name.replace("%(theme)s", t) for t in ("light", "dark")}):
        if one not in held:
            problems.append("look.yaml's %s names %s, which config/static/authentik/brand does not hold" % (what, one))
        named.setdefault(one, what)

def addresses(what, value):
    if not isinstance(value, str):
        problems.append("look.yaml's %s is %r, not a list of CSS declarations" % (what, value))
        return
    bare = re.sub(r""""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'""", '""', value)
    if "\\" in bare or re.search(r"(?i)src\(|image\(|image-set\(|@import", bare):
        problems.append("look.yaml's %s names an address otherwise than by url(\"%s...\")" % (what, PREFIX))
    for found in re.findall(r"""(?i)url\(\s*(?:"([^"]*)"|'([^']*)'|([^)'"\s]*))\s*\)""", value):
        brand_file(what, "".join(found))
    if len(re.findall(r"(?i)url\(", value)) != len(re.findall(r"""(?i)url\(\s*(?:"[^"]*"|'[^']*'|[^)'"\s]*)\s*\)""",
                                                              value)):
        problems.append("look.yaml's %s holds a url( this check cannot read" % what)

entries = doc.get("entries") or []
brand = [e for e in entries if isinstance(e, dict) and e.get("model") == "authentik_brands.brand"]
flows = [e for e in entries if isinstance(e, dict) and e.get("model") == "authentik_flows.flow"]
attrs = (brand[0].get("attrs") or {}) if len(brand) == 1 else {}
if len(brand) != 1 or brand[0].get("identifiers") != {"default": True} \
        or attrs.get("branding_custom_css") != ("File", "/blueprints/custom/look.css"):
    problems.append("look.yaml does not give the default brand look.css alone, by !File /blueprints/custom/look.css")
if len(brand) + len(flows) != len(entries):
    problems.append("look.yaml declares what is neither the brand nor a flow's title, layout or background")
for key in sorted(set(attrs) - set(FIELDS)):
    problems.append("look.yaml gives the brand its %s, which is not its look" % key)
if not isinstance(attrs.get("branding_title"), str) or not attrs["branding_title"].strip():
    problems.append("look.yaml gives the brand no title, so the pages and authenticator apps say authentik")
brand_file("branding_logo", attrs.get("branding_logo"), themed=True)
brand_file("branding_favicon", attrs.get("branding_favicon"), themed=True)
brand_file("branding_default_flow_background", attrs.get("branding_default_flow_background"), themed=True)

# The user interface's settings, as it reads them.
SETTINGS = {"enabledFeatures": ("apiDrawer", "notificationDrawer", "settings", "applicationEdit", "search",
                                "requests", "agents"),
            "navbar": ("userDisplay",), "theme": ("base", "background", "cardBackground"),
            "pagination": ("perPage",), "layout": ("type",), "locale": None, "defaults": ("userPath",)}
CHOICES = {("navbar", "userDisplay"): ("username", "name", "email", "none"),
           ("theme", "base"): ("automatic", "light", "dark"), ("layout", "type"): ("row", "2-column", "3-column")}
extra = attrs.get("attributes") or {}
settings = extra.get("settings") if isinstance(extra, dict) else None
if not isinstance(extra, dict) or set(extra) - {"settings"} or not isinstance(settings, dict):
    problems.append("look.yaml gives the brand attributes other than the user interface's settings")
    settings = {}
for group, value in sorted(settings.items()):
    if group not in SETTINGS:
        problems.append("look.yaml's settings name %s, which the user interface does not read" % group)
    elif SETTINGS[group] is None:
        if not isinstance(value, str):
            problems.append("look.yaml's settings give %s as %r, not a string" % (group, value))
    elif not isinstance(value, dict):
        problems.append("look.yaml's settings give %s as %r, not a map" % (group, value))
    else:
        for key, setting in sorted(value.items()):
            what = "%s.%s" % (group, key)
            if key not in SETTINGS[group]:
                problems.append("look.yaml's settings name %s, which the user interface does not read" % what)
            elif group == "enabledFeatures" and not isinstance(setting, bool):
                problems.append("look.yaml's settings give %s as %r, not true or false" % (what, setting))
            elif (group, key) in CHOICES and setting not in CHOICES[(group, key)]:
                problems.append("look.yaml's settings give %s as %r, not one of %s"
                                % (what, setting, ", ".join(CHOICES[(group, key)])))
            elif group == "theme" and key in ("background", "cardBackground"):
                addresses("settings' %s" % what, setting)

# What it sets on a flow: only on one that exists, which upstream's blueprint
# makes, or an apply before that one makes a flow with nothing else in it.
LAYOUTS = ("stacked", "content_left", "content_right", "sidebar_left", "sidebar_right")
for e in flows:
    ident, flow = e.get("identifiers") or {}, e.get("attrs") or {}
    slug = ident.get("slug")
    if set(ident) != {"slug"} or e.get("conditions") != [("Find", ["authentik_flows.flow", ["slug", slug]])]:
        problems.append("look.yaml's entry for the flow %s does not name it by its slug alone, on the condition "
                        "that it exists" % slug)
    for key in sorted(set(flow) - {"title", "layout", "background"}):
        problems.append("look.yaml sets the %s of the flow %s, which is not its look" % (key, slug))
    if "title" in flow and (not isinstance(flow["title"], str) or not flow["title"].strip()):
        problems.append("look.yaml gives the flow %s no title" % slug)
    if "layout" in flow and flow["layout"] not in LAYOUTS:
        problems.append("look.yaml gives the flow %s the layout %r, not one of %s"
                        % (slug, flow["layout"], ", ".join(LAYOUTS)))
    if "background" in flow:
        brand_file("background of the flow %s" % slug, flow["background"], themed=True)

# The mounts: look.css where the worker reads it, the brand where the server
# serves it.
worker = services.get("authentik-worker") or {}
if not any(str(v).split(":")[:2] == ["../config/static/authentik/blueprints", "/blueprints/custom"]
           for v in worker.get("volumes") or []):
    problems.append("authentik-worker does not mount config/static/authentik/blueprints at /blueprints/custom, "
                    "where look.yaml reads look.css")
server = services.get("authentik-server") or {}
if "../config/static/authentik/brand:/web/dist/assets/purplecoral:ro" not in [str(v) for v in
                                                                             server.get("volumes") or []]:
    problems.append("authentik-server does not mount config/static/authentik/brand read-only at "
                    "/web/dist/assets/purplecoral, where it serves the files look.yaml names")

# The files, served to anyone who asks.
SVG = "{http://www.w3.org/2000/svg}"
ELEMENTS = {"svg", "title", "desc", "defs", "g", "path", "use", "rect", "circle", "ellipse", "linearGradient",
            "radialGradient", "stop", "filter", "feGaussianBlur"}
ATTRIBUTES = {"viewBox", "preserveAspectRatio", "role", "aria-labelledby", "aria-hidden", "id", "d", "fill",
              "fill-rule", "fill-opacity", "opacity", "transform", "filter", "href", "x", "y", "width", "height", "cx",
              "cy", "r", "rx", "ry", "x1", "y1", "x2", "y2", "gradientUnits", "gradientTransform", "offset",
              "stop-color", "stop-opacity", "stdDeviation", "stroke", "stroke-width", "stroke-opacity"}
for name, data in held.items():
    where = "config/static/authentik/brand/" + name
    if name not in named:
        problems.append("%s is served to anyone who asks, and look.yaml does not name it" % where)
    if name.endswith(".svg"):
        if re.search(rb"(?i)<!DOCTYPE|<!ENTITY|<\?xml-stylesheet", data):
            problems.append("%s declares a document type, an entity or a stylesheet" % where)
            continue
        try:
            root = ET.fromstring(data)
        except ET.ParseError as exc:
            problems.append("%s cannot be read as SVG: %s" % (where, exc))
            continue
        if root.tag != SVG + "svg":
            problems.append("%s is not an SVG" % where)
        for el in root.iter():
            tag = el.tag[len(SVG):] if el.tag.startswith(SVG) else el.tag
            if not el.tag.startswith(SVG) or tag not in ELEMENTS:
                problems.append("%s holds %s, which is not a shape, a gradient or a blur" % (where, tag))
            for key, value in el.attrib.items():
                if key not in ATTRIBUTES:
                    problems.append("%s gives %s the attribute %s, which is not drawing alone" % (where, tag, key))
                elif key == "href" and not re.fullmatch(r"#[A-Za-z][\w.-]*", value):
                    problems.append("%s links %s to %s, outside the file" % (where, tag, value))
                elif "url(" in value.lower() and not re.fullmatch(r"url\(#[A-Za-z][\w.-]*\)", value.strip()):
                    problems.append("%s gives %s the address %s, outside the file" % (where, tag, value))
    elif name.endswith(".png"):
        if data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
            problems.append("%s is not a PNG" % where)
        elif named.get(name) == "branding_favicon":
            width, height = struct.unpack(">II", data[16:24])
            if width != height or width < 32:
                problems.append("%s, the brand's icon, is %dx%d, where a tab draws it square" % (where, width, height))
            if data != icon:
                problems.append("%s, the brand's icon, is not config/static/uptime-kuma/purplecoral-icon.png, the "
                                "one the status page wears" % where)
    else:
        problems.append("%s is neither an SVG nor a PNG" % where)

# The library's icons.
raw = access.get("entries") or []
if isinstance(raw, dict):
    raw = [e for section in raw.values() for e in (section or [])]
for e in raw:
    if not isinstance(e, dict) or e.get("model") != "authentik_core.application" or e.get("state") == "absent":
        continue
    app = e.get("attrs") or {}
    if app.get("meta_hide") is not True and not re.fullmatch(r"fa://fa-[a-z0-9]+(-[a-z0-9]+)*",
                                                             str(app.get("meta_icon"))):
        problems.append("access.yaml's application %s shows in the library without a Font Awesome icon, "
                        "meta_icon: fa://fa-..., so it wears its initial" % (e.get("identifiers") or {}).get("slug"))

for n, line in enumerate(text.split("\n"), 1):
    if re.search(r"[<>&]", line):
        problems.append("look.css line %d holds %s, which Authentik escapes in every page's head, breaking the "
                        "rule: write it as a CSS escape in a string, or reword the comment"
                        % (n, " and ".join(sorted(set(re.findall(r"[<>&]", line))))))
if "*/" not in text.split("/*")[-1] and "/*" in text:
    problems.append("look.css leaves a comment open")
css = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
logo = attrs.get("branding_logo") if isinstance(attrs.get("branding_logo"), str) else ""
LOGOS = {t: 'url("%s")' % logo.replace("%(theme)s", t) for t in ("light", "dark")} if logo.startswith(PREFIX) else {}
scan = css
for ref in set(LOGOS.values()):
    scan = scan.replace(ref, "")
bare = re.sub(r""""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'""", '""', scan)
if "\\" in bare:
    problems.append("look.css carries a backslash escape outside a string, which can spell url( or an address "
                    "this check cannot read: write it out")
for name in sorted(set(m.lower() for m in re.findall(r"(?i)(url\(|src\(|image\(|image-set\(|@import)", bare))):
    problems.append("look.css names an address by %s, which every visitor's browser would fetch: the logo's own "
                    "files alone may be named, by url(\"%s\") as look.yaml names the logo" % (name, logo))
for alt in re.findall(r'content\s*:\s*var\(\s*--lg-logo\s*\)\s*/\s*"([^"]*)"', css):
    if alt != attrs.get("branding_title"):
        problems.append("look.css draws the logo under the name %r, not the brand's title, %r, which the user "
                        "interface's logo carries" % (alt, attrs.get("branding_title")))

# Rules as a tree: (prelude, items) for a block, a string for a declaration.
pos = 0

def block(top):
    global pos
    items, buf = [], ""
    while pos < len(css):
        c = css[pos]
        if c in "\"'":
            end = pos + 1
            while end < len(css) and css[end] != c:
                end += 2 if css[end] == "\\" else 1
            buf, pos = buf + css[pos:end + 1], end + 1
            continue
        pos += 1
        if c == "{":
            items.append((buf.strip(), block(False)))
            buf = ""
        elif c == "}":
            if top:
                raise ValueError("a closing brace closes nothing")
            return items + ([buf.strip()] if buf.strip() else [])
        elif c == ";":
            items += [buf.strip()] if buf.strip() else []
            buf = ""
        else:
            buf += c
    if not top:
        raise ValueError("a brace is left open")
    if buf.strip():
        raise ValueError("text follows the last rule: %r" % buf.strip()[:60])
    return items

def selectors(prelude):
    out, depth, cur = [], 0, ""
    for ch in prelude:
        depth += {"(": 1, ")": -1, "[": 1, "]": -1}.get(ch, 0)
        if ch == "," and depth == 0:
            out, cur = out + [cur.strip()], ""
        else:
            cur += ch
    return out + [cur.strip()]

PALETTE = (":root", 'html[data-theme="dark"]')
SCOPES = ("html:has(ak-flow-executor)", ":host(ak-flow-executor)", ':host([part~="challenge"])',
          "ak-flow-executor", 'html[data-theme="dark"] ak-flow-executor', ":host(ak-library-impl)",
          "ak-interface-user", 'html[data-theme="dark"] ak-interface-user', ":host(ak-interface-user)",
          ":host(ak-user-settings)", ":host(ak-user-settings-flow-executor)", ":host(ak-user-settings-password)",
          ":host(ak-user-stage-prompt)", ":host(ak-stage-authenticator-validate-code)",
          ":host(ak-stage-authenticator-validate-webauthn)", ":host(ak-stage-authenticator-validate-duo)")

def scoped(sel):
    # A scope's name whole: ak-interface-user does not admit ak-interface-user-x.
    return any(sel == s or sel.startswith(s) and not re.match(r"[-\w]", sel[len(s)]) for s in SCOPES)

# The second factor's stage draws the form for the device chosen as an
# element of its own, which does not carry the stage's part
# (web/src/flow/stages/authenticator_validate at 2026.11.1). Every factor a
# blueprint offers needs its form styled as the stage is, but for what only
# the stage itself draws.
CHALLENGE = ':host([part~="challenge"])'
FORM_OF = {"static": "code", "totp": "code", "email": "code", "sms": "code", "webauthn": "webauthn", "duo": "duo"}
OWN = re.compile(r'\s*(ak-flow-card|fieldset\[name="login-sources"\]|(\.pf-c-button)?\.authenticator-button|qr-code|'
                 r'\.pf-c-login__main-footer-band|\.pf-c-button\.source-button)')
VALIDATE = "authentik_stages_authenticator_validate.authenticatorvalidatestage"
forms = {}
for name, bp in blueprints.items():
    found = bp.get("entries") if isinstance(bp, dict) else None
    if isinstance(found, dict):
        found = [e for section in found.values() for e in (section or [])]
    for e in found or []:
        if isinstance(e, dict) and e.get("model") == VALIDATE:
            stage = (e.get("identifiers") or {}).get("name")
            for cls in (e.get("attrs") or {}).get("device_classes") or sorted(FORM_OF):
                if cls not in FORM_OF:
                    problems.append("%s's stage %s offers %s, whose form this check does not know"
                                    % (name, stage, cls))
                else:
                    forms.setdefault(FORM_OF[cls], "%s, which %s's stage %s offers" % (cls, name, stage))
if not forms:
    problems.append("no blueprint declares a second factor's stage, so this check holds the forms to nothing")
pf_primary = {}

def check(items):
    for item in items:
        if isinstance(item, str):
            problems.append("look.css declares %r outside any rule" % item[:60])
            continue
        prelude, body = item
        words = prelude.split()
        if prelude.startswith("@"):
            if words[0].lower() in ("@media", "@supports"):
                check(body)
            elif not (words[0].lower() == "@keyframes" and len(words) == 2 and words[1].startswith("lg-")
                      or words[0].lower() == "@property" and len(words) == 2 and words[1].startswith("--lg-")):
                problems.append("look.css holds %s, which this check cannot judge: only @media, @supports, and "
                                "@keyframes and @property named lg-" % prelude[:60])
            continue
        decls = [d for d in body if isinstance(d, str)]
        if len(decls) != len(body):
            problems.append("the rule %s nests another, which this check cannot judge" % prelude[:60])
        sels = selectors(prelude)
        for sel in sels:
            if sel.startswith(CHALLENGE) and not OWN.match(sel[len(CHALLENGE):]):
                for form, why in sorted(forms.items()):
                    if ":host(ak-stage-authenticator-validate-%s)%s" % (form, sel[len(CHALLENGE):]) not in sels:
                        problems.append("look.css styles the stage's %s but not ak-stage-authenticator-validate-%s's, "
                                        "the form Authentik draws apart from the stage for %s: there it keeps "
                                        "Authentik's own look" % (sel[len(CHALLENGE):].strip(), form, why))
            if any(d.split(":")[0].strip() == "--pf-global--primary-color--100" for d in decls):
                pf_primary.setdefault(sel, prelude)
            if sel in PALETTE:
                stray = [d for d in decls if not d.startswith("--lg-") or d.startswith("--lg-title-")]
                if stray:
                    problems.append("look.css's %s sets %s, which reaches every page Authentik draws: there it may "
                                    "set the palette's --lg- properties alone, not a flow card's --lg-title-"
                                    % (sel, stray[0].split(":")[0]))
                theme = "light" if sel == ":root" else "dark"
                for d in decls:
                    prop, _, value = d.partition(":")
                    if prop.strip() == "--lg-logo" and value.strip() != LOGOS.get(theme):
                        problems.append("look.css's %s gives --lg-logo %s, not the %s theme's logo, %s, as look.yaml "
                                        "names it" % (sel, value.strip(), theme, LOGOS.get(theme)))
            elif sel.startswith(":host(ak-flow-card)"):
                stray = [d for d in decls if not re.fullmatch(r"[-a-z]+\s*:\s*var\(--lg-title-[a-z-]+\s*,.+\)", d)]
                if stray:
                    problems.append("look.css restyles every flow card, the user settings' too, by %s: there each "
                                    "value must be var(--lg-title-..., Authentik's own)" % stray[0].split(":")[0])
            elif not scoped(sel):
                problems.append("look.css styles %s, which is neither a flow's own nor the user interface's: "
                                "the admin interface would wear it" % sel[:80])

try:
    check(block(True))
except ValueError as exc:
    problems.append("look.css cannot be read as CSS: %s" % exc)
# PatternFly's blue, which every component inherits from the root, is the
# palette's on a flow's page and in the user interface, light and dark. A
# flow's spinner has no other way to it.
for root in ("ak-flow-executor", "ak-interface-user"):
    for theme, sel in (("light", root), ("dark", 'html[data-theme="dark"] ' + root)):
        if sel not in pf_primary:
            problems.append("look.css gives %s no --pf-global--primary-color--100 for the %s theme, so PatternFly's "
                            "blue stays on what Authentik draws there in its own colours%s"
                            % (root, theme, ", as on the spinner a flow's page turns while it loads"
                               if root == "ak-flow-executor" else ""))
print("\n".join("FAIL " + p for p in problems) or "OK")
LOOKPY
)" || [[ "${look}" != OK && "${look}" != FAIL* ]]; then
    bad "the look check did not run to completion: unverified, not passed:"
    printf '%s\n' "${look}" | sed 's/^/      /' | head -n 20
  elif [[ "${look}" == OK ]]; then
    pass "Authentik's look styles a flow's pages and the user interface alone, each second factor's form as its stage and PatternFly's blue in the palette's violet, names no address but the logo's own, survives the head's escaping and serves only its own drawings, and every application the library shows wears an icon"
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "look: ${line#FAIL }"
    done <<<"${look}"
  fi
else
  note "PyYAML absent: Authentik's look NOT verified"
fi

# ---------------------------------------------------------------------------
# Who reaches what. Forward auth lets a request through only when Authentik
# has a provider for its host, and then only for whom that provider's
# application is bound to: a route with no provider answers 404, and one whose
# application has no binding admits anyone who can sign in. The whole
# household, on routes chain-admin exists to keep from them. The routers live
# in Traefik's configuration and the providers in access.yaml, and nothing
# but this keeps the two in step.
# ---------------------------------------------------------------------------
if python3 -c 'import yaml' 2>/dev/null; then
  if ! scripts/authentik-blueprints.sh --expected > "${RENDERED}/.authentik.json" 2> "${RENDERED}/.authentik.err"; then
    bad "the Authentik blueprints could not be read:"
    sed 's/^/      /' "${RENDERED}/.authentik.err"
  else
    access_rc=0
    access="$(DOMAIN="${DOMAIN}" LAN_SUBNET="${LAN_SUBNET:-}" ADMIN_SUBNET="${ADMIN_SUBNET:-}" \
                HOMEPAGE_SERVICES="${RENDERED}/homepage/services.yaml" KUMA_MONITORS="${RENDERED}/uptime-kuma" \
                PROXMOX_HOST="${PROXMOX_HOST:-}" DMZ_WEB_HOST="${DMZ_WEB_HOST:-}" DMZ_API_HOST="${DMZ_API_HOST:-}" \
                env "${vm_env[@]}" VMS="${vms[*]}" python3 - "${RENDERED}/.authentik.json" "${TRAEFIK_MODEL}" \
                config/static/authentik/blueprints scripts/authentik-blueprints.sh stacks/*.yaml 2>&1 <<'ACCESSPY'
import glob, ipaddress, json, os, re, sys, yaml
from urllib.parse import urlsplit

declared = json.load(open(sys.argv[1]))
domain = os.environ["DOMAIN"]
problems = []

# Traefik's routers as the router checks above read them. A name in both
# providers already failed there, so a bare name is one router.
http = json.load(open(sys.argv[2]))["http"]
middlewares = {k.rsplit("@", 1)[0]: v for k, v in http["middlewares"].items() if k.endswith("@file")}
routers = {k.rsplit("@", 1)[0]: (str(r.get("rule") or ""), [str(m) for m in r.get("middlewares") or []])
           for k, r in http["routers"].items()}

# The Proxmox host and each VM are optional (docs/08-proxmox.md §13). While
# one's address is empty, its routes file, guarded by '# requires:' on that
# address, is not rendered, and the hosts it names wait for it: Authentik keeps
# their providers and clients ready, so adding the VM later needs nothing
# there, and every check below of what Traefik does on such a host waits too.
# What Authentik itself holds is checked either way.
waiting = set()
for path in sorted(glob.glob("config/templates/traefik/dynamic/*.tmpl")):
    with open(path) as f:
        guard = re.match(r"#\s*requires:\s*(.*)", f.readline())
        text = f.read()
    names = guard.group(1).split() if guard else []
    if any(re.fullmatch(r"PROXMOX_HOST|VM_[A-Z0-9_]+_HOST|DMZ_(WEB|API)_HOST", n) and not os.environ.get(n)
           for n in names):
        waiting |= {h.replace("${DOMAIN}", domain).lower() for h in re.findall(r"Host\(`([^`]+)`\)", text)}


def leaves(name, seen=()):
    name = name.split("@")[0]
    chain = (middlewares.get(name) or {}).get("chain")
    if not chain or name in seen:
        return {name}
    out = set()
    for m in chain.get("middlewares") or []:
        out |= leaves(str(m), seen + (name,))
    return out


# Whether a rule can match a request for a host, as Traefik v3.7 reads it:
# Host as host_matches below, HostRegexp as an unanchored search, and, given a
# path, Path, PathPrefix and PathRegexp against it. Any other matcher as
# satisfiable for every request, and &&, || and ! with Go's precedence, which
# the rule parser takes from go/parser. Each answer is True, False or None for
# "may". A rule this cannot parse may match any host.
def parse_rule(rule):
    toks, i = [], 0
    while i < len(rule):
        if rule[i].isspace():
            i += 1
        elif rule.startswith(("&&", "||"), i):
            toks.append(rule[i:i + 2])
            i += 2
        elif rule[i] in "!()":
            toks.append(rule[i])
            i += 1
        else:
            m = re.match(r"([A-Za-z]+)\(\s*((?:`[^`]*`\s*,?\s*)*)\)", rule[i:])
            if not m:
                raise ValueError(rule[i:])
            toks.append(("m", m.group(1), re.findall(r"`([^`]*)`", m.group(2))))
            i += m.end()
    pos = [0]

    def peek():
        return toks[pos[0]] if pos[0] < len(toks) else None

    def take():
        pos[0] += 1
        return toks[pos[0] - 1]

    def expr():
        node = term()
        while peek() == "||":
            take()
            node = ("or", node, term())
        return node

    def term():
        node = factor()
        while peek() == "&&":
            take()
            node = ("and", node, factor())
        return node

    def factor():
        tok = take() if peek() is not None else None
        if tok == "!":
            return ("not", factor())
        if tok == "(":
            node = expr()
            if take() != ")":
                raise ValueError("unbalanced")
            return node
        if isinstance(tok, tuple):
            return tok
        raise ValueError("expected a matcher")

    node = expr()
    if peek() is not None:
        raise ValueError("trailing")
    return node


PATHS = ("Path", "PathPrefix", "PathRegexp")


def decided(node, path):
    if node[0] == "m":
        return node[1] in ("Host", "HostRegexp") or path is not None and node[1] in PATHS
    return all(decided(n, path) for n in node[1:])


# Whether a Host argument names a host, as host() in pkg/muxer/http/matcher.go
# reads it at v3.8.3: without regard to case, `*` as every host, a leading *
# as the first label, empty or not, and a trailing dot on the argument ignored.
# It refuses any other argument but word characters, dots, hyphens and colons
# after an optional `*.`, and that router is not built.
def host_matches(expr, host):
    def domain(want):
        return want == (".".join(["*"] + host.split(".")[1:]) if want.startswith("*") else host)
    expr = expr.lower()
    return expr == "*" or domain(expr) or expr.endswith(".") and domain(expr[:-1])


def can_match(node, host, path=None):
    kind = node[0]
    if kind == "m":
        name, args = node[1], node[2]
        if not decided(node, path):
            return True
        if len(args) != 1:
            return None
        if name == "Host":
            return host_matches(args[0], host)
        if name == "Path":
            return path == args[0]
        if name == "PathPrefix":
            return path.startswith(args[0])
        try:
            return re.search(args[0], host if name == "HostRegexp" else path) is not None
        except re.error:
            return None
    if kind == "not":
        if not decided(node[1], path):
            return True
        inner = can_match(node[1], host, path)
        return None if inner is None else not inner
    a, b = can_match(node[1], host, path), can_match(node[2], host, path)
    if kind == "and":
        return False if False in (a, b) else True if (a, b) == (True, True) else None
    return True if True in (a, b) else False if (a, b) == (False, False) else None


def answers_for(name, host):
    try:
        return can_match(parse_rule(routers[name][0]), host) is not False
    except (ValueError, IndexError):
        return True


# Every router on a host, not the last one read: providers are per host, so
# every route to a name shares its one application and its bindings.
guarded, admin_hosts, named, on_admin = {}, {}, {}, {}
for name, (rule, mws) in sorted(routers.items()):
    held = set().union(*(leaves(m) for m in mws)) if mws else set()
    hosts = named[name] = [h.strip().lower() for h in re.findall(r"\bHost\(`([^`]+)`\)", rule)]
    on_admin[name] = {"authentik", "admin-only"} <= held
    if on_admin[name]:
        for host in hosts:
            admin_hosts.setdefault(host, []).append(name)
    if "authentik" not in held:
        continue
    if len(hosts) != 1:
        problems.append("router %s carries forward auth and names %d hosts. access.yaml gives one host one provider"
                        % (name, len(hosts)))
        continue
    guarded.setdefault(hosts[0], []).append((name, "admin-only" in held))

# A path on an admin host carried by a looser chain is an exemption (AGENTS.md
# §5): it answers the whole LAN, and with forward auth its bindings are the
# admin route's own, so a household binding added for it opens both. Only
# Authentik's own outpost prefix, on chain-identity, may answer every host.
for name, (rule, mws) in sorted(routers.items()):
    if on_admin[name] or [m.split("@")[0] for m in mws] == ["chain-identity"]:
        continue
    shared = {host: ", ".join(sorted(admin)) for host, admin in sorted(admin_hosts.items())
              if answers_for(name, host)}
    if len(shared) == 1:
        (host, admin), = shared.items()
        problems.append("router %s answers for %s, which %s serves on chain-admin, and is not on chain-admin "
                        "itself%s" % (name, host, admin, "" if host in named[name]
                                      else ": its rule, %s, matches that name" % rule))
    elif shared:
        problems.append("router %s answers for %d hosts that chain-admin routes serve, and is not on chain-admin "
                        "itself: its rule, %s, matches %s" % (name, len(shared), rule, "; ".join(
                            "%s (%s)" % kv for kv in shared.items())))

providers = {}
for pname, p in declared["forward_auth"].items():
    providers[re.sub(r"^https://", "", p["external_host"] or "").rstrip("/").lower()] = (pname, p)

admin_routes = 0
for host, routes in sorted(guarded.items()):
    admins = [name for name, on in routes if on]
    router, admin = ", ".join(admins or [name for name, _ in routes]), bool(admins)
    if host not in providers:
        problems.append("router %s carries forward auth, and access.yaml has no provider for %s: it answers 404"
                        % (router, host))
        continue
    pname, p = providers[host]
    others = sorted(set(p["bindings"]) - {"group:gateway-admins"})
    if admin:
        admin_routes += len(routes)
        if "group:gateway-admins" not in p["bindings"]:
            problems.append("router %s is on chain-admin, and %s's application is not bound to gateway-admins: "
                            "anyone who can sign in reaches it" % (router, pname))
        elif others:
            problems.append("router %s is on chain-admin, and %s's application also admits %s"
                            % (router, pname, ", ".join(others)))
    if p["mode"] != "forward_single":
        problems.append("%s is in mode %s: every provider here answers for its own host alone, so no session "
                        "cookie is shared with the other names in DOMAIN" % (pname, p["mode"]))
    if p["intercept_header_auth"]:
        problems.append("%s has intercept_header_auth on, which upstream advises against where the application "
                        "reads Authorization itself, as the *arrs and Proxmox do" % pname)
    if (p.get("skip_path_regex") or "").strip() or (p.get("cookie_domain") or "").strip() or p.get("authentication_flow"):
        problems.append("%s sets skip_path_regex, cookie_domain or authentication_flow: a path through with no "
                        "session, a cookie shared across names, or a sign-in without the brand's second factor" % pname)
waiting_providers = 0
for host, (pname, p) in sorted(providers.items()):
    if host not in guarded and host in waiting:
        waiting_providers += 1
    elif host not in guarded:
        problems.append("access.yaml has a provider for %s (%s), and no router with forward auth answers for it"
                        % (host, pname))

# The couple's apps (AGENTS.md §4). chain-personal is chain-household's
# composition, and chain-personal-map that and a page's policy, both held
# below, so only the bindings tell them from the household's: every host on
# either has an application that admits the personal group alone, never
# gateway-admins, whose members administer the network and are not the couple,
# nor a household group, where every invitation lands. And whatever forwards
# to the personal VM is on one of the two, or on chain-admin, which the loop
# above holds to gateway-admins alone: on any other chain the household, or
# with chain-internal every LAN device, reaches the couple's finances.
chain_of = {name: [m.split("@")[0] for m in mws] for name, (_, mws) in routers.items()}
PERSONAL = (["chain-personal"], ["chain-personal-map"])


# The servers behind a service, a failover's main and fallback both, since it
# forwards to either.
def servers_of(ref, provider, seen=()):
    key = ref if "@" in ref else "%s@%s" % (ref, provider)
    svc = http["services"].get(key) or {}
    failover = svc.get("failover")
    if isinstance(failover, dict) and key not in seen:
        return [u for part in ("service", "fallback")
                for u in servers_of(str(failover.get(part) or ""), key.rsplit("@", 1)[1], seen + (key,))]
    return [str(s.get("url")) for s in (svc.get("loadbalancer") or {}).get("servers") or []]


def backends(name):
    key = next(k for k in http["routers"] if k.rsplit("@", 1)[0] == name)
    return servers_of(str(http["routers"][key].get("service") or ""), key.rsplit("@", 1)[1])


personal_routes, personal_vm = 0, os.environ.get("VM_PERSONAL_HOST", "")
to_personal = {name for name in routers if personal_vm and any(urlsplit(u).hostname == personal_vm
                                                               for u in backends(name))}
for name in sorted(n for n, c in chain_of.items() if c in PERSONAL):
    personal_routes += 1
    for host in named[name]:
        if host in providers and providers[host][1]["bindings"] != ["group:personal"]:
            problems.append("router %s is on %s, and %s's application admits %s, not the personal group alone"
                            % (name, chain_of[name][0], providers[host][0],
                               ", ".join(providers[host][1]["bindings"]) or "anyone who can sign in"))
# With no personal VM no router forwards to it: its routes file is not
# rendered, and a route left elsewhere to an address it no longer has is
# another host's, judged as that host's. openNutrition's two routes that
# openGym's web app calls cross-origin, which no preflight could pass through
# forward auth, are on chain-internal, and that router alone may be: each
# takes openNutrition's own credential, and the checks of nutrition.${DOMAIN}
# below hold it to those two paths. So is what the phones ask of Dawarich,
# each request with its member's key, which the checks of places.${DOMAIN}
# hold to a list of paths. So is the bills' calendar, which a phone's
# calendar polls with no cookie and no sign-in: its address is its
# credential, and the check below holds its rule to that one path.
CROSS_ORIGIN, BY_KEY = {"opennutrition-integration"}, {"dawarich-api"}
BY_ADDRESS = {"bills": r"Host(`bills.%s`) && PathRegexp(`^/[0-9a-f]{64}/bills\.ics$`)" % domain}
for name in sorted(to_personal):
    if name in CROSS_ORIGIN | BY_KEY and chain_of[name] == ["chain-internal"]:
        continue
    if name in BY_ADDRESS and chain_of[name] == ["chain-internal"]:
        if routers[name][0] != BY_ADDRESS[name]:
            problems.append("router %s is on chain-internal with the rule %s, not %s: the household would reach "
                            "more of the personal VM than the calendar's secret address" % (
                                name, routers[name][0], BY_ADDRESS[name]))
        continue
    if chain_of[name] not in PERSONAL + (["chain-admin"],):
        problems.append("router %s forwards to the personal VM (%s) on %s, not chain-personal, chain-personal-map or "
                        "chain-admin: the household would reach the couple's apps" % (
                            name, personal_vm, ", ".join(chain_of[name]) or "no chain"))

# The outpost signs in an Authorization header, Bearer or Basic with an app
# password, with no second factor and whatever intercept_header_auth says
# (2026.11.1: src/outpost/proxy/auth.rs:226-269). Forward auth must send it
# none, and no router may hand a client the endpoints that read one.
for name, m in sorted(middlewares.items()):
    fa = m.get("forwardauth")
    if not isinstance(fa, dict) or "/outpost.goauthentik.io/" not in str(fa.get("address") or ""):
        continue
    # paerser v0.2.2 splits a string on commas and trims each name
    # (parser/element_fill.go:145-174). An empty list sends every header.
    names = fa.get("authrequestheaders")
    names = names.split(",") if isinstance(names, str) else names if isinstance(names, list) else []
    sent = [h for h in (str(h).strip().lower() for h in names) if h]
    if not sent or "authorization" in sent:
        problems.append("middleware %s sends the outpost %s, and an app password there signs in with no second "
                        "factor" % (name, "Authorization" if sent else "every request header, Authorization among them"))
# The four endpoints, two of the suffixes auth/envoy{*rest} takes
# (src/outpost/proxy/application/mod.rs:143-163), and any other path: the
# whole subtree stays out of reach.
OUTPOST_AUTH = ["/outpost.goauthentik.io/auth/" + p for p in ("traefik", "nginx", "caddy", "envoy", "envoy/x",
                                                              "envoyx", "x")]
for key, r in sorted(http["routers"].items()):
    name, provider = key.rsplit("@", 1)
    urls = servers_of(str(r.get("service") or ""), provider)
    if not any(re.match(r"https?://authentik-server[:/]", str(u)) for u in urls):
        continue
    try:
        rule = parse_rule(str(r.get("rule") or ""))
    except (ValueError, IndexError):
        rule = None
    for host in sorted(guarded):
        reached = [p for p in OUTPOST_AUTH if rule is None or can_match(rule, host, p) is not False]
        if reached:
            problems.append("router %s hands a client %s on %s, and the outpost's endpoints under "
                            "/outpost.goauthentik.io/auth/ sign in whatever Authorization header they are sent"
                            % (name, reached[0], host))
            break

outpost = declared["outpost"] or {}
unserved = sorted(set(declared["forward_auth"]) - set(outpost.get("providers") or []))
if unserved:
    problems.append("the embedded outpost does not list %s, so those routes answer 404" % ", ".join(unserved))
if outpost.get("authentik_host") != "https://auth.%s" % domain:
    problems.append("the embedded outpost signs browsers in at %r, not https://auth.%s"
                    % (outpost.get("authentik_host"), domain))

# sign_out and the outpost's other paths are served by its own handlers
# (src/outpost/proxy/application/mod.rs at 2026.11.1), which only router
# authentik-outpost reaches. Forward auth handles the sign-in callback and a
# signed logout itself (handlers/forward.rs:98-108) and lets the rest through
# to the protected route, so that router must answer every path under
# /outpost.goauthentik.io/ on every forward-auth host but the forward-auth
# endpoints under auth/, which the check above keeps from every router, and,
# being on chain-identity, nothing else. This reads its rule for "must" where
# can_match reads for "may": Host and PathPrefix alone, in the four spellings
# Traefik's parser registers (pkg/rules/parser.go at v3.8.3) and with
# arguments it accepts, each leaf True, False or None and combined as Kleene's
# logic does.
def spelt(name, matcher):
    return name in (matcher, matcher.lower(), matcher.upper(), matcher.capitalize())


HOST_ARGUMENT = re.compile(r"\*|(\*\.)?[\w.:-]+", re.ASCII)


def readable(node):
    if node[0] != "m":
        return all(readable(n) for n in node[1:])
    name, args = node[1], node[2]
    return len(args) == 1 and (spelt(name, "Host") and HOST_ARGUMENT.fullmatch(args[0])
                               or spelt(name, "PathPrefix") and args[0].startswith("/"))


def kleene(node, leaf):
    kind = node[0]
    if kind == "m":
        return leaf(node[1], node[2][0])
    if kind == "not":
        inner = kleene(node[1], leaf)
        return None if inner is None else not inner
    a, b = kleene(node[1], leaf), kleene(node[2], leaf)
    if kind == "and":
        return False if False in (a, b) else True if (a, b) == (True, True) else None
    return True if True in (a, b) else False if (a, b) == (False, False) else None


OUTPOST_PREFIX = "/outpost.goauthentik.io/"
OUTPOST_ENDPOINTS = OUTPOST_PREFIX + "auth/"


# Whether the rule matches every path under the prefix on this host, those
# under auth/ aside: a prefix there holds none of the rest.
def covers(node, host):
    return kleene(node, lambda name, arg: host_matches(arg, host) if spelt(name, "Host") else
                  True if OUTPOST_PREFIX.startswith(arg) else False if arg.startswith(OUTPOST_ENDPOINTS)
                  else None if arg.startswith(OUTPOST_PREFIX) else False)


# Whether it may match a path outside the prefix, on any host.
def strays(node):
    return kleene(node, lambda name, arg: False if spelt(name, "PathPrefix") and arg.startswith(OUTPOST_PREFIX)
                  else None) is not False


outpost_rule = routers.get("authentik-outpost", ("",))[0]
try:
    reach = parse_rule(outpost_rule)
except (ValueError, IndexError):
    reach = None
if "authentik-outpost" not in routers:
    problems.append("no router is named authentik-outpost, so /outpost.goauthentik.io/ on every forward-auth host "
                    "reaches the route it protects instead of Authentik")
elif reach is None or not readable(reach):
    problems.append("cannot read router authentik-outpost's rule \"%s\": only Host and PathPrefix, joined by &&, || "
                    "and !, are read here, so whether it answers /outpost.goauthentik.io/ on every forward-auth host, and "
                    "nothing else, is unverified, not passed" % outpost_rule)
else:
    covered = {host: covers(reach, host) for host in sorted(guarded)}
    missed = [host for host, ok in covered.items() if ok is False]
    partly = [host for host, ok in covered.items() if ok is None]
    if missed:
        problems.append("router authentik-outpost does not answer /outpost.goauthentik.io/ on %s, so there the path "
                        "reaches the route it protects instead of Authentik" % ", ".join(missed))
    if partly:
        problems.append("router authentik-outpost is not shown to answer every path under /outpost.goauthentik.io/ "
                        "but auth/ on %s, so there the rest reach the route it protects instead of Authentik"
                        % ", ".join(partly))
    if strays(reach):
        problems.append("router authentik-outpost may answer paths outside /outpost.goauthentik.io/, and any it takes "
                        "reach Authentik on chain-identity instead of the route they belong to")

oidc, enrol = declared["oidc"].get("Jellyfin") or {}, declared["enrollment"]
if oidc.get("redirect_uris") != ["strict https://media.%s/sso/OID/redirect/authentik" % domain]:
    problems.append("Jellyfin's redirect URI is %s, not the SSO plugin's strict https://media.%s/sso/OID/redirect/authentik"
                    % (oidc.get("redirect_uris"), domain))
if "media.%s" % domain not in waiting and not any("Host(`media.%s`)" % domain in rule for rule, _ in routers.values()):
    problems.append("no router answers for media.%s, where Jellyfin's sign-in returns" % domain)
# An invitation that names no group, as one made in Authentik's own pages,
# gets the invitation policy's default: groups Jellyfin admits, and the
# blueprints mark, or the policy refuses every such invitation.
for group in enrol["default_groups"]:
    if "group:%s" % group not in oidc.get("bindings", []):
        problems.append("an invitation that names no group puts people in %s, which Jellyfin's application does "
                        "not admit" % group)
    if group not in enrol["invitable"]:
        problems.append("an invitation that names no group puts people in %s, which no blueprint marks "
                        "gateway_invitable, so the invitation policy refuses every such invitation" % group)

# Homarr builds its redirect URI from the host it is asked on, and gives an
# account a board by the groups its client admits, by name: only a group
# binding says who that is, and none at all would admit anyone who can sign in.
homarr_host = "mediahub.%s" % domain
homarr = declared["oidc"].get("Homarr") or {}
if homarr.get("redirect_uris") != ["strict https://%s/api/auth/callback/oidc" % homarr_host]:
    problems.append("Homarr's redirect URI is %s, not strict https://%s/api/auth/callback/oidc, where Homarr's "
                    "sign-in returns" % (homarr.get("redirect_uris"), homarr_host))
if homarr_host not in waiting and not any("Host(`%s`)" % homarr_host in rule for rule, _ in routers.values()):
    problems.append("no router answers for %s, where Homarr's sign-in returns" % homarr_host)
if not any(b.startswith("group:") for b in homarr.get("bindings", [])):
    problems.append("Homarr's application is bound to no group: everyone who can sign in would get a Homarr account")
for b in sorted(b for b in homarr.get("bindings", []) if not b.startswith("group:")):
    problems.append("Homarr's application is bound to %s, not a group: Homarr places an account by the groups it "
                    "admits, and this admits people no group names" % b)


# Homarr's MCP endpoints make a lasting API key from any session that reaches
# them and consents on Homarr's page (apps/nextjs/src/app/api/mcp/oauth/ at
# v2.8.2), and a key outlives the session and the groups it was made with. Each
# request below must be taken on mediahub.${DOMAIN} by a router on
# noop@internal, and Homarr's own pages by none, as Traefik v3.8.3 chooses:
# the highest priority, a rule's length unless set (pkg/server/router/router.go
# L252-254), and of equals none for certain.
# Matchers are read as in pkg/muxer/http/matcher.go: a header by any value,
# its name in any case, ClientIP by the connection's own address (L40-59),
# one IPv4 address or network here, and a query by any value of its key as
# Go's url.Values decodes it, in its own case. Any other matcher this does
# not read leaves the answer unknown, and unknown fails. A request given by
# host and client alone leaves its path, method, headers and query unknown,
# so True means every such request. One given with its path and no query has
# none.
def client_in(arg, client):
    try:
        net = ipaddress.ip_network(arg, strict=False)
    except ValueError:
        return None
    return ipaddress.ip_address(client) in net if net.version == 4 and client else None


def matches(node, req):
    kind = node[0]
    if kind == "not":
        inner = matches(node[1], req)
        return None if inner is None else not inner
    if kind in ("and", "or"):
        a, b = matches(node[1], req), matches(node[2], req)
        if kind == "and":
            return False if False in (a, b) else True if (a, b) == (True, True) else None
        return True if True in (a, b) else False if (a, b) == (False, False) else None
    name, args = node[1], node[2]
    values = lambda: req["headers"].get(args[0].lower(), [])
    try:
        if spelt(name, "Host") and len(args) == 1:
            return host_matches(args[0], req["host"])
        if spelt(name, "ClientIP") and len(args) == 1:
            return client_in(args[0], req.get("client"))
        if "path" not in req:
            return None
        if spelt(name, "Path") and len(args) == 1:
            return req["path"] == args[0]
        if spelt(name, "PathPrefix") and len(args) == 1:
            return req["path"].startswith(args[0])
        if spelt(name, "PathRegexp") and len(args) == 1:
            return re.search(args[0], req["path"]) is not None
        if spelt(name, "Method") and len(args) == 1:
            return req["method"] == args[0].upper()
        if spelt(name, "Header") and len(args) == 2:
            return args[1] in values()
        if spelt(name, "HeaderRegexp") and len(args) == 2:
            return any(re.search(args[1], v) for v in values())
        if spelt(name, "Query") and len(args) == 2:
            return args[1] in (req.get("query") or {}).get(args[0], [])
        if spelt(name, "QueryRegexp") and len(args) == 2:
            return any(re.search(args[1], v) for v in (req.get("query") or {}).get(args[0], []))
    except re.error:
        return None
    return None


served = []
for key, r in http["routers"].items():
    points = r.get("entrypoints") or ["websecure"]
    if "websecure" not in points:
        continue
    rule = str(r.get("rule") or "")
    try:
        node = parse_rule(rule)
    except (ValueError, IndexError):
        node = None
    try:
        rank = int(r.get("priority") or 0) or len(rule)
    except (TypeError, ValueError):
        rank = len(rule)
    served.append((rank, key.rsplit("@", 1)[0], node, str(r.get("service") or "")))
served.sort(key=lambda s: -s[0])


def taken(req):
    for rank, name, node, service in served:
        found = matches(node, req) if node else None
        if found is False:
            continue
        if found is None:
            return None, "router %s's rule, at priority %d, cannot be read for it" % (name, rank)
        tied = [n for r, n, nd, _ in served if r == rank and n != name and (matches(nd, req) if nd else None) is not False]
        if tied:
            return None, "routers %s and %s may both take it at priority %d" % (name, tied[0], rank)
        return (name, service), None
    return None, "no router takes it"


for method, path, header, refused in (
        ("POST", "/api/mcp/oauth/register", None, True), ("GET", "/api/mcp/oauth/authorize", None, True),
        ("POST", "/api/mcp/oauth/authorize", None, True),
        ("POST", "/api/mcp/oauth/token", None, True), ("POST", "/api/mcp", None, True),
        ("POST", "/api/mcp/mcp", None, True), ("GET", "/.well-known/oauth-authorization-server", None, True),
        ("GET", "/.WELL-KNOWN/oauth-protected-resource/api/mcp", None, True),
        ("GET", "/api/trpc/apiKeys.getAll", ("ApiKey", "0.0"), True), ("GET", "/api/apps", ("ApiKey", "0.0"), True),
        ("GET", "/api/trpc/board.getAllBoards", ("Authorization", "Bearer 0.0"), True),
        ("GET", "/", None, False), ("GET", "/boards/media", None, False),
        ("GET", "/api/trpc/board.getAllBoards", None, False), ("GET", "/api/auth/callback/oidc", None, False)):
    if homarr_host in waiting:
        break
    what = "%s %s on %s%s" % (method, path, homarr_host, " with an %s header" % header[0] if header else "")
    winner, why = taken({"host": homarr_host, "path": path, "method": method,
                         "headers": {header[0].lower(): [header[1]]} if header else {}})
    if winner is None:
        problems.append("whether %s is %s cannot be read from Traefik's routers: %s"
                        % (what, "refused" if refused else "Homarr's", why))
    elif refused and winner[1] != "noop@internal":
        problems.append("%s reaches router %s, not a refusal on noop@internal: %s" % (what, winner[0], (
            "an API key outlives the session and the groups it was made with" if header else
            "Homarr's MCP endpoints make a lasting API key from any session that reaches them")))
    elif not refused and winner[1] == "noop@internal":
        problems.append("%s is refused by router %s: Homarr's own pages and sign-in are refused with it"
                        % (what, winner[0]))

# Ghostfolio's security-token sign-in, POST /api/v1/auth/anonymous, signs in
# with any account's token around Authentik (auth.controller.ts at 3.108.0),
# and the anonymous sign-up and the two routes that issue a new token make
# one, an account's own and an administrator's for any account
# (user.controller.ts and users.controller.ts at 3.108.0). NestJS on Express
# takes each route in any case and with a trailing slash. Each request below
# must be taken on wealth.${DOMAIN} by a router on noop@internal, and
# Ghostfolio's own pages, API, sign-in and user administration by none.
folio_host = "wealth.%s" % domain
for method, path, refused in (
        ("POST", "/api/v1/auth/anonymous", True), ("POST", "/API/V1/Auth/Anonymous", True),
        ("POST", "/api/v1/auth/anonymous/", True), ("GET", "/api/v1/auth/anonymous", True),
        ("POST", "/api/v1/user", True), ("POST", "/API/V1/User/", True),
        ("POST", "/api/v1/user/access-token", True), ("POST", "/API/V1/User/Access-Token/", True),
        ("POST", "/api/v1/users/c0ffee/access-token", True), ("POST", "/API/V1/Users/c0ffee/Access-Token/", True),
        ("GET", "/", False), ("GET", "/en/home", False), ("GET", "/api/v1/info", False),
        ("GET", "/api/v1/health", False), ("GET", "/api/auth/oidc", False),
        ("GET", "/api/auth/oidc/callback", False), ("POST", "/api/v1/auth/oauth/exchange-code", False),
        ("POST", "/api/v1/auth/anonymous/x", False),
        ("GET", "/api/v1/user", False), ("PUT", "/api/v1/user/setting", False),
        ("POST", "/api/v1/user/c0ffee", False), ("GET", "/api/v1/users", False),
        ("GET", "/api/v1/users/c0ffee", False), ("DELETE", "/api/v1/users/c0ffee", False)):
    if not os.environ.get("VM_PERSONAL_HOST") or folio_host in waiting:
        break
    what = "%s %s on %s" % (method, path, folio_host)
    winner, why = taken({"host": folio_host, "path": path, "method": method, "headers": {}})
    if winner is None:
        problems.append("whether %s is %s cannot be read from Traefik's routers: %s"
                        % (what, "refused" if refused else "Ghostfolio's", why))
    elif refused and winner[1] != "noop@internal":
        problems.append("%s reaches router %s, not a refusal on noop@internal: %s" % (what, winner[0], (
            "the token sign-in signs in around Authentik with any account's token" if "anonymous" in path.lower()
            else "it makes a security token, which the token sign-in takes around Authentik")))
    elif not refused and winner[1] == "noop@internal":
        problems.append("%s is refused by router %s: Ghostfolio's own pages and sign-in are refused with it"
                        % (what, winner[0]))

# Jellyfin's startup API makes the administrator for whoever asks while its
# wizard is not complete, in any case, as ASP.NET Core routes it
# (StartupController.cs at v12.4). The media VM completes it on its own port,
# so each request below must be taken on media.${DOMAIN} by a router on
# noop@internal, and Jellyfin's own pages, API and sign-in by none.
jellyfin_host = "media.%s" % domain
for method, path, refused in (
        ("POST", "/Startup/User", True), ("POST", "/startup/user", True), ("GET", "/STARTUP/FirstUser/", True),
        ("POST", "/Startup/Complete", True), ("GET", "/Startup", True),
        ("GET", "/", False), ("GET", "/web/", False), ("GET", "/System/Info/Public", False),
        ("POST", "/Users/AuthenticateByName", False), ("GET", "/sso/OID/redirect/authentik", False),
        ("GET", "/StartupX", False), ("GET", "/web/startup", False)):
    if not os.environ.get("VM_MEDIA_HOST") or jellyfin_host in waiting:
        break
    what = "%s %s on %s" % (method, path, jellyfin_host)
    winner, why = taken({"host": jellyfin_host, "path": path, "method": method, "headers": {}})
    if winner is None:
        problems.append("whether %s is %s cannot be read from Traefik's routers: %s"
                        % (what, "refused" if refused else "Jellyfin's", why))
    elif refused and winner[1] != "noop@internal":
        problems.append("%s reaches router %s, not a refusal on noop@internal: Jellyfin's startup API makes the "
                        "administrator for whoever asks while its wizard is not complete" % (what, winner[0]))
    elif not refused and winner[1] == "noop@internal":
        problems.append("%s is refused by router %s: Jellyfin's own pages, API and sign-in are refused with it"
                        % (what, winner[0]))

# Aurral's onboarding makes an administrator of whoever completes it while
# Aurral has none, and links Aurral to an aurral.org account
# (backend/routes/onboarding.ts at v3.5.2). The media VM completes it before
# Aurral serves, and each request below must still be taken on
# music.${DOMAIN} by a router on noop@internal, in any case and with a
# trailing slash, and Aurral's own pages, API, sign-in and Subsonic API by none.
# The Subsonic API, in any case, is taken by aurral-subsonic, which writes no
# access log: each call carries its player's password or a hash of it.
aurral_host = "music.%s" % domain
for method, path, refused in (
        ("POST", "/api/onboarding/complete", True), ("POST", "/API/Onboarding/Complete/", True),
        ("GET", "/api/onboarding/hub-link", True), ("POST", "/api/onboarding/hub-link", True),
        ("DELETE", "/api/onboarding/hub-link", True), ("GET", "/api/onboarding", True),
        ("GET", "/", False), ("GET", "/onboarding", False), ("GET", "/api/health/bootstrap", False),
        ("POST", "/api/auth/login", False), ("GET", "/api/auth/oidc/login", False), ("GET", "/sso/callback", False),
        ("GET", "/rest/ping.view", False), ("GET", "/REST/getCoverArt.view", False), ("POST", "/rest/stream", False),
        ("GET", "/rest", False), ("GET", "/api/onboardingx", False), ("GET", "/restore", False)):
    if not os.environ.get("VM_MEDIA_HOST") or aurral_host in waiting:
        break
    what = "%s %s on %s" % (method, path, aurral_host)
    winner, why = taken({"host": aurral_host, "path": path, "method": method, "headers": {}})
    subsonic = re.match(r"(?i)/rest(/|$)", path) is not None
    if winner is None:
        problems.append("whether %s is %s cannot be read from Traefik's routers: %s"
                        % (what, "refused" if refused else "Aurral's", why))
    elif subsonic != (winner[0] == "aurral-subsonic"):
        problems.append("%s reaches router %s: %s" % (what, winner[0], (
            "only aurral-subsonic, which writes no access log, may take Aurral's Subsonic API, whose every call "
            "carries its player's password or a hash of it" if subsonic else
            "aurral-subsonic takes only Aurral's Subsonic API under /rest")))
    elif refused and winner[1] != "noop@internal":
        problems.append("%s reaches router %s, not a refusal on noop@internal: Aurral's onboarding makes an "
                        "administrator of whoever completes it while Aurral has none" % (what, winner[0]))
    elif not refused and winner[1] == "noop@internal":
        problems.append("%s is refused by router %s: Aurral's own pages, sign-in and Subsonic API are refused "
                        "with it" % (what, winner[0]))
if os.environ.get("VM_MEDIA_HOST") and aurral_host not in waiting and next(
        ((r.get("observability") or {}).get("accesslogs") for k, r in http["routers"].items()
         if k.rsplit("@", 1)[0] == "aurral-subsonic"), None) is not False:
    problems.append("router aurral-subsonic writes an access log, or is missing, and the password or hash each "
                    "Subsonic call carries reaches the log, its archive and Vector's copies: observability.accessLogs "
                    "false")

# Audiobookshelf's /init makes a root account for whoever asks while it has
# none (server/Server.js at v3.0.1). The media VM makes that account before
# Audiobookshelf serves, and each request below must still be taken on
# audiobooks.${DOMAIN} by a router on noop@internal, in any case and with a
# trailing slash, and Audiobookshelf's own pages, API and sign-in by none. A
# request with a token in its query, as its web client and its phone apps
# send for each cover, file and stream, and as a sign-in through Authentik
# ends with, is taken by audiobookshelf-token, which writes no access log: the
# token signs in as its account, for an hour or, an API key, until revoked
# (server/auth/ at v3.0.1).
abs_host = "audiobooks.%s" % domain
for method, path, query, refused in (
        ("POST", "/init", {}, True), ("POST", "/INIT/", {}, True), ("GET", "/Init", {}, True),
        ("POST", "/init", {"token": ["t"]}, True), ("POST", "/init", {"accessToken": ["t"]}, True),
        ("GET", "/", {}, False), ("GET", "/login", {}, False), ("POST", "/login", {}, False),
        ("GET", "/status", {}, False), ("GET", "/auth/openid", {"callback": ["/login"]}, False),
        ("GET", "/auth/openid/callback", {"code": ["c"], "state": ["s"]}, False),
        ("GET", "/auth/openid/mobile-redirect", {"code": ["c"], "state": ["s"]}, False),
        ("GET", "/initx", {}, False), ("GET", "/init/x", {}, False), ("GET", "/api/me", {"tokenx": ["t"]}, False),
        ("GET", "/api/items/i/cover", {"token": ["t"]}, False), ("GET", "/hls/s/output.m3u8", {"token": ["t"]}, False),
        ("GET", "/api/items/i/file/f", {"ts": ["1"], "token": ["t"]}, False),
        ("GET", "/login", {"accessToken": ["t"], "state": ["s"]}, False),
        ("GET", "/api/items/i/cover", {"token": [""]}, False)):
    if not os.environ.get("VM_MEDIA_HOST") or abs_host in waiting:
        break
    what = "%s %s%s on %s" % (method, path, "?" + "&".join("%s=%s" % (k, v) for k, vs in query.items() for v in vs)
                              if query else "", abs_host)
    winner, why = taken({"host": abs_host, "path": path, "method": method, "headers": {}, "query": query})
    token = "token" in query or "accessToken" in query
    if winner is None:
        problems.append("whether %s is %s cannot be read from Traefik's routers: %s"
                        % (what, "refused" if refused else "Audiobookshelf's", why))
    elif refused:
        if winner[1] != "noop@internal":
            problems.append("%s reaches router %s, not a refusal on noop@internal: Audiobookshelf's /init makes a "
                            "root account for whoever asks while it has none" % (what, winner[0]))
    elif winner[1] == "noop@internal":
        problems.append("%s is refused by router %s: Audiobookshelf's own pages, API and sign-in are refused with it"
                        % (what, winner[0]))
    elif token != (winner[0] == "audiobookshelf-token"):
        problems.append("%s reaches router %s: %s" % (what, winner[0], (
            "only audiobookshelf-token, which writes no access log, may take a request with a token in its query, "
            "which signs in as its account" if token else
            "audiobookshelf-token takes only requests with a token in their query")))
if os.environ.get("VM_MEDIA_HOST") and abs_host not in waiting and next(
        ((r.get("observability") or {}).get("accesslogs") for k, r in http["routers"].items()
         if k.rsplit("@", 1)[0] == "audiobookshelf-token"), None) is not False:
    problems.append("router audiobookshelf-token writes an access log, or is missing, and the token each of "
                    "Audiobookshelf's covers, files and streams carries reaches the log, its archive and Vector's "
                    "copies: observability.accessLogs false")

# ntfy's web app follows each topic with its token in the query, and ntfy reads
# either name (web/src/app/Connection.js and server/server_auth.go at v2.39.0).
# ntfy-token takes those requests and no other, and writes no access log.
for path, query in (("/alerts/ws", {"since": ["1"], "auth": ["t"]}), ("/alerts/json", {"authorization": ["t"]}),
                    ("/", {}), ("/alerts/json", {"poll": ["1"]}), ("/alerts/ws", {"authx": ["t"]})):
    what = "GET %s?%s on ntfy.%s" % (path, "&".join("%s=%s" % (k, vs[0]) for k, vs in query.items()), domain)
    winner, why = taken({"host": "ntfy.%s" % domain, "path": path, "method": "GET", "headers": {}, "query": query})
    want = "ntfy-token" if {"auth", "authorization"} & set(query) else "ntfy"
    if winner is None or winner[0] != want:
        problems.append("%s reaches %s, not router %s: ntfy-token, which writes no access log, takes each request with "
                        "a credential in its query, and only those" % (
                            what, "router " + winner[0] if winner else "a router that cannot be read: " + why, want))
if next(((r.get("observability") or {}).get("accesslogs") for k, r in http["routers"].items()
         if k.rsplit("@", 1)[0] == "ntfy-token"), None) is not False:
    problems.append("router ntfy-token writes an access log, or is missing, and the token ntfy's web app sends for "
                    "each topic reaches the log, its archive and Vector's copies: observability.accessLogs false")

# Authentik's API for what runs code inside it, or names a script for its pages,
# as its security hardening guide lists it, with the permission checks and
# redirect stages the guide leaves out: a write to any of it must be taken on
# auth.${DOMAIN} by a router on noop@internal, in any case and however a slash
# is written. Traefik v3.8.3 routes a path with every escape decoded but a
# reserved character's written in capitals, %2F among them
# (pkg/muxer/http/mux.go), and Authentik hands the path on for Django to decode
# the rest. Reads of the same, the rest of the API, the sign-in and the pages
# must reach Authentik, its uploads authentik-files and the admin interface's
# page alone authentik-admin.
RESERVED = {"%3A", "%2F", "%3F", "%23", "%5B", "%5D", "%40", "%21", "%24", "%26", "%27", "%28", "%29", "%2A",
            "%2B", "%2C", "%3B", "%3D", "%25"}


def routed(path):
    return re.sub(r"%[0-9A-Fa-f]{2}",
                  lambda m: m.group(0) if m.group(0) in RESERVED else chr(int(m.group(0)[1:], 16)), path)


auth_host = "auth.%s" % domain
for method, path, want in (
        ("POST", "/api/v3/policies/expression/", None), ("PUT", "/api/v3/policies/expression/0/", None),
        ("PATCH", "/api/v3/propertymappings/provider/scope/0/", None),
        ("DELETE", "/api/v3/propertymappings/all/0/", None), ("POST", "/api/v3/propertymappings/all/0/test/", None),
        ("POST", "/api/v3/stages/prompt/prompts/", None), ("POST", "/api/v3/managed/blueprints/", None),
        ("POST", "/api/v3/managed/blueprints/import/", None), ("POST", "/api/v3/managed/blueprints/0/apply/", None),
        ("POST", "/api/v3/stages/captcha/", None), ("POST", "/API/V3/Policies/Expression/", None),
        ("POST", "/api/v3/rbac/permission_checks/", None), ("PATCH", "/api/v3/rbac/permission_checks/0/", None),
        ("PUT", "/api/v3/rbac%2Fpermission_checks/0/", None), ("POST", "/api/v3/stages/redirect/", None),
        ("PATCH", "/api/v3/stages%2Fredirect/0/", None),
        ("POST", "/api/v3/policies%2Fexpression/", None), ("POST", "/api%2fv3%2fmanaged%2fblueprints/", None),
        ("POST", "/api/v3/%70olicies/expression/", None), ("post", "/api/v3/stages/captcha/", None),
        ("GET", "/api/v3/policies/expression/", "authentik"), ("HEAD", "/api/v3/managed/blueprints/", "authentik"),
        ("OPTIONS", "/api/v3/propertymappings/all/", "authentik"),
        ("GET", "/api/v3/rbac/permission_checks/", "authentik"), ("GET", "/api/v3/stages/redirect/", "authentik"),
        ("POST", "/api/v3/rbac/roles/", "authentik"), ("PATCH", "/api/v3/admin/settings/", "authentik"),
        ("POST", "/api/v3/stages/prompt/stages/", "authentik"), ("POST", "/api/v3/policies/all/0/test/", "authentik"),
        ("POST", "/api/v3/flows/executor/default-authentication-flow/", "authentik"),
        ("GET", "/if/flow/default-authentication-flow/", "authentik"), ("GET", "/if/user/", "authentik"),
        ("GET", "/if/admin/", "authentik-admin"),
        ("GET", "/files/media/public/household.png", "authentik-files")):
    what = "%s %s on %s" % (method, path, auth_host)
    winner, why = taken({"host": auth_host, "path": routed(path), "method": method, "headers": {}})
    if winner is None:
        problems.append("whether %s is %s cannot be read from Traefik's routers: %s"
                        % (what, "refused" if want is None else "taken by " + want, why))
    elif want is None and winner[1] != "noop@internal":
        problems.append("%s reaches router %s, not a refusal on noop@internal: a write there changes what runs "
                        "inside Authentik, which a blueprint on disk alone may" % (what, winner[0]))
    elif want is not None and winner[0] != want:
        problems.append("%s reaches router %s, not %s: %s" % (what, winner[0], want, (
            "Authentik's uploads would be answered under authentik-csp, which lets inline script run, in place of "
            "Authentik's own sandbox" if want == "authentik-files" else
            "the admin interface's page would be answered under authentik-csp, which allows Apple's script that "
            "no admin page loads" if want == "authentik-admin" else
            "it would be answered under authentik-csp-admin, which refuses Apple's script, so a sign-in by Apple "
            "there could not begin" if winner[0] == "authentik-admin" else
            "Authentik's own pages, sign-in and reads are refused with it")))

# Inbox Zero's webhooks and scheduled calls are the VM's relay's, made on
# the stack's own network, and Traefik answers each itself, in any case, as
# it does the routes of the features switched off there and its SSO plugin's
# registry of providers. Its pages, its sign-in through Authentik, its
# sign-in's callbacks, the linking of a mailbox and its own API reach it.
inbox_host = "inbox.%s" % domain
for method, path, refused in (
        ("POST", "/api/google/webhook", True), ("POST", "/API/Google/Webhook", True),
        ("POST", "/api/outlook/webhook", True), ("GET", "/api/outlook/linking/auth-url", True),
        ("GET", "/api/cron/scheduled-actions", True), ("POST", "/api/cron/automation-jobs", True),
        ("GET", "/api/watch/all", True), ("POST", "/api/resend/digest/all", True),
        ("POST", "/api/ai/digest", True), ("POST", "/api/automation-jobs/execute", True),
        ("GET", "/api/follow-up-reminders", True), ("GET", "/api/meeting-briefs", True),
        ("POST", "/api/slack/events", True), ("POST", "/api/teams/events", True), ("POST", "/api/telegram/events", True),
        ("GET", "/api/mcp/integrations", True), ("POST", "/api/stripe/webhook", True),
        ("POST", "/api/lemon-squeezy/webhook", True), ("POST", "/api/apple/webhook", True),
        ("GET", "/api/v1/rules", True), ("GET", "/api/sso/signin", True), ("POST", "/api/mobile-review/sign-in", True),
        ("POST", "/api/auth/sso/register", True), ("POST", "/API/Auth/SSO/Delete-Provider", True),
        ("GET", "/api/auth/sso/providers", True), ("GET", "/api/auth/sso/saml2/sp/metadata", True),
        ("GET", "/api/public/booking-links/household", True), ("GET", "/book/household", True), ("GET", "/book", True),
        ("GET", "/", False), ("GET", "/login", False), ("GET", "/api/health", False),
        ("GET", "/estate/sign-in.html", False), ("POST", "/api/auth/sign-in/sso", False),
        ("GET", "/api/auth/sso/callback/authentik", False), ("GET", "/connect-mailbox", False),
        ("GET", "/api/google/linking/auth-url", False),
        ("GET", "/api/auth/callback/google", False), ("GET", "/api/google/linking/callback", False),
        ("GET", "/api/google/calendar/callback", False), ("POST", "/api/watch", False), ("GET", "/api/user/me", False),
        ("GET", "/api/user/meeting-briefs", False), ("GET", "/api/ai/models", False), ("GET", "/bookshelf", False)):
    if not os.environ.get("VM_PERSONAL_HOST") or inbox_host in waiting:
        break
    what = "%s %s on %s" % (method, path, inbox_host)
    winner, why = taken({"host": inbox_host, "path": path, "method": method, "headers": {}})
    if winner is None:
        problems.append("whether %s is %s cannot be read from Traefik's routers: %s"
                        % (what, "refused" if refused else "Inbox Zero's", why))
    elif refused and winner[1] != "noop@internal":
        problems.append("%s reaches router %s, not a refusal on noop@internal: only the VM's relay or Inbox Zero "
                        "itself calls it, or it serves a feature switched off there" % (what, winner[0]))
    elif not refused and winner[1] == "noop@internal":
        problems.append("%s is refused by router %s: Inbox Zero's own pages and sign-in are refused with it"
                        % (what, winner[0]))

# Nametag's scheduled calls are the VM's timer's, made inside its container,
# and Traefik answers each itself, in any case, as it does the maintenance
# call, the billing, the native apps' sign-in and the password sign-in's
# routes. Its pages, its sign-in through Authentik and its own API reach it.
circle_host = "circle.%s" % domain
for method, path, refused in (
        ("GET", "/api/cron/send-reminders", True), ("GET", "/API/Cron/Purge-Deleted", True),
        ("GET", "/api/cron/carddav-sync", True), ("DELETE", "/api/dev/clear-rate-limits", True),
        ("POST", "/api/billing/checkout", True), ("GET", "/api/auth/native/browser/start", True),
        ("POST", "/api/auth/native/login", True), ("POST", "/api/auth/register", True),
        ("POST", "/api/auth/forgot-password", True), ("POST", "/api/auth/reset-password", True),
        ("GET", "/api/auth/verify-email", True), ("POST", "/api/auth/resend-verification", True),
        ("POST", "/api/auth/check-verification", True),
        ("GET", "/", False), ("GET", "/login", False), ("GET", "/api/health", False),
        ("GET", "/api/auth/providers", False), ("POST", "/api/auth/signin/oidc", False),
        ("GET", "/api/auth/callback/oidc", False), ("GET", "/api/auth/session", False),
        ("GET", "/api/auth/registration-status", False), ("GET", "/api/auth/available-providers", False),
        ("GET", "/api/people", False), ("GET", "/api/people/search", False), ("GET", "/people/x", False),
        ("GET", "/api/unsubscribe", False), ("GET", "/settings", False)):
    if not os.environ.get("VM_PERSONAL_HOST") or circle_host in waiting:
        break
    what = "%s %s on %s" % (method, path, circle_host)
    winner, why = taken({"host": circle_host, "path": path, "method": method, "headers": {}})
    if winner is None:
        problems.append("whether %s is %s cannot be read from Traefik's routers: %s"
                        % (what, "refused" if refused else "Nametag's", why))
    elif refused and winner[1] != "noop@internal":
        problems.append("%s reaches router %s, not a refusal on noop@internal: only the VM's timer calls it, inside "
                        "Nametag's container, or it serves a feature switched off there" % (what, winner[0]))
    elif not refused and winner[1] == "noop@internal":
        problems.append("%s is refused by router %s: Nametag's own pages and sign-in are refused with it"
                        % (what, winner[0]))

# openNutrition: the admin's AI settings, which outrank AI_PROVIDER on the VM,
# and the one-time code sign-in for another device are refused in any case.
# The pairing code's redeem and the summary, with the methods openGym's web
# app and its preflight send, take the cross-origin router, which passes no
# forward auth. Everything else, those two paths with another method or
# spelling included, passes forward auth on chain-personal.
nutrition_host = "nutrition.%s" % domain
for method, path, kind in (
        ("GET", "/api/v1/admin/ai", "refused"), ("PUT", "/api/v1/admin/ai", "refused"),
        ("DELETE", "/api/v1/admin/ai", "refused"), ("POST", "/API/V1/Admin/AI/test", "refused"),
        ("GET", "/api/v1/admin/ai/models", "refused"), ("POST", "/api/v1/auth/device-code", "refused"),
        ("POST", "/api/v1/auth/device-code/redeem", "refused"),
        ("GET", "/api/v1/integration/summary", "cross"), ("OPTIONS", "/api/v1/integration/summary", "cross"),
        ("POST", "/api/v1/integration/pair/redeem", "cross"),
        ("OPTIONS", "/api/v1/integration/pair/redeem", "cross"),
        ("POST", "/api/v1/integration/summary", "auth"), ("GET", "/api/v1/integration/pair/redeem", "auth"),
        ("GET", "/API/v1/integration/summary", "auth"), ("GET", "/api/v1/integration/summary/", "auth"),
        ("POST", "/api/v1/integration/pair", "auth"), ("GET", "/api/v1/integration/opengym", "auth"),
        ("POST", "/api/v1/integration/opengym/sync", "auth"), ("GET", "/", "auth"),
        ("GET", "/api/v1/health", "auth"), ("GET", "/api/v1/auth/config", "auth"),
        ("POST", "/api/v1/auth/login", "auth"), ("POST", "/api/v1/auth/register", "auth"),
        ("GET", "/api/v1/admin/invites", "auth"), ("POST", "/api/v1/me/tokens", "auth"),
        ("GET", "/api/v1/ai/status", "auth"), ("GET", "/api/v1/share", "auth")):
    if not os.environ.get("VM_PERSONAL_HOST") or nutrition_host in waiting:
        break
    what = "%s %s on %s" % (method, path, nutrition_host)
    winner, why = taken({"host": nutrition_host, "path": path, "method": method, "headers": {}})
    if winner is None:
        problems.append("whether %s is %s cannot be read from Traefik's routers: %s" % (what, {
            "refused": "refused", "cross": "openGym's to call", "auth": "behind forward auth"}[kind], why))
    elif kind == "refused" and winner[1] != "noop@internal":
        problems.append("%s reaches router %s, not a refusal on noop@internal: %s" % (what, winner[0], (
            "the device sign-in serves the native apps alone, none of which passes forward auth"
            if "device-code" in path.lower() else
            "one save of the AI settings sends the couple's meals to an outside provider")))
    elif kind == "cross" and (winner[0] not in CROSS_ORIGIN or chain_of.get(winner[0]) != ["chain-internal"]):
        problems.append("%s reaches router %s on %s, not opennutrition-integration on chain-internal: openGym's web "
                        "app calls it cross-origin, and forward auth answers its preflight with a redirect no fetch "
                        "follows" % (what, winner[0], ", ".join(chain_of.get(winner[0]) or []) or "no chain"))
    elif kind == "auth" and (winner[1] == "noop@internal" or chain_of.get(winner[0]) != ["chain-personal"]):
        problems.append("%s reaches router %s on %s, not forward auth on chain-personal: %s" % (
            what, winner[0], ", ".join(chain_of.get(winner[0]) or []) or "no chain",
            "openNutrition's own pages and sign-in are refused with it" if winner[1] == "noop@internal" else
            "only the pairing redeem and the summary may skip forward auth"))

# Dawarich, whose phones alone pass the sign-in, by a key (docs/04-services.md,
# "The one API that passes the sign-in"). Its first-run page makes whoever
# opens it first the administrator, and a change at users/me takes the account
# away, so both are refused whatever a request carries. A request with a key,
# in either form a phone sends one, is judged by the key: dawarich-api takes
# it on the paths of a list, and Traefik refuses it on any other and a key of
# any other shape, since the sign-in answers by a redirect whose address holds
# the one asked for, the key in it, and Authentik logs that. PHONES and
# OTHERS are every route under /api/v1 at 1.26.1 (config/routes.rb), so a rule
# widened to one fails here. With no key, only the health check that
# upstream's own app asks first passes the sign-in. The page that shows a key
# is dawarich-key's, which leaves it Dawarich's own policy.
places_host, places_key = "places.%s" % domain, "0f" * 32
PHONES = {
    "POST": "owntracks/points overland/batches traccar/points points visits visits/batch",
    "GET": "areas areas/7 countries/visited digests digests/2026 families/locations families/locations/history "
           "families/mine health insights insights/details maps/statistics photos photos/7/thumbnail "
           "photos/7/thumbnail.jpg places places/7 places/nearby places/search points points/tracked_months settings "
           "settings/mobile stats tags/privacy_zones tracks tracks/7 tracks/7/points tracks/7/segments trips trips/7 "
           "users/me visits visits/7 visits/7/possible_places"}
OTHERS = {
    "POST": "achievements/unlocks/7/seen achievements/unlocks/dismiss achievements/unlocks/next areas auth/apple "
            "auth/google auth/login auth/otp_challenge auth/register demo_data digests families/invitations "
            "families/invitations/accept families/invitations/preview families/location_requests "
            "families/location_requests/7/accept families/location_requests/7/decline families/mine immich/enrich "
            "immich/enrich/scan imports imports/pending mcp notes places points/reapply_anomaly_filter "
            "points/transitions recalculations subscriptions/callback trips users/exist users/me/two_factor/backup_codes "
            "users/me/two_factor/confirm users/me/two_factor/setup visits/7/select_place visits/bulk_update "
            "visits/merge webhooks webhooks/7/regenerate_secret webhooks/7/test",
    "GET": "achievements achievements/7 countries/borders countries/visited_cities demo_data flights geofence_events "
           "imports imports/7 locations locations/suggestions maps/hexagons maps/hexagons/bounds maps/hexagons/fog mcp "
           "notes notes/7 plan ready residency settings/transportation_recalculation_status shared/7/photos "
           "shared/7/photos/7/thumbnail shared/7/points shared/7/route shared/7/tiles/1/2/3.mvt shared/7/trip "
           "tiles/hexagons/1/2/3.mvt tiles/points/1/2/3.mvt tiles/tracks/1/2/3.mvt tiles/trips/7/1/2/3.mvt timeline "
           "webhooks webhooks/7 points.json points/ POINTS pointsx points/7",
    "PATCH": "achievements/7/sharing areas/7 families/mine families/sharing notes/7 places/7 points/7 "
             "points/7/mark_valid points/7/position settings settings/mobile tracks/7/segments/7 trips/7 users/me "
             "visits/7 webhooks/7",
    "DELETE": "areas/7 demo_data digests/2026 families/invitations/7 families/members/7 families/mine mcp notes/7 "
              "places/7 points/7 points/bulk_destroy settings/appearance trips/7 users/me users/me/two_factor visits/7 "
              "webhooks/7"}
OTHERS["PUT"] = OTHERS["PATCH"]
# A phone's own path under a method it does not use is refused with the rest,
# whether Dawarich has such a route or not.
PHONES, OTHERS = ({method: set(paths.split()) for method, paths in table.items()} for table in (PHONES, OTHERS))
OTHERS = {method: (paths | set().union(*PHONES.values())) - PHONES.get(method, set()) for method, paths in OTHERS.items()}
by_header, by_query = ({"authorization": ["Bearer " + places_key]}, {}), ({}, {"api_key": [places_key]})
nothing, places = ({}, {}), []
for table, want in ((PHONES, "dawarich-api"), (OTHERS, "dawarich-refused")):
    for method, paths in table.items():
        places += [(method, "/api/v1/" + p, sent, want) for p in sorted(paths) for sent in (by_header, by_query)]
places += [("HEAD", "/api/v1/points", by_header, "dawarich-api")]
# A key of another shape, and one on the pages, whose addresses hold it.
places += [("POST", "/api/v1/owntracks/points", sent, "dawarich-refused") for sent in (
    [({"authorization": [v]}, {}) for v in ("Bearer", "Bearer ", "Bearer x", "bearer " + places_key[:-1],
                                            "Bearer " + places_key + "0", "Bearer " + places_key.upper())] +
    [({}, {"api_key": [v]}) for v in ("", "x", places_key[:-1], places_key + "0", places_key.upper())])]
places += [("GET", path, by_query, "dawarich-refused") for path in ("/", "/map/v2", "/settings/api_key", "/cable",
                                                                    "/auth/ios/success")]
places += [("POST", "/api/v1/owntracks/points", ({"authorization": ["bearer  " + places_key]}, {}), "dawarich-api")]
places += [(method, path, sent, "dawarich-refused") for sent in (nothing, by_header, by_query) for method, path in (
    ("GET", "/setup"), ("GET", "/setup/"), ("GET", "/setup/new"), ("GET", "/setup.json"), ("POST", "/setup"),
    ("GET", "/Setup/New"), ("GET", routed("/%73etup")), ("DELETE", "/api/v1/users/me"),
    ("DELETE", "/api/v1/users/me.json"), ("DELETE", "/API/V1/Users/Me/"), ("PATCH", "/api/v1/users/me"),
    ("POST", "/api/v1/users/me"), ("DELETE", "/api/v1/users/me/two_factor"))]
places += [(method, path, nothing, want) for method, path, want in (
    ("GET", "/api/v1/health", "dawarich-api"), ("HEAD", "/api/v1/health", "dawarich-api"),
    ("POST", "/api/v1/health", "dawarich"), ("GET", "/api/v1/health/", "dawarich"),
    ("GET", "/api/v1/ready", "dawarich"), ("POST", "/api/v1/owntracks/points", "dawarich"),
    ("GET", "/api/v1/points", "dawarich"), ("GET", "/api/v1/users/me", "dawarich"),
    ("DELETE", "/api/v1/points/7", "dawarich"), ("GET", "/api/v1/shared/7/points", "dawarich"),
    ("GET", "/", "dawarich"), ("GET", "/map/v2", "dawarich"), ("GET", "/cable", "dawarich"),
    ("GET", "/users/sign_in", "dawarich"), ("POST", "/users/auth/openid_connect", "dawarich"),
    ("GET", "/users/auth/openid_connect/callback", "dawarich"), ("GET", "/setupx", "dawarich"),
    ("GET", "/settings", "dawarich"), ("GET", "/settings/api_keys", "dawarich"),
    ("GET", "/settings/api_key", "dawarich-key"), ("POST", "/settings/api_key/qr", "dawarich-key"),
    ("GET", "/settings/api_key.json", "dawarich-key"))]
unlike = {}
for method, path, (headers, query), want in places:
    if not os.environ.get("VM_PERSONAL_HOST") or places_host in waiting:
        break
    winner, why = taken({"host": places_host, "path": path, "method": method, "headers": headers, "query": query})
    if winner is None or winner[0] != want or (winner[1] == "noop@internal") != (want == "dawarich-refused"):
        sent = ("a key as a bearer token" if headers == by_header[0] else "a key as api_key" if query == by_query[1]
                else "no key" if (headers, query) == nothing else "%r" % (headers or query))
        unlike.setdefault((winner[0] if winner else "no router for certain, as %s" % why, want), []).append(
            "%s %s with %s" % (method, path, sent))
WHY = {"dawarich-refused": "Dawarich's first-run page makes its first visitor the administrator, a change at users/me "
                           "takes the account away, and any other request with a key would leave the key in "
                           "Authentik's logs or do what no phone here needs",
       "dawarich-api": "a phone passes no sign-in, so it would be sent to one and report nothing",
       "dawarich": "only a phone's key passes the sign-in",
       "dawarich-key": "the page that shows a key would be answered under dawarich-csp, which lets inline script "
                       "run, in place of Dawarich's own policy"}
for (got, want), requests in sorted(unlike.items()):
    problems.append("on %s, %s%s reach%s %s, not %s: %s" % (
        places_host, "; ".join(requests[:3]), " and %d more" % (len(requests) - 3) if len(requests) > 3 else "",
        "" if len(requests) > 1 else "es", got, want, WHY[want]))
for name, chain in (("dawarich", "chain-personal-map"), ("dawarich-key", "chain-personal"),
                    ("dawarich-api", "chain-internal"), ("dawarich-refused", "chain-internal")):
    if os.environ.get("VM_PERSONAL_HOST") and places_host not in waiting and chain_of.get(name) != [chain]:
        problems.append("router %s is on %s, not %s: %s" % (name, ", ".join(chain_of.get(name) or []) or "no chain",
                                                           chain, WHY[name]))
for name in sorted(n for n, c in chain_of.items() if "chain-personal-map" in c and n != "dawarich"):
    problems.append("router %s is on chain-personal-map, whose policy is written for Dawarich's pages: it refuses what "
                    "another app's load, and lets them ask the two hosts Dawarich draws a map from" % name)

# Actual's route, whose /openid-cb?token= carries a sign-in's session token,
# writes no access log, so no token of its reaches the log, its archive or the
# off-box copy. Nor does Ghostfolio's, whose paths name the portfolio's
# holdings, and whose sign-in returned through /<language>/auth/<token> before
# 3.104.0. Nor do Inbox Zero's, whose paths name the couple's correspondents,
# Nametag's, whose searches name the people the couple knows,
# openNutrition's, whose paths carry the days of the couple's diary and the
# barcodes and searches of what they eat, and the bills' calendar's, whose
# path is its credential, and its refusal's, whose paths hold that address
# mistyped. Nor do Dawarich's four, whose addresses hold the days and places
# the couple look at, and a phone's key.
for name, carried in (("actual", "its sign-in's session token"), ("ghostfolio", "the portfolio's holdings"),
                      ("inbox-zero", "the couple's correspondents"), ("nametag", "the people the couple knows"),
                      ("opennutrition", "the days of the couple's food diary and what they eat"),
                      ("bills", "the calendar's secret address"),
                      ("bills-refused", "a mistyped calendar address"),
                      ("dawarich", "the days and places the couple look at"),
                      ("dawarich-key", "when a phone's key was looked up"),
                      ("dawarich-api", "the key each phone sends"),
                      ("dawarich-refused", "a phone's key, mistyped or sent elsewhere")):
    if not os.environ.get("VM_PERSONAL_HOST"):
        break
    key = next((k for k in http["routers"] if k.rsplit("@", 1)[0] == name), None)
    if key is None:
        problems.append("no router %s, whose URLs carry %s" % (name, carried))
    elif (http["routers"][key].get("observability") or {}).get("accesslogs") is not False:
        problems.append("router %s writes an access log, and %s reaches the log, its archive and Vector's copies "
                        "with it: observability.accessLogs false" % (name, carried))

# bills.${DOMAIN} answers the calendar's secret address from the personal VM
# and nothing else. Every other path is taken by a refusal on noop@internal,
# the address mistyped among them, which no router would otherwise take and
# Traefik would log in full. A path below is an address in form, never the
# operator's own.
bills_host, address = "bills.%s" % domain, "/%s/bills.ics" % ("0f" * 32)
for path, ours in ((address, True), (address + "/", False), (address.upper(), False), (address[:-4], False),
                   (address.rsplit("/", 1)[0] + "/", False), ("/%s/bills.ics" % ("0f" * 31), False),
                   ("/health", False), ("/", False)):
    if not os.environ.get("VM_PERSONAL_HOST") or bills_host in waiting:
        break
    winner, why = taken({"host": bills_host, "path": path, "method": "GET", "headers": {}})
    if winner is None:
        problems.append("GET %s on %s reaches no router for certain, as %s: %s" % (
            path, bills_host, why, "the calendar's address in form must reach bills" if ours else
            "a request no router takes is logged with its path, the address mistyped"))
    elif ours and winner[0] != "bills":
        problems.append("GET %s on %s, the calendar's address in form, reaches router %s, not bills"
                        % (path, bills_host, winner[0]))
    elif not ours and winner[1] != "noop@internal":
        problems.append("GET %s on %s reaches router %s, not a refusal on noop@internal: %s" % (
            path, bills_host, winner[0], "the personal VM answers the calendar's address alone here"
            if winner[0] == "bills" else "a request no router takes is logged with its path, the address mistyped"))

# security-headers-sameorigin is security-headers but for X-Frame-Options,
# SAMEORIGIN for DENY. Three routes take it, each through a chain that is its
# base chain's composition but for it: IT-Tools', whose subnet calculator
# frames a page of its own, Jellyfin's, whose SSO plugin frames Jellyfin's web
# client to finish a sign-in, and must, or every browser's sign-in stops on
# the plugin's page, and the Omada controller's, whose report export frames
# the controller's own page, and must, or no report is exported.
base = (middlewares.get("security-headers") or {}).get("headers") or {}
variant = (middlewares.get("security-headers-sameorigin") or {}).get("headers") or {}
if variant:
    want = {k: v for k, v in base.items() if k not in ("framedeny", "customframeoptionsvalue")}
    got = {k: v for k, v in variant.items() if k not in ("framedeny", "customframeoptionsvalue")}
    if got != want:
        problems.append("security-headers-sameorigin differs from security-headers in more than X-Frame-Options: %s"
                        % ", ".join(sorted(k for k in set(got) | set(want) if got.get(k) != want.get(k))))
    if str(variant.get("customframeoptionsvalue", "")).upper() != "SAMEORIGIN" or variant.get("framedeny"):
        problems.append("security-headers-sameorigin does not send X-Frame-Options: SAMEORIGIN alone")
# Traefik replaces X-Forwarded-For and X-Real-Ip, as no entry point trusts
# another's, but passes CF-Connecting-IP, which no Cloudflare sets here.
# openNutrition reads it before either (TRUST_PROXY on the personal VM), so a
# caller naming a new address each time would pass its throttles on sign-in
# and pairing codes. security-headers empties it, which takes it off, and
# both chains openNutrition's routers take carry security-headers.
sent = {str(k).lower(): v for k, v in (base.get("customrequestheaders") or {}).items()}
if base and sent.get("cf-connecting-ip") != "":
    problems.append("security-headers does not empty CF-Connecting-IP: openNutrition reads it as the client's "
                    "address, so a caller could name a new one each time and pass its sign-in and pairing throttles")
for chain in ("chain-personal", "chain-internal"):
    held = [m.split("@")[0] for m in ((middlewares.get(chain) or {}).get("chain") or {}).get("middlewares") or []]
    if held and "security-headers" not in held:
        problems.append("%s lacks security-headers, so CF-Connecting-IP reaches openNutrition as sent" % chain)
# Nor does Traefik touch Forwarded, which Rack (3.2.9, in Dawarich) reads a
# caller's address, host and scheme from before any X-Forwarded-* header. It is
# emptied for every route, as an app here may read it before it says so.
if base and sent.get("forwarded") != "":
    problems.append("security-headers does not empty Forwarded: Dawarich reads the client's address, host and scheme "
                    "from it before X-Forwarded-*, so a caller could name its own and pass its throttles")
bare = sorted(name for name, (_, mws) in routers.items()
              if not str(next(r for k, r in http["routers"].items() if k.rsplit("@", 1)[0] == name).get("service")
                         or "").endswith("@internal")
              and not {"security-headers", "security-headers-sameorigin"} &
              (set().union(*(leaves(m) for m in mws)) if mws else set()))
if bare:
    problems.append("%s forward%s with neither security-headers nor its sameorigin variant, so CF-Connecting-IP and "
                    "Forwarded reach the app as sent" % (", ".join(bare), "" if len(bare) > 1 else "s"))
SAMEORIGIN = (("chain-household-sameorigin", "chain-household", "it-tools", "IT-Tools"),
              ("chain-internal-sameorigin", "chain-internal", "jellyfin", "Jellyfin"),
              ("chain-admin-sameorigin", "chain-admin", "omada", "the Omada controller"))
for framed, plain, router, app in SAMEORIGIN:
    mine = [m.split("@")[0] for m in ((middlewares.get(framed) or {}).get("chain") or {}).get("middlewares") or []]
    theirs = [m.split("@")[0] for m in ((middlewares.get(plain) or {}).get("chain") or {}).get("middlewares") or []]
    takers = sorted(n for n, c in chain_of.items() if framed in c)
    if (mine or takers) and mine != ["security-headers-sameorigin" if m == "security-headers" else m for m in theirs]:
        problems.append("%s is %s, not %s's composition with security-headers-sameorigin for security-headers"
                        % (framed, ", ".join(mine) or "nothing", plain))
    if takers not in ([], [router]):
        problems.append("%s is taken by %s: %s alone frames a page of its own" % (framed, ", ".join(takers), app))
if "jellyfin" in chain_of and chain_of["jellyfin"] != ["chain-internal-sameorigin"]:
    problems.append("router jellyfin is on %s, not chain-internal-sameorigin alone: the SSO plugin's page frames "
                    "Jellyfin's web client to finish a sign-in, which security-headers' X-Frame-Options: DENY refuses"
                    % (", ".join(chain_of["jellyfin"]) or "no chain"))
if "omada" in chain_of and chain_of["omada"] != ["chain-admin-sameorigin"]:
    problems.append("router omada is on %s, not chain-admin-sameorigin alone: the controller's report export "
                    "frames its own page, which security-headers' X-Frame-Options: DENY refuses"
                    % (", ".join(chain_of["omada"]) or "no chain"))
if "convertx" in chain_of and chain_of["convertx"] not in (["chain-household"], ["chain-admin"]):
    problems.append("router convertx is on %s, not chain-household or chain-admin: ConvertX asks no sign-in of its "
                    "own, so forward auth is the only one" % (", ".join(chain_of["convertx"]) or "no chain"))
framed_apps = [app for framed, _, router, app in SAMEORIGIN if chain_of.get(router) == [framed]]
framed_list = " and ".join(filter(None, [", ".join(framed_apps[:-1]), framed_apps[-1]])) if framed_apps else ""
framed_said = ("%s alone may be framed, and by %s own origin alone"
               % (framed_list[:1].upper() + framed_list[1:], "its" if len(framed_apps) == 1 else "each one's")
               if framed_apps else "No route may be framed")

# Pages that take their scripts from cdn.jsdelivr.net, which no browser here
# reaches: qui's Swagger UI, and Dispatcharr's Swagger UI, ReDoc and the
# redirects to them. A router on noop@internal must take each, whatever its
# case or trailing slash, and none may take the apps' own pages or schemas.
for sub, app, path, refused in (
        ("qbit", "qui", "/api/docs", True), ("qbit", "qui", "/API/Docs/", True),
        ("qbit", "qui", "/", False), ("qbit", "qui", "/api/openapi.json", False),
        ("qbit", "qui", "/api/instances", False), ("qbit", "qui", "/api/docsearch", False),
        ("iptv", "Dispatcharr", "/api/swagger/", True), ("iptv", "Dispatcharr", "/api/swagger", True),
        ("iptv", "Dispatcharr", "/API/ReDoc/", True), ("iptv", "Dispatcharr", "/swagger", True),
        ("iptv", "Dispatcharr", "/redoc/", True), ("iptv", "Dispatcharr", "/", False),
        ("iptv", "Dispatcharr", "/api/schema/", False), ("iptv", "Dispatcharr", "/api/swagger.json", False),
        ("iptv", "Dispatcharr", "/api/channels/channels/", False)):
    host = "%s.%s" % (sub, domain)
    if host in waiting:
        continue
    winner, why = taken({"host": host, "path": path, "method": "GET", "headers": {}})
    if winner is None:
        problems.append("whether GET %s on %s is %s cannot be read from Traefik's routers: %s"
                        % (path, host, "refused" if refused else app + "'s", why))
    elif refused and winner[1] != "noop@internal":
        problems.append("GET %s on %s reaches router %s, not a refusal on noop@internal: the page takes "
                        "its scripts from cdn.jsdelivr.net" % (path, host, winner[0]))
    elif not refused and winner[1] == "noop@internal":
        problems.append("GET %s on %s is refused by router %s: %s's own pages are refused with it"
                        % (path, host, winner[0], app))

# The VMs sit inside home-only like any LAN host, and run what answers the
# internet, the media VM's download clients above all. The recovery tools ask
# for no second factor, Traefik's dashboard for nothing, so on each tool's
# hosts a router on noop@internal must take every request any VM sends,
# whatever its path, method and headers, and nothing at or above it may take
# one but another refusal or Authentik's own routes. Every other LAN address
# must still reach the tool's own router: a refusal wider than the VMs takes
# the recovery tools from the house.
RECOVERY = (("dashboard", "Traefik's dashboard", "nothing"), ("adguard", "AdGuard", "no second factor"),
            ("wireguard", "wg-easy", "no second factor"))
vms = []
for var in os.environ["VMS"].split():
    if not os.environ.get(var):
        continue
    try:
        vms.append((var, ipaddress.IPv4Address(os.environ.get(var, ""))))
    except ValueError:
        problems.append("%s %r is not an IPv4 address, so whether the recovery tools are refused it is unverified"
                        % (var, os.environ.get(var, "")))
probes = set()
try:
    lan = ipaddress.ip_network(os.environ.get("LAN_SUBNET", ""), strict=False)
except ValueError:
    problems.append("LAN_SUBNET is not a network, so whether the rest of the LAN reaches the recovery tools is "
                    "unverified")
else:
    near = {int(lan.network_address) + 1, int(lan.broadcast_address) - 1}
    near |= {int(a) + step for _, a in vms for step in (-1, 1)}
    try:
        admins = ipaddress.ip_network(os.environ.get("ADMIN_SUBNET", ""), strict=False)
        near |= {int(admins.network_address), int(admins.broadcast_address)}
    except ValueError:
        pass
    probes = {ipaddress.ip_address(n) for n in near if int(lan.network_address) < n < int(lan.broadcast_address)}
    probes -= {a for _, a in vms}
identity = {name for name, (_, mws) in routers.items() if [m.split("@")[0] for m in mws] == ["chain-identity"]}
recovery_hosts = []
for key, label, asks in RECOVERY:
    if key not in routers:
        continue
    if not named[key]:
        problems.append("router %s names no host, so whether the VMs are refused %s is unverified" % (key, label))
    for host in named[key]:
        recovery_hosts.append(host)
        for var, addr in vms:
            req = {"host": host, "client": str(addr)}
            refusals = [(rank, name) for rank, name, node, service in served
                        if service == "noop@internal" and node and matches(node, req) is True]
            if not refusals:
                problems.append("no router on noop@internal takes every request %s (%s) sends to %s, so it reaches %s, "
                                "which asks for %s" % (var, addr, host, label, asks))
                continue
            top, refusal = max(refusals)
            for rank, name, node, service in served:
                if rank >= top and service != "noop@internal" and name not in identity and \
                        (matches(node, req) if node else None) is not False:
                    problems.append("router %s, at priority %d, may take a request %s (%s) sends to %s %s %s at %d, "
                                    "which refuses it: above that, only another refusal or Authentik's own routes may "
                                    "answer a recovery tool's host" % (name, rank, var, addr, host,
                                                                       "ahead of" if rank > top else "level with",
                                                                       refusal, top))
        for addr in sorted(probes):
            winner, why = taken({"host": host, "path": "/", "method": "GET", "headers": {}, "client": str(addr)})
            if winner is None:
                problems.append("whether %s reaches %s from %s cannot be read from Traefik's routers: %s"
                                % (host, label, addr, why))
            elif winner[0] != key:
                problems.append("GET / on %s from %s reaches router %s, not %s: the recovery tools must answer every "
                                "LAN address but the VMs'" % (host, addr, winner[0], key))

# security.txt, on the two names a reader asks: there, its own router must
# take /.well-known/security.txt from a LAN address, and nothing else on www,
# which is the DMZ's site. It sits on chain-internal, as www does, and names
# no other host: a path on an admin route's host is refused above.
SECURITY_HOSTS = (domain, "www." + domain)
reader = str(min(probes)) if probes else None
if "security-txt" not in routers:
    problems.append("no router named security-txt serves /.well-known/security.txt")
else:
    if [m.split("@")[0] for m in routers["security-txt"][1]] != ["chain-internal"]:
        problems.append("router security-txt is on %s, not chain-internal alone, as the site at www.%s is"
                        % (", ".join(routers["security-txt"][1]) or "no chain", domain))
    stray = sorted(set(named["security-txt"]) - set(SECURITY_HOSTS))
    if stray:
        problems.append("router security-txt names %s besides %s" % (", ".join(stray), " and ".join(SECURITY_HOSTS)))
    for host in SECURITY_HOSTS:
        winner, why = taken({"host": host, "path": "/.well-known/security.txt", "method": "GET", "headers": {},
                             "client": reader})
        if winner is None:
            problems.append("whether /.well-known/security.txt on %s reaches its router cannot be read from "
                            "Traefik's routers: %s" % (host, why))
        elif winner[0] != "security-txt":
            problems.append("/.well-known/security.txt on %s reaches router %s, not security-txt" % (host, winner[0]))
    for path in ("/", "/.well-known/security.txt.bak", "/.well-known/"):
        winner, _ = taken({"host": "www." + domain, "path": path, "method": "GET", "headers": {}, "client": reader})
        if winner and winner[0] == "security-txt":
            problems.append("router security-txt takes GET %s on www.%s, which is the DMZ site's" % (path, domain))

# The admin dashboard, on admin.${DOMAIN} alone, the one name its API admits
# besides Uptime Kuma's, and on chain-admin alone. Each tile's link is asked
# from the first address in ADMIN_SUBNET: one no router takes is a 404 on the
# dashboard, and one a refusal takes closes that tool to its administrators.
# Its status must ask what Uptime Kuma's monitor of that router asks, or, for
# a router Kuma cannot watch, Kuma's own among them, where Traefik forwards it:
# a status asking another tool is green while its own is down.
try:
    admin_net = ipaddress.ip_network(os.environ.get("ADMIN_SUBNET", ""), strict=False)
    admin_addr = str(next(admin_net.hosts(), admin_net.network_address))
except ValueError:
    admin_addr = None
    problems.append("ADMIN_SUBNET is not a network, so where the admin dashboard's links lead is unverified")
if "status" not in routers:
    problems.append("no router named status serves Uptime Kuma")
elif [m.split("@")[0] for m in routers["status"][1]] != ["chain-status"]:
    problems.append("router status is on %s, not chain-status alone, whose policy keeps the browser from the flag "
                    "font Kuma's page would fetch from cdn.jsdelivr.net" % (", ".join(routers["status"][1]) or "no chain"))
if "homepage" not in routers:
    problems.append("no router named homepage serves the admin dashboard")
else:
    if [m.split("@")[0] for m in routers["homepage"][1]] != ["chain-admin"]:
        problems.append("router homepage is on %s, not chain-admin alone"
                        % (", ".join(routers["homepage"][1]) or "no chain"))
    if named["homepage"] != ["admin." + domain]:
        problems.append("router homepage names %s, not admin.%s alone, the name HOMEPAGE_ALLOWED_HOSTS admits"
                        % (", ".join(named["homepage"]) or "no host", domain))
try:
    tiles = yaml.safe_load(open(os.environ["HOMEPAGE_SERVICES"])) or []
except (OSError, yaml.YAMLError):
    tiles = []
# A container's tile links nowhere: its state comes from Docker, and it is
# checked with the stacks.
tiles = [(name, tile if isinstance(tile, dict) else {})
         for group in (tiles if isinstance(tiles, list) else []) if isinstance(group, dict)
         for entries in group.values() for entry in entries or [] if isinstance(entry, dict)
         for name, tile in entry.items()]
# Nor does a tile of the Security group's: it shows the summary Homepage
# serves itself, which the check of its widgets above holds.
def summary_only(tile):
    ws = ([tile["widget"]] if "widget" in tile else []) + list(tile.get("widgets") or [])
    return bool(ws) and all(isinstance(w, dict) and w.get("type") == "customapi" for w in ws)


tiles = [(name, tile) for name, tile in tiles
         if tile.get("href") or not (tile.get("container") or summary_only(tile))]
watching = {}
for path in sorted(glob.glob(os.path.join(os.environ["KUMA_MONITORS"], "*.yaml"))):
    for m in ((yaml.safe_load(open(path)) or {}).get("monitors") or {}).values():
        for r in (m.get("routers") or []) if isinstance(m, dict) else []:
            watching[r] = str(m.get("url") or "")


def origin(url):
    u = urlsplit(url)
    try:
        return "%s://%s:%s" % (u.scheme, (u.hostname or "").lower(), u.port or {"http": 80, "https": 443}.get(u.scheme))
    except ValueError:
        return None


# The networks each service is on, by their names: a status Homepage asks a
# container for by name answers only on a network the two share, and a tile
# whose backend shares none with it shows no status, its container's health
# showing in Containers instead.
nets, cnames = {}, {}
for path in sys.argv[5:]:
    doc = yaml.safe_load(open(path)) or {}
    top = {k: (v or {}).get("name") or k for k, v in (doc.get("networks") or {}).items()}
    for cname, c in (doc.get("services") or {}).items():
        keys = c.get("networks") or {}
        nets[cname] = {top.get(k, k) for k in (keys if isinstance(keys, (list, dict)) else [])}
        cnames[str(c.get("container_name") or cname)] = cname


def apart(url):
    # The service a URL asks for by name, when Homepage shares no network with it.
    host = str(urlsplit(url).hostname or "").lower()
    svc = host if host in nets else cnames.get(host)
    return svc if svc and not nets[svc] & nets.get("homepage", set()) else None


for name, tile in tiles if admin_addr else []:
    href, status = tile.get("href"), str(tile.get("siteMonitor") or "")
    if status and apart(status):
        problems.append("homepage tile %s's status asks %s, and Homepage shares no network with %s: it never answers"
                        % (name, status, apart(status)))
        continue
    url = urlsplit(str(href or ""))
    try:
        port = url.port
    except ValueError:
        port = -1
    if url.scheme != "https" or not url.hostname or port not in (None, 443):
        problems.append("homepage tile %s links to %r, not an https:// address Traefik serves" % (name, href))
        continue
    winner, why = taken({"host": url.hostname, "path": url.path or "/", "method": "GET", "headers": {},
                         "client": admin_addr})
    if winner is None:
        problems.append("homepage tile %s links to %s, and from %s %s" % (name, href, admin_addr, why))
    elif winner[1] == "noop@internal":
        problems.append("homepage tile %s links to %s, which router %s refuses %s"
                        % (name, href, winner[0], admin_addr))
    elif winner[0] in watching:
        if status != watching[winner[0]] and not (not status and apart(watching[winner[0]])):
            problems.append("homepage tile %s's status asks %s, and Uptime Kuma watches router %s at %s"
                            % (name, status or "nothing", winner[0], watching[winner[0]]))
    else:
        key = next(k for k in http["routers"] if k.rsplit("@", 1)[0] == winner[0])
        urls = servers_of(winner[1], key.rsplit("@", 1)[1])
        if origin(status) not in {origin(str(u)) for u in urls}:
            problems.append("homepage tile %s's status asks %s, and router %s, which no monitor watches, forwards "
                            "to %s" % (name, status or "nothing", winner[0], ", ".join(map(str, urls)) or "nothing"))

# A group binding admits the members of every group below the bound one
# (User.all_groups at 2026.11.1), so where the household lands must not be
# gateway-admins or under it, however the blueprints write the relation.
def ancestors(group, seen=()):
    found = set()
    for parent in declared["parents"].get(group) or {}:
        if parent not in seen:
            found |= {parent} | ancestors(parent, seen + (group,))
    return found


# Binding gateway-admins itself to Jellyfin, so administrators can use it, is
# no harm. An invitation that lands a stranger in it is. The groups an
# invitation lands in are those it names, judged as it is opened and again as
# the account is written by one policy, which refuses the administrators',
# the couple's and superuser groups and any beneath them, whatever the marks
# say (enrollment.yaml). So the write gives no group of its own, the policy
# keeps those words, and no blueprint marks or defaults to such a group.
landing = set(enrol["invitable"]) | set(enrol["default_groups"]) | ({enrol["group"]} - {None})
if enrol["group"] is not None:
    problems.append("household-enrollment's write puts every new account in %s, whatever its invitation names"
                    % enrol["group"])
for word in ("gateway-admins", "jellyfin-admins", "personal", "is_superuser"):
    if word not in enrol["refuses"]:
        problems.append("household-enrollment-invited's code no longer names %s among what it refuses, so a link "
                        "could name it" % word)
write_gate = next((v for k, v in enrol["gates"].items() if k != "flow" and k.split(" ", 1)[1] == enrol["write_stage"]),
                  [])
if not any(p.split(" sha256:")[0] == "household-enrollment-invited" for p in enrol["gates"].get("flow", [])) or \
        not any(p.split(" sha256:")[0] == "household-enrollment-invited" for p in write_gate) or \
        enrol["write_flags"] != [False, True]:
    problems.append("household-enrollment-invited is not bound both to the flow and to its write, judged as the write "
                    "is reached, so an account's groups are not the ones its invitation names and was judged by")
for group in sorted(landing & {"gateway-admins", "jellyfin-admins", "personal"}):
    problems.append("an invitation may put people in %s itself: the blueprints mark it, default to it or write "
                    "every account into it" % group)
for group in sorted(landing):
    above = ancestors(group) | {group}
    if above & set(declared["superuser_groups"]):
        problems.append("an invitation may put people in %s, which is or sits beneath a superuser group" % group)
    if "jellyfin-admins" in above - {group}:
        problems.append("an invitation may put people in %s, which sits beneath jellyfin-admins: each of its members "
                        "passes every binding on jellyfin-admins" % group)
household = landing | {b.split(":", 1)[1] for b in oidc.get("bindings", []) if b.startswith("group:")}
for group in sorted(household):
    if "gateway-admins" in ancestors(group):
        problems.append("%s, where invitations put people or which Jellyfin admits, inherits gateway-admins: each "
                        "of its members passes every chain-admin binding" % group)

# personal is the couple, given by hand (access.yaml): never where an
# invitation lands, since a leaked link would then open the finances, and
# alone in its place in the tree. Under another group, the couple would pass
# that group's bindings. Any group under it, gateway-admins or a household one,
# would pass every chain-personal binding and each of the couple's clients.
if "personal" not in declared["groups"]:
    problems.append("access.yaml declares no group personal, which every chain-personal application admits alone")
for parent in sorted(ancestors("personal")):
    problems.append("personal sits under %s, so each of the couple passes every binding on %s" % (parent, parent))
for group in sorted(g for g in declared["parents"] if g != "personal" and "personal" in ancestors(g)):
    problems.append("%s sits under personal, so each of its members passes every chain-personal binding and each of "
                    "the couple's OpenID clients" % group)

# The couple's OpenID clients: every client that returns to one of the
# couple's routes or to the personal VM, or that admits personal at all. Each
# admits personal alone, as the route's forward auth does, so either gate
# holds by itself should the other be loosened. Returns, at an exact address,
# to a route on chain-personal or chain-personal-map, where forward auth
# already asks for personal, and offers authorization_code alone, as its app
# exchanges one code per sign-in.
personal_clients = 0
for cname, client in sorted(declared["oidc"].items()):
    returns = []
    for entry in client.get("redirect_uris") or []:
        mode, _, url = entry.partition(" ")
        u = urlsplit(url)
        winner, why = taken({"host": (u.hostname or "").lower(), "path": u.path or "/", "method": "GET",
                             "headers": {}, "client": reader})
        returns.append((mode, url, winner, why))
    if not ("group:personal" in client.get("bindings", []) or
            any(w and (chain_of.get(w[0]) in PERSONAL or w[0] in to_personal) for _, _, w, _ in returns)):
        continue
    personal_clients += 1
    if client.get("bindings") != ["group:personal"]:
        problems.append("OpenID client %s is the couple's, and its application admits %s, not the personal group "
                        "alone" % (cname, ", ".join(client.get("bindings") or []) or "anyone who can sign in"))
    if client.get("grant_types") != ["authorization_code"]:
        problems.append("OpenID client %s is the couple's, and offers %s: its app exchanges one code per sign-in, "
                        "and Authentik honours every grant listed, and only those" % (
                            cname, ", ".join(client.get("grant_types") or []) or "no grant"))
    if not returns:
        problems.append("OpenID client %s is the couple's, and returns nowhere" % cname)
    for mode, url, winner, why in returns:
        if mode != "strict":
            problems.append("OpenID client %s returns to %s by %s matching, which admits whatever else the pattern "
                            "matches: each of the couple's clients returns to one exact address" % (cname, url, mode))
        if winner is None and (urlsplit(url).hostname or "").lower() in waiting:
            continue
        if winner is None:
            problems.append("whether OpenID client %s's return to %s reaches a chain-personal route cannot be read "
                            "from Traefik's routers: %s" % (cname, url, why))
        elif chain_of.get(winner[0]) not in PERSONAL:
            problems.append("OpenID client %s returns to %s, which router %s takes on %s, not chain-personal or "
                            "chain-personal-map" % (cname, url, winner[0],
                                                    ", ".join(chain_of.get(winner[0]) or []) or "no chain"))

# The invitation is taken after the prompts, since a provider's round trip
# starts the flow again (enrollment.yaml), and must still come before the
# account is written, with no policy on its binding that could skip it.
stages = [s.split(" ", 1)[1] for s in enrol["stages"]]
invitation, write = enrol["invitation_stage"], enrol["write_stage"]
skippable = [k for k in enrol["gates"] if k != "flow" and k.split(" ", 1)[1] == invitation]
if (enrol["without_invitation"] or invitation not in stages or write not in stages
        or stages.index(invitation) > stages.index(write) or skippable):
    problems.append("the household-enrollment flow does not insist on an invitation before it writes an account: "
                    "anyone who reaches auth.%s could make one" % domain)
mfa = declared["mfa"]["name"]
if mfa not in stages or enrol["login_stage"] not in stages or stages.index(mfa) > stages.index(enrol["login_stage"]):
    problems.append("the household-enrollment flow logs a new account in before %s makes it enrol a second factor" % mfa)
# The same of a member who signs in with Apple, Google or GitHub, whose flow
# refuses whoever opens it any other way.
signin = declared["source_sign_in"]
stages, login = [s.split(" ", 1)[1] for s in signin["stages"]], "default-authentication-login"
if mfa not in stages or login not in stages or stages.index(mfa) > stages.index(login):
    problems.append("the %s flow signs a member in with a provider before %s asks for the second factor "
                    "(sources.yaml)" % (signin["slug"], mfa))
for key in sorted(k for k in signin["gates"] if k != "flow"):
    problems.append("the %s flow runs its stage %s only when a policy allows it, and one that fails skips the stage "
                    "(sources.yaml)" % (signin["slug"], key))
if not any(p.startswith("%s-if-sso " % signin["slug"]) for p in signin["gates"].get("flow", [])):
    problems.append("the %s flow is not held to a provider's sign-in by its if-sso policy, so anyone may open it "
                    "(sources.yaml)" % signin["slug"])

for name in declared["bootstrap"]["applied_by"]:
    problems.append("%s may apply Authentik's bootstrap blueprint, by name or path or through Authentik's events "
                    "blueprint, which makes a deleted or renamed akadmin again" % name)

files = sorted(os.path.basename(f) for f in glob.glob(os.path.join(sys.argv[3], "*.yaml")))
listed = re.search(r"^BLUEPRINTS=\(([^)]*)\)", open(sys.argv[4]).read(), re.M)
listed = sorted(listed.group(1).split()) if listed else []
if files != listed:
    problems.append("authentik-blueprints.sh applies %s, and the directory holds %s"
                    % (", ".join(listed) or "nothing", ", ".join(files)))

identity = next(p for p in sys.argv[5:] if p.endswith("identity.yaml"))
services = (yaml.safe_load(open(identity)) or {}).get("services") or {}
worker = services.get("authentik-worker", {}).get("environment") or {}
server = services.get("authentik-server", {}).get("environment") or {}
# Every client's secret, as its blueprint entry names it with !Env, so a
# client added later is held to the same as Jellyfin's and Homarr's, and one
# its conditions leave out with this .env as well.
secrets = sorted({"JELLYFIN_OIDC_CLIENT_SECRET", "HOMARR_OIDC_CLIENT_SECRET"} |
                 {c["secret_env"] for c in list(declared["oidc"].values()) +
                  list((declared.get("unapplied") or {}).values()) if c.get("secret_env")})
# Sign in with Google's, Apple's and GitHub's values, which sources.yaml reads.
providers = ["GOOGLE_CLIENT_ID", "GOOGLE_CLIENT_SECRET", "APPLE_SERVICES_ID", "APPLE_TEAM_ID", "APPLE_KEY_ID",
             "APPLE_PRIVATE_KEY", "GITHUB_CLIENT_ID", "GITHUB_CLIENT_SECRET"]
for key, source in [("GATEWAY_DOMAIN", "DOMAIN")] + [(key, key) for key in secrets + providers]:
    if not str(worker.get(key, "")).startswith("${%s" % source):
        problems.append("authentik-worker's %s is not ${%s}, which is what the blueprints are checked against here"
                        % (key, source))
for key in secrets + providers + ["AUTHENTIK_BOOTSTRAP_PASSWORD"]:
    if key in server:
        problems.append("authentik-server is given %s, which only the worker reads" % key)

# What Authentik's security hardening guide asked of the sign-in, as the
# blueprints declare it. A device whose sign-ins keep failing is turned away
# by a stage the reputation policy alone gates, ahead of upstream's
# identification stage at 10 (flow-default-authentication-flow.yaml at
# 2026.11.1), and judged as the device reaches it: Authentik keeps one plan
# for every visitor not yet signed in (authentik/flows/planner.py), so a
# stage judged in the plan would turn away all of them or none.
rep = declared.get("reputation")
gated = sorted(k for k, v in declared["login"]["own_gates"].items() if rep and v == [rep["name"]])
if not rep or not rep["check_ip"] or rep["threshold"] >= 0:
    problems.append("no reputation policy scores the address a sign-in fails from, so a device that keeps guessing "
                    "is never turned away (require-mfa.yaml)")
elif not gated:
    problems.append("no stage of the sign-in flow is gated by %s alone, so a device that keeps guessing is never "
                    "turned away (require-mfa.yaml)" % rep["name"])
for key in gated:
    order, stage = key.split(" ", 1)
    if int(order) >= 10:
        problems.append("%s is bound at %s, not ahead of the identification stage at 10, so a device it turns away "
                        "may still try passwords" % (stage, order))
    if declared["login"]["own_flags"].get(key) != [False, True]:
        problems.append("%s is not judged as each device reaches it: Authentik keeps one plan for every visitor not "
                        "yet signed in, so it would turn away all of them or none" % stage)
if declared.get("identification") != {"show_matched_user": False, "pretend_user_exists": True}:
    problems.append("the sign-in page shows the account a name matched, or stops at a name that matches no one, so "
                    "it tells anyone who reaches auth.%s which names have accounts (require-mfa.yaml)" % domain)
pw = declared.get("password")
if not pw or not pw["hibp"] or pw["allowed"]:
    problems.append("the policy a chosen password is held to accepts one found in a breach (enrollment.yaml)")
told = {}
for rule in (declared.get("alerts") or {}).values():
    if rule["group"] == "gateway-admins":
        for action in rule["actions"]:
            told.setdefault(action, []).extend(rule["transports"])
for action in ("login_failed", "suspicious_request", "configuration_error", "configuration_warning",
               "policy_exception", "property_mapping_exception"):
    if not told.get(action):
        problems.append("no alert tells gateway-admins of %s (alerts.yaml)" % action)
for name, rule in sorted((declared.get("alerts") or {}).items()):
    for transport in rule["transports"]:
        if not transport.endswith(" local"):
            problems.append("%s sends by %s, outside Authentik, where the names and addresses its events carry are "
                            "not meant to go (alerts.yaml)" % (name, transport))
# How long a failure counts against its device, which require-mfa.yaml's
# message tells a device it turns away: within the hour.
for name, env in (("authentik-server", server), ("authentik-worker", worker)):
    if str(env.get("AUTHENTIK_REPUTATION__EXPIRY", "")) != "3600":
        problems.append("%s keeps a failed sign-in against its device for %s seconds, not 3600, and require-mfa.yaml "
                        "tells a device it turns away that it can try again within the hour"
                        % (name, env.get("AUTHENTIK_REPUTATION__EXPIRY") or "Authentik's default of 86400"))
# What Authentik would send its maker of this install: its errors, a daily ask
# for the newest version and, from the server alone, a page view at each start.
quiet = {"AUTHENTIK_ERROR_REPORTING__ENABLED": "false", "AUTHENTIK_DISABLE_UPDATE_CHECK": "true"}
for name, env, want in (("authentik-server", server, dict(quiet, AUTHENTIK_DISABLE_STARTUP_ANALYTICS="true")),
                        ("authentik-worker", worker, quiet)):
    for key in sorted(want):
        if str(env.get(key, "")).lower() != want[key]:
            problems.append("%s's %s is %s, not %s, so Authentik tells its maker of this install"
                            % (name, key, env.get(key) or "unset", want[key]))
hardening_said = ("Authentik turns away a device after %d failed sign-ins in an hour, its sign-in page tells no one "
                  "which names have accounts, a chosen password found in a breach is refused, and gateway-admins are "
                  "told of failed sign-ins and suspicious requests. At auth.%s Traefik refuses every write to what "
                  "runs code inside Authentik, however its path is written, and answers Authentik's uploads under "
                  "Authentik's own policy" % (-rep["threshold"] if rep else 0, domain))

if homarr_host in waiting:
    homarr_said = "Homarr's client admits by group alone, its route waiting for the media VM"
else:
    homarr_said = ("Homarr's client returns to its own route and admits by group alone, and at %s Traefik refuses "
                   "Homarr's MCP endpoints, their discovery documents and any API key or Authorization header ahead "
                   "of Homarr's route" % homarr_host)
if vms:
    recovery_said = ("At %s it refuses the VMs every request ahead of the recovery tools, which every other LAN "
                     "address reaches" % ", ".join(recovery_hosts))
else:
    recovery_said = "The recovery tools answer every LAN address, with no VM's address set to refuse"
print("\n".join("FAIL " + p for p in problems) if problems else
      "OK %d routes carry forward auth, each host with its own provider in the embedded outpost, which is never "
      "sent an Authorization header and whose own router answers /outpost.goauthentik.io/ but auth/ on each. The "
      "%d on chain-admin admit gateway-admins alone and share no host with a looser route but Authentik's outpost "
      "prefix. The %d on chain-personal or chain-personal-map admit the personal group alone, as the %d OpenID clients "
      "returning there do, and nothing else forwards to the personal VM but chain-admin and the paths openGym and the "
      "couple's phones ask by a credential of the app's own. The personal group is no invitation's, sits under "
      "no group and holds none. Invitations name only marked groups, %s by default, which Jellyfin admits, outside "
      "gateway-admins, jellyfin-admins and personal, through a second factor. "
      "%s. %s. %s. %s. The router for security.txt takes its path on %s alone, and the admin dashboard on admin.%s alone, its %d "
      "links each reaching a route from %s, and each status asking what that route's monitor asks, or with none "
      "its backend%s"
      % (sum(len(r) for r in guarded.values()), admin_routes, personal_routes, personal_clients,
         " and ".join(enrol["default_groups"]) or "none", homarr_said,
         recovery_said, hardening_said, framed_said, " and ".join(SECURITY_HOSTS), domain, len(tiles), admin_addr,
         ". Providers waiting for the routes of a VM or Proxmox host whose address is not set yet: %d"
         % waiting_providers if waiting_providers else ""))
ACCESSPY
)" || access_rc=$?
    # A traceback is neither OK nor FAIL, and its exit status says so even when
    # its message happens to contain either word.
    case "${access_rc}:${access}" in
      0:OK*) pass "${access#OK }" ;;
      0:*FAIL*)
        while IFS= read -r line; do
          [[ "${line}" == FAIL* ]] && bad "access: ${line#FAIL }"
        done <<<"${access}" ;;
      *) bad "the access check did not run to completion: unverified, not passed:"
         printf '%s\n' "${access}" | sed 's/^/      /' ;;
    esac
  fi
else
  note "PyYAML absent: forward auth's providers and bindings NOT verified"
fi

# ---------------------------------------------------------------------------
# What is watched. Uptime Kuma holds exactly the monitors under
# config/templates/uptime-kuma, and nothing but this ties them to the routes:
# a router added without its monitor fails where nobody hears it, and a
# monitor asking another address than the route forwards to watches the wrong
# thing while looking green. A job that alerts when it fails has to report when
# it succeeds too, or one that stops running is never missed.
# ---------------------------------------------------------------------------
if python3 -c 'import yaml' 2>/dev/null; then
  if ! scripts/uptime-kuma.sh --expected > "${RENDERED}/.kuma.json" 2> "${RENDERED}/.kuma.err"; then
    bad "the monitors and status page under config/templates/uptime-kuma could not be read:"
    sed 's/^/      /' "${RENDERED}/.kuma.err"
  else
    watched_rc=0
    watched="$(DOMAIN="${DOMAIN}" PI_LAN_IP="${PI_LAN_IP}" WG_HOST="${WG_HOST:-}" DDNS="${ddns_token:+on}" \
                 EMAIL_ALIAS_DOMAIN="${EMAIL_ALIAS_DOMAIN:-}" \
                 python3 - "${RENDERED}/.kuma.json" "${TRAEFIK_MODEL}" \
                 scripts/schedule.sh config/templates/uptime-kuma stacks/*.yaml 2>&1 <<'KUMAPY'
import glob, ipaddress, json, os, re, sys, yaml
from urllib.parse import urlsplit

declared = json.load(open(sys.argv[1]))
schedule, templates, stacks = sys.argv[3], sys.argv[4], sys.argv[5:]
domain, pi = os.environ["DOMAIN"].lower(), os.environ["PI_LAN_IP"]
problems = []


def origin(url):
    u = urlsplit(url)
    return "%s://%s:%s" % (u.scheme, (u.hostname or "").lower(), u.port or {"http": 80, "https": 443}.get(u.scheme))


# Each router, and the servers behind the service it forwards to, as the
# router checks above read them, with what Traefik's own health checks ask of
# each server.
http = json.load(open(sys.argv[2]))["http"]
routers, services, asked = {}, {}, {}
for key, svc in http["services"].items():
    balancer = (svc or {}).get("loadbalancer") or {}
    servers = balancer.get("servers") or []
    services[key] = [str(x.get("url")) for x in servers]
    if balancer.get("healthcheck"):
        for x in servers:
            asked.setdefault(origin(str(x.get("url"))), set()).add(
                urlsplit(str(balancer["healthcheck"].get("path") or "/")).path)


# A failover forwards to its main service or its fallback, so a monitor of
# either watches it.
def resolve(key, seen=()):
    failover = (http["services"].get(key) or {}).get("failover")
    if not isinstance(failover, dict) or key in seen:
        return services.get(key) or []
    provider = key.rsplit("@", 1)[1]
    return [u for part in ("service", "fallback") for u in resolve(
        (lambda r: r if "@" in r else "%s@%s" % (r, provider))(str(failover.get(part) or "")), seen + (key,))]


services = {key: resolve(key) for key in services}
for key, r in http["routers"].items():
    name, provider = key.rsplit("@", 1)
    svc = str(r.get("service") or "")
    routers[name] = svc if "@" in svc else "%s@%s" % (svc, provider)
pinned = {}
# And the networks each service is on, by their names, to tell whether Kuma
# can reach a container it asks for by name at all.
nets, cnames = {}, {}
for path in stacks:
    doc = yaml.safe_load(open(path)) or {}
    top = {k: (v or {}).get("name") or k for k, v in (doc.get("networks") or {}).items()}
    for cname, c in (doc.get("services") or {}).items():
        if cname == "uptime-kuma":
            for entry in c.get("extra_hosts") or []:
                host, _, address = str(entry).replace("${DOMAIN}", domain).replace("${PI_LAN_IP}", pi).partition(":")
                pinned[host.lower()] = address
        keys = c.get("networks") or {}
        nets[cname] = {top.get(k, k) for k in (keys if isinstance(keys, (list, dict)) else [])}
        if c.get("network_mode"):
            nets[cname] = {"network_mode " + str(c["network_mode"])}
        cnames[str(c.get("container_name") or cname)] = cname

watched = dict(declared["monitors"])
watched.update(declared["skipped"])
groups, unmonitored = declared["groups"], declared["unmonitored"]

covered = {}
for key, m in sorted(watched.items()):
    if m["group"] not in groups:
        problems.append("monitor %s is in group %s, which no file under config/templates/uptime-kuma declares"
                        % (key, m["group"]))
    for r in m["routers"]:
        if r not in routers:
            problems.append("monitor %s watches router %s, which no Traefik configuration defines" % (key, r))
            continue
        if r in covered:
            problems.append("router %s is watched by both %s and %s" % (r, covered[r], key))
        covered[r] = key
        if routers[r].endswith("@internal"):
            continue
        backends = services.get(routers[r]) or []
        if m["type"] != "http":
            problems.append("monitor %s watches router %s as a %s monitor. Only an http one is compared with the route"
                            % (key, r, m["type"]))
        elif not backends:
            problems.append("router %s forwards to %s, whose servers this check cannot find" % (r, routers[r]))
        elif origin(m["url"]) not in {origin(b) for b in backends}:
            problems.append("monitor %s asks %s, and router %s forwards to %s: it watches something other than the route"
                            % (key, origin(m["url"]), r, ", ".join(backends)))
        elif urlsplit(m["url"]).path not in asked.get(origin(m["url"]), {urlsplit(m["url"]).path}):
            problems.append("monitor %s asks %s, and Traefik's health check of router %s asks %s: a service that answers "
                            "one alone is down here while its route works, or up here while its route answers 503"
                            % (key, urlsplit(m["url"]).path, r, ", ".join(sorted(asked[origin(m["url"])]))))
    # A container asked by name answers only on a network Kuma shares with it:
    # one on none of Kuma's is down for good, whatever it serves.
    asks = {"http": lambda: urlsplit(m.get("url") or "").hostname, "port": lambda: m.get("hostname"),
            "dns": lambda: m.get("server")}.get(m["type"], lambda: None)()
    target = str(asks or "").lower()
    target = target if target in nets else cnames.get(target)
    if target and not nets[target] & nets.get("uptime-kuma", set()):
        problems.append("monitor %s asks %s, which is on %s, and Uptime Kuma on %s: it can never reach it"
                        % (key, asks, ", ".join(sorted(nets[target])) or "no network",
                           ", ".join(sorted(nets.get("uptime-kuma", set()))) or "no network"))
    if m["type"] == "http":
        host = (urlsplit(m["url"]).hostname or "").lower()
        if (host == domain or host.endswith("." + domain)) and pinned.get(host) != pi:
            problems.append("monitor %s asks %s, which the gateway's containers resolve publicly, where the private "
                            "zone has no records: pin it to ${PI_LAN_IP} in uptime-kuma's extra_hosts" % (key, host))
for r in sorted(unmonitored):
    if r not in routers:
        problems.append("unmonitored lists %s, which is not a router" % r)
    elif r in covered:
        problems.append("router %s is watched by %s and listed as unmonitored" % (r, covered[r]))
missing = sorted(set(routers) - set(covered) - set(unmonitored))
if missing:
    problems.append("no monitor watches %s, and unmonitored gives no reason: a route added without its monitor is "
                    "one nobody hears fail" % ", ".join(missing))

# The DDNS updater has no route and no unit. What it keeps is watched instead,
# as the internet resolves it, while it runs: from a resolver of the gateway's
# own, AdGuard may answer WG_HOST with a rewrite to PI_LAN_IP.
def is_public(server):
    try:
        return ipaddress.ip_address(server).is_global
    except ValueError:
        return False


if os.environ.get("DDNS") and not any(
        m["type"] == "dns" and str(m.get("hostname", "")).lower() == os.environ["WG_HOST"].lower()
        and is_public(str(m.get("server", ""))) for m in declared["monitors"].values()):
    problems.append("the DDNS updater runs, and no dns monitor asks a public resolver for WG_HOST (%s): a "
                    "record deleted or a zone lapsed is heard only when a peer away from home fails"
                    % os.environ["WG_HOST"])
# The email aliases likewise: their MX record, as the internet resolves it,
# pointing at Cloudflare's hosts, or every alias refuses mail unheard until
# the day's smoke.
alias_domain = os.environ.get("EMAIL_ALIAS_DOMAIN", "").strip().lower()
if alias_domain and not any(
        m["type"] == "dns" and m.get("record") == "MX" and str(m.get("hostname", "")).lower() == alias_domain
        and is_public(str(m.get("server", ""))) and str(m.get("suffix") or "").endswith("mx.cloudflare.net")
        for m in declared["monitors"].values()):
    problems.append("the email aliases are on, and no dns monitor asks a public resolver for %s's MX record "
                    "ending in mx.cloudflare.net: a record deleted or moved refuses every alias's mail unheard"
                    % alias_domain)

names = {}
for key, m in watched.items():
    names.setdefault(m["name"], []).append(key)
for key, name in groups.items():
    names.setdefault(name, []).append("group:" + key)
for name, keys in sorted(names.items()):
    if len(keys) > 1:
        problems.append("%s are all named %r in Uptime Kuma" % (", ".join(sorted(keys)), name))

# Every unit schedule.sh writes, and whether it alerts and reports. The
# heartbeat's report of success is its own ping, which the check at
# HEARTBEAT_URL misses, off the Pi, when it stops. The weekly reboot's is the
# boot it makes, which make smoke misses by the Pi's uptime when it stops.
units = {}
for m in re.finditer(r"cat >/etc/systemd/system/([\w@.-]+)\.service <<'?(\w+)'?\n(.*?)\n\2\n",
                     open(schedule).read(), re.S):
    units[m.group(1)] = ("${ONFAILURE}" in m.group(3), "${KUMAPUSH}" in m.group(3),
                         "ExecStart=${ROOT}/scripts/heartbeat.sh" in m.group(3) or
                         "ExecStart=${ROOT}/scripts/weekly-reboot.sh" in m.group(3))
jobs = set()
for path in glob.glob(os.path.join(templates, "*.tmpl")):
    jobs.update(re.findall(r"(?m)^\s+job:\s*(\S+)\s*$", open(path).read()))
pushes = 0
for key, m in sorted(watched.items()):
    if m["type"] == "push":
        pushes += 1
        if not units.get(m["job"], (False, False, False))[1]:
            problems.append("push monitor %s waits for %s, and no unit schedule.sh writes by that name reports to "
                            "it with ${KUMAPUSH}: it would go down and stay down" % (key, m["job"]))
for unit, (alerts, reports, elsewhere) in sorted(units.items()):
    if alerts and not (reports or elsewhere):
        problems.append("%s alerts when it fails and does not report to Uptime Kuma when it succeeds, so it is "
                        "never missed if it stops running" % unit)
    if reports and unit not in jobs:
        problems.append("%s reports to Uptime Kuma, and no push monitor under config/templates/uptime-kuma "
                        "waits for it" % unit)
if not units:
    problems.append("found no units in schedule.sh: the pattern this check reads has changed")

# The status page's look, which uptime-kuma.sh has already refused if its
# stylesheet names an address or its logo is not a PNG.
page = declared.get("status_page") or {}
look = ("" if not page else ", and the status page %s in the theme %s with %s and %s" % (
    page["slug"], page["theme"],
    "%s, which names no address," % page["stylesheet"] if page.get("stylesheet") else "Kuma's own styles",
    "the logo %s" % page["logo"] if page.get("logo") else "Kuma's own logo"))
print("\n".join("FAIL " + p for p in problems) if problems else
      "OK %d routers are each watched at their own backend or listed as unmonitored with a reason, and every job "
      "that alerts on failure reports success to one of the %d push monitors, or is the heartbeat (%d monitors, %d "
      "set aside for a VM's profile that is off there)%s" % (len(routers), pushes, len(declared["monitors"]),
                                                      len(declared["skipped"]), look))
KUMAPY
)" || watched_rc=$?
    case "${watched_rc}:${watched}" in
      0:OK*) pass "${watched#OK }" ;;
      0:*FAIL*)
        while IFS= read -r line; do
          [[ "${line}" == FAIL* ]] && bad "monitors: ${line#FAIL }"
        done <<<"${watched}" ;;
      *) bad "the monitor check did not run to completion: unverified, not passed:"
         printf '%s\n' "${watched}" | sed 's/^/      /' ;;
    esac
  fi
else
  note "PyYAML absent: Uptime Kuma's monitors NOT compared with the routes"
fi

# ---------------------------------------------------------------------------
# Podman's API socket, which speaks Docker's, and the admin dashboard's view of
# it. Only the three socket proxies mount the socket, or a directory above it
# (AGENTS.md invariant 1). Dozzle's is held by the block after this one.
# Homepage asks dashboard-socket-proxy and nothing else, over a Unix socket on a
# volume the two of them alone mount. The proxy has no network, and its
# configuration is the policy below, line for line, comments aside: GET
# /containers/json and one-shot stats, and 403 for everything else, inspect and
# its Config.Env above all. A change to the policy is a change here as well. And
# every container the stacks keep running is on the dashboard exactly once: an
# unprofiled one as a tile in Containers, a profiled one by its own labels,
# since it exists only with its profile.
# ---------------------------------------------------------------------------
if python3 -c 'import yaml' 2>/dev/null; then
  dashboard_rc=0
  dashboard="$(python3 - "${RENDERED}/.compose-all.json" "${ROOT}" "${RENDERED}/homepage" 2>&1 <<'DASHBOARDPY'
import json, os, re, sys, yaml

compose, root, tree = sys.argv[1:4]
try:
    model = json.load(open(compose))
    services = model["services"]
except (OSError, ValueError, KeyError):
    sys.exit(print("UNREADABLE"))
problems = []
proxy, home = services.get("dashboard-socket-proxy"), services.get("homepage") or {}
main = services.get("docker-socket-proxy") or {}
cfg_path = os.path.realpath(os.path.join(root, "config/static/socket-proxy/dashboard.cfg"))
POLICY = [
    "global", "uid 0", "log stdout format raw daemon warning", "maxconn 64",
    "defaults", "mode http", "log global", "option httplog", "option dontlognull", "timeout connect 5s",
    "timeout client 30s", "timeout server 30s", "timeout http-request 10s",
    "frontend dashboard", "bind {socket} mode 666", "acl get method GET",
    r"acl list path -m reg ^(/v[0-9]+\.[0-9]+)?/containers/json$",
    r"acl stats path -m reg ^(/v[0-9]+\.[0-9]+)?/containers/[A-Za-z0-9][A-Za-z0-9_.-]*/stats$",
    "acl once url_param(stream) -m str false 0",
    "http-request allow if get list", "http-request allow if get stats once", "http-request deny",
    "default_backend docker",
    "backend docker", "server docker /var/run/docker.sock",
]
home_dir = None
mounting = sorted(name for name, s in services.items() for v in s.get("volumes") or []
                  if v.get("type") == "bind" and str(v.get("source") or "").rstrip("/") in
                  ("", "/var", "/var/run", "/run", "/run/podman", "/var/run/podman", "/run/podman/podman.sock",
                   "/var/run/podman/podman.sock", "/var/run/docker.sock", "/run/docker.sock"))
if mounting != ["dashboard-socket-proxy", "docker-socket-proxy", "dozzle-socket-proxy"]:
    problems.append("%s mount Podman's API socket or a directory above it, which the three socket proxies alone may "
                    "(AGENTS.md invariant 1): whoever reaches it can start a container as root"
                    % (", ".join(mounting) or "nothing"))
# volumes_from hands a service every mount of the one it names, by service or
# container name, and the proxies', Homepage's and Dozzle's mounts are
# Podman's socket, the dashboard's or Dozzle's.
holders = {"docker-socket-proxy", "dashboard-socket-proxy", "homepage", "dozzle-socket-proxy", "dozzle"}
held = holders | {services[n].get("container_name") for n in holders if n in services} - {None}
for name, s in sorted(services.items()):
    taken = [ref for ref in s.get("volumes_from") or []
             if (ref.split(":")[1] if ref.startswith("container:") else ref.split(":")[0]) in held]
    if taken:
        problems.append("%s takes the mounts of %s by volumes_from, and with them Podman's socket, the dashboard's "
                        "or Dozzle's, which the socket proxies, homepage and dozzle alone may hold (AGENTS.md "
                        "invariant 1)"
                        % (name, ", ".join(taken)))
if proxy is None:
    problems.append("no dashboard-socket-proxy serves the admin dashboard's container list")
else:
    if proxy.get("image") != main.get("image"):
        problems.append("dashboard-socket-proxy runs %s, not docker-socket-proxy's %s, whose HAProxy the policy was "
                        "read against" % (proxy.get("image"), main.get("image")))
    if proxy.get("network_mode") != "none" or proxy.get("networks") or proxy.get("ports"):
        problems.append("dashboard-socket-proxy has a network or a port. network_mode none leaves it its socket alone")
    if proxy.get("read_only") is not True or "ALL" not in [str(c).upper() for c in proxy.get("cap_drop") or []] \
            or proxy.get("cap_add") or proxy.get("privileged") \
            or "no-new-privileges:true" not in (proxy.get("security_opt") or []):
        problems.append("dashboard-socket-proxy is not read-only with every capability dropped and no-new-privileges")
    mounts = proxy.get("volumes") or []
    by_target = {v.get("target"): v for v in mounts}
    sock = by_target.get("/var/run/docker.sock") or {}
    cfg = by_target.get("/usr/local/etc/haproxy/haproxy.cfg.template") or {}
    vols = [v for v in mounts if v.get("type") == "volume"]
    if sock.get("type") != "bind" or sock.get("source") != "/run/podman/podman.sock" or not sock.get("read_only"):
        problems.append("dashboard-socket-proxy does not mount Podman's API socket, /run/podman/podman.sock, read-only at /var/run/docker.sock")
    if cfg.get("type") != "bind" or os.path.realpath(cfg.get("source") or "") != cfg_path or not cfg.get("read_only"):
        problems.append("dashboard-socket-proxy does not mount config/static/socket-proxy/dashboard.cfg read-only as "
                        "its template, so it runs upstream's, which serves every container's environment")
    if len(vols) != 1 or vols[0].get("read_only") or len(mounts) != 3:
        problems.append("dashboard-socket-proxy mounts %s: Podman's socket, its configuration and its own socket's "
                        "volume are all it needs" % ", ".join(str(v.get("target")) for v in mounts))
    else:
        key, socket_dir = vols[0]["source"], vols[0]["target"]
        # By the volume's name, not its key: another key can name the same one.
        volname = {k: (v or {}).get("name") or k for k, v in (model.get("volumes") or {}).items()}
        sharers = sorted(name for name, s in services.items() for v in s.get("volumes") or []
                         if v.get("type") == "volume" and volname.get(v.get("source"), v.get("source")) ==
                         volname.get(key, key))
        if sharers != ["dashboard-socket-proxy", "homepage"]:
            problems.append("%s mount the dashboard's socket volume, which homepage and dashboard-socket-proxy alone "
                            "may: whoever mounts it reads Podman's API" % ", ".join(sharers))
        hm = [v for v in home.get("volumes") or [] if v.get("type") == "volume" and
              volname.get(v.get("source"), v.get("source")) == volname.get(key, key)]
        if len(hm) == 1 and hm[0].get("read_only"):
            home_dir = hm[0]["target"]
        else:
            problems.append("homepage does not mount the dashboard's socket volume read-only")
        # Read as the socket proxy's template is above: HAProxy splits at \n
        # alone and ends a line at a \r as at a #, so `#\r http-request deny`
        # was a comment to HAProxy, which then served everything, and a rule
        # to a check splitting lines as Python does (observed on 3.4.2).
        try:
            raw = open(cfg_path, "rb").read().split(b"\n")
        except OSError as exc:
            raw = []
            problems.append("config/static/socket-proxy/dashboard.cfg cannot be read: %s" % exc)
        stray = [n for n, l in enumerate(raw, 1) if re.search(rb"[^\t -~]", l)]
        if stray:
            problems.append("config/static/socket-proxy/dashboard.cfg holds a byte other than printable ASCII, a tab "
                            "or a newline on line %s%s, which HAProxy may read otherwise than this check, so what it "
                            "serves is unverified" % (", ".join(map(str, stray[:5])),
                                                      " and %d more" % (len(stray) - 5) if len(stray) > 5 else ""))
        lines = [l.strip() for l in (r.decode("ascii", "replace") for r in raw)
                 if l.strip() and not l.strip().startswith("#")]
        want = [l.replace("{socket}", socket_dir.rstrip("/") + "/docker.sock") for l in POLICY]
        if raw and lines != want:
            n = next((i for i, (a, b) in enumerate(zip(lines, want)) if a != b), min(len(lines), len(want)))
            problems.append("config/static/socket-proxy/dashboard.cfg is not the policy validate.sh holds: line %d "
                            "of its directives is %r, not %r" % (n + 1, lines[n] if n < len(lines) else "missing",
                                                                 want[n] if n < len(want) else "nothing"))


def load(name):
    try:
        return yaml.safe_load(open(os.path.join(tree, name)))
    except (OSError, yaml.YAMLError):
        return None


servers = load("docker.yaml")
server = None
if not isinstance(servers, dict) or len(servers) != 1:
    problems.append("homepage/docker.yaml names %s Docker hosts, not dashboard-socket-proxy's socket alone"
                    % (len(servers) if isinstance(servers, dict) else "no"))
else:
    (server, spec), = servers.items()
    if home_dir and spec != {"socket": home_dir.rstrip("/") + "/docker.sock"}:
        problems.append("homepage/docker.yaml's %s is %s, not {socket: %s/docker.sock}, dashboard-socket-proxy's "
                        "socket as homepage mounts it" % (server, json.dumps(spec), home_dir.rstrip("/")))

shown = {}
groups = load("services.yaml") or []
for group in groups if isinstance(groups, list) else []:
    for gname, entries in group.items() if isinstance(group, dict) else []:
        for entry in entries or []:
            for name, tile in entry.items() if isinstance(entry, dict) else []:
                tile = tile if isinstance(tile, dict) else {}
                if gname != "Containers":
                    if "container" in tile or "server" in tile:
                        problems.append("homepage tile %s in %s shows a container: Containers alone does"
                                        % (name, gname))
                    continue
                extra = sorted(set(tile) - {"description", "server", "container"})
                if extra or not tile.get("container") or tile.get("server") != server:
                    problems.append("homepage tile %s in Containers is not a description, server %s and a container "
                                    "alone%s" % (name, server, ": it has " + ", ".join(extra) if extra else ""))
                if tile.get("container") in shown:
                    problems.append("container %s has two tiles, %s and %s" % (tile.get("container"),
                                                                              shown[tile["container"]], name))
                shown.setdefault(tile.get("container"), name)

# Kept running: restart always, unless-stopped or on-failure. config-render and
# the standby sync run and exit, and have no state to show.
running, labelled = {}, 0
for name, s in sorted(services.items()):
    if not str(s.get("restart") or "no").startswith(("always", "unless-stopped", "on-failure")):
        continue
    cname = s.get("container_name") or name
    marks = {k: str(v) for k, v in (s.get("labels") or {}).items() if k.startswith("homepage.")}
    if s.get("profiles"):
        labelled += 1
        if marks.get("homepage.group") != "Containers" or marks.get("homepage.name") != name \
                or not marks.get("homepage.description") \
                or set(marks) - {"homepage.group", "homepage.name", "homepage.description", "homepage.weight"}:
            problems.append("%s runs only with its profile, so its tile comes from its own labels, and they are not "
                            "homepage.group Containers, homepage.name %s and a homepage.description, with "
                            "homepage.weight at most" % (name, name))
        if cname in shown:
            problems.append("homepage tile %s shows %s, which exists only with its profile: it would read not found "
                            "the rest of the time" % (shown[cname], cname))
        continue
    running[cname] = name
    if marks:
        problems.append("%s carries %s: an unprofiled container's tile is declared in config/templates/homepage"
                        % (name, ", ".join(sorted(marks))))
    if cname not in shown:
        problems.append("no tile in Containers shows %s (%s), which the stacks keep running" % (name, cname))
    elif shown[cname] != name:
        problems.append("the tile showing %s is named %s, not its service, %s" % (cname, shown[cname], name))
for cname, tile in sorted(shown.items()):
    if cname not in running and not any((s.get("container_name") or n) == cname and s.get("profiles")
                                        for n, s in services.items()):
        problems.append("homepage tile %s shows %s, which the stacks do not keep running" % (tile, cname))
print("\n".join("FAIL " + p for p in problems) if problems else "OK %d %d" % (len(running), labelled))
DASHBOARDPY
)" || dashboard_rc=$?
  case "${dashboard_rc}:${dashboard}" in
    0:OK*)
      read -r _ shown_count labelled_count <<<"${dashboard}"
      pass "only the three socket proxies mount Podman's socket. The admin dashboard reads Podman's API through dashboard-socket-proxy alone, with no network, on the policy held here: the container list and one-shot stats, and each of the ${shown_count} containers the stacks keep running has its tile, ${labelled_count} more by its own labels while its profile is on" ;;
    0:UNREADABLE*) bad "could not read every service from the stacks' model: the dashboard's container view is unverified, not passed" ;;
    0:*FAIL*)
      while IFS= read -r line; do
        [[ "${line}" == FAIL* ]] && bad "dashboard: ${line#FAIL }"
      done <<<"${dashboard}" ;;
    *) bad "the dashboard check did not run to completion: unverified, not passed:"
       printf '%s\n' "${dashboard}" | sed 's/^/      /' ;;
  esac
else
  note "PyYAML absent: the admin dashboard's container view and list NOT checked"
fi

# ---------------------------------------------------------------------------
# Dozzle, kept apart. It asks no one to sign in, so whoever reaches its port
# reads every container's logs here and through its agents, and pushes rules its
# agents run. So it is on gw_logs, internal, with Traefik, whose route reaches
# it, and Uptime Kuma, whose monitor does, and on gw_dozzle alone, whose traffic
# gateway.nft narrows to the VMs on 7007 and 2375, and it reads Podman's API
# through dozzle-socket-proxy alone, over a Unix socket on a volume the two of
# them alone mount, on the policy below, line for line, comments aside, read as
# the dashboard's is. Every profile is read, or a profiled service could join
# either network unseen. The stacks' model is JSON, so PyYAML is not needed.
# ---------------------------------------------------------------------------
if command -v python3 >/dev/null; then
  dozzlenet_rc=0
  dozzlenet="$(python3 - "${RENDERED}/.compose-all.json" "${ROOT}" 2>&1 <<'DOZZLENETPY'
import json, os, re, sys

compose, root = sys.argv[1:3]
try:
    model = json.load(open(compose))
    services = model["services"]
except (OSError, ValueError, KeyError):
    sys.exit(print("UNREADABLE"))
problems = []
named = {k: (v or {}).get("name") or k for k, v in (model.get("networks") or {}).items()}
volname = {k: (v or {}).get("name") or k for k, v in (model.get("volumes") or {}).items()}
members = {}
for name, svc in services.items():
    for key in svc.get("networks") or {}:
        members.setdefault(named.get(key, key), set()).add(name)
# A service in another's network namespace is on that one's networks as well.
joined = {"dozzle", "traefik", "uptime-kuma"}
joined |= {(services.get(n) or {}).get("container_name") for n in list(joined)} - {None}
for name, svc in sorted(services.items()):
    kind, _, target = str(svc.get("network_mode") or "").partition(":")
    if kind in ("service", "container") and target in joined:
        problems.append("%s takes %s's network namespace (network_mode %s:%s), and with it every network %s is on, "
                        "gw_logs among them" % (name, target, kind, target, target))
for net, want, why in (
        ("gw_logs", {"traefik", "uptime-kuma", "dozzle"}, "whoever else is on it reaches Dozzle, which asks no one to "
                                                         "sign in"),
        ("gw_dozzle", {"dozzle"}, "gateway.nft lets it reach the VMs on 7007 and 2375, and whoever shares it reaches "
                                  "Dozzle"),
        ("gw_socket", {"docker-socket-proxy", "vector"}, "whoever else is on it reads every container's environment "
                                                         "and logs")):
    have = members.get(net, set())
    if have != want:
        problems.append("%s holds %s, not %s alone: %s" % (net, ", ".join(sorted(have)) or "nothing",
                                                           ", ".join(sorted(want)), why))
for name, svc in sorted(services.items()):
    dead = sorted(k for k in svc.get("labels") or {} if k.startswith("traefik."))
    if dead:
        problems.append("%s carries %s: Traefik takes its routes from files alone, so the label makes none"
                        % (name, ", ".join(dead)))
prep = open(os.path.join(root, "scripts/host-prep.sh")).read()
block = re.search(r"^NETWORKS=\((.*?)^\)", prep, re.S | re.M)
rows = {r[0]: r for r in (l.strip().strip('"').split("|") for l in (block.group(1).splitlines() if block else []))
        if len(r) == 5}
for net, internal, why in (("gw_logs", "true", "internal, so it is no one's way out and no default route"),
                           ("gw_dozzle", "false", "not internal, or Dozzle dials no agent")):
    if net not in rows:
        problems.append("host-prep.sh creates no %s" % net)
    elif rows[net][3] != internal:
        problems.append("host-prep.sh makes %s with internal %s: it must be %s" % (net, rows[net][3], why))
dozzle, proxy = services.get("dozzle") or {}, services.get("dozzle-socket-proxy")
main = services.get("docker-socket-proxy") or {}
others = sorted(named.get(k, k) for k in dozzle.get("networks") or {} if named.get(k, k) not in ("gw_logs", "gw_dozzle"))
if others or dozzle.get("network_mode"):
    problems.append("dozzle is on %s as well: every container there reaches it"
                    % ", ".join(others or [str(dozzle.get("network_mode"))]))
if (dozzle.get("environment") or {}).get("DOCKER_HOST") != "unix:///run/dozzle/docker.sock":
    problems.append("dozzle's DOCKER_HOST is %r, not unix:///run/dozzle/docker.sock, dozzle-socket-proxy's socket"
                    % (dozzle.get("environment") or {}).get("DOCKER_HOST"))
POLICY = [
    "global", "uid 0", "log stdout format raw daemon warning", "maxconn 4000",
    "defaults", "mode http", "log global", "option httplog", "option dontlognull", "timeout connect 5s",
    "timeout client 10m", "timeout server 10m", "timeout http-request 10s",
    "frontend dozzle", "bind {socket} mode 600",
    "acl get method GET", "acl ping method HEAD GET",
    r"acl ping_path path -m reg ^(/v[0-9]+\.[0-9]+)?/_ping$",
    r"acl daemon path -m reg ^(/v[0-9]+\.[0-9]+)?/(version|info)$",
    r"acl events path -m reg ^(/v[0-9]+\.[0-9]+)?/events$",
    r"acl list path -m reg ^(/v[0-9]+\.[0-9]+)?/containers/json$",
    r"acl one path -m reg ^(/v[0-9]+\.[0-9]+)?/containers/[A-Za-z0-9][A-Za-z0-9_.-]*/(json|logs|stats)$",
    "http-request allow if ping ping_path", "http-request allow if get daemon", "http-request allow if get events",
    "http-request allow if get list", "http-request allow if get one", "http-request deny",
    "use_backend events if events", "default_backend docker",
    "backend docker", "server docker /var/run/docker.sock",
    "backend events", "timeout server 1d", "server docker /var/run/docker.sock",
]
cfg_path = os.path.realpath(os.path.join(root, "config/static/socket-proxy/dozzle.cfg"))
if proxy is None:
    problems.append("no dozzle-socket-proxy serves Dozzle's view of the containers")
else:
    if proxy.get("image") != main.get("image"):
        problems.append("dozzle-socket-proxy runs %s, not docker-socket-proxy's %s, whose HAProxy the policy was read "
                        "against" % (proxy.get("image"), main.get("image")))
    if proxy.get("network_mode") != "none" or proxy.get("networks") or proxy.get("ports"):
        problems.append("dozzle-socket-proxy has a network or a port. network_mode none leaves it its socket alone")
    if proxy.get("read_only") is not True or "ALL" not in [str(c).upper() for c in proxy.get("cap_drop") or []] \
            or proxy.get("cap_add") or proxy.get("privileged") \
            or "no-new-privileges:true" not in (proxy.get("security_opt") or []):
        problems.append("dozzle-socket-proxy is not read-only with every capability dropped and no-new-privileges")
    mounts = proxy.get("volumes") or []
    by_target = {v.get("target"): v for v in mounts}
    sock = by_target.get("/var/run/docker.sock") or {}
    cfg = by_target.get("/usr/local/etc/haproxy/haproxy.cfg.template") or {}
    vols = [v for v in mounts if v.get("type") == "volume"]
    if sock.get("type") != "bind" or sock.get("source") != "/run/podman/podman.sock" or not sock.get("read_only"):
        problems.append("dozzle-socket-proxy does not mount Podman's API socket, /run/podman/podman.sock, read-only at /var/run/docker.sock")
    if cfg.get("type") != "bind" or os.path.realpath(cfg.get("source") or "") != cfg_path or not cfg.get("read_only"):
        problems.append("dozzle-socket-proxy does not mount config/static/socket-proxy/dozzle.cfg read-only as its "
                        "template, so it runs upstream's, which serves Dozzle every write")
    if len(vols) != 1 or vols[0].get("read_only") or len(mounts) != 3:
        problems.append("dozzle-socket-proxy mounts %s: Podman's socket, its configuration and its own socket's "
                        "volume are all it needs" % ", ".join(str(v.get("target")) for v in mounts))
    else:
        key, socket_dir = vols[0]["source"], vols[0]["target"]
        # By the volume's name, not its key: another key can name the same one.
        sharers = sorted(name for name, svc in services.items() for v in svc.get("volumes") or []
                         if v.get("type") == "volume" and volname.get(v.get("source"), v.get("source")) ==
                         volname.get(key, key))
        if sharers != ["dozzle", "dozzle-socket-proxy"]:
            problems.append("%s mount Dozzle's socket volume, which dozzle and dozzle-socket-proxy alone may: "
                            "whoever mounts it reads Podman's API" % ", ".join(sharers))
        dm = [v for v in dozzle.get("volumes") or [] if v.get("type") == "volume" and
              volname.get(v.get("source"), v.get("source")) == volname.get(key, key)]
        if len(dm) != 1 or not dm[0].get("read_only") or dm[0].get("target") != "/run/dozzle":
            problems.append("dozzle does not mount Dozzle's socket volume read-only at /run/dozzle, where its "
                            "DOCKER_HOST looks")
        try:
            raw = open(cfg_path, "rb").read().split(b"\n")
        except OSError as exc:
            raw = []
            problems.append("config/static/socket-proxy/dozzle.cfg cannot be read: %s" % exc)
        stray = [n for n, l in enumerate(raw, 1) if re.search(rb"[^\t -~]", l)]
        if stray:
            problems.append("config/static/socket-proxy/dozzle.cfg holds a byte other than printable ASCII, a tab or "
                            "a newline on line %s%s, which HAProxy may read otherwise than this check, so what it "
                            "serves is unverified" % (", ".join(map(str, stray[:5])),
                                                      " and %d more" % (len(stray) - 5) if len(stray) > 5 else ""))
        lines = [l.strip() for l in (r.decode("ascii", "replace") for r in raw)
                 if l.strip() and not l.strip().startswith("#")]
        want = [l.replace("{socket}", socket_dir.rstrip("/") + "/docker.sock") for l in POLICY]
        if raw and lines != want:
            n = next((i for i, (a, b) in enumerate(zip(lines, want)) if a != b), min(len(lines), len(want)))
            problems.append("config/static/socket-proxy/dozzle.cfg is not the policy validate.sh holds: line %d of "
                            "its directives is %r, not %r" % (n + 1, lines[n] if n < len(lines) else "missing",
                                                              want[n] if n < len(want) else "nothing"))
print("\n".join("FAIL " + p for p in problems) if problems else "OK")
DOZZLENETPY
)" || dozzlenet_rc=$?
  case "${dozzlenet_rc}:${dozzlenet}" in
    0:OK) pass "Dozzle is on gw_logs, internal, with Traefik and Uptime Kuma alone, and on gw_dozzle alone, and reads Podman's API through dozzle-socket-proxy alone, with no network, on the policy held here: the list, a container's json, logs and stats, events, ping, version and info" ;;
    0:UNREADABLE*) bad "could not read every service from the stacks' model: Dozzle's networks and container view are unverified, not passed" ;;
    0:*FAIL*)
      while IFS= read -r line; do
        [[ "${line}" == FAIL* ]] && bad "Dozzle: ${line#FAIL }"
      done <<<"${dozzlenet}" ;;
    *) bad "the Dozzle network check did not run to completion: unverified, not passed:"
       printf '%s\n' "${dozzlenet}" | sed 's/^/      /' ;;
  esac
else
  note "python3 absent: Dozzle's networks and container view NOT checked"
fi

# ---------------------------------------------------------------------------
# Images built here: Traefik's with the CrowdSec plugin inside
# (images/traefik), and Uptime Kuma's with its flag font served by Kuma rather
# than asked of cdn.jsdelivr.net (images/uptime-kuma). Each is tagged
# gw-<service>:<the release its Dockerfile's upstream stage builds from>,
# never pulled, since a registry's image of that name is no one's here, and
# fetches nothing that a sha256 in its Dockerfile does not pin. Its health
# check is declared in the stack: a Podman build writes OCI's format, which
# holds none, so the image loses upstream's. Every profile is read.
# ---------------------------------------------------------------------------
if command -v python3 >/dev/null; then
  built_rc=0
  built="$(python3 - "${RENDERED}/.compose-all.json" "${ROOT}" 2>&1 <<'BUILTPY'
import json, os, re, sys

compose, root = sys.argv[1:3]
try:
    services = json.load(open(compose))["services"]
except (OSError, ValueError, KeyError):
    sys.exit(print("UNREADABLE"))
BUILT = {"traefik": "images/traefik", "uptime-kuma": "images/uptime-kuma"}
problems = []
for name in sorted(set(BUILT) - set(services)):
    problems.append("BUILT in validate.sh names %s, which no stack declares" % name)
for name, svc in sorted(services.items()):
    image = str(svc.get("image") or "")
    if name not in BUILT:
        if svc.get("build"):
            problems.append("%s is built here, and BUILT in validate.sh names no Dockerfile for it" % name)
        elif image.startswith("gw-"):
            problems.append("%s runs %s, a name no upstream registry holds, and nothing builds it" % (name, image))
        continue
    context = os.path.join(root, BUILT[name])
    try:
        dockerfile = open(os.path.join(context, "Dockerfile"), encoding="utf-8").read()
    except OSError:
        dockerfile = ""
    up = re.search(r"(?m)^FROM\s+(\S+)\s+AS\s+upstream\s*$", dockerfile)
    base = up.group(1) if up else ""
    base_ref, _, base_digest = base.partition("@")
    tag = base_ref.rpartition(":")[2]
    if not re.fullmatch(r"[a-z0-9][a-z0-9./_-]*:[^:@/]+", base_ref) or \
            not re.search(r"(?<![\d.])\d+\.\d+\.\d+(?![\d.])", tag) or not re.fullmatch(r"sha256:[0-9a-f]{64}", base_digest):
        problems.append("%s/Dockerfile's upstream stage is %s, not an exact release pinned by its digest"
                        % (BUILT[name], base or "missing"))
    elif image != "gw-%s:%s" % (name, tag):
        problems.append("%s runs %r, not gw-%s:%s, the release %s/Dockerfile builds from" % (name, image, name, tag, BUILT[name]))
    if svc.get("pull_policy") != "never":
        problems.append("%s may be pulled: gw-%s is built here, and a registry's image of that name is no one's here"
                        % (name, name))
    if os.path.realpath(str((svc.get("build") or {}).get("context") or "")) != os.path.realpath(context):
        problems.append("%s is not built from %s" % (name, BUILT[name]))
    for line in re.findall(r"(?m)^ADD\b.*$", dockerfile):
        if not re.fullmatch(r"ADD --checksum=sha256:[0-9a-f]{64} https://\S+ /\S+", line.strip()):
            problems.append("%s/Dockerfile adds a file no sha256 pins, or from no https address: %s"
                            % (BUILT[name], line.strip()[:90]))
    hc = svc.get("healthcheck") or {}
    test = hc.get("test") or []
    first = str(test[0] if isinstance(test, list) else test).upper() if test else "NONE"
    if hc.get("disable") or first == "NONE":
        problems.append("%s declares no healthcheck: a Podman build writes OCI's format, which holds none, so "
                        "gw-%s has lost the one upstream's image declares" % (name, name))
print("\n".join("FAIL " + p for p in problems) if problems else "OK")
BUILTPY
)" || built_rc=$?
  case "${built_rc}:${built}" in
    0:OK) pass "Traefik's and Uptime Kuma's images are built here from images/, each tagged with the release it builds from, never pulled, fetching only what a sha256 pins, its health check declared in the stack. No other service is built" ;;
    0:UNREADABLE*) bad "could not read every service from the stacks' model: the images built here are unverified, not passed" ;;
    0:*FAIL*)
      while IFS= read -r line; do
        [[ "${line}" == FAIL* ]] && bad "images: ${line#FAIL }"
      done <<<"${built}" ;;
    *) bad "the check of the images built here did not run to completion: unverified, not passed:"
       printf '%s\n' "${built}" | sed 's/^/      /' ;;
  esac
else
  note "python3 absent: the images built here NOT checked"
fi

# ---------------------------------------------------------------------------
# Traefik's CrowdSec plugin is in its image (images/traefik), so a start
# fetches nothing. The static configuration declares it under localPlugins,
# by a module the Dockerfile fetches against a sha256, and declares no remote
# plugin, which Traefik would ask plugins.traefik.io for at every start. A
# plugin that fails to build stops Traefik, rather than leaving every router
# that names it answering 404 (docs/decisions.md, The CrowdSec plugin is built
# into Traefik's image).
# ---------------------------------------------------------------------------
if python3 -c 'import yaml' 2>/dev/null; then
  tplugins_rc=0
  tplugins="$(python3 - "${RENDERED}/traefik/traefik.yaml" "${ROOT}/images/traefik/Dockerfile" 2>&1 <<'TPLUGINSPY'
import re, sys, yaml
try:
    exp = (yaml.safe_load(open(sys.argv[1])) or {}).get("experimental") or {}
    dockerfile = open(sys.argv[2], encoding="utf-8").read()
except (OSError, yaml.YAMLError) as exc:
    sys.exit("could not read the rendered traefik.yaml or images/traefik/Dockerfile: %s" % exc)
fetched = set(re.findall(r"(?m)^ADD --checksum=sha256:[0-9a-f]{64} "
                         r"https://plugins\.traefik\.io/public/download/(\S+)/\$\{PLUGIN_VERSION\} /\S+$", dockerfile))
if not re.search(r"(?m)^ARG PLUGIN_VERSION=v\d+\.\d+\.\d+$", dockerfile):
    sys.exit("images/traefik/Dockerfile pins no exact PLUGIN_VERSION")
problems = []
if exp.get("plugins"):
    problems.append("experimental.plugins declares %s, which Traefik fetches from plugins.traefik.io at every "
                    "start: declare it under localPlugins and fetch it in images/traefik/Dockerfile"
                    % ", ".join(sorted(exp["plugins"])))
local = exp.get("localPlugins") or {}
if "crowdsec" not in local:
    problems.append("experimental.localPlugins declares no crowdsec, which every chain naming the crowdsec middleware needs")
for name, desc in sorted(local.items()):
    module = str((desc or {}).get("moduleName") or "")
    if module not in fetched:
        problems.append("localPlugins.%s names %s, which images/traefik/Dockerfile does not fetch"
                        % (name, module or "no module"))
if exp.get("abortOnPluginFailure") is not True:
    problems.append("abortOnPluginFailure is not true, so a plugin that fails to build leaves every router "
                    "that names it answering 404 while Traefik runs")
print("\n".join("FAIL " + p for p in problems) if problems else "OK")
TPLUGINSPY
)" || tplugins_rc=$?
  case "${tplugins_rc}:${tplugins}" in
    0:OK) pass "Traefik's CrowdSec plugin is a local plugin in its image, fetched by images/traefik/Dockerfile against a sha256, so a start fetches nothing, and a plugin that fails to build stops Traefik" ;;
    0:*FAIL*)
      while IFS= read -r line; do
        [[ "${line}" == FAIL* ]] && bad "Traefik's plugins: ${line#FAIL }"
      done <<<"${tplugins}" ;;
    *) bad "the check of Traefik's plugins did not run to completion: unverified, not passed:"
       printf '%s\n' "${tplugins}" | sed 's/^/      /' ;;
  esac
else
  note "PyYAML absent: Traefik's plugins NOT checked"
fi

# ---------------------------------------------------------------------------
# Every timer schedule.sh writes names TZ's zone, and systemd refuses one
# whose zone it cannot read, so systemd's own parser judges TZ.
# ---------------------------------------------------------------------------
if [[ -n "${TZ:-}" ]]; then
  if ! command -v systemd-analyze >/dev/null; then
    note "TZ NOT checked as a zone: systemd-analyze is not installed here"
  elif systemd-analyze calendar "daily ${TZ}" >/dev/null 2>&1; then
    pass "TZ=${TZ} is a zone systemd reads, which every timer here names"
  else
    bad "TZ=${TZ} is not a zone systemd reads, and every timer schedule.sh writes names it: pick one from timedatectl list-timezones"
  fi
fi

# ---------------------------------------------------------------------------
# The Pi's weekly reboot is a day and a time systemd reads, and keeps clear of
# the router's own. One set from 45 minutes before the router's could be held
# its 30 minutes and then boot as the router goes down, which the Pi has not
# been seen to survive (docs/gaps.md, 54). For 30 minutes after it the router
# may still be bringing its WAN up (docs/decisions.md, The Pi reboots once a
# week, after the router).
# ---------------------------------------------------------------------------
week_minute() {
  local days=(Mon Tue Wed Thu Fri Sat Sun) i
  [[ "$1" =~ ^(Mon|Tue|Wed|Thu|Fri|Sat|Sun)\ ([01][0-9]|2[0-3]):([0-5][0-9])$ ]] || return 1
  for i in "${!days[@]}"; do [[ "${days[i]}" == "${BASH_REMATCH[1]}" ]] && break; done
  echo $(( i * 1440 + 10#${BASH_REMATCH[2]} * 60 + 10#${BASH_REMATCH[3]} ))
}
for key in "${left_out[@]}"; do
  note "${key} is not in .env, so it takes .env.example's ${!key}: add the line to choose it"
done
router_at=""
if [[ -n "${ROUTER_REBOOT}" ]] && ! router_at="$(week_minute "${ROUTER_REBOOT}")"; then
  bad "ROUTER_REBOOT=${ROUTER_REBOOT} is not a day and a time, as Sun 04:00, nor empty for none, so WEEKLY_REBOOT cannot be held clear of it"
fi
if [[ -z "${WEEKLY_REBOOT}" ]]; then
  note "WEEKLY_REBOOT is empty, so the Pi reboots only when HOST_REBOOT_TIME or a person reboots it"
elif ! pi_at="$(week_minute "${WEEKLY_REBOOT}")"; then
  bad "WEEKLY_REBOOT=${WEEKLY_REBOOT} is not a day and a time, as Sun 04:45, nor empty for none"
elif command -v systemd-analyze >/dev/null && [[ -n "${TZ:-}" ]] &&
     ! systemd-analyze calendar "${WEEKLY_REBOOT} ${TZ}" >/dev/null 2>&1; then
  bad "WEEKLY_REBOOT=${WEEKLY_REBOOT} in TZ=${TZ} is not a time systemd reads, which gateway-reboot.timer needs"
elif [[ -z "${ROUTER_REBOOT}" ]]; then
  pass "WEEKLY_REBOOT=${WEEKLY_REBOOT} is a day and a time, and ROUTER_REBOOT is empty, so there is no router reboot to keep clear of"
elif [[ -z "${router_at}" ]]; then
  :
elif (( (gap = (pi_at - router_at + 10080) % 10080) < 30 || gap > 10080 - 45 )); then
  bad "WEEKLY_REBOOT=${WEEKLY_REBOOT} is within 45 minutes before or 30 after the router's reboot, ROUTER_REBOOT=${ROUTER_REBOOT}: a Pi that boots while the router is down starts CrowdSec without the internet"
else
  pass "WEEKLY_REBOOT=${WEEKLY_REBOOT} keeps clear of the router's reboot, ROUTER_REBOOT=${ROUTER_REBOOT}"
fi

# ---------------------------------------------------------------------------
# OnFailure= belongs in [Unit]. Placed in [Service] systemd warns once and
# carries on: `systemd-analyze verify` prints "Unknown key name 'OnFailure' in
# section 'Service', ignoring." and still exits 0, so a misplaced line looks
# installed and alerts about nothing. systemd will not catch this. This does.
# ---------------------------------------------------------------------------
if ! onfail="$(python3 - scripts/schedule.sh 2>&1 <<'ONFAILPY'
import re, sys

text = open(sys.argv[1]).read()
problems, alerting = [], 0
# Each unit is written by a heredoc. Walk them and track the current section.
for body in re.findall(r"<<'?[A-Z]+'?\n(.*?)\n[A-Z]+\n", text, re.S):
    if "OnFailure" not in body and "${ONFAILURE}" not in body:
        continue
    alerting += 1
    section = None
    for line in body.splitlines():
        line = line.strip()
        if line.startswith("[") and line.endswith("]"):
            section = line
        elif (line.startswith("OnFailure=") or line == "${ONFAILURE}") and section != "[Unit]":
            problems.append("OnFailure appears in %s, where systemd ignores it" % (section or "no section"))
if not alerting:
    problems.append("found no unit with OnFailure= in schedule.sh: the pattern this check reads has changed")
print("\n".join(problems + ["DONE"]))
ONFAILPY
)" || [[ "${onfail}" != *DONE ]]; then
  bad "the OnFailure= placement check did not run to completion: unverified, not passed:"
  printf '%s\n' "${onfail}" | sed 's/^/      /' | head -n 20
elif [[ -z "${onfail%DONE}" ]]; then
  pass "every OnFailure= schedule.sh writes is in [Unit]"
else
  bad "an OnFailure= would be silently ignored:"
  printf '%s\n' "${onfail%DONE}" | sed '/^$/d;s/^/      /'
fi

# ---------------------------------------------------------------------------
# adguardhome-sync exits 0 on every sync error, so standby-sync.sh judges the
# run from its log, and that judgement is all that stands between a failed sync
# and a unit reporting success. It is exercised here against canned logs, each
# bad one a copy of the good one with exactly one defect.
# ---------------------------------------------------------------------------
SYNCSH=scripts/standby-sync.sh
if [[ ! -f "${SYNCSH}" ]]; then
  note "standby-sync.sh's log verdict NOT checked: ${SYNCSH} does not exist"
elif [[ ! -x "${SYNCSH}" ]]; then
  bad "${SYNCSH} is not executable: gateway-standby-sync.service cannot run it"
elif ((INSTALL == 0)); then
  logs="${RENDERED}/synclogs"
  mkdir -p "${logs}"
  at='"ts":"2026-09-26T09:07:02.114+1000","logger":"sync"'
  pair='"from":"adguardhome:3000","to":"192.0.2.3:3443"'
  opening=(
    "{\"level\":\"INFO\",${at},\"caller\":\"sync/sync.go:40\",\"msg\":\"AdGuardHome sync\",\"version\":\"0.9.6\"}"
    "{\"level\":\"INFO\",${at},\"caller\":\"sync/sync.go:229\",\"msg\":\"Connected to origin\",\"from\":\"adguardhome:3000\",\"version\":\"v0.107.79\"}"
    "{\"level\":\"INFO\",${at},\"caller\":\"sync/sync.go:341\",\"msg\":\"Start sync\",${pair}}"
    "{\"level\":\"INFO\",${at},\"caller\":\"sync/sync.go:362\",\"msg\":\"Connected to replica\",${pair},\"version\":\"v0.107.79\"}"
  )
  done_line="{\"level\":\"INFO\",${at},\"caller\":\"sync/sync.go:351\",\"msg\":\"Sync done\",${pair},\"duration\":\"0.79s\"}"
  printf '%s\n' "${opening[@]}" "${done_line}" >"${logs}/good.log"
  printf '%s\n' "${opening[@]}" \
    "{\"level\":\"ERROR\",${at},\"caller\":\"sync/sync.go:393\",\"msg\":\"Error syncing DNS rewrites\",${pair},\"error\":\"401 Unauthorized\"}" \
    "${done_line}" >"${logs}/error.log"
  printf '%s\n' "${opening[@]}" >"${logs}/nodone.log"
  printf '%s\n' "${opening[@]}" \
    "{\"level\":\"WARN\",${at},\"caller\":\"sync/sync.go:373\",\"msg\":\"Versions do not match\",${pair},\"originVersion\":\"v0.107.79\",\"replicaVersion\":\"v0.107.78\"}" \
    "${done_line}" >"${logs}/version.log"

  verdicts=""
  for want in error:1 nodone:1 version:1 good:0; do
    timeout 30 "./${SYNCSH}" --check-log "${logs}/${want%%:*}.log" </dev/null >/dev/null 2>&1
    got=$?
    [[ "${got}" == "${want##*:}" ]] || verdicts+="${want%%:*} log exited ${got}, expected ${want##*:}. "
  done
  if [[ -z "${verdicts}" ]]; then
    pass "standby-sync.sh fails an ERROR line, a missing 'Sync done' and a version mismatch, and passes a clean run"
  else
    bad "standby-sync.sh --check-log misjudges a sync log, so its unit cannot be trusted to fail:"
    printf '      %s\n' "${verdicts% }"
  fi
fi

# ---------------------------------------------------------------------------
# The Pi's own ntfy, and the URLs that reach it (docs/decisions.md, Alerts go
# to the Pi's own ntfy). Both passwords are needed at its every start, as the
# files secret-files.sh writes, and make ntfy makes them. A URL to it signs
# in as estate, in its user part, by NTFY_PASSWORD, at its own topic: a
# password left from before a change is refused, and its alerts go nowhere.
# Every URL is https: elsewhere an ntfy topic is the password, and a token in
# a query string is one too. Over http either is readable by anything on the
# path, and the alert exists precisely for moments when the network is not
# behaving. A credential in a query is refused even so: Traefik's access log
# keeps the query whole, and another service's may too.
# ---------------------------------------------------------------------------
if ! ntfy_out="$(DOMAIN="${DOMAIN:-}" NTFY_PASSWORD="${NTFY_PASSWORD:-}" \
                 NTFY_READER_PASSWORD="${NTFY_READER_PASSWORD:-}" NTFY_UPSTREAM="${NTFY_UPSTREAM:-}" \
                 ALERT_URL="${ALERT_URL:-}" HOUSEHOLD_ALERT_URL="${HOUSEHOLD_ALERT_URL:-}" \
                 python3 -I - 2>&1 <<'NTFYPY'
import os, re, urllib.parse

env = os.environ
host = "ntfy." + env.get("DOMAIN", "")
for key in ("NTFY_PASSWORD", "NTFY_READER_PASSWORD"):
    value = env.get(key, "")
    if not value:
        print("FAIL|%s is empty, and ntfy cannot start without it: make ntfy makes it" % key)
    elif not re.fullmatch(r"[A-Za-z0-9]{16,128}", value):
        print("FAIL|%s is not 16 to 128 letters and digits, the only characters a URL carries as they are" % key)
if env.get("NTFY_PASSWORD") and env["NTFY_PASSWORD"] == env.get("NTFY_READER_PASSWORD"):
    print("FAIL|NTFY_PASSWORD and NTFY_READER_PASSWORD are the same, so every phone could publish as the estate")
upstream = env.get("NTFY_UPSTREAM", "")
if not upstream:
    print("note|NTFY_UPSTREAM is empty: no iPhone is woken for a message, and one shows it only when its app is opened")
elif not re.fullmatch(r"https://[A-Za-z0-9.-]+(:[0-9]{1,5})?/?", upstream):
    print("FAIL|NTFY_UPSTREAM is not an https server's root, such as https://ntfy.sh")
for key, topic in (("ALERT_URL", "alerts"), ("HOUSEHOLD_ALERT_URL", "household")):
    value = env.get(key, "")
    if not value:
        if key == "ALERT_URL":
            print("note|ALERT_URL unset: a failed backup, drill, smoke test, off-box push, standby sync or heartbeat"
                  " tells nobody. make ntfy points it at the Pi's own ntfy")
        continue
    if not value.startswith("https://"):
        print("FAIL|%s is not https: it carries a password, a topic or a token, which would be sent in clear" % key)
        continue
    url = urllib.parse.urlsplit(value)
    if re.search(r"(^|&)(auth|authorization|token|access_token)=", url.query, re.I):
        print("FAIL|%s carries a credential in its query, which an access log keeps whole: put it in the URL's"
              " user part, which a client sends as a header" % key)
    elif url.hostname == host:
        if (url.username, url.password, url.path, url.query, url.fragment) != ("estate", env.get("NTFY_PASSWORD"), "/" + topic, "", "") \
                or url.port not in (None, 443):
            print("FAIL|%s is the Pi's ntfy, but not https://estate:<NTFY_PASSWORD>@%s/%s, so ntfy refuses it or"
                  " files it under another topic: empty it, then make ntfy" % (key, host, topic))
        else:
            print("OK|%s is the Pi's own ntfy, its %s topic, as estate" % (key, topic))
    else:
        print("note|%s is another service's, so what it is sent leaves the house: empty it, then make ntfy, to keep"
              " it on the Pi" % key)
NTFYPY
)"; then
  bad "the ntfy settings could not be read: ${ntfy_out}"
else
  while IFS='|' read -r level message; do
    case "${level}" in
      OK) pass "${message}" ;;
      FAIL) bad "${message}" ;;
      note) note "${message}" ;;
    esac
  done <<<"${ntfy_out}"
fi

# ---------------------------------------------------------------------------
# HEARTBEAT_URL is a healthchecks ping URL, and the UUID or ping key in it is
# the credential: anyone holding it can report this Pi healthy. heartbeat.sh
# adds /fail and /log to it, so it must end at the check itself
# (healthchecks v4.4 hc/api/urls.py), and hands it to curl's config on stdin
# inside quotes, where a quote or '#' in the host sends every ping to the
# server's root instead. An '@' is refused only before the path, where it
# would make what follows it the host. In the path curl sends it as path.
#
# It is the one alert that does not depend on this house, so its host must not
# be in it: a name under DOMAIN is answered by AdGuard's rewrite with the Pi,
# and an address on LAN_SUBNET, DMZ_SUBNET or DOCKER_SUBNET goes down with the
# power and the WAN the check is there to watch. A name in some other zone that
# resolves into the house cannot be told from here (docs/01-install.md).
# ---------------------------------------------------------------------------
heartbeat_shape='^https://[^/?#@[:space:]"\]+(/[^/?#[:space:]"\]+)+/?$'
heartbeat_home=""
if [[ "${HEARTBEAT_URL:-}" =~ ${heartbeat_shape} ]]; then
  heartbeat_home="$(HEARTBEAT_URL="${HEARTBEAT_URL}" DOMAIN="${DOMAIN:-}" PI_LAN_IP="${PI_LAN_IP:-}" \
                    STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" DNS_VIP="${DNS_VIP:-}" LAN_SUBNET="${LAN_SUBNET:-}" \
                    DMZ_SUBNET="${DMZ_SUBNET:-}" DOCKER_SUBNET="${DOCKER_SUBNET:-}" \
                    python3 - 2>/dev/null <<'HOMEPY'
import ipaddress, os, urllib.parse

env = os.environ
host = (urllib.parse.urlsplit(env["HEARTBEAT_URL"]).hostname or "").rstrip(".")
domain = env.get("DOMAIN", "").lower().rstrip(".")
try:
    addr = ipaddress.ip_address(host)
except ValueError:
    addr = None

def inside():
    for name in ("PI_LAN_IP", "STANDBY_LAN_IP", "DNS_VIP"):
        try:
            if addr == ipaddress.ip_address(env.get(name, "")):
                return name
        except ValueError:
            pass
    for name in ("LAN_SUBNET", "DMZ_SUBNET", "DOCKER_SUBNET"):
        try:
            if addr in ipaddress.ip_network(env.get(name, ""), strict=False):
                return "on " + name
        except ValueError:
            pass
    return None

where = inside() if addr is not None else None
if not host:
    print("could not be read")
elif domain and (host == domain or host.endswith("." + domain)):
    print("%s is under DOMAIN, which AdGuard answers with the Pi's own address" % host)
elif host == "localhost" or (addr is not None and addr.is_loopback):
    print("%s is this host" % host)
elif where:
    print("%s is %s" % (host, where))
else:
    print("outside")
HOMEPY
)"
fi
# HEALTHCHECKS_API_KEY is read once, by setup's heartbeat step while
# HEARTBEAT_URL is empty (../tools/healthchecks.py). healthchecks reads a key of
# 32 characters alone, and its write API refuses a read-only one, hcr_
# (hc/api/decorators.py at v5.0.3).
hc_key_ok=0
if [[ -n "${HEALTHCHECKS_API_KEY:-}" ]]; then
  if [[ "${HEALTHCHECKS_API_KEY}" == hcr_* ]]; then
    bad "HEALTHCHECKS_API_KEY is a read-only key, which cannot make the heartbeat's check: give a read-write one"
  elif [[ ! "${HEALTHCHECKS_API_KEY}" =~ ^[A-Za-z0-9_-]{32}$ ]]; then
    bad "HEALTHCHECKS_API_KEY is not a healthchecks API key, which is 32 letters, digits, dashes and underscores"
  else
    hc_key_ok=1
    [[ -z "${HEARTBEAT_URL:-}" ]] ||
      note "HEALTHCHECKS_API_KEY goes unused while HEARTBEAT_URL is set: empty it, and revoke it in the project"
  fi
fi
if [[ -z "${HEARTBEAT_URL:-}" && -n "${HEALTHCHECKS_API_KEY:-}" ]]; then
  (( hc_key_ok == 0 )) ||
    note "HEARTBEAT_URL unset: setup's heartbeat step makes the check from HEALTHCHECKS_API_KEY, and stores it"
elif [[ -z "${HEARTBEAT_URL:-}" ]]; then
  quiet="a Pi that is off, a WAN outage and a wedged Uptime Kuma tell nobody"
  # shellcheck source=scripts/alert-url.sh
  if (source scripts/alert-url.sh && alert_url_direct); then
    quiet="a Pi that is off, a WAN outage, a wedged Uptime Kuma and a stopped ntfy tell nobody, and a phone reads of a stopped Traefik or AdGuard only once it is back"
  fi
  note "HEARTBEAT_URL unset: ${quiet} (docs/01-install.md)"
elif [[ "${HEARTBEAT_URL}" != https://* ]]; then
  bad "HEARTBEAT_URL is not https: the check's UUID would cross the internet in clear, and"
  printf '      anyone on the path could report this Pi healthy with it\n'
elif [[ ! "${HEARTBEAT_URL}" =~ ${heartbeat_shape} ]]; then
  bad "HEARTBEAT_URL is not a ping URL heartbeat.sh can extend: it needs a path with no empty segment,"
  printf "      and no query, fragment, space, quote or backslash, nor an '@' before the path (https://hc-ping.com/<uuid>)\n"
elif [[ "${HEARTBEAT_URL%/}" =~ /(fail|start|log|[0-9]+)$ ]]; then
  bad "HEARTBEAT_URL ends in /${BASH_REMATCH[1]}, a healthchecks endpoint: give the check's own URL,"
  printf '      to which heartbeat.sh adds /fail and /log itself\n'
elif [[ "${heartbeat_home}" != outside ]]; then
  bad "HEARTBEAT_URL's host ${heartbeat_home:-could not be read}: a check in the house goes"
  printf '      down with the Pi, the power and the WAN it is there to report\n'
else
  pass "HEARTBEAT_URL is an https ping URL, which gateway-heartbeat.timer pings every five minutes"
fi

# ---------------------------------------------------------------------------
# forward drops everything the gw-* bridges send to 100.64.0.0/10, the router's
# WAN side under CGNAT and a tailnet's addresses alike, and the drop stands
# (AGENTS.md §5). Uptime Kuma sends ALERT_URL's notifications, Vector ships to
# LOG_REMOTE_URL, Dozzle dials DOZZLE_REMOTE_HOSTS and DOZZLE_REMOTE_AGENTS, adguardhome-sync and Kuma
# reach the standby and DNS_VIP, and Traefik and Kuma reach the VMs, Proxmox
# and the DMZ hosts, all from those bridges: an address there fails only when
# it is first needed, and a LAN there takes every LAN host but this Pi.
# alert.sh and heartbeat.sh run on the host, which the drop does not cover, so
# HEARTBEAT_URL is not read here. An address in any form inet_aton reads is
# caught, since glibc's getaddrinfo, which Kuma's axios ends in, reads them all
# (2.39, observed), and so is an IPv6 literal mapping one: Go dials it as IPv4
# (1.24, observed), and Linux connects a dual-stack TCP socket to it over IPv4
# (v6.12 net/ipv6/tcp_ipv6.c:220-246, not observed, as no kernel here has
# IPv6). A name is not resolved, so one whose public record is in the range is
# not.
# ---------------------------------------------------------------------------
if ! cgnat="$(ALERT_URL="${ALERT_URL:-}" LOG_REMOTE_URL="${LOG_REMOTE_URL:-}" \
               DOZZLE_REMOTE_HOSTS="${DOZZLE_REMOTE_HOSTS:-}" DOZZLE_REMOTE_AGENTS="${DOZZLE_REMOTE_AGENTS:-}" \
               PROXMOX_HOST="${PROXMOX_HOST:-}" \
               DMZ_WEB_HOST="${DMZ_WEB_HOST:-}" DMZ_API_HOST="${DMZ_API_HOST:-}" \
               STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" DNS_VIP="${DNS_VIP:-}" LAN_SUBNET="${LAN_SUBNET:-}" \
               env "${vm_env[@]}" VMS="${vms[*]}" python3 - 2>&1 <<'CGNATPY'
import csv, ipaddress, os, socket, urllib.parse

env = os.environ
out = []
called = [("ALERT_URL", "Uptime Kuma's notifications", env.get("ALERT_URL", "")),
          ("LOG_REMOTE_URL", "Vector's remote sink", env.get("LOG_REMOTE_URL", ""))]
# go-arg reads each variable as one CSV record (v1.6.1 parse.go), and Dozzle
# v11.6.6 takes the URL, or an agent's host and port, before the first '|' of
# each (container/host.go, container/agent/client.go).
for entry in next(csv.reader([env.get("DOZZLE_REMOTE_HOSTS", "")]), []):
    if entry.strip():
        called.append(("DOZZLE_REMOTE_HOSTS", "Dozzle", entry.strip().split("|")[0]))
for entry in next(csv.reader([env.get("DOZZLE_REMOTE_AGENTS", "")]), []):
    if entry.strip():
        called.append(("DOZZLE_REMOTE_AGENTS", "Dozzle", "//" + entry.strip().split("|")[0]))
for name in ["PROXMOX_HOST"] + env["VMS"].split() + ["DMZ_WEB_HOST", "DMZ_API_HOST"]:
    if env.get(name):
        called.append((name, "Traefik's route and Kuma's monitor", "//" + env[name]))
# REPLICA1_URL in stacks/dns.yaml, and uptime-kuma/failover.yaml.tmpl. DNS_VIP
# is forwarded while the standby holds it.
for name, who in (("STANDBY_LAN_IP", "adguardhome-sync and Kuma's monitor"), ("DNS_VIP", "Kuma's monitor")):
    if env.get(name):
        called.append((name, who, "//" + env[name]))
cgnat = ipaddress.ip_network("100.64.0.0/10")
try:
    lan = ipaddress.ip_network(env.get("LAN_SUBNET", ""), strict=False)
except ValueError:
    lan = None
if lan is not None and lan.overlaps(cgnat):
    out.append("FAIL LAN_SUBNET %s overlaps 100.64.0.0/10, which forward drops from every gw-* container, so no "
               "container reaches a LAN host but this Pi. The range is carrier-grade NAT's shared space (RFC 6598), "
               "not a LAN's, so the drop stands (AGENTS.md §5): number the LAN outside it" % lan)
for name, who, url in called:
    if not url:
        continue
    try:
        host = (urllib.parse.urlsplit(url).hostname or "").rstrip(".")
    except ValueError:
        host = ""
    if not host:
        out.append("NOTE %s holds no host this can read, so it was not checked against 100.64.0.0/10: "
                   "unverified, not passed" % name)
        continue
    try:
        addr = ipaddress.IPv4Address(socket.inet_aton(host))
    except OSError:
        try:
            addr = ipaddress.IPv6Address(host).ipv4_mapped
        except ValueError:
            if host == "ts.net" or host.endswith(".ts.net"):
                out.append("NOTE %s names %s, a Tailscale name this does not resolve: the containers ask the public "
                           "resolvers host-prep.sh gives Docker, never MagicDNS, and an answer in 100.64.0.0/10 is "
                           "dropped (AGENTS.md §5)" % (name, host))
            continue
    if addr is not None and addr in cgnat:
        out.append("FAIL %s names %s, inside 100.64.0.0/10, which forward drops from every gw-* container, so %s "
                   "would never reach it, and an exception would open that address to every container on the bridge, "
                   "so the drop stands (AGENTS.md §5): use an address outside it"
                   % (name, host if host == str(addr) else "%s (%s)" % (host, addr), who))
if not [o for o in out if o.startswith("FAIL") or o.endswith("unverified, not passed")]:
    out.append("OK   no address a container calls is in 100.64.0.0/10, which forward drops from the containers")
print("\n".join(out + ["DONE"]))
CGNATPY
  )" || [[ "${cgnat}" != *DONE ]]; then
  bad "the 100.64.0.0/10 destination check did not run to completion: unverified, not passed"
else
  while IFS= read -r line; do
    case "${line}" in
      OK*)   pass "${line#OK   }" ;;
      FAIL*) bad "${line#FAIL }" ;;
      NOTE*) note "${line#NOTE }" ;;
    esac
  done <<<"${cgnat%DONE}"
fi

# ---------------------------------------------------------------------------
# A post-quantum age recipient, checked to its checksum, as a mistyped one
# would fail only when backup.sh encrypts .env or backup-push.sh an archive
# (../tools/age_recipient.py).
# ---------------------------------------------------------------------------
if [[ -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  note "BACKUP_AGE_RECIPIENT is empty, so the backups leave .env out and the personal VM's install stops at its validate step: make age-key asks for it, or makes its key pair"
elif ! why="$(printf '%s\n' "${BACKUP_AGE_RECIPIENT}" | python3 -I "${STACK_TOOLS}/age_recipient.py")"; then
  bad "BACKUP_AGE_RECIPIENT ${why}"
  printf '      make age-key asks for another, or makes a key pair.\n'
fi

# ---------------------------------------------------------------------------
# The off-box copy is guarded on two variables, and half-configured is the
# dangerous state: schedule.sh installs nothing, so the operator believes there
# is a copy off the device and there is not. This check says which half is
# missing.
# ---------------------------------------------------------------------------
if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
  if [[ -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
    bad "BACKUP_OFFBOX_REMOTE is set but BACKUP_AGE_RECIPIENT is not: schedule.sh"
    printf '      installs no off-box timer, so nothing is being copied off the Pi.\n'
    printf '      A backup is entirely credentials and is never pushed in the clear.\n'
  elif [[ "${BACKUP_OFFBOX_REMOTE}" != *:* ]]; then
    # Not echoed either: 'b2,key=…' has no colon and is still the credential.
    bad "BACKUP_OFFBOX_REMOTE has no 'remote:' before its path."
    printf '      rclone wants remote:path. A bare path is a directory on this Pi,\n'
    printf '      which is the one place an off-box copy must not be.\n'
  elif [[ -z "${BACKUP_OFFBOX_REMOTE%%:*}" || "${BACKUP_OFFBOX_REMOTE%%:*}" == *[,=]* ]]; then
    # Not echoed: the value is the credential.
    bad "BACKUP_OFFBOX_REMOTE is an inline rclone connection string or carries ',key=value'"
    printf '      overrides, which put the credential in rclone'"'"'s argv, the journal and syslog.\n'
    printf '      Name a remote configured with sudo rclone config. backup-push.sh refuses this.\n'
  else
    pass "off-box backup configured: ${BACKUP_OFFBOX_REMOTE} (age-encrypted)"
  fi
else
  note "BACKUP_OFFBOX_REMOTE unset: backups survive a bad upgrade, not the SD card"
fi

# ---------------------------------------------------------------------------
# chain-admin is narrower than chain-internal, and must stay that way. Every
# consumer device on the LAN is trusted by position in five other places. The
# administrative surfaces do not have to accept it. The vacuity test is the
# point of the check: an admin-only range covering ${LAN_SUBNET} passes a
# name-only check while enforcing nothing, and the ranges are parsed the way
# Traefik parses them, not the way Python is willing to.
# ---------------------------------------------------------------------------
if python3 -c 'import yaml' 2>/dev/null; then
  if ! chains="$(LAN_SUBNET="${LAN_SUBNET}" PROXMOX_HOST="${PROXMOX_HOST}" DOMAIN="${DOMAIN}" \
                 WG_SUBNET="${WG_SUBNET:-}" WG_ADMIN_SUBNET="${WG_ADMIN_SUBNET:-}" ADMIN_SUBNET="${ADMIN_SUBNET:-}" \
                 env "${vm_env[@]}" VMS="${vms[*]}" python3 - "${TRAEFIK_MODEL}" <<'CHAINPY'
import ipaddress, json, os, re, sys

# The definitions Traefik serves: the first of each name across every file it
# loads, not whichever middlewares.yaml happens to hold.
model = json.load(open(sys.argv[1]))["http"]
mw = {k.rsplit("@", 1)[0]: v for k, v in model["middlewares"].items() if k.endswith("@file")}
out = []

def chain(name):
    return [str(m).split("@")[0] for m in ((mw.get(name) or {}).get("chain") or {}).get("middlewares", [])]

def ranges(name):
    return ((mw.get(name) or {}).get("ipallowlist") or {}).get("sourcerange") or []

# Traefik v3 parses each entry with net.ParseIP then net.ParseCIDR, so a
# decimal prefix length is the only accepted suffix and host bits are masked
# away rather than rejected. Python's ipaddress is happy with more than that,
# and every difference between the two is a rule that reads as one thing here
# and enforces another there, or fails to build the middleware at all, which
# takes every router carrying it out of service.
ACCEPTS = re.compile(r"^[0-9A-Fa-f:.]+(/[0-9]{1,3})?$")

def parse(where, raw):
    text = str(raw)
    if not ACCEPTS.match(text):
        out.append("FAIL %s range %r is a form Traefik cannot parse: a netmask or hostmask "
                   "suffix fails net.ParseCIDR, the middleware never builds, and every router "
                   "on it stops serving" % (where, text))
        return None
    try:
        net = ipaddress.ip_network(text, strict=False)
    except ValueError as exc:
        out.append("FAIL %s range %r is not a network: %s" % (where, text, exc))
        return None
    try:
        ipaddress.ip_network(text)
    except ValueError:
        out.append("FAIL %s range %r has host bits set: Traefik masks it to %s, which is wider "
                   "than it reads" % (where, text, net))
    if net.version == 6:
        mapped = net.network_address.ipv4_mapped
        if mapped is not None and net.prefixlen >= 96:
            # Go's net.IPNet.Contains normalises a v4-mapped prefix, so this
            # admits IPv4 clients however it is written.
            net = ipaddress.ip_network((mapped, net.prefixlen - 96), strict=False)
        else:
            out.append("FAIL %s range %r is IPv6, which is disabled end to end (AGENTS.md 7.2) "
                       "and is not evaluated by the checks below" % (where, text))
            return None
    return net

admin_ranges, internal_ranges = ranges("admin-only"), ranges("lan-only")
if not admin_ranges:
    out.append("FAIL admin-only is not defined, or declares no sourceRange")
if not internal_ranges:
    out.append("FAIL lan-only is not defined, or declares no sourceRange")

admin = [n for n in (parse("admin-only", r) for r in admin_ranges) if n is not None]
internal = [n for n in (parse("lan-only", r) for r in internal_ranges) if n is not None]

chain_admin, chain_internal = chain("chain-admin"), chain("chain-internal")
if not chain_admin or not chain_internal:
    out.append("FAIL chain-admin or chain-internal is missing: the check is broken, not the configuration")
if "admin-only" not in chain_admin:
    out.append("FAIL chain-admin does not use admin-only")
if "lan-only" in chain_admin:
    out.append("FAIL chain-admin still carries lan-only, so it is no narrower than chain-internal")
if "lan-only" not in chain_internal:
    out.append("FAIL chain-internal no longer uses lan-only: the household's own apps, Jellyfin for the television "
               "among them, need every LAN device and peer")
if "admin-only" in chain_internal:
    out.append("FAIL chain-internal uses admin-only, which locks the household out of its own apps")

# chain-recovery holds the tools that must work while Authentik is down, so
# they sit behind no second factor (Traefik's dashboard has no login at all)
# and answer the LAN alone: never a peer, whose key is all it would take.
recovery = chain("chain-recovery")
if not recovery:
    out.append("FAIL chain-recovery is missing: the recovery tools' routes name it")
else:
    if "home-only" not in recovery:
        out.append("FAIL chain-recovery does not carry home-only, so the recovery tools answer outside the LAN")
    if {"lan-only", "admin-only"} & set(recovery):
        out.append("FAIL chain-recovery carries %s, which admits more than the LAN, or less of it, to tools with no "
                   "second factor" % " and ".join(sorted({"lan-only", "admin-only"} & set(recovery))))
    if "authentik" in recovery:
        out.append("FAIL chain-recovery carries authentik, so the recovery tools fail while Authentik is down")

# chain-household is Homarr's: every LAN device and WireGuard peer, only
# through forward auth, and with no rate limit, which a board's first load
# exceeds (AGENTS.md §5).
household = chain("chain-household")
if not household:
    out.append("FAIL chain-household is missing: Homarr's route names it")
else:
    if "authentik" not in household:
        out.append("FAIL chain-household does not carry authentik, so Homarr answers every lan-only source with no "
                   "Authentik session, whatever its own settings say")
    if "lan-only" not in household or "admin-only" in household:
        out.append("FAIL chain-household does not admit lan-only's range alone, so the household is refused Homarr "
                   "from its own devices")
    if "rate-limit" in household:
        out.append("FAIL chain-household carries rate-limit, which answers part of a Homarr board's first load 429")

# chain-personal is the couple's: chain-household's composition, middleware for
# middleware, so whatever holds chain-household to every LAN device and peer,
# through forward auth and with no rate limit, holds it too. Only the
# bindings of its applications, to personal alone, set it apart (AGENTS.md
# §4), and the access check holds those. A chain that differed would answer
# the couple from a range, or with a limit, their apps were never judged under.
personal = chain("chain-personal")
if not personal:
    out.append("FAIL chain-personal is missing: the personal VM's routes name it")
elif personal != household:
    out.append("FAIL chain-personal is %s, not chain-household's composition (%s): the bindings, not the chain, are "
               "what set the couple's apps apart" % (", ".join(personal), ", ".join(household) or "none"))

# chain-personal-map is Dawarich's pages': chain-personal's composition,
# middleware for middleware, and dawarich-csp, the policy its pages are
# answered under in place of the one Dawarich only reports by. It names the two
# hosts a map is drawn from and the sign-in, and nothing broader: a page's
# script or picture from anywhere else would tell it where the couple have
# been (docs/decisions.md, "Dawarich, and what its pages may ask of others").
domain, personal_map = os.environ.get("DOMAIN", ""), chain("chain-personal-map")
map_policy = str({str(k).lower(): v for k, v in ((mw.get("dawarich-csp") or {}).get("headers") or {}).items()}
                 .get("contentsecuritypolicy") or "")
MAP_POLICY = {"default-src": "'self'", "script-src": "'self' 'unsafe-inline'", "style-src": "'self' 'unsafe-inline'",
              "img-src": "'self' data: blob:", "media-src": "'self' blob:", "font-src": "'self' data:",
              "connect-src": "'self' wss://places.%s https://tyles.dwri.xyz https://protomaps.github.io" % domain,
              "worker-src": "'self' blob:", "object-src": "'none'", "base-uri": "'self'", "frame-ancestors": "'none'",
              "form-action": "'self' https://auth.%s" % domain}
if personal_map != personal + ["dawarich-csp"]:
    out.append("FAIL chain-personal-map is %s, not chain-personal's composition (%s) and dawarich-csp: Dawarich is "
               "answered under rules none of the couple's other apps is" % (
                   ", ".join(personal_map) or "missing", ", ".join(personal) or "none"))
if map_policy != "; ".join("%s %s" % kv for kv in MAP_POLICY.items()):
    out.append("FAIL dawarich-csp's policy is %r, not %r: Dawarich's pages may ask Traefik's own name, the two hosts "
               "a map is drawn from and the sign-in, and no other" % (
                   map_policy, "; ".join("%s %s" % kv for kv in MAP_POLICY.items())))

# chain-status is Uptime Kuma's: chain-admin's composition, middleware for
# middleware, and fonts-self, whose policy takes fonts from Kuma alone. Kuma's
# page would fetch a flag font from cdn.jsdelivr.net, which no browser here
# reaches (AGENTS.md §4).
status = chain("chain-status")
fonts = {str(k).lower(): v for k, v in ((mw.get("fonts-self") or {}).get("headers") or {}).items()}
if status != chain_admin + ["fonts-self"]:
    out.append("FAIL chain-status is %s, not chain-admin's composition (%s) and fonts-self: Kuma is answered under "
               "rules no other admin tool is" % (", ".join(status) or "missing", ", ".join(chain_admin) or "none"))
if fonts.get("contentsecuritypolicy") != "font-src 'self' data:":
    out.append("FAIL fonts-self's policy is %r, not \"font-src 'self' data:\": Kuma's page fetches its flag font "
               "from cdn.jsdelivr.net" % fonts.get("contentsecuritypolicy"))

# chain-identity serves Authentik's sign-in page, whose first load exceeds a
# rate limit as a board's does (AGENTS.md §5).
if "rate-limit" in chain("chain-identity"):
    out.append("FAIL chain-identity carries rate-limit, which answers part of Authentik's sign-in page's first load "
               "429, so the page never draws")

# authentik-csp is the policy Authentik's pages are answered under, which
# Authentik leaves to the proxy (its security hardening guide). It holds what
# bounds a page something was injected into: frames from nowhere, since a
# browser that reads frame-ancestors ignores security-headers' DENY, no
# plugin, no base but the page's own, connections to Authentik alone,
# images from Authentik and data: alone, since an image's address carries
# whatever an injected page puts in it, and script from Authentik and one
# file of one host, never a host by wildcard or scheme, or a path ending in a
# slash, which names every file below it.
# Authentik's uploads keep the stricter policy Authentik gives them, which
# Traefik would set this one over, so authentik-files carries none.
def policy_of(name):
    headers = {str(k).lower(): v for k, v in ((mw.get(name) or {}).get("headers") or {}).items()}
    return str(headers.get("contentsecuritypolicy") or "")


csp = {}
for part in policy_of("authentik-csp").split(";"):
    if part.split():
        csp.setdefault(part.split()[0].lower(), part.split()[1:])
if "authentik-csp" not in chain("chain-identity"):
    out.append("FAIL chain-identity does not carry authentik-csp, so Authentik's pages are answered under no content "
               "security policy")
for directive, want, why in (
        ("default-src", "'self'", "what no other directive names would load from elsewhere"),
        ("object-src", "'none'", "a plugin could load"),
        ("base-uri", "'self'", "an injected base could send the page's relative links elsewhere"),
        ("frame-ancestors", "'none'", "a browser that reads it ignores security-headers' DENY")):
    if csp.get(directive) != [want]:
        out.append("FAIL authentik-csp's %s is %s, not %s, and %s"
                   % (directive, " ".join(csp.get(directive) or ["unset"]), want, why))
for source in csp.get("script-src", []):
    if source not in ("'self'", "'unsafe-inline'") and not re.fullmatch(r"https://[a-z0-9.-]+/[^*\s]*[^/*\s]", source):
        out.append("FAIL authentik-csp's script-src allows %s, beyond Authentik itself and one file of one host"
                   % source)
for source in csp.get("connect-src", []):
    if source not in ("'self'", "wss://auth.%s" % os.environ.get("DOMAIN", "")):
        out.append("FAIL authentik-csp lets Authentik's pages connect to %s, beyond Authentik itself" % source)
for source in csp.get("img-src", []):
    if source not in ("'self'", "data:"):
        out.append("FAIL authentik-csp lets Authentik's pages load images from %s, beyond Authentik itself and data:, "
                   "and an image's address carries whatever an injected page puts in it" % source)

# authentik-csp-admin is the admin interface's page's: authentik-csp's,
# directive for directive, without Apple's script, which no admin page loads.
# Its help panels build no script from their text (ak-mdx at 2026.11.1), so
# script built from a string stays out here as well.
# chain-identity-admin is chain-identity's composition with it in
# authentik-csp's place, so the page answers whom the sign-in answers, and
# under no looser policy than this. Which paths it takes is the route walk's.
admin_csp = {}
for part in policy_of("authentik-csp-admin").split(";"):
    if part.split():
        admin_csp.setdefault(part.split()[0].lower(), part.split()[1:])
if admin_csp != dict(csp, **{"script-src": ["'self'", "'unsafe-inline'"]}):
    out.append("FAIL authentik-csp-admin is not authentik-csp with script-src 'self' 'unsafe-inline' "
               "alone, so the admin interface's page is answered under a policy no check here bounds")
identity_admin, want_admin = chain("chain-identity-admin"), ["authentik-csp-admin" if m == "authentik-csp" else m
                                                             for m in chain("chain-identity")]
if identity_admin != want_admin:
    out.append("FAIL chain-identity-admin is %s, not chain-identity's composition with authentik-csp-admin in "
               "authentik-csp's place (%s): the admin interface's page would answer callers, or under rules, the "
               "sign-in does not" % (", ".join(identity_admin) or "missing", ", ".join(want_admin)))
files = (model.get("routers") or {}).get("authentik-files@file")
held, todo = [], [str(m).split("@")[0] for m in (files or {}).get("middlewares") or []]
while todo:
    name = todo.pop(0)
    held.append(name)
    todo[:0] = chain(name)
if not files:
    out.append("FAIL no authentik-files router answers Authentik's uploads, so authentik-csp, which lets inline "
               "script run, replaces the sandbox Authentik gives them")
elif [m for m in held if policy_of(m)]:
    out.append("FAIL authentik-files carries %s, whose policy Traefik sets over the stricter one Authentik gives its "
               "uploads" % " and ".join(m for m in held if policy_of(m)))
elif "lan-only" not in held:
    out.append("FAIL authentik-files does not carry lan-only, so Authentik's uploads answer callers no other route "
               "of Authentik's does")

lan = ipaddress.ip_network(os.environ["LAN_SUBNET"])

# Exact coverage, not a per-range test: two halves of the LAN cover it while
# neither is a supernet of it, and a per-range check would pass both.
def uncovered(target, nets):
    remaining = [target]
    for net in nets:
        keep = []
        for part in remaining:
            if net.version != part.version:
                keep.append(part)
            elif part.subnet_of(net):
                pass
            elif net.subnet_of(part):
                keep.extend(part.address_exclude(net))
            else:
                keep.append(part)
        remaining = keep
    return remaining

if admin and not uncovered(lan, admin):
    out.append("FAIL admin-only covers the whole of %s, so chain-admin enforces nothing beyond "
               "chain-internal" % lan)
elif admin and not any(n.version == lan.version and n.subnet_of(lan) for n in admin):
    out.append("NOTE no admin-only range is inside %s: no LAN address reaches chain-admin" % lan)

# home-only is the whole LAN and nothing more: the recovery tools must answer
# every LAN device, and no WireGuard peer.
home_ranges = ranges("home-only")
home = [n for n in (parse("home-only", r) for r in home_ranges) if n is not None]
try:
    wg = ipaddress.ip_network(os.environ["WG_SUBNET"], strict=False)
except ValueError:
    wg = None
    out.append("FAIL WG_SUBNET is not a range, so who of the peers reaches chain-admin and chain-recovery is unverified")
if not home_ranges:
    out.append("FAIL home-only is not defined, or declares no sourceRange")
elif uncovered(lan, home):
    out.append("FAIL home-only leaves %s of %s out, which the recovery tools must answer"
               % (", ".join(map(str, uncovered(lan, home))), lan))
if wg is not None and any(n.version == wg.version and n.overlaps(wg) for n in home):
    out.append("FAIL home-only admits WireGuard peers (%s) to the recovery tools, which ask no second factor" % wg)
if any(n.version == lan.version and not n.subnet_of(lan) and not (wg is not None and n.overlaps(wg)) for n in home):
    out.append("FAIL home-only reaches outside %s" % lan)

# A peer reaches chain-admin from WG_ADMIN_SUBNET alone, the administrators'
# devices. With it empty, from nowhere.
try:
    admin_peers = ipaddress.ip_network(os.environ["WG_ADMIN_SUBNET"]) if os.environ["WG_ADMIN_SUBNET"] else None
except ValueError:
    admin_peers = None
for n in admin:
    if wg is not None and n.version == wg.version and n.overlaps(wg) and \
            not (admin_peers is not None and n.subnet_of(admin_peers)):
        out.append("FAIL admin-only admits %s, WireGuard peers %s, only WG_ADMIN_SUBNET%s may reach chain-admin"
                   % (n, "outside WG_ADMIN_SUBNET" if admin_peers else "while WG_ADMIN_SUBNET is empty",
                      " (%s)" % admin_peers if admin_peers else ""))

# The router check knows lan-only and admin-only by name alone, so each admits
# exactly the ranges middlewares.yaml.tmpl gives it from .env: one more is
# answered on every router carrying it. The CrowdSec plugin lets a caller in
# its clientTrustedIPs through with no ban lookup and no AppSec, so those are
# lan-only's (AGENTS.md §4): one more is a source the tripwire never judges.
def defined(*names):
    nets = {}
    for name in names:
        try:
            nets[name] = ipaddress.ip_network(os.environ[name], strict=False)
        except ValueError:
            pass
    return nets

lan_wg = defined("LAN_SUBNET", "WG_SUBNET")
held = []
if internal_ranges:
    held.append(("lan-only", "admit", internal, lan_wg, "and every router carrying it answers there",
                 "which every router carrying it must answer"))
if admin_ranges:
    held.append(("admin-only", "admit", admin,
                 defined("ADMIN_SUBNET", *(["WG_ADMIN_SUBNET"] if os.environ["WG_ADMIN_SUBNET"] else [])),
                 "and chain-admin answers there", "which chain-admin must answer"))
plugin = ((mw.get("crowdsec") or {}).get("plugin") or {}).get("crowdsec")
if isinstance(plugin, dict):
    # Traefik hands a plugin a string split at its commas (mapstructure's
    # StringToSliceHookFunc), and the plugin trims each entry.
    raw = plugin.get("clienttrustedips") or []
    trusted = [n for n in (parse("the CrowdSec plugin's clientTrustedIPs", str(r).strip())
                           for r in (raw if isinstance(raw, list) else str(raw).split(","))) if n is not None]
    held.append(("the CrowdSec plugin", "trust", trusted, lan_wg,
                 "and lets a caller there through with no ban lookup and no AppSec",
                 "so AppSec inspects, and may refuse, the household's requests from there"))
else:
    out.append("FAIL crowdsec is not defined as the CrowdSec plugin, so what its chains let past it is unverified")
for who, verb, got, want, beyond, lacking in held:
    for n in sorted(set(got) - set(want.values()), key=str):
        out.append("FAIL %s %ss %s beyond %s, %s" % (who, verb, n, " and ".join(want), beyond))
    for name, n in want.items():
        if n not in got:
            out.append("FAIL %s does not %s %s %s, %s" % (who, verb, name, n, lacking))

# The recovery tools' own routers, by name, so a route moved back onto
# chain-internal is seen whatever the chains say.
routers = model["routers"]
for key, label in (("dashboard@file", "Traefik's dashboard"), ("adguard@file", "AdGuard"),
                   ("wireguard@file", "wg-easy")):
    r = routers.get(key)
    if r is None:
        out.append("FAIL %s's router %s is not loaded, so where it answers is unverified" % (label, key))
        continue
    provider = key.rsplit("@", 1)[1]
    held = [str(m) if "@" in str(m) else "%s@%s" % (m, provider) for m in r.get("middlewares") or []]
    if held != ["chain-recovery@file"]:
        out.append("FAIL %s's router %s carries %s, not chain-recovery: it has no second factor, and would answer "
                   "WireGuard peers" % (label, key, ", ".join(held) or "no middleware"))

# A host chain-admin protects must not sit inside the range that reaches it.
# The media VM is the sharpest case: netavark there source-NATs the download
# containers to the VM's own address, and AGENTS.md calls those the containers
# most likely to be exploited.
for name in ["PROXMOX_HOST"] + os.environ["VMS"].split():
    value = os.environ.get(name, "")
    if not value:
        continue
    try:
        addr = ipaddress.ip_address(value)
    except ValueError:
        continue
    if any(addr.version == n.version and addr in n for n in admin):
        out.append("FAIL admin-only contains %s (%s): a host that chain-admin protects must not "
                   "be inside the range that reaches it" % (name, value))

print("\n".join(out + ["DONE"]))
CHAINPY
  )" || [[ "${chains}" != *DONE ]]; then
    chains="FAIL the chain-admin, chain-household, chain-personal and chain-personal-map check did not run to completion: unverified, not passed"
  else
    chains="${chains%DONE}"
  fi
  if [[ -z "${chains//[[:space:]]/}" ]]; then
    pass "chain-admin is narrower than chain-internal, and not vacuously so. chain-household admits lan-only's range through forward auth, with no rate limit, and chain-personal is its composition, as chain-personal-map is with a policy that names the two hosts Dawarich draws a map from"
    pass "the recovery tools are on chain-recovery, the LAN alone. Peers reach chain-admin $([[ -n "${WG_ADMIN_SUBNET:-}" ]] && echo "from WG_ADMIN_SUBNET alone" || echo "from nowhere, WG_ADMIN_SUBNET being empty")"
    pass "lan-only, home-only and admin-only admit exactly the ranges .env gives them, and the CrowdSec plugin trusts lan-only's alone, so a router carrying one refuses the internet by itself"
    pass "authentik-csp bounds Authentik's pages: no frame, plugin or other base, connections to Authentik alone, images from Authentik and data: alone, and script from Authentik and Apple's one file. The admin interface's page loads no script but Authentik's, and none built from a string. Authentik's uploads keep Authentik's own sandbox, through a route on lan-only"
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] || continue
      case "${line}" in
        FAIL*) bad "${line#FAIL }" ;;
        NOTE*) note "${line#NOTE }" ;;
      esac
    done <<<"${chains}"
  fi
else
  note "PyYAML absent: the chain-admin narrowing, chain-household, chain-personal and chain-personal-map were NOT verified"
fi

# ---------------------------------------------------------------------------
# A router that names a certResolver but no domains does not inherit the
# entrypoint's wildcard: applyModel copies entryPoints.<name>.http.tls onto a
# router only when the router has none at all, and ACME then derives the
# domains from the router's Host() rule. Every such router orders its own
# single-hostname certificate, and each one is published to Certificate
# Transparency, so the internal service map becomes publicly searchable. The
# blocks are kept and filled in rather than removed, because a router with no
# tls at all falls off the TLS mux and serves cleartext on :443 if the
# entrypoint model is ever renamed or misrendered.
#
# Any other domains do the same: a router naming its own host, or a second
# wildcard, orders a certificate of its own. So each must ask for exactly the
# one ${DOMAIN} with *.${DOMAIN}. Option names are matched without regard to
# case, as paerser v0.2.2, Traefik v3.8.3's decoder, matches them
# (parser/nodes_metadata.go:159).
# ---------------------------------------------------------------------------
if [[ -s "${TRAEFIK_MODEL}" ]]; then
  if ! certs="$(DOMAIN="${DOMAIN}" python3 - "${TRAEFIK_MODEL}" 2>&1 <<'CERTPY'
import json, os, sys

# The router checks' model, whose option names are already folded.
model = json.load(open(sys.argv[1]))
domain = os.environ["DOMAIN"].strip().lower()
WILDCARD = [(domain, ["*." + domain])]
out, seen = [], 0


def asked(tls):
    """The (main, sans) pairs a router orders, in its order. None when the
    block has a shape this does not read, which counts as a failure."""
    domains = tls.get("domains")
    if domains in (None, "", [], {}):
        return []
    if not isinstance(domains, list):
        return None
    pairs = []
    for d in domains:
        if not isinstance(d, dict):
            return None
        sans = d.get("sans")
        sans = [] if sans in (None, "") else [sans] if isinstance(sans, str) else sans
        if not isinstance(sans, list) or set(d) - {"main", "sans"}:
            return None
        pairs.append((str(d.get("main") or "").strip().lower(), [str(s).strip().lower() for s in sans]))
    return pairs


for proto in ("http", "tcp"):
    for key, router in sorted(model[proto]["routers"].items()):
        tls = router.get("tls")
        if not isinstance(tls, dict) or not tls.get("certresolver"):
            continue
        seen += 1
        where = "%s: router %r" % (router["source"], key.rsplit("@", 1)[0])
        pairs = asked(tls)
        if pairs == []:
            out.append("%s names a certResolver but no domains, so ACME orders a certificate for its own "
                       "hostname" % where)
        elif pairs is None:
            out.append("%s names a certResolver with domains this check cannot read, so what ACME orders for "
                       "it is unverified" % where)
        elif pairs != WILDCARD:
            out.append("%s asks for %s, not %s with *.%s alone, so ACME orders a certificate of its own"
                       % (where, "; ".join((m or "no main") + (" with " + ", ".join(s) if s else "")
                                           for m, s in pairs), domain, domain))

if not seen:
    out.append("no router names a certResolver at all: the check is broken, not the configuration")
print("\n".join(out + ["DONE"]))
CERTPY
)" || [[ "${certs}" != *DONE ]]; then
    bad "the certificate check did not run to completion: unverified, not passed:"
    printf '%s\n' "${certs}" | sed 's/^/      /' | head -n 20
  elif [[ -z "${certs%DONE}" ]]; then
    pass "every certResolver router asks for the one wildcard certificate, ${DOMAIN} with *.${DOMAIN}"
  else
    bad "a router would order a certificate of its own, which Certificate Transparency publishes:"
    printf '%s\n' "${certs%DONE}" | sed '/^$/d;s/^/      /'
  fi
else
  note "Traefik's routers were not read (see above): the routers' certificates NOT verified"
fi

# ---------------------------------------------------------------------------
# Invariant 5: networks and volumes are external, so host-prep.sh must create
# everything the stacks expect. A missing one fails at 'up', not here, unless
# this check exists. One that is not external at all is worse: it is named
# for the project, as Compose named it, and Podman creates a volume of that
# name empty at the first start, so Authentik or AdGuard starts on it while
# backup.sh keeps archiving the real one. So each is read from the stacks'
# merged model, every profile on, where neither the order a stack writes
# name: and external: in nor an override file can hide one. A service with no
# networks: key shows here as the project's default network, which
# host-prep.sh never creates.
# ---------------------------------------------------------------------------
if ! external="$(python3 - "${RENDERED}/.compose-all.json" 2>&1 <<'EXTERNALPY'
import json, pathlib, re, sys

prep = pathlib.Path("scripts/host-prep.sh").read_text()


def created(array):
    m = re.search(r"^%s=\((.*?)^\)" % array, prep, re.S | re.M)
    return {word.strip('"').split("|")[0] for line in (m.group(1).splitlines() if m else [])
            for word in line.split("#")[0].split()}


try:
    model = json.load(open(sys.argv[1]))
except (OSError, ValueError) as exc:
    sys.exit("cannot read the stacks' merged model: %s" % exc)
problems, count = [], 0
for kind, array in (("network", "NETWORKS"), ("volume", "VOLUMES")):
    made = created(array)
    if not made:
        problems.append("no names found in host-prep.sh's %s array" % array)
    for key, spec in sorted((model.get(kind + "s") or {}).items()):
        count += 1
        name = (spec or {}).get("name") or key
        if (spec or {}).get("external") is not True:
            problems.append("%s %s (%s) is not external: mark it so, and have host-prep.sh's %s create it"
                            % (kind, key, name, array))
        elif name not in made:
            problems.append("%s %s is %s, which host-prep.sh's %s does not create" % (kind, key, name, array))
if not count:
    problems.append("the stacks' merged model has no networks or volumes: the check is broken, not the "
                    "configuration")
print("\n".join(problems + ["COUNT=%d" % count]))
EXTERNALPY
)" || [[ ! "${external}" =~ COUNT=([0-9]+)$ ]]; then
  bad "the invariant-5 check did not run to completion: unverified, not passed:"
  printf '%s\n' "${external}" | sed 's/^/      /' | head -n 20
elif [[ -z "${external%COUNT=*}" ]]; then
  pass "all ${BASH_REMATCH[1]} networks and volumes are external, and host-prep.sh creates each of them"
else
  bad "a network or volume is not one host-prep.sh creates (AGENTS.md invariant 5):"
  printf '%s\n' "${external%COUNT=*}" | sed '/^$/d;s/^/      /'
fi

# The Postgres image and its volume mount move together. From 18 the image
# keeps its cluster in /var/lib/postgresql/<major>/docker and refuses to start
# with anything mounted at .../data. Before 18 PGDATA is .../data itself, and a
# mount on the parent leaves it on an anonymous volume, where the image initdbs
# an empty cluster that Authentik then migrates and runs on. The first pairing
# fails loudly. The second is silent, which is why this exists. Both values are
# read the way restore.sh reads them, so a shape this cannot parse is one the
# drill cannot either.
pg_image="$(sed -n 's/^[[:space:]]*image:[[:space:]]*\(docker\.io\/library\/postgres:[^[:space:]]*\)$/\1/p' stacks/identity.yaml | head -n1)"
pg_major="$(sed -n 's/^docker\.io\/library\/postgres:\([0-9][0-9]*\).*/\1/p' <<<"${pg_image}")"
pg_mount="$(sed -n 's/^[[:space:]]*-[[:space:]]*authentik-db:\(\/[^[:space:]:]*\).*$/\1/p' stacks/identity.yaml | head -n1)"
if [[ -z "${pg_major}" || -z "${pg_mount}" ]]; then
  bad "could not read the Postgres major or the authentik-db mount from stacks/identity.yaml: restore.sh reads both the same way"
elif (( pg_major >= 18 )) && [[ "${pg_mount}" != /var/lib/postgresql ]]; then
  bad "postgres:${pg_major} needs authentik-db on /var/lib/postgresql, not ${pg_mount}: the image refuses to start"
elif (( pg_major < 18 )) && [[ "${pg_mount}" != /var/lib/postgresql/data ]]; then
  bad "postgres:${pg_major} keeps PGDATA at /var/lib/postgresql/data. A mount on ${pg_mount} leaves the cluster on an anonymous volume"
else
  pass "the Postgres image (${pg_major}) and the authentik-db mount (${pg_mount}) agree"
fi

# backup.sh records the wg-easy tag and restore.sh refuses a database from a
# newer one, both reading the image line with this expression. A line it cannot
# parse (quoted, or with a trailing comment) records an empty tag, and the
# refusal would be skipped without a word.
wg_tag="$(sed -n 's/^[[:space:]]*image:[[:space:]]*ghcr\.io\/wg-easy\/wg-easy:\([^@[:space:]]*\)\(@sha256:[0-9a-f]\{64\}\)\{0,1\}$/\1/p' stacks/access.yaml | head -n1)"
if [[ -z "${wg_tag}" ]]; then
  bad "could not read the wg-easy tag from stacks/access.yaml the way backup.sh and restore.sh do: restore's downgrade refusal would be skipped"
else
  pass "the wg-easy tag (${wg_tag}) reads the same to validate, backup and restore"
fi

# ---------------------------------------------------------------------------
# The hosts lines. No network has a name service (host-prep.sh, the Podman
# step), so a container finds each neighbour it dials by a line of its
# extra_hosts. Each line names a service that shares a network with it, at
# the address that service fixes there, or Authentik's name at the Pi, and
# every name its configuration dials, rendered or in its environment, has
# one. Each fixed address sits in its network's subnet, below the dynamic
# range host-prep.sh gives Podman, and is no other service's there.
# ---------------------------------------------------------------------------
if hosts="$(DOMAIN="${DOMAIN}" PI_LAN_IP="${PI_LAN_IP}" python3 - "${RENDERED}/.compose-all.json" "${RENDERED}" 2>&1 <<'HOSTSPY'
import ipaddress, json, os, pathlib, re, sys

try:
    model = json.load(open(sys.argv[1]))
    services = model["services"]
except (OSError, ValueError, KeyError):
    sys.exit(print("UNREADABLE"))
rendered = pathlib.Path(sys.argv[2])
problems = []
networks = model.get("networks") or {}
prep = pathlib.Path("scripts/host-prep.sh").read_text()
block = re.search(r"^NETWORKS=\((.*?)^\)", prep, re.S | re.M)
declared = {}
for line in (block.group(1).splitlines() if block else []):
    row = line.strip().strip('"').split("|")
    if len(row) == 5:
        declared[row[0]] = (ipaddress.ip_network(row[1]), ipaddress.ip_network(row[2]))
held = {}
for name, s in sorted(services.items()):
    for key, spec in sorted((s.get("networks") or {}).items()):
        addr = (spec or {}).get("ipv4_address")
        real = (networks.get(key) or {}).get("name")
        if not addr or real not in declared:
            continue
        subnet, dynamic = declared[real]
        a = ipaddress.ip_address(addr)
        if a not in subnet or a in dynamic:
            problems.append("%s fixes %s on %s, outside %s or inside its dynamic range %s, which Podman hands out"
                            % (name, addr, real, subnet, dynamic))
        if (real, addr) in held:
            problems.append("%s and %s both fix %s on %s" % (held[(real, addr)], name, addr, real))
        held[(real, addr)] = name
def fixed(svc, key):
    return (((services.get(svc) or {}).get("networks") or {}).get(key) or {}).get("ipv4_address")
lines = {}
for name, s in sorted(services.items()):
    mine = {}
    for h in s.get("extra_hosts") or []:
        host, _, ip = h.partition("=")
        if mine.get(host, ip) != ip:
            problems.append("%s gives %s two addresses in its extra_hosts" % (name, host))
        mine[host] = ip
    lines[name] = mine
    if s.get("network_mode", "").startswith("service:") and mine:
        problems.append("%s shares another container's namespace and sets extra_hosts, which Podman refuses" % name)
    for host, ip in sorted(mine.items()):
        if host == "auth.%s" % os.environ["DOMAIN"] and ip == os.environ["PI_LAN_IP"]:
            continue
        shared = [k for k in (s.get("networks") or {}) if k in ((services.get(host) or {}).get("networks") or {})]
        if not shared:
            problems.append("%s's extra_hosts name %s, which shares no network with it" % (name, host))
        elif not any(fixed(host, k) == ip for k in shared):
            problems.append("%s's extra_hosts give %s %s, not the address %s fixes on a network the two share (%s)"
                            % (name, host, ip, host, ", ".join(sorted(filter(None, (fixed(host, k) for k in shared))))
                               or "it fixes none"))
# Authentik believes X-Forwarded-For from these peers alone, by its leftmost
# address, which it then logs, scores for reputation and judges policies by.
# So the list is loopback and Traefik's fixed address on each network the two
# share: a range would let any container in it name the client.
if "authentik-server" in services and "traefik" in services:
    raw = str((services["authentik-server"].get("environment") or {}).get("AUTHENTIK_LISTEN__TRUSTED_PROXY_CIDRS") or "")
    both = [k for k in (services["authentik-server"].get("networks") or {})
            if k in (services["traefik"].get("networks") or {})]
    want = {"127.0.0.0/8", "::1/128"} | {"%s/32" % fixed("traefik", k) for k in both if fixed("traefik", k)}
    if {c.strip() for c in raw.split(",") if c.strip()} != want:
        problems.append("authentik-server's AUTHENTIK_LISTEN__TRUSTED_PROXY_CIDRS is %s, not %s: wider, any container "
                        "in it names the client Authentik logs and judges, and without Traefik every sign-in is "
                        "Traefik's" % (raw or "unset", ",".join(sorted(want))))
# What each service dials by a service's name: in the trees config-render
# writes for it, and in its own environment.
TREES = {"traefik": "traefik", "homepage": "homepage", "uptime-kuma": "uptime-kuma", "vector": "vector"}
NAME = re.compile(r"(?:\b[a-z][a-z0-9+.-]*://|(?:Host|host|hostname)\"?:\s*\"?)([a-z][a-z0-9-]*)(?=[:/\"'\s]|$)")
for svc, tree in sorted(TREES.items()):
    if svc not in services:
        continue
    text = ""
    for f in sorted((rendered / tree).rglob("*")):
        if f.is_file():
            text += f.read_text(errors="replace") + "\n"
    for env_value in (services[svc].get("environment") or {}).values():
        text += "%s\n" % env_value
    dialled = {m.group(1) for m in NAME.finditer(text)} & set(services)
    for host in sorted(dialled - set(lines.get(svc) or {})):
        problems.append("%s dials %s by name, and its extra_hosts give it no address for it" % (svc, host))
for svc, s in sorted(services.items()):
    if svc in TREES:
        continue
    for key, value in sorted((s.get("environment") or {}).items()):
        for host in sorted({m.group(1) for m in NAME.finditer("%s" % value)} & set(services) |
                           ({str(value)} & set(services) if key.endswith("_HOST") else set())):
            if host not in (lines.get(svc) or {}):
                problems.append("%s's %s dials %s by name, and its extra_hosts give it no address for it"
                                % (svc, key, host))
# The Pi's own scripts dial ntfy by its address, as the host has no hosts line.
own = re.search(r"^OWN_NTFY=(\S+)$", pathlib.Path("scripts/alert-url.sh").read_text(), re.M)
routed = re.search(r"http://ntfy:(\d+)", (rendered / "traefik/dynamic/gateway.yaml").read_text())
if not own or not routed or own.group(1) != "%s:%s" % (fixed("ntfy", "edge"), routed.group(1)):
    problems.append("scripts/alert-url.sh's OWN_NTFY is %s, not ntfy's address on gw_edge and the port its route asks "
                    "(%s:%s): the Pi's own alerts would reach nobody"
                    % (own.group(1) if own else "unset", fixed("ntfy", "edge"), routed.group(1) if routed else "none"))
if not declared:
    problems.append("could not read host-prep.sh's NETWORKS, so the fixed addresses were not held to them")
print("\n".join(problems) if problems else "CLEAN")
HOSTSPY
)"; then
  case "${hosts}" in
    CLEAN) pass "every hosts line names a neighbour at the address it fixes on a network the two share, and every name a configuration dials has one" ;;
    UNREADABLE|"") bad "could not read the services from the stacks' model: the hosts lines are unverified" ;;
    *) bad "the hosts lines and the fixed addresses disagree:"; printf '%s\n' "${hosts}" | sed 's/^/      /' ;;
  esac
else
  bad "the hosts-lines check did not run to completion: unverified, not passed:"
  printf '%s\n' "${hosts}" | sed 's/^/      /' | head -n 10
fi

# ---------------------------------------------------------------------------
# gateway.nft accepts container traffic by interface NAME now, not by the
# `br-*` wildcard, so the bridge names have to be identical in two files
# that nothing else connects. A name in one and not the other is not a syntax
# error and `nft -c` cannot see it: the ruleset loads, and the containers on
# the missing bridge lose every forwarded packet.
#
# Rule by rule, not as one pool of names. A set that names any bridge names
# them all: one short, in an accept, cuts that network off. In a drop, such
# as the one keeping containers off the router, it exempts that network. Two
# kinds of set leave bridges out. Each bridge's drop of what it sends to the
# rest names every other bridge, and podman0. The drop of what an internal
# network's containers send to a published port names the internal ones,
# and must come ahead of the accept of published ports, which would take
# the packet first. And no accept may name an interface by wildcard, by
# exclusion or by a name nothing here creates, or it re-opens what naming
# the bridges closed.
# ---------------------------------------------------------------------------
if ! bridges="$(python3 - config/templates/nftables/*.nft.tmpl 2>&1 <<'BRIDGEPY'
import pathlib, re, sys

prep = pathlib.Path("scripts/host-prep.sh").read_text()
block = re.search(r"^NETWORKS=\((.*?)^\)", prep, re.S | re.M)
declared, internal = set(), set()
if block:
    for line in block.group(1).splitlines():
        row = line.split("#")[0].strip().strip('"')
        if row.count("|") == 4:
            declared.add(row.split("|")[4])
            if row.split("|")[3] == "true":
                internal.add(row.split("|")[4])

# Interfaces this design accepts traffic from or to besides the bridges.
OTHERS = {"lo", "wg0", "podman0", "${LAN_IF}", "${DMZ_IF}"}
# Out of the bridges anything. Into them only a published port (AGENTS.md §5).
SHAPES = {"iifname": "iifname %s accept", "oifname": "oifname %s ct status dnat accept"}
INTERNAL = "iifname %s ct status dnat drop"
problems, sets, places = [], {"iifname": 0, "oifname": 0}, {"internal": [], "oifname": []}
for path in sys.argv[1:]:
    text = re.sub(r"#[^\n]*", "", re.sub(r'comment "[^"]*"', "", pathlib.Path(path).read_text()))
    for m in re.finditer(r'\b((?:iif|oif)(?:name)?)\s+(!=\s*)?(\{[^}]*\}|"[^"]*"|[^\s;]+)', text):
        kind, negated, operand = m.groups()
        names = re.findall(r'"([^"]*)"', operand) if operand[0] in '{"' else [operand]
        rule = " ".join(text[text.rfind("\n", 0, m.start()) + 1:text.find("\n", m.end())].split())
        where = "%s:%d (%s)" % (pathlib.Path(path).name, text.count("\n", 0, m.start()) + 1, rule)
        accepts = re.search(r"\baccept$", rule) is not None
        if operand in ("vmap", "map"):
            # The verdict is picked per interface from the map, which this does
            # not read: it may accept any name in it.
            problems.append("%s picks its verdict by interface from a map, which this check cannot read" % where)
            continue
        if operand[0] == "{" and any(n.startswith("gw-") for n in names):
            own = re.match(r'iifname "([^"]+)" oifname \{', rule)
            cross = (kind == "oifname" and own and own.group(1) in declared and rule.endswith(" drop")
                     and set(names) == (declared - {own.group(1)}) | {"podman0"})
            inner = (kind == "iifname" and internal and set(names) == internal and not negated
                     and rule == INTERNAL % " ".join(operand.split()))
            if inner:
                places["internal"].append((path, m.start(), where))
            if set(names) != declared and not cross and not inner:
                problems.append("%s names %s of the bridges host-prep.sh creates, not all %d: %s"
                                % (where, len(set(names) & declared), len(declared), ", ".join(sorted(
                                    ["missing " + n for n in declared - set(names)]
                                    + ["unknown " + n for n in set(names) - declared]))))
            elif accepts and not negated and kind in SHAPES and rule == SHAPES[kind] % " ".join(operand.split()):
                sets[kind] += 1
                if kind == "oifname":
                    places["oifname"].append((path, m.start(), where))
        for name in names:
            if name.startswith("gw-") and name not in declared:
                problems.append("%s matches %s, which no network creates" % (where, name))
            elif accepts and ("*" in name or name not in declared | OTHERS):
                problems.append("%s accepts %s, which is %s" % (where, name, "a wildcard" if "*" in name
                                                                  else "no interface this design names"))
        if accepts and negated:
            problems.append("%s accepts every interface but %s" % (where, ", ".join(names)))
for kind, count in sorted(sets.items()):
    if count != 1:
        problems.append("gateway.nft has %d '%s' rules, not one" % (count, SHAPES[kind] % "{ <every bridge> }"))
drop = INTERNAL % "{ <the internal bridges> }"
if internal and len(places["internal"]) != 1:
    problems.append("gateway.nft has %d '%s' rules, not one, so a container on an internal network reaches "
                    "Traefik's published ports at its own bridge's address whenever that bridge forwards"
                    % (len(places["internal"]), drop))
elif internal and len(places["oifname"]) == 1:
    (dpath, dat, dwhere), (apath, aat, _) = places["internal"][0], places["oifname"][0]
    if dpath != apath or dat > aat:
        problems.append("%s comes %s the accept of published ports, which takes the packet first, so it never "
                        "matches" % (dwhere, "after" if dpath == apath else "in another file than"))

if not declared:
    problems.append("no bridge names found in host-prep.sh's NETWORKS array")
for name in sorted(declared):
    if len(name) > 15:
        problems.append("%s is %d characters. The kernel caps an interface name at 15" % (name, len(name)))
print("\n".join("      " + p for p in problems))
print("COUNT=%d" % len(declared))
BRIDGEPY
)" || [[ ! "${bridges}" =~ COUNT=([0-9]+)$ ]]; then
  bad "the bridge-name check did not run to completion: unverified, not passed:"
  printf '%s\n' "${bridges}" | sed 's/^/      /' | head -n 20
else
  bridge_count="${BASH_REMATCH[1]}"
  bridge_problems="$(printf '%s' "${bridges%COUNT=*}" | sed '/^[[:space:]]*$/d')"
  if [[ -z "${bridge_problems}" ]]; then
    pass "${bridge_count} container bridges are named identically in host-prep.sh and every rule under config/templates/nftables, and every accept names its interfaces outright"
  else
    bad "the container bridge names have drifted between host-prep.sh and config/templates/nftables:"
    printf '%s\n' "${bridge_problems}"
  fi
fi

# A malformed line in the blocklist file drops that list silently: the applier
# skips it and AdGuard simply never blocks what it would have blocked. The
# AdGuard DNS filter's source address is the list AdGuard already enables as
# filter_1, under a URL it counts as another list, and so is filter_1's own
# address spelt any other way (AGENTS.md §5). Both addresses are read from
# adguard-filters.sh and compared as it compares them.
FILTERS=config/static/adguard/filters.tsv
if [[ -f "${FILTERS}" ]]; then
  filter_1="$(sed -n 's/^FILTER_1="\(https:\/\/[^"]*\)"$/\1/p' scripts/adguard-filters.sh)"
  dns_source="$(sed -n 's/^DNS_FILTER_SOURCE="\(https:\/\/[^"]*\)"$/\1/p' scripts/adguard-filters.sh)"
  if [[ -z "${filter_1}" || -z "${dns_source}" ]]; then
    bad "could not read FILTER_1 and DNS_FILTER_SOURCE from scripts/adguard-filters.sh: filters.tsv's copies of the AdGuard DNS filter are unverified, not passed"
  fi
  filter_problems="$(awk -F'\t' -v filter_1="${filter_1}" -v source="${dns_source}" '
    function same(u,   n, h) {
      sub(/[?#].*/, "", u)
      if (!match(u, /^[A-Za-z][A-Za-z0-9+.-]*:\/\/[^\/]*/)) return u
      n = RLENGTH
      h = tolower(substr(u, 1, n))
      if (h ~ /^https:/) sub(/:443$/, "", h)
      else if (h ~ /^http:/) sub(/:80$/, "", h)
      return h substr(u, n + 1)
    }
    /^[[:space:]]*(#|$)/ { next }
    NF != 2       { printf "      not exactly one tab: %s\n", substr($0, 1, 60); next }
    $2 !~ /^https:\/\// { printf "      not an https URL: %s\n", $1 }
    source != "" && same($2) == same(source) {
      printf "      a second copy of filter_1, which AdGuard enables itself: %s\n", $1 }
    filter_1 != "" && same($2) == same(filter_1) && $2 != filter_1 {
      printf "      filter_1 at another spelling of its address, which AdGuard holds as another list: %s\n", $1 }
    { if (seen[$2]++) printf "      duplicate URL: %s\n", $1 }
  ' "${FILTERS}")"
  if [[ -n "${filter_problems}" ]]; then
    bad "config/static/adguard/filters.tsv has malformed entries:"
    printf '%s\n' "${filter_problems}"
  elif [[ -n "${filter_1}" && -n "${dns_source}" ]]; then
    pass "$(grep -cvE '^[[:space:]]*(#|$)' "${FILTERS}") AdGuard blocklists are well formed"
  fi
fi

# The devices' rules, the robot vacuum's (docs/09-iot.md §8.3), the
# television's (§6) and the Meta Quest's (docs/decisions.md, The Quest is
# refused Meta's shared CDN), and the media VM's (The media VM resolves the
# names its own scripts call), asked of adguard-filters.sh as make reload asks
# it, which refuses a vacuum.txt, tv.txt, quest.txt or media.txt it cannot
# write rules from and an address that is not four plain numbers. The media
# VM's address is judged with the other VMs', above. Where each address may
# be is judged here: on LAN_SUBNET or IOT_SUBNET, where AdGuard meets the
# device by its own address, and at none of the estate's own, whose lookups
# the rules would cut. Inside ADMIN_SUBNET the device would pass admin-only
# too. No two may share an address, as one device cannot be two, so each is
# held apart from those before it.
rules_written=1
vacuum_rules="$(./scripts/adguard-filters.sh --print-rules 2>&1)" || rules_written=0
placement() {  # placement VAR WHAT CUT
  PLACED_VAR="$1" PLACED_WHAT="$2" PLACED_CUT="$3" PLACED_HOST="${!1}" \
    LAN_SUBNET="${LAN_SUBNET:-}" IOT_SUBNET="${IOT_SUBNET:-}" ADMIN_SUBNET="${ADMIN_SUBNET:-}" \
    PI_LAN_IP="${PI_LAN_IP:-}" ROUTER_IP="${ROUTER_IP:-}" DNS_VIP="${DNS_VIP:-}" \
    STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" PROXMOX_HOST="${PROXMOX_HOST:-}" \
    IOT_VACUUM_HOST="${IOT_VACUUM_HOST:-}" TV_HOST="${TV_HOST:-}" \
    env "${vm_env[@]}" VMS="${vms[*]}" python3 - <<'PLACEPY'
import ipaddress, os

env = os.environ
var, what, cut = env["PLACED_VAR"], env["PLACED_WHAT"], env["PLACED_CUT"]
host = ipaddress.ip_address(env["PLACED_HOST"])
out = []
nets = {}
for name in ("LAN_SUBNET", "IOT_SUBNET", "ADMIN_SUBNET"):
    try:
        nets[name] = ipaddress.ip_network(env.get(name, ""), strict=False) if env.get(name) else None
    except ValueError:
        nets[name] = None
home = [n for n in ("IOT_SUBNET", "LAN_SUBNET") if nets[n] is not None and host in nets[n]]
if not home:
    out.append("FAIL %s %s is a host of neither LAN_SUBNET nor IOT_SUBNET: AdGuard meets the "
               "%s by its own address, on one of the two, and the rules would name no device" % (var, host, what))
elif host in (nets[home[0]].network_address, nets[home[0]].broadcast_address):
    out.append("FAIL %s %s is the network or broadcast address of %s" % (var, host, home[0]))
if nets["ADMIN_SUBNET"] is not None and host in nets["ADMIN_SUBNET"]:
    out.append("FAIL %s %s is inside ADMIN_SUBNET %s: membership of that range is the "
               "credential chain-admin accepts, and an appliance is no administrator" % (var, host, nets["ADMIN_SUBNET"]))
others = ("PI_LAN_IP", "ROUTER_IP", "DNS_VIP", "STANDBY_LAN_IP", "PROXMOX_HOST") + tuple(env["VMS"].split())
devices = ("IOT_VACUUM_HOST", "TV_HOST", "QUEST_HOST")
others += devices[:devices.index(var)]
for name in others:
    try:
        if env.get(name) and ipaddress.ip_address(env[name]) == host:
            out.append("FAIL %s is %s's address, %s: the rules would %s" % (var, name, host, cut))
    except ValueError:
        pass
if not out:
    out.append("OK %s" % (home[0] if home else ""))
print("\n".join(out))
PLACEPY
}
if (( rules_written == 0 )); then
  bad "AdGuard's rules cannot be written: ${vacuum_rules}"
elif [[ -z "${IOT_VACUUM_HOST:-}" ]]; then
  pass "the vacuum's names in config/static/adguard/vacuum.txt are well formed, and no rules are written while IOT_VACUUM_HOST is empty"
elif ! placed="$(placement IOT_VACUUM_HOST robot "refuse that host every name but Roborock's and the time servers'")"; then
  bad "the vacuum's address could not be judged: unverified, not passed"
elif [[ "${placed}" == OK* ]]; then
  pass "the vacuum's rules are written for IOT_VACUUM_HOST ${IOT_VACUUM_HOST}, a host of ${placed#OK } and none of the estate's own, which may resolve $(grep -c '^@@||' <<<"${vacuum_rules}") names of vacuum.txt and those under them"
  if [[ "${placed#OK }" == LAN_SUBNET && -n "${IOT_SUBNET:-}" ]]; then
    note "the vacuum is on the LAN, not the IoT network: docs/09-iot.md section 8.2 moves it, and IOT_VACUUM_HOST with it"
  fi
else
  while IFS= read -r line; do
    [[ -n "${line}" ]] && bad "${line#FAIL }"
  done <<<"${placed}"
fi
if (( rules_written == 1 )); then
  if [[ -z "${TV_HOST:-}" ]]; then
    pass "the television's names in config/static/adguard/tv.txt are well formed, and no rules are written while TV_HOST is empty"
  elif ! placed="$(placement TV_HOST television "refuse that host the television's names, Samsung's viewing data, advertising and log hosts")"; then
    bad "the television's address could not be judged: unverified, not passed"
  elif [[ "${placed}" == OK* ]]; then
    refused="$(awk -v s="\$client=${TV_HOST},important" 'substr($0, 1, 2) == "||" && substr($0, length($0) - length(s) + 1) == s' <<<"${vacuum_rules}" | grep -c .)"
    pass "the television's rules are written for TV_HOST ${TV_HOST}, a host of ${placed#OK } and none of the estate's own, which refuse it the ${refused} names of tv.txt and those under them, whatever the household's lists say"
    if [[ "${placed#OK }" == IOT_SUBNET ]]; then
      note "the television is on the IoT network, where lan-only answers it 403 for media.${DOMAIN:-DOMAIN}: docs/decisions.md, The wired TV stays on the LAN, unsegmented"
    fi
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line#FAIL }"
    done <<<"${placed}"
  fi
  if [[ -z "${QUEST_HOST:-}" ]]; then
    pass "the Quest's names in config/static/adguard/quest.txt are well formed, and no rules are written while QUEST_HOST is empty"
  elif ! placed="$(placement QUEST_HOST Quest "refuse that host the names of quest.txt, Meta's shared CDN among them")"; then
    bad "the Quest's address could not be judged: unverified, not passed"
  elif [[ "${placed}" == OK* ]]; then
    refused="$(awk -v s="\$client=${QUEST_HOST},important" 'substr($0, 1, 2) == "||" && substr($0, length($0) - length(s) + 1) == s' <<<"${vacuum_rules}" | grep -c .)"
    kept="$(awk -v s="\$client=${QUEST_HOST},important" 'substr($0, 1, 4) == "@@||" && substr($0, length($0) - length(s) + 1) == s' <<<"${vacuum_rules}" | grep -c .)"
    if [[ "${refused}" == 1 ]]; then quest_said="name of quest.txt and those under it"; else quest_said="names of quest.txt and those under them"; fi
    pass "the Quest's rules are written for QUEST_HOST ${QUEST_HOST}, a host of ${placed#OK } and none of the estate's own, which refuse it the ${refused} ${quest_said}, but for the ${kept} it keeps, whatever the household's lists say"
    if [[ "${placed#OK }" == IOT_SUBNET ]]; then
      note "the Quest is on the IoT network, where Steam Link finds no computer to stream from: docs/decisions.md, Steam Link streams within the LAN"
    fi
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line#FAIL }"
    done <<<"${placed}"
  fi
  if [[ -z "${VM_MEDIA_HOST:-}" ]]; then
    pass "the media VM's names in config/static/adguard/media.txt are well formed, and no rules are written while VM_MEDIA_HOST is empty"
  else
    kept="$(awk -v s="\$client=${VM_MEDIA_HOST},important" 'substr($0, 1, 4) == "@@||" && substr($0, length($0) - length(s) + 1) == s' <<<"${vacuum_rules}" | grep -c .)"
    if [[ "${kept}" == 1 ]]; then media_said="name of media.txt and those under it"; else media_said="names of media.txt and those under them"; fi
    pass "the media VM's rules are written for VM_MEDIA_HOST ${VM_MEDIA_HOST}, which resolves the ${kept} ${media_said}, whatever the household's lists say"
  fi
fi

# The work network's rules (docs/10-work-devices.md §7), from the same
# --print-rules, which refuses a work.txt it cannot write rules from and a
# WORK_SUBNET that is not a plain network. Where the range may lie is judged
# with the other segments, above.
if (( rules_written == 1 )); then
  if [[ -z "${WORK_SUBNET:-}" ]]; then
    pass "the work network's names in config/static/adguard/work.txt are well formed, and no rules are written while WORK_SUBNET is empty"
  elif grep -qxF "@@*\$client=${WORK_SUBNET}" <<<"${vacuum_rules}"; then
    refused="$(awk -v s="\$client=${WORK_SUBNET},important" 'substr($0, 1, 2) == "||" && substr($0, length($0) - length(s) + 1) == s' <<<"${vacuum_rules}" | grep -c .)"
    pass "the work network's rules are written for WORK_SUBNET ${WORK_SUBNET}, which may not resolve the ${refused} $( ((refused == 1)) && echo name || echo names) of work.txt and those under them, and meets no household list"
  else
    bad "the work network's rules for WORK_SUBNET ${WORK_SUBNET} lack the exception that keeps the household's lists off it"
  fi
fi

# The household's blocked topics (docs/decisions.md, The household's blocked
# topics follow .env), resolved as make reload resolves them before it asks
# AdGuard's catalogue, which refuses a topics.tsv it cannot read, a list there
# that filters.tsv also holds, a names file it cannot write rules from, and a
# word that is not one in lower case. A word that is no topic must be a
# service or group of AdGuard's catalogue, which only AdGuard holds, so make
# reload judges it, and changes nothing while one is unknown.
if ! topics="$(./scripts/adguard-filters.sh --print-topics 2>&1)"; then
  bad "ADGUARD_BLOCK cannot be applied: ${topics}"
elif ! said="$(python3 -c 'import json, sys
d = json.loads(sys.argv[1])
def words(xs):
    return ", ".join(xs[:-1]) + " and " + xs[-1] if len(xs) > 1 else "".join(xs)
t, o = d["topics"], d["others"]
listed = [x["topic"] for x in d["lists"]]
named = [x["topic"] for x in d["files"] if x["on"]]
n = sum(1 for r in d["rules"] if r.startswith("||"))
how = (["the list%s of %s" % ("" if len(listed) == 1 else "s", words(listed))] if listed else []) + \
    (["%d name%s of %s in Custom filtering rules" % (n, "" if n == 1 else "s", words(named))] if named else [])
said = "the %s %s of topics.tsv, with %s" % ("topic" if len(t) == 1 else "topics", words(t), " and ".join(how)) if t \
    else "no topic of topics.tsv"
if o:
    said += ", besides %s, which AdGuard'"'"'s catalogue must hold at make reload" % words(o)
elif not t:
    said = "nothing, so the household meets no topic'"'"'s list and no blocked service"
print(said)' "${topics}" 2>&1)"; then
  bad "adguard-filters.sh --print-topics did not print the JSON this check reads: ${said}"
else
  if [[ -n "${ADGUARD_BLOCK+set}" ]]; then
    pass "ADGUARD_BLOCK=${ADGUARD_BLOCK} names ${said}"
  else
    pass "ADGUARD_BLOCK, which .env leaves out, takes .env.example's $(sed -n 's/^ADGUARD_BLOCK=//p' .env.example), which names ${said}"
    note "ADGUARD_BLOCK is not in .env, so make reload blocks .env.example's topics: add the line to choose them"
  fi
fi

# ---------------------------------------------------------------------------
# The diagrams are documentation that can break silently. A mermaid block that
# does not parse renders as a red error box on GitHub, and a diagram naming a
# variable this deployment does not have is the same defect as a check that
# cannot fail: it looks like information. Full parsing needs the mermaid
# library, which has no business on a Pi. These are the failures that can be
# caught without it. They are the repository's alone, so make setup leaves
# them out.
# ---------------------------------------------------------------------------
if ((INSTALL)); then
  :
elif ! mermaid="$(python3 - README.md AGENTS.md docs/*.md 2>&1 <<'MERMAIDPY'
import pathlib, re, sys

# GitHub renders these. Anything else: a typo in the type, or a diagram kind
# from a newer mermaid than GitHub ships: shows an error box, not a diagram.
RENDERABLE = {
    "flowchart", "graph", "sequenceDiagram", "stateDiagram", "stateDiagram-v2",
    "classDiagram", "erDiagram", "journey", "gantt", "pie", "gitGraph",
    "mindmap", "timeline", "quadrantChart", "requirementDiagram", "C4Context",
    "sankey-beta", "block-beta", "xychart-beta",
}
known = set(re.findall(r"(?m)^([A-Za-z_][A-Za-z0-9_]*)=",
                       pathlib.Path(".env.example").read_text()))
problems, blocks = [], 0

for path in sys.argv[1:]:
    lines = pathlib.Path(path).read_text().splitlines()
    inside, start, buf = False, 0, []
    for n, line in enumerate(lines, 1):
        if not inside and re.match(r"^\s*```mermaid\s*$", line):
            inside, start, buf = True, n, []
            continue
        if inside and re.match(r"^\s*```\s*$", line):
            inside, blocks = False, blocks + 1
            body = [b for b in buf if b.strip() and not b.strip().startswith("%%")]
            where = "%s:%d" % (path, start)
            if not body:
                problems.append("%s: empty mermaid block" % where)
                continue
            kind = body[0].strip().split()[0].rstrip(";")
            if kind not in RENDERABLE:
                problems.append("%s: '%s' is not a diagram type GitHub renders" % (where, kind))
            for b in buf:
                # A hardcoded colour is chosen while looking at one GitHub theme
                # and is unreadable in the other, which nobody checks.
                if re.search(r"(?:fill|stroke|color)\s*:\s*#", b):
                    problems.append("%s: hardcoded colour, unreadable in one theme: %s"
                                    % (where, b.strip()[:52]))
                for var in re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", b):
                    if var not in known:
                        problems.append("%s: ${%s} is not in .env.example" % (where, var))
            continue
        if inside:
            buf.append(line)
    if inside:
        problems.append("%s:%d: mermaid fence is never closed" % (path, start))

print("\n".join("      " + p for p in sorted(set(problems))))
print("COUNT=%d" % blocks)
MERMAIDPY
)" || [[ ! "${mermaid}" =~ COUNT=([0-9]+)$ ]]; then
  bad "the diagram check did not run to completion: unverified, not passed:"
  printf '%s\n' "${mermaid}" | sed 's/^/      /' | head -n 20
else
  mermaid_count="${BASH_REMATCH[1]}"
  mermaid_problems="$(printf '%s' "${mermaid%COUNT=*}" | sed '/^[[:space:]]*$/d')"
  if [[ -z "${mermaid_problems}" ]]; then
    pass "${mermaid_count} mermaid diagrams are well formed and name only real variables"
  else
    bad "the documentation diagrams have problems:"
    printf '%s\n' "${mermaid_problems}"
  fi
fi

# ---------------------------------------------------------------------------
# The standby is a host of its own, and every way the two drift is silent
# until the day it takes over: a different AdGuard answers differently, a
# different Unbound validates differently, and a VRRP parameter that differs
# gives two MASTERs rather than an error. The standby reads nothing of this
# directory, so the comparison lives here, against standby/ beside it.
# With failover off there is no keepalived, no sync and no standby to drift
# from, so this Pi is not held to the Zero's files: turning failover on runs
# the comparison before anything takes the address, and CI runs it with the
# failover fixture on each release candidate that changes either side.
# ---------------------------------------------------------------------------
STANDBY_REPO="${STANDBY_REPO:-${ROOT}/../standby}"
if [[ -z "${DNS_VIP:-}${STANDBY_LAN_IP:-}" ]]; then
  note "standby parity not needed: failover is off, so no standby runs these pins. Turning it on compares them"
elif [[ ! -f "${STANDBY_REPO}/compose.yaml" ]]; then
  note "standby parity NOT checked: no standby/ at ${STANDBY_REPO} (set STANDBY_REPO)"
else
  parity="$(IOT_SUBNET="${IOT_SUBNET:-}" WORK_SUBNET="${WORK_SUBNET:-}" DNS_VIP="${DNS_VIP:-}" \
            python3 - "${STANDBY_REPO}" 2>&1 <<'PARITYPY'
import os, pathlib, re, sys

gw, sb = pathlib.Path("."), pathlib.Path(sys.argv[1])

def read(path):
    try:
        return path.read_bytes()
    except OSError:
        return None

def same_bytes(ours, theirs, label, why):
    a, b = read(gw / ours), read(sb / theirs)
    if b is None:
        print("FAIL the standby has no %s" % theirs)
    elif a != b:
        print("FAIL the standby's %s differs from %s: %s" % (theirs, ours, why))
    else:
        print("OK   %s" % label)

def pins(path):
    found = {}
    text = (read(path) or b"").decode(errors="replace")
    for ref in re.findall(r"(?m)^\s*image:\s*[\"']?([^\s\"'#]+)", text):
        # The tag and its digest: both hosts run the same bytes, not just the
        # same name for them.
        bare, _, digest = ref.partition("@")
        repo, _, tag = bare.rpartition(":")
        repo = re.sub(r"^docker\.io/", "", repo)
        if repo in ("adguard/adguardhome", "klutchell/unbound"):
            found.setdefault(repo, set()).add(tag + ("@" + digest[:19] if digest else ""))
    return found

ours, theirs = pins(gw / "stacks/dns.yaml"), pins(sb / "compose.yaml")
drift = []
for repo in ("adguard/adguardhome", "klutchell/unbound"):
    a, b = ours.get(repo, set()), theirs.get(repo, set())
    if len(a) != 1 or a != b:
        drift.append("%s: %s here, %s on the standby" % (repo, ",".join(sorted(a)) or "none",
                                                         ",".join(sorted(b)) or "none"))
if drift:
    print("FAIL image pins differ: bump the standby first, then the Pi: %s" % "; ".join(drift))
else:
    print("OK   AdGuard and Unbound pins are identical on both hosts")

same_bytes("config/static/unbound/unbound.conf", "config/static/unbound/gateway.conf",
           "the standby's Unbound includes this unbound.conf byte for byte",
           "copy it across unchanged: the standby's sizing belongs in its own unbound.conf")
same_bytes("config/static/keepalived/dns-health.sh", "config/static/keepalived/dns-health.sh",
           "dns-health.sh is byte-identical, so a given fault costs both nodes the same weight",
           "a probe that differs breaks the priority order the weights were chosen for")
same_bytes("scripts/lib.sh", "scripts/lib.sh", "scripts/lib.sh is byte-identical",
           "load_env must parse .env the same way on both hosts")
same_bytes("scripts/render.sh", "scripts/render.sh", "scripts/render.sh is byte-identical",
           "both are links to ../../tools/render-pi.sh, and a file in a link's place is a copy to keep in step")

# keepalived: the parameters both instances must agree on, and the scripts that
# must cost both nodes the same. ${VAR} is read as a token, so its braces do
# not end a block.
def keepalived(path):
    raw = read(path)
    if raw is None:
        return None
    lines = []
    for line in raw.decode(errors="replace").splitlines():
        line = re.split(r"[#!]", line, maxsplit=1)[0].strip()
        if line:
            lines.append(re.sub(r"\s+", " ", re.sub(r"\$\{(\w+)\}", r"<\1>", line)))
    text = "\n".join(lines)
    conf = {}
    for key in ("vrrp_version", "virtual_router_id", "advert_int"):
        conf[key] = re.findall(r"(?m)^%s (\S+)$" % key, text)
    conf["virtual_ipaddress"] = re.findall(r"(?ms)^virtual_ipaddress \{\n(.*?)\n?\}", text)
    for name, body in re.findall(r"(?ms)^vrrp_script (\w+) \{\n(.*?)\n?\}", text):
        conf["script " + name] = body.splitlines()
    conf["lines"] = lines
    return conf

def adguard(body):
    own, rest = {}, []
    for line in body or []:
        m = re.match(r'(script "\S+ adguard|interval|weight) (\S+)(.*)$', line)
        if m:
            own[m.group(1).split()[0]] = m.group(2)
            line = "%s <OWN>%s" % (m.group(1), m.group(3))
        rest.append(line)
    return own, rest

tmpl = "config/templates/keepalived/keepalived.conf.tmpl"
ka_gw, ka_sb = keepalived(gw / tmpl), keepalived(sb / tmpl)
if ka_sb is None:
    print("FAIL the standby has no %s" % tmpl)
elif ka_gw is None:
    print("FAIL the gateway has no %s" % tmpl)
else:
    diff = []
    for key in ("vrrp_version", "virtual_router_id", "advert_int", "virtual_ipaddress",
                "script unbound", "script clock"):
        if len(ka_gw.get(key) or []) == 0:
            diff.append("%s not found here" % key)
        elif ka_gw.get(key) != ka_sb.get(key):
            diff.append(key)
    own_gw, body_gw = adguard(ka_gw.get("script adguard"))
    own_sb, body_sb = adguard(ka_sb.get("script adguard"))
    for key, want_gw, want_sb, what in (
            ("script", "<PI_LAN_IP>", "<STANDBY_LAN_IP>", "ask each node's own address"),
            ("interval", "2", "5", "run every 2 s here and every 5 s on the standby (docs/07-standby.md §3)")):
        if (own_gw.get(key), own_sb.get(key)) != (want_gw, want_sb):
            diff.append("the adguard probe must %s, not %s here and %s on the standby"
                        % (what, own_gw.get(key), own_sb.get(key)))
    if body_gw != body_sb:
        diff.append("script adguard beyond its target, interval and weight")
    if diff:
        print("FAIL the keepalived templates disagree: differing VRRP parameters give two "
              "MASTERs, and differing scripts break the priority order: %s" % ", ".join(diff))
    else:
        print("OK   VRRP version, router id, advert interval, VIP and health scripts agree")

# What the parameters above do not make: the priority order docs/07-standby.md
# §3 sets out. Each node's base priority and weights, the Pi's preempt_delay and
# handover, no nopreempt to keep either deferring to a node it should outbid,
# the same probes tracked on both, and each taking adverts from the other alone,
# at TTL 255.
def blocks(lines):
    root, stack = [], []
    for line in lines:
        if line.endswith("{"):
            node = (line[:-1].strip(), [])
            (stack[-1][1] if stack else root).append(node)
            stack.append(node)
        elif line == "}":
            if not stack:
                return None
            stack.pop()
        else:
            (stack[-1][1] if stack else root).append((line, None))
    return None if stack else root

def order(conf, node, peer, priority, delay, weights, handover):
    tree = blocks(conf["lines"])
    if tree is None:
        return ["%s's template does not close every block it opens" % node]
    inst = [kids for head, kids in tree if kids is not None and head.startswith("vrrp_instance ")]
    if len(inst) != 1:
        return ["%s's template has %d vrrp_instance blocks, not one" % (node, len(inst))]
    keys = [line.split() for line, kids in inst[0] if kids is None]
    sub = {head: [line for line, _ in kids] for head, kids in inst[0] if kids is not None}
    value = lambda key: [k[1] if len(k) > 1 else "" for k in keys if k[0] == key]
    wrong = []
    if value("priority") != [priority]:
        wrong.append("%s's priority is %s, not %s" % (node, " ".join(value("priority")) or "unset", priority))
    if value("preempt_delay") != ([delay] if delay else []):
        wrong.append("%s's preempt_delay is %s, not %s" % (node, " ".join(value("preempt_delay")) or "unset",
                                                           delay or "unset"))
    if value("nopreempt"):
        wrong.append("%s sets nopreempt" % node)
    if sorted(sub.get("track_script") or []) != ["adguard", "clock", "unbound"]:
        wrong.append("%s tracks %s, not adguard, unbound and clock" % (node, ", ".join(sub.get("track_script") or [])
                                                                        or "no script"))
    if sub.get("unicast_peer") != ["<%s> min_ttl 255 max_ttl 255" % peer]:
        wrong.append("%s's unicast_peer is %s, not <%s> min_ttl 255 max_ttl 255"
                     % (node, " / ".join(sub.get("unicast_peer") or []) or "absent", peer))
    files = [kids for head, kids in tree if head == "track_file handover" and kids is not None]
    weight = [l.split()[1] for kids in files for l, _ in kids if l.split()[0] == "weight" and len(l.split()) > 1]
    if (sub.get("track_file") or []) != (["handover"] if handover else []):
        wrong.append("%s's instance tracks the files %s, not %s" % (node, ", ".join(sub.get("track_file") or [])
                                                                     or "none", handover and "handover" or "none"))
    elif handover and weight != [handover]:
        wrong.append("%s's track_file handover weighs %s, not %s" % (node, " ".join(weight) or "nothing", handover))
    for name, want in weights:
        got = [l.split()[1] for l in conf.get("script " + name) or [] if l.startswith("weight ")]
        if got != [want]:
            wrong.append("%s's %s probe weighs %s, not %s" % (node, name, " ".join(got) or "nothing", want))
    return wrong

if ka_gw is not None and ka_sb is not None:
    wrong = (order(ka_gw, "this Pi", "STANDBY_LAN_IP", "150", "30",
                   (("adguard", "-120"), ("unbound", "-60"), ("clock", "-60")), "-100")
             + order(ka_sb, "the standby", "PI_LAN_IP", "100", None,
                     (("adguard", "-90"), ("unbound", "-60"), ("clock", "-60")), None))
    if wrong:
        print("FAIL the keepalived instances do not keep the priority order docs/07-standby.md §3 sets "
              "out: %s" % "; ".join(wrong))
    else:
        print("OK   the Pi at 150 with preempt_delay 30 and its handover at -100, the standby at 100, "
              "neither nopreempt, each weighting the same three probes as docs/07-standby.md §3 has "
              "them, and each taking adverts from the other alone at TTL 255")

# Where the sync pushes: REPLICA1_URL here, and on the standby the port it
# publishes on STANDBY_LAN_IP, its forward grant from the Pi, and the port
# adguard-setup.sh gives AdGuard's HTTPS.
dns = (read(gw / "stacks/dns.yaml") or b"").decode(errors="replace")
url = re.search(r"(?m)^\s*REPLICA1_URL:\s*[\"']?https://\$\{STANDBY_LAN_IP[^}]*\}:(\d+)[\"']?\s*$", dns)
if not url:
    print("FAIL stacks/dns.yaml has no REPLICA1_URL of https://${STANDBY_LAN_IP}:<port>")
else:
    port = url.group(1)
    compose_sb = (read(sb / "compose.yaml") or b"").decode(errors="replace")
    nft_sb = "\n".join(re.sub(r"#.*", "", l) for l in (read(sb / "config/templates/nftables/standby.nft.tmpl")
                                                         or b"").decode(errors="replace").splitlines())
    setup_sb = (read(sb / "scripts/adguard-setup.sh") or b"").decode(errors="replace")
    pub = re.findall(r"(?m)^\s*-\s*[\"']?\$\{STANDBY_LAN_IP[^}]*\}:%s:(\d+)/tcp[\"']?\s*$" % port, compose_sb)
    missing = []
    if len(pub) != 1:
        missing.append("compose.yaml publishes ${STANDBY_LAN_IP}:%s/tcp %d times, not once" % (port, len(pub)))
    elif not re.search(r"[\"']port_https[\"']:\s*%s\b" % pub[0], setup_sb):
        missing.append("adguard-setup.sh does not set port_https to %s, where compose.yaml forwards %s"
                       % (pub[0], port))
    if not re.search(r"(?m)\bct status dnat tcp dport %s ip saddr \$\{PI_LAN_IP\} accept\b" % port, nft_sb):
        missing.append("standby.nft.tmpl has no 'ct status dnat tcp dport %s ip saddr ${PI_LAN_IP} accept'"
                       % port)
    if missing:
        print("FAIL the standby does not serve the sync as this Pi pushes it, to https://STANDBY_LAN_IP:%s "
              "from PI_LAN_IP alone: %s" % (port, "; ".join(missing)))
    else:
        print("OK   the standby publishes, admits from the Pi and serves HTTPS on %s, where REPLICA1_URL "
              "pushes" % port)

# The IoT and work networks' DNS while the standby holds DNS_VIP: the router
# routes each there as it does here, and the standby answers it only if its
# firewall takes the range into the set its DNS grant names. Its own .env must
# give the same value, which this checkout cannot see. Its validate.sh holds
# the rendered grant to it.
def text(path):
    return "\n".join(re.sub(r"#.*", "", l) for l in (read(sb / path) or b"").decode(errors="replace").splitlines())

for name, label in (("IOT_SUBNET", "the IoT network"), ("WORK_SUBNET", "the work network")):
    net = os.environ.get(name, "")
    if not net or not os.environ.get("DNS_VIP"):
        continue
    tmpl = text("config/templates/nftables/standby.nft.tmpl")
    sets = {}
    for set_name, body in re.findall(r"(?ms)^\s*set (\w+) \{\n(.*?)^\s*\}", tmpl):
        m = re.search(r"\belements\s*=\s*\{\s*\$\{(\w+)\}\s*\}", body)
        sets[set_name] = m.group(1) if m else None
    grant = re.search(r"\bth dport 53 ip saddr @(\w+) accept\b", tmpl)
    missing = []
    if not grant or sets.get(grant.group(1)) != "DNS_CLIENTS":
        missing.append("standby.nft.tmpl's DNS grant does not take its sources from ${DNS_CLIENTS}")
    if not re.search(r"(?m)^\s*export DNS_CLIENTS=.*\$\{%s\b" % name, text("scripts/dns-clients.sh")):
        missing.append("scripts/dns-clients.sh does not derive DNS_CLIENTS from %s" % name)
    if not re.search(r"(?m)^%s=" % name, text(".env.example")):
        missing.append(".env.example declares no %s" % name)
    if missing:
        print("FAIL the standby cannot answer %s %s while it holds DNS_VIP: update its checkout: %s"
              % (label, net, "; ".join(missing)))
    else:
        print("OK   the standby answers %s's DNS while it holds DNS_VIP, once its own .env "
              "names %s=%s" % (label, name, net))
print("DONE")
PARITYPY
)"
  if [[ "${parity}" != *DONE ]]; then
    bad "the standby parity check did not run to completion: unverified, not passed:"
    printf '%s\n' "${parity}" | sed 's/^/      /'
  else
    while IFS= read -r line; do
      case "${line}" in
        OK*)   pass "standby: ${line#OK   }" ;;
        FAIL*) bad "standby: ${line#FAIL }" ;;
      esac
    done <<<"${parity}"
  fi
fi

# ---------------------------------------------------------------------------
# Each VM runs a directory of its own in this repository: the media VM
# media/, the apps VM apps/, the personal VM personal/. A port that moves on one
# side only is a route that answers 502 or a published port nothing routes to.
# A monitor that asks another path than the service's healthcheck is green
# while the service is not, or red for good. A profile on one side only is an
# optional service watched while it is off, or never, and a sign-in configured
# there for another client, issuer, return address or secret than access.yaml
# declares here fails only when someone signs in. Compared here, against each
# sibling directory, like the standby. With none at the path, nothing is
# compared, and the note says so. With no .env there, nothing that lives only
# in it.
# ---------------------------------------------------------------------------
# Prints one parity check's lines, each under its VM's name. Anything without
# its DONE, a traceback included, is a check that did not run.
parity_report() {
  local label="$1" out="$2" line
  if [[ "${out}" != *DONE ]]; then
    bad "the ${label} parity check did not run to completion: unverified, not passed:"
    printf '%s\n' "${out}" | sed 's/^/      /'
    return 0
  fi
  while IFS= read -r line; do
    case "${line}" in
      OK*)   pass "${label}: ${line#OK   }" ;;
      FAIL*) bad "${label}: ${line#FAIL }" ;;
      NOTE*) note "${label}: ${line#NOTE }" ;;
    esac
  done <<<"${out}"
}

# One VM against its checkout: label, checkout, the VM's address variable, the
# template of its routes here, the variable holding its COMPOSE_PROFILES here,
# and whether its OpenID clients are compared in this generic way (1) or, as
# the media VM's are, by a block of their own (0). Returns 1 when there is no
# checkout, so that block is skipped too. The address and profile variables
# are passed by name through env, since "${hostvar}=..." before a command is a
# word, not an assignment, and bash would run it.
sibling_parity() {
  local label="$1" repo="$2" hostvar="$3" template="$4" profvar="$5" clients="$6" out
  # A VM with no address is not set up yet (docs/08-proxmox.md §13): nothing
  # here routes to it or watches it, so there is nothing to hold its directory
  # to until its address is set, when this compares it again.
  if [[ -z "${!hostvar:-}" ]]; then
    note "${label}/ is not compared: ${hostvar} is empty, so this Pi fronts no ${label} VM yet (docs/08-proxmox.md §13)"
    return 1
  fi
  if [[ ! -f "${repo}/compose.yaml" || ! -d "${repo}/stacks" ]]; then
    note "${label} parity NOT checked: no ${label}/ directory at ${repo} (set ${label^^}_REPO)"
    return 1
  fi
  out="$(env LABEL="${label}" HOSTVAR="${hostvar}" PROFVAR="${profvar}" CLIENTS="${clients}" \
             "${hostvar}=${!hostvar:-}" "${profvar}=${!profvar:-}" DOMAIN="${DOMAIN:-}" \
             PI_LAN_IP="${PI_LAN_IP:-}" ADMIN_SUBNET="${ADMIN_SUBNET:-}" \
             python3 - "${repo}" "${template}" "${TRAEFIK_MODEL}" "${RENDERED}/.authentik.json" \
             "${RENDERED}/.kuma.json" 2>&1 <<'SIBLINGPY'
# argv: the VM's directory, the gateway's template of its routes, Traefik's
# model, and the declared Authentik state and monitors. The secrets the
# clients' comparison reads are this .env's, which load_env has exported.
import csv, json, os, pathlib, re, sys
from urllib.parse import urljoin, urlsplit

repo, template = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
label, hostvar, profvar = os.environ["LABEL"], os.environ["HOSTVAR"], os.environ["PROFVAR"]
name, vm, domain = label + "/", os.environ[hostvar], os.environ["DOMAIN"].lower()
var = re.escape(hostvar)
# ${DOMAIN}, bare or with the :? or :- the stacks take, as the siblings write it.
DOMAIN_REF = r"\$\{DOMAIN(?::?[?-][^}]*)?\}"
try:
    import yaml
except ImportError:
    yaml = None


def load(path):
    try:
        return json.loads(pathlib.Path(path).read_text())
    except (OSError, ValueError):
        return None


# The ports, read as the routes and the stacks write them: a route here is a
# single-quoted http(s)://${VAR}:<port>, a publish there a short-syntax list
# item, quoted or not, whose variable has at most a :? modifier, and whose
# protocol, if named, follows the container's port. The VM's routes are its
# template's and those of any template named for it with a suffix, such as
# personal-polled.yaml.tmpl, whose routes wake nothing.
stem = template.name.split(".")[0]
files = [t.read_text() for t in sorted(template.parent.glob(stem + "*.yaml.tmpl"))
         if t.name == template.name or t.name.startswith(stem + "-")]
routes = "".join(files)
routed = {int(p) for p in re.findall(r"url:\s*'https?://\$\{%s\}:(\d+)'" % var, routes)}
published = {}
for stack in sorted(repo.glob("stacks/*.yaml")):
    for host, inner in re.findall(r"(?m)^\s*-\s*[\"']?\$\{%s(?::\?[^}]*)?\}:(\d+):(\d+)" % var, stack.read_text()):
        published[int(host)] = (int(inner), stack.name)


# Its services, as the stacks read them: anchors merged, an environment written
# as a list read as the mapping it is.
theirs, used, owner, unreadable = {}, set(), {}, []
if yaml is None:
    print("NOTE %s's services NOT read: PyYAML is missing, so its monitors, publishes and sign-ins are not compared"
          % name)
for stack in sorted(repo.glob("stacks/*.yaml")) if yaml else []:
    try:
        doc = yaml.safe_load(stack.read_text()) or {}
    except yaml.YAMLError as exc:
        print("FAIL %sstacks/%s cannot be read: %s" % (name, stack.name, " ".join(str(exc).split())[:160]))
        continue
    for svc_name, svc in ((doc.get("services") or {}) if isinstance(doc, dict) else {}).items():
        svc = svc if isinstance(svc, dict) else {}
        environment = svc.get("environment") or {}
        if isinstance(environment, list):
            environment = dict(str(e).partition("=")[::2] for e in environment)
        svc["environment"] = {str(k): "" if v is None else str(v) for k, v in environment.items()}
        theirs[svc_name] = svc
        used.update(svc.get("profiles") or [])
        # Who publishes each port, for a monitor that must ask its own
        # service: a publish this cannot read is one the route check above
        # cannot see either.
        for entry in svc.get("ports") or []:
            m = re.fullmatch(r"\$\{%s(?::\?[^}]*)?\}:(\d+):(\d+)(?:/(?:tcp|udp))?" % var, str(entry)) \
                if isinstance(entry, str) else None
            if m:
                owner[int(m.group(1))] = svc_name
            else:
                unreadable.append("%s publishes %r" % (svc_name, entry))
if unreadable:
    print("FAIL %s: %s, which the route check cannot read. Publish each port as ${%s:?...}:HOST:CONTAINER, a "
          "short-syntax list item" % (name, "; ".join(unreadable), hostvar))

# A port Dozzle's agent publishes is no route: Dozzle dials it, and the block
# on agents below holds it to DOZZLE_REMOTE_AGENTS instead. Without PyYAML no
# service is read, so a port published from a stack that runs Dozzle's image
# is left out of the comparison, and said so.
agent_ports = {p for p, who in owner.items()
               if re.sub(r"^docker\.io/", "", str(theirs[who].get("image") or "")).split(":")[0] == "amir20/dozzle"
               and theirs[who].get("command") in (["agent"], "agent")}
if yaml is None:
    agent_ports = {p for p, (_, stack) in published.items() if "amir20/dozzle" in (repo / "stacks" / stack).read_text()}
    if agent_ports:
        print("NOTE %s's port%s %s NOT compared with the routes: PyYAML is missing, so a Dozzle agent's publish "
              "cannot be told from a service's" % (name, "s" if len(agent_ports) > 1 else "",
                                                     ", ".join(map(str, sorted(agent_ports)))))
# Nor is a port the Omada controller publishes for its devices: they dial it
# from the LAN, and the VM's own firewall admits them alone to it. Its
# interface is a route like any other, and the one port of it compared here.
device_ports = {p for p, who in owner.items()
                if re.sub(r"^docker\.io/", "", str(theirs[who].get("image") or "")).split(":")[0]
                == "mbentley/omada-controller"} - routed
agent_ports |= device_ports
if not routed:
    print("FAIL %s routes no http://${%s}:<port>: the pattern this check reads has changed" % (template.name, hostvar))
elif not published:
    print("FAIL %s/stacks publishes nothing on ${%s}: the pattern this check reads has changed" % (repo, hostvar))
else:
    unrouted, dangling = sorted(set(published) - routed - agent_ports), sorted(routed - set(published))
    if unrouted:
        print("FAIL %s publishes %s with no route here"
              % (name, ", ".join("%d (%s)" % (p, published[p][1]) for p in unrouted)))
    if dangling:
        print("FAIL %s routes %s, which %s does not publish" % (template.name, ", ".join(map(str, dangling)), name))
    if not unrouted and not dangling:
        print("OK   the %d routed ports are the %d %s publishes%s%s" % (
            len(routed), len(published) - len(agent_ports), name,
            ", beside its Dozzle agent's" if agent_ports - device_ports else "",
            ", beside the Omada devices' own" if device_ports else ""))

# A monitor of this VM is keyed by its service's name there. It waits for the
# profile that service runs under, asks a port that service publishes, or the
# one whose network it shares, and asks the path the service's own
# healthcheck asks, on the container port the VM maps that port to, or it
# reports an optional service down for good, watches another service, or calls
# healthy a path the service does not answer as health. And it asks by the
# name and the scheme that healthcheck gives, where it gives any: Dawarich
# answers 403 to a name but its own and 301 to a request not made by HTTPS.
def by_name(headers):
    said = ["%s: %s" % (k, re.sub(DOMAIN_REF, domain, str(v)).lower())
            for k, v in sorted((str(k).lower(), v) for k, v in headers) if k in ("host", "x-forwarded-proto")]
    return " (%s)" % ", ".join(said) if said else ""


mine = {p.strip() for p in os.environ[profvar].split(",") if p.strip()}
declared = load(sys.argv[5])
watched, behind, asks = {}, {}, {}
if not declared:
    print("NOTE the %s monitors NOT compared with %s: PyYAML or the declared monitors are missing" % (label, name))
elif yaml:
    watched = dict(declared["monitors"])
    watched.update(declared["skipped"])
    watched = {k: m for k, m in watched.items() if m["type"] == "http" and urlsplit(m["url"]).hostname == vm}
    wrong, unchecked = [], []
    for key, m in sorted(watched.items()):
        for router in m.get("routers") or []:
            behind[router] = key
        svc = theirs.get(key)
        if svc is None:
            wrong.append("monitor %s asks the %s VM, and %s has no service named %s" % (key, label, name, key))
            continue
        runs = svc.get("profiles") or []
        if len(runs) > 1:
            wrong.append("%s runs %s under %s, and a monitor waits for one profile" % (name, key, ", ".join(runs)))
        elif (runs[0] if runs else None) != m["profile"]:
            wrong.append("monitor %s waits for %s, and %s runs %s %s" % (
                key, "profile " + m["profile"] if m["profile"] else "no profile", name, key,
                "under profile " + runs[0] if runs else "whatever the profiles"))
        url = urlsplit(m["url"])
        shared = re.fullmatch(r"service:(.+)", str(svc.get("network_mode") or ""))
        shares = {key} | ({shared.group(1)} if shared else set())
        if url.port in owner and owner[url.port] not in shares:
            wrong.append("monitor %s asks :%s, which %s publishes for %s" % (key, url.port, name, owner[url.port]))
        test = " ".join(str(t) for t in ((svc.get("healthcheck") or {}).get("test") or []))
        health = re.search(r"(https?)://(?:localhost|127\.0\.0\.1):(\d+)(/[^\s'\"|]*)", test)
        inner = published.get(url.port, (url.port, None))[0]
        if not health:
            unchecked.append(key)
            continue
        named = by_name(re.findall(r"(?i)\b(host|x-forwarded-proto): *([^\s'\"]+)", test))
        asks[key] = (int(health.group(2)), health.group(3) + named)
        # With its query, which some health routes need: SABnzbd's version
        # is mode=version on its API.
        path = (url.path or "/") + ("?" + url.query if url.query else "") + by_name((m.get("headers") or {}).items())
        if asks[key] != (inner, path):
            wrong.append("monitor %s asks :%s%s (the container's :%s), and %s's healthcheck for %s asks :%s%s"
                         % (key, url.port, path, inner, name, key, health.group(2), asks[key][1]))
        if url.scheme != health.group(1):
            wrong.append("monitor %s asks over %s, and %s's healthcheck for %s asks over %s"
                         % (key, url.scheme, name, key, health.group(1)))
    unknown = sorted(mine - used)
    if unknown:
        wrong.append("%s names %s, which no %s service runs under" % (profvar, ", ".join(unknown), name))
    for w in wrong:
        print("FAIL " + w)
    if not wrong:
        print("OK   the %d %s monitors wait for the profiles their services run under, each asks a port its own "
              "service publishes, and the %d whose healthchecks name a URL ask what those ask, by the same name"
              % (len(watched), label, len(watched) - len(unchecked)))
    if unchecked:
        print("NOTE the paths of %s NOT compared: %s's healthcheck for each names no http(s)://127.0.0.1 or "
              "localhost URL" % (", ".join(unchecked), name))

# The VM's .env, where the shared values and the client secrets live. Its
# client IDs ship filled in .env.example, so with no .env they are read there.
envfile = repo / ".env"
served = {}
source = envfile if envfile.is_file() else repo / ".env.example"
values = {}
for line in source.read_text().splitlines() if source.is_file() else []:
    m = re.match(r"\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$", line)
    if m:
        values[m.group(1)] = m.group(2).strip()

# The names each routed service goes by here, from Traefik's routers. An app
# builds its links, redirects, CSRF origins and OpenID return address from the
# public address its environment gives it, so every https name in DOMAIN it is
# given, Authentik's apart, is the one the gateway routes it at. Another is a
# name whose links lead to some other route, or to nothing. A variable that
# names another app of the VM, as openNutrition's INTEGRATION_ORIGINS names
# openGym's origin, which its routes answer cross-origin, must name a route
# here to that VM. One that names a route of another VM the app calls, as
# Inbox Zero's OLLAMA_BASE_URL names the media VM's Ollama, names the router
# that serves it, on chain-personal-vm, which admits the personal VM alone,
# while the app runs and its .env asks for that provider.
PEER_ORIGINS = {("opennutrition", "INTEGRATION_ORIGINS")}
UPSTREAMS = {("inbox-zero", "OLLAMA_BASE_URL"): ("ollama", "chain-personal-vm@file", "INBOX_ZERO_LLM_PROVIDER", "ollama")}
model = load(sys.argv[3])
hosts = {}
if model is None:
    print("NOTE the names %s's services call themselves NOT compared with the routes: Traefik's routers could not be "
          "read" % name)
else:
    http = model["http"]

    # Each server behind a service: a failover's are its main service's and
    # its fallback's.
    def servers(ref, provider, seen=()):
        key = ref if "@" in ref else "%s@%s" % (ref, provider)
        svc = http["services"].get(key) or {}
        failover = svc.get("failover")
        if isinstance(failover, dict) and key not in seen:
            return [u for part in ("service", "fallback")
                    for u in servers(str(failover.get(part) or ""), key.rsplit("@", 1)[1], seen + (key,))]
        return [str(s.get("url")) for s in (svc.get("loadbalancer") or {}).get("servers") or []]

    for key, r in http["routers"].items():
        if any(urlsplit(u).hostname == vm for u in servers(str(r.get("service") or ""), key.rsplit("@", 1)[1])):
            hosts[key.rsplit("@", 1)[0]] = {
                h.lower() for h in re.findall(r"\bHost\(`([^`]+)`\)", str(r.get("rule") or ""))}
    wrong, naming = [], set()
    for router, key in sorted(behind.items()):
        svc = theirs.get(key)
        if svc is None or router not in hosts:
            continue
        for k, v in sorted(svc["environment"].items()):
            for label_ in re.findall(r"https://([A-Za-z0-9-]+)\.%s" % DOMAIN_REF, v):
                if label_.lower() == "auth":
                    continue
                naming.add(key)
                if (key, k) in UPSTREAMS:
                    router, chain, switch, wanted = UPSTREAMS[(key, k)]
                    upstream = http["routers"].get(router + "@file") or {}
                    up_hosts = {h.lower() for h in re.findall(r"\bHost\(`([^`]+)`\)", str(upstream.get("rule") or ""))}
                    up_chains = [m if "@" in m else m + "@file" for m in map(str, upstream.get("middlewares") or [])]
                    if values.get(switch) == wanted and set(svc.get("profiles") or []) <= mine and (
                            "%s.%s" % (label_.lower(), domain) not in up_hosts or chain not in up_chains):
                        wrong.append("%s's %s names https://%s.${DOMAIN} (%s) with %s=%s, and router %s does not "
                                     "serve it on %s: is the other VM's address set here?" % (
                                         name, key, label_, k, switch, wanted, router, chain.split("@")[0]))
                elif (key, k) in PEER_ORIGINS:
                    if not any("%s.%s" % (label_.lower(), domain) in h for h in hosts.values()):
                        wrong.append("%s's %s names https://%s.${DOMAIN} (%s), which no route here to %s serves" % (
                            name, key, label_, k, name))
                elif "%s.%s" % (label_.lower(), domain) not in hosts[router]:
                    wrong.append("%s's %s gives it https://%s.${DOMAIN} (%s), and router %s serves it at %s" % (
                        name, key, label_, k, router, ", ".join(sorted(hosts[router])) or "no host"))
    for w in wrong:
        print("FAIL " + w)
    if not wrong and naming:
        print("OK   the %d routed %s services that are given their own address (%s) are given the one their router "
              "serves" % (len(naming), name, ", ".join(sorted(naming))))

# Traefik keeps a server in its route while its health check passes and takes
# it out while it fails. One asking a path or port the service does not answer
# as health is a route that answers 503 with the service up, and one asking
# what answers while the service is not keeps a dead server in. Each asks what
# the service's own healthcheck asks, on the container port the VM maps the
# checked port to, as its monitor does. Held to the monitor alone, a path
# corrected there would leave this one behind. Traefik logs each failure too,
# so the check of a service that runs under a profile there is in a block on
# it, but for one a failover reads, which has to learn that the service is
# off. They are read from the templates, a block's mark as a key beside its
# check, so that each is compared whichever profiles .env names.
wrong, compared = [], []
asked = {urlsplit(m["url"]).port: key for key, m in watched.items()}
for text in files if asked else []:
    services = yaml.safe_load(re.sub(r"(?m)^( *)# block profile: (.+)\n *healthCheck:$",
                                     r"\1block: '\2'\n\1healthCheck:", text))["http"]["services"]
    read = [str(v) for s in services.values() for v in (s.get("failover") or {}).values()]
    for service, balancer in ((k, s.get("loadBalancer") or {}) for k, s in services.items()):
        check = balancer.get("healthCheck") or {}
        for server in balancer.get("servers") or [] if check else []:
            port = int(check.get("port") or urlsplit(server["url"]).port or 80)
            key = asked.get(port)
            if key is None or key not in theirs:
                continue
            compared.append(service)
            sends = dict(check.get("headers") or {}, **({"host": check["hostname"]} if check.get("hostname") else {}))
            got = (published.get(port, (port, None))[0], str(check.get("path") or "/") + by_name(sends.items()))
            if key in asks and got != asks[key]:
                wrong.append("service %s's health check asks :%s%s (the container's :%s), and %s's healthcheck for "
                             "%s asks :%s%s: Traefik takes a server out of the route while its check fails"
                             % (service, port, got[1], got[0], name, key, asks[key][0], asks[key][1]))
            want = " ".join([profvar] + theirs[key]["profiles"]) if theirs[key].get("profiles") and service not in read \
                else None
            if balancer.get("block") != want:
                wrong.append("service %s's health check is in %s, and must be in %s: Traefik logs one that fails each "
                             "time it asks, for good while its service is off, and a failover reads its main "
                             "service's always" % (service, *(
                                 "a block on profile " + b if b else "no block" for b in (balancer.get("block"), want))))
for w in wrong:
    print("FAIL " + w)
if compared and not wrong:
    print("OK   each health check on a route to %s (%s) asks what that service's own healthcheck asks, and waits for "
          "the profile it runs under" % (name, ", ".join(sorted(set(compared)))))

# The OpenID clients that return to this VM's routes, each to the service its
# router's monitor names, or to the one service that front depends on which
# signs in, where the front names no client itself: openGym's web container
# passes /api to opengym-api. The service there signs in with the client ID and
# secret its environment names as <APP>_SSO_CLIENT_ID and _SECRET, asks the
# endpoints under the client's own application, returns where the client
# allows, asks only for scopes the client maps, and holds the secret this .env
# gives the worker. A mismatch shows only as a failed sign-in.
if os.environ["CLIENTS"] == "1":
    expected = load(sys.argv[4]) or {}
    clients = expected.get("oidc")
    # A client access.yaml applies only under conditions this .env does not
    # meet is compared all the same, but for its secret, which it waits for.
    unapplied = expected.get("unapplied") or {}
    if clients is not None:
        clients = dict(clients, **unapplied)
    if clients is None or model is None or not declared or yaml is None:
        print("NOTE %s's sign-ins NOT compared: access.yaml, Traefik's routers, the monitors or PyYAML could not be "
              "read" % name)
    else:
        SSO = {kind: re.compile(r"\$\{([A-Z0-9_]+)_SSO_CLIENT_%s(?::?[?-][^}]*)?\}" % kind)
               for kind in ("ID", "SECRET")}
        signs_in = {}
        for key, svc in theirs.items():
            text = "\n".join(svc["environment"].values())
            ids, secrets = set(SSO["ID"].findall(text)), set(SSO["SECRET"].findall(text))
            if ids or secrets:
                signs_in[key] = (ids, secrets)
        GENERIC = {"authorize", "token", "userinfo", "introspect", "revoke", "device"}

        def signer(key):
            if key in signs_in or key not in theirs:
                return key
            deps = sorted(d for d in theirs[key].get("depends_on") or [] if d in signs_in)
            return deps[0] if len(deps) == 1 else key

        # The return address an app sends when no *_REDIRECT_URL or
        # *_CALLBACK_URL names it, derived as the app derives it: Actual's
        # new URL("/openid/callback", ACTUAL_OPENID_SERVER_HOSTNAME),
        # Ghostfolio's ROOT_URL + "/api/auth/oidc/callback" unless its
        # OIDC_CALLBACK_URL names one, linkding's (mozilla-django-oidc) the
        # host it was asked at + LD_CONTEXT_PATH + "oidc/callback/", and
        # Nametag's (NextAuth) NEXTAUTH_URL + "/api/auth/callback/" + its
        # provider's ID, oidc (lib/auth.ts at 0.70.0). Each is a list of
        # (address, or None for a base not given, how it is built). None for
        # an app this does not know.
        def built_returns(svc, names):
            m = re.fullmatch(r"(?:docker\.io/)?([^@:]+(?::\d+/[^@:]+)?)(?::[\w.-]+)?(?:@\S+)?",
                             str(svc.get("image") or ""))
            image = m.group(1) if m else ""
            env = {k: re.sub(DOMAIN_REF, domain, v) for k, v in svc["environment"].items()}
            if image == "actualbudget/actual-server":
                base = env.get("ACTUAL_OPENID_SERVER_HOSTNAME")
                return [(urljoin(base, "/openid/callback") if base else None,
                         "/openid/callback on ACTUAL_OPENID_SERVER_HOSTNAME")]
            if image == "ghostfolio/ghostfolio":
                if env.get("OIDC_CALLBACK_URL"):
                    return []
                base = env.get("ROOT_URL")
                return [(base + "/api/auth/oidc/callback" if base else None, "ROOT_URL + /api/auth/oidc/callback")]
            if image == "sissbruecker/linkding":
                return [("https://%s/%soidc/callback/" % (h, env.get("LD_CONTEXT_PATH", "")),
                         "the host it is asked at + LD_CONTEXT_PATH + oidc/callback/") for h in sorted(names)]
            if image == "ghcr.io/mattogodoy/nametag":
                base = env.get("NEXTAUTH_URL")
                return [(base.rstrip("/") + "/api/auth/callback/oidc" if base else None,
                         "NEXTAUTH_URL + /api/auth/callback/oidc")]
            return None

        wrong, notes, unreturned = [], [], []
        for cname, c in sorted(clients.items()):
            returns = {entry.partition(" ")[2] for entry in c.get("redirect_uris") or []}
            # A router no monitor watches has None for its service, and sorts first.
            targets = sorted({(behind.get(router), router) for router, names in hosts.items()
                              for url in returns if (urlsplit(url).hostname or "").lower() in names},
                             key=lambda t: (t[0] or "", t[1]))
            for key, router in targets:
                if key is None:
                    wrong.append("client %s returns to router %s, which no monitor ties to a service of %s" % (
                        cname, router, name))
                    continue
                key = signer(key)
                served[key] = cname
                if key not in theirs:
                    continue
                ids, secrets = signs_in.get(key, (set(), set()))
                if len(ids) != 1 or ids != secrets:
                    wrong.append("client %s returns to %s's %s, whose environment names %s, not one "
                                 "<APP>_SSO_CLIENT_ID and its _SECRET" % (cname, name, key, ", ".join(sorted(
                                     ["%s_SSO_CLIENT_ID" % i for i in ids] + ["%s_SSO_CLIENT_SECRET" % s
                                                                              for s in secrets])) or "neither"))
                    continue
                app, = ids
                environment = theirs[key]["environment"]
                text = "\n".join(environment.values())
                for slug in sorted(set(re.findall(r"https://auth\.%s/application/o/([^/\s'\"]+)" % DOMAIN_REF, text))
                                   - GENERIC):
                    if slug != c["app"]:
                        wrong.append("%s's %s asks Authentik's application %s, and client %s is application %s"
                                     % (name, key, slug, cname, c["app"]))
                named = False
                for k, v in sorted(environment.items()):
                    if re.search(r"ISSUER(?:_URL)?$", k.upper()) and not re.fullmatch(
                            r"https://auth\.%s/application/o/%s/" % (DOMAIN_REF, re.escape(str(c["app"]))), v):
                        wrong.append("%s's %s has %s %r, not https://auth.${DOMAIN}/application/o/%s/, the issuer "
                                     "Authentik names in every token of client %s, trailing slash included"
                                     % (name, key, k, v, c["app"], cname))
                    if re.search(r"(?:^|_)(?:REDIRECT|CALLBACK)_UR[IL]$", k.upper()) and "LOGOUT" not in k.upper():
                        named = True
                        url = re.sub(DOMAIN_REF, domain, v)
                        if url not in returns:
                            wrong.append("%s's %s returns to %s (%s), which client %s does not allow: it allows %s"
                                         % (name, key, url, k, cname, ", ".join(sorted(returns))))
                    if re.search(r"(?:^|_)SCOPES?$", k.upper()):
                        mapped = {s.split(" ", 1)[0] for s in c.get("scopes") or []}
                        missing = sorted(set(re.findall(r"[A-Za-z0-9_.:-]+", v)) - mapped)
                        if missing:
                            wrong.append("%s's %s asks for %s (%s), which client %s maps no claim to: Authentik "
                                         "answers nothing for a scope its provider has no mapping for"
                                         % (name, key, ", ".join(missing), k, cname))
                built = built_returns(theirs[key], hosts.get(router, set()))
                if built is None and not named:
                    unreturned.append(key)
                for url, how in built or []:
                    if url is None:
                        wrong.append("%s's %s builds its return address as %s, and its environment gives it no base"
                                     % (name, key, how))
                    elif url not in returns:
                        wrong.append("%s's %s returns to %s (%s), which client %s does not allow: it allows %s"
                                     % (name, key, url, how, cname, ", ".join(sorted(returns))))
                if values.get("%s_SSO_CLIENT_ID" % app) != c["client_id"]:
                    wrong.append("%s's %s gives %s_SSO_CLIENT_ID %r, not %r, client %s's ID" % (
                        name, source.name, app, values.get("%s_SSO_CLIENT_ID" % app), c["client_id"], cname))
                if not envfile.is_file():
                    continue
                if cname in unapplied:
                    notes.append("%s's %s cannot sign in yet: client %s applies only while this .env holds %s"
                                 % (name, key, cname, " and ".join(unapplied[cname]["unmet"])))
                    continue
                if not values.get("%s_SSO_CLIENT_SECRET" % app):
                    notes.append("%s's %s sign-in is not configured there yet: its %s_SSO_CLIENT_SECRET is this "
                                 ".env's %s" % (name, key, app, c.get("secret_env")))
                elif values["%s_SSO_CLIENT_SECRET" % app] != os.environ.get(c.get("secret_env") or "", ""):
                    wrong.append("%s's %s_SSO_CLIENT_SECRET is not this .env's %s, client %s's secret" % (
                        name, app, c.get("secret_env"), cname))
        for key in sorted(set(signs_in) - set(served)):
            wrong.append("%s's %s signs in with %s, and no client access.yaml declares returns to its route" % (
                name, key, ", ".join(sorted("%s_SSO_CLIENT_ID" % i for i in signs_in[key][0])) or "a client secret"))
        for w in wrong:
            print("FAIL " + w)
        for n in notes:
            print("NOTE " + n)
        if unreturned:
            print("NOTE the return addresses of %s's %s NOT compared: no *_REDIRECT_URL or *_CALLBACK_URL names one, "
                  "and this check does not know how the image builds it" % (name, ", ".join(sorted(set(unreturned)))))
        if not wrong:
            print("OK   %s" % ("the %d OpenID clients returning to %s's routes (%s) are the ones its services sign in "
                               "with: each ID, as its %s has it, each issuer and endpoint under the client's own "
                               "application, each %sscope the client allows%s"
                               % (len(served), name, ", ".join(sorted(served.values())),
                                  ".env" if envfile.is_file() else ".env.example",
                                  "" if unreturned else "return address, named or as the app builds it, and ",
                                  ", and each secret this .env's" if envfile.is_file() and not notes else "")
                               if served else "no OpenID client returns to %s's routes, and none of its services "
                               "signs in through one" % name))

# The Dozzle agents this VM runs: a service on Dozzle's image whose command is
# its agent.
agents = {}
for key, svc in sorted(theirs.items()):
    image = re.sub(r"^docker\.io/", "", str(svc.get("image") or ""))
    if image.split(":")[0] == "amir20/dozzle" and svc.get("command") in (["agent"], "agent"):
        agents[key] = svc

# The values both .env files hold, compared as each directory's own scripts
# read them, KEY=value alone.
if envfile.is_file():
    keys = ("DOMAIN", "PI_LAN_IP", hostvar, "ADMIN_SUBNET")
    listed = "%s and %s" % (", ".join(keys[:-1]), keys[-1])
    differ = [k for k in keys if values.get(k, "").lower() != os.environ[k].lower()]
    if differ:
        print("FAIL %s between this .env and %s's: %s" % (
            "%s differs" % differ[0] if len(differ) == 1 else "%s differ" % ", ".join(differ), name,
            "; ".join("%s here, %s there" % (os.environ[k], values.get(k, "absent")) for k in differ)))
    else:
        print("OK   %s agree with %s's .env" % (listed, name))
    running = {p.strip() for p in values.get("COMPOSE_PROFILES", "").split(",") if p.strip()}
    if running != mine:
        print("FAIL %s is not %s's COMPOSE_PROFILES (%s), so Uptime Kuma watches the wrong optional services" % (
            profvar, name, "; ".join(part for part in (
                "only here: " + ", ".join(sorted(mine - running)) if mine - running else "",
                "only there: " + ", ".join(sorted(running - mine)) if running - mine else "") if part)))
    else:
        print("OK   %s is %s's COMPOSE_PROFILES" % (profvar, name))
else:
    unread = ["DOMAIN", "PI_LAN_IP", hostvar, "ADMIN_SUBNET", profvar] + (["the client secrets"] if served else []) + \
        (["the Dozzle agent's pair"] if agents else [])
    print("NOTE %s and %s NOT compared: %s has no .env" % (", ".join(unread[:-1]), unread[-1], name))

# The agents' ports are no route but addresses Dozzle dials, so each is held
# to DOZZLE_REMOTE_AGENTS instead: named there exactly while its profile runs,
# with a port monitor keyed by its service that waits for that profile, and,
# while it runs, on this hub's own Dozzle release and holding this .env's
# pair. The releases move together: Dozzle only marks an agent on another
# release outdated (HostCard.vue at v11.4.3), and an RPC either adds is one
# the other answers Unimplemented. Dozzle reads the variable as one CSV
# record (go-arg v1.6.1), each entry an address, then a name and a group after
# each '|' (agent.ParseEndpoint, internal/container/agent/client.go at
# v11.6.6). Without PyYAML no service is read, so none of this is compared.
dialled = {e.strip().split("|")[0] for e in next(csv.reader([os.environ.get("DOZZLE_REMOTE_AGENTS", "")]), [])
           if e.strip()}
hub = re.search(r"(?m)^\s*image:\s*['\"]?(?:docker\.io/)?(amir20/dozzle:[^\s'\"]+)",
                pathlib.Path("stacks/observability.yaml").read_text())
wrong = []
if yaml is None and any(a.rsplit(":", 1)[0] == vm for a in dialled):
    print("NOTE %s's Dozzle agents NOT compared with DOZZLE_REMOTE_AGENTS: PyYAML is missing" % name)
for key, svc in sorted(agents.items()):
    ports = [p for p, who in owner.items() if who == key]
    runs = (svc.get("profiles") or [None])[0]
    on = runs is None or runs in mine
    image = re.sub(r"^docker\.io/", "", str(svc.get("image") or ""))
    if on and (hub is None or image != hub.group(1)):
        wrong.append("%s's %s runs %s, and Dozzle here runs %s: the two move together, as Dozzle shows an agent on "
                     "another release only as outdated, and an RPC either adds the other lacks" % (
                         name, key, image, hub.group(1) if hub else "no amir20/dozzle image this can read"))
    for port in ports:
        address = "%s:%d" % (vm, port)
        if on and address not in dialled:
            wrong.append("DOZZLE_REMOTE_AGENTS does not name %s, %s's %s, which runs while %s %s" % (
                address, name, key, profvar, "names " + runs if runs else "names anything"))
        if not on and address in dialled:
            wrong.append("DOZZLE_REMOTE_AGENTS names %s, and %s's %s is off while %s does not name %s: Dozzle "
                         "would dial it and warn every few seconds" % (address, name, key, profvar, runs))
        kuma = [(k, m) for k, m in (declared or {}).get("monitors", {}).items()] + \
               [(k, m) for k, m in (declared or {}).get("skipped", {}).items()]
        found = [(k, m) for k, m in kuma if m.get("type") == "port" and str(m.get("hostname")) == vm
                 and int(m.get("port") or 0) == port]
        if declared and (len(found) != 1 or found[0][0] != key or found[0][1].get("profile") != runs):
            wrong.append("no port monitor asks %s:%d as %s, waiting for %s, as one Uptime Kuma monitor keyed by "
                         "%s's service must" % (hostvar, port, key, "profile " + runs if runs else "no profile",
                                                name))
    if on and envfile.is_file():
        for k in ("DOZZLE_AGENT_CERT", "DOZZLE_AGENT_KEY"):
            if values.get(k, "") != os.environ.get(k, ""):
                wrong.append("%s's %s is not this .env's: its %s answers no hub holding this pair" % (name, k, key))
mine_ports = {"%s:%d" % (vm, p) for k in agents for p, who in owner.items() if who == k}
for address in sorted(a for a in dialled if a.rsplit(":", 1)[0] == vm and a not in mine_ports and yaml):
    wrong.append("DOZZLE_REMOTE_AGENTS names %s, where %s publishes no Dozzle agent" % (address, name))
for w in wrong:
    print("FAIL " + w)
if agents and not wrong:
    print("OK   %s runs Dozzle's agent as %s, %s" % (
        name, ", ".join(sorted(agents)), "on this hub's release, named in DOZZLE_REMOTE_AGENTS with its monitor" +
        (" and this .env's pair" if envfile.is_file() else ", its pair NOT compared: %s has no .env" % name)
        if any((s.get("profiles") or [None])[0] in mine or not s.get("profiles") for s in agents.values())
        else "off, and named nowhere"))
print("DONE")
SIBLINGPY
)"
  parity_report "${label}" "${out}"
}

# The media VM's clients are compared by a block of their own: Jellyfin's is
# configured in its SSO plugin, not its environment, and Homarr's also gives
# boards by group and signs out through the outpost.
MEDIA_REPO="${MEDIA_REPO:-${ROOT}/../media}"
if sibling_parity media "${MEDIA_REPO}" VM_MEDIA_HOST config/templates/traefik/dynamic/media.yaml.tmpl \
     MEDIA_PROFILES 0; then
  media="$(JELLYFIN_OIDC_CLIENT_SECRET="${JELLYFIN_OIDC_CLIENT_SECRET:-}" \
           HOMARR_OIDC_CLIENT_SECRET="${HOMARR_OIDC_CLIENT_SECRET:-}" \
           QUI_OIDC_CLIENT_SECRET="${QUI_OIDC_CLIENT_SECRET:-}" \
           AURRAL_OIDC_CLIENT_SECRET="${AURRAL_OIDC_CLIENT_SECRET:-}" \
           AUDIOBOOKSHELF_OIDC_CLIENT_SECRET="${AUDIOBOOKSHELF_OIDC_CLIENT_SECRET:-}" \
           AUTHENTIK_DECLARED="${RENDERED}/.authentik.json" \
           python3 - "${MEDIA_REPO}" 2>&1 <<'MEDIAPY'
import json, os, pathlib, re, sys

repo = pathlib.Path(sys.argv[1])

# The OpenID clients access.yaml declares, by provider name. None when it
# could not be read, which the access check above has already failed.
try:
    clients = json.loads(pathlib.Path(os.environ.get("AUTHENTIK_DECLARED", "")).read_text()).get("oidc") or {}
except (OSError, ValueError):
    clients = {}

# Homarr gives a board to the groups its declaration names, and Authentik's
# groups claim puts each account in them by name: a group only one side names
# is empty for good, or admitted to nothing. Its issuer must be the
# application access.yaml declares for its client. Both are files there, read
# whether or not that checkout has a .env.
homarr = clients.get("Homarr")
if homarr:
    wrong, admitted = [], {b.split(":", 1)[1] for b in homarr["bindings"] if b.startswith("group:")}
    try:
        import yaml
    except ImportError:
        yaml = None
    groups = service = None
    for path in [repo / "config/static/homarr/dashboard.yaml"] + sorted(repo.glob("stacks/*.yaml")):
        try:
            doc = yaml.safe_load(path.read_text()) if yaml else {}
            if not isinstance(doc, dict):
                raise ValueError("not a mapping")
        except (OSError, ValueError, yaml.YAMLError if yaml else ValueError) as exc:
            wrong.append("%s cannot be read: %s" % (path.relative_to(repo), " ".join(str(exc).split())[:160]))
            continue
        if path.parent.name == "homarr":
            groups = doc.get("groups")
        else:
            service = (doc.get("services") or {}).get("homarr") or service
    if not yaml:
        print("NOTE the media VM's Homarr groups and issuer NOT compared: PyYAML is missing")
    else:
        if not wrong and not isinstance(groups, dict):
            wrong.append("config/static/homarr/dashboard.yaml has no groups: mapping, so it names no group Homarr "
                         "gives a board to")
        elif not wrong:
            for g in sorted(set(groups) - admitted):
                wrong.append("Homarr declares group %s, which Authentik does not admit to Homarr: a Homarr group no "
                             "Authentik binding admits is empty for good" % g)
            for g in sorted(admitted - set(groups)):
                wrong.append("Homarr gives no group, and so no board, to %s, which Authentik admits to it" % g)
        environment = (service or {}).get("environment") or {}
        if isinstance(environment, list):
            environment = dict(str(e).partition("=")[::2] for e in environment)
        issuer = str(environment.get("AUTH_OIDC_ISSUER") or "")
        slug = re.fullmatch(r"https://auth\.\$\{DOMAIN(?::?[?-][^}]*)?\}/application/o/([^/]+)/", issuer)
        if service and (not slug or slug.group(1) != homarr["app"]):
            wrong.append("Homarr asks %r for its issuer, not https://auth.${DOMAIN}/application/o/%s/, the "
                         "application access.yaml declares for its client" % (issuer, homarr["app"]))
        # Signing out of Homarr ends the outpost's session on the host Homarr's
        # client returns to. Sent to any other, it ends no session at all.
        host = re.fullmatch(r"strict https://([a-z0-9-]+)\.[^/]+/api/auth/callback/oidc",
                            (homarr.get("redirect_uris") or [""])[0])
        logout = str(environment.get("AUTH_LOGOUT_REDIRECT_URL") or "")
        if service and host and not re.fullmatch(r"https://%s\.\$\{DOMAIN(?::?[?-][^}]*)?\}/outpost\.goauthentik\.io/"
                                                 r"sign_out" % host.group(1), logout):
            wrong.append("Homarr signs out to %r, not https://%s.${DOMAIN}/outpost.goauthentik.io/sign_out, the "
                         "outpost on the host its client returns to" % (logout, host.group(1)))
        if wrong:
            print("FAIL the media VM's " + "; ".join(wrong))
        else:
            print("OK   the media VM's Homarr gives boards to exactly the groups its client admits (%s), asks "
                  "the issuer access.yaml declares, and signs out on its own host" % ", ".join(sorted(admitted)))

# Aurral turns away whoever its OIDC_ALLOWED_GROUPS leaves out, after
# Authentik has let them through, and makes administrators of
# OIDC_ADMIN_GROUPS: the groups its client admits, its administrators among
# them, and the issuer, return address and sign-out page it is given, all
# files there. Without its client's sign-out page, Aurral leaves Authentik's
# session as it was, and nobody is offered the end of it.
aurral = clients.get("Aurral")
if aurral:
    try:
        import yaml
    except ImportError:
        yaml = None
    service = None
    for f in sorted((repo / "stacks").glob("*.yaml")) if yaml else ():
        service = ((yaml.safe_load(open(f)) or {}).get("services") or {}).get("aurral") or service
    if yaml is None:
        print("NOTE the media VM's Aurral NOT compared with its client: PyYAML is not installed here")
    elif service is None:
        print("FAIL access.yaml declares Aurral's client, and no stack in the media VM declares aurral")
    else:
        wrong, admitted = [], sorted(b.split(":", 1)[1] for b in aurral["bindings"] if b.startswith("group:"))
        environment = service.get("environment") or {}
        if isinstance(environment, list):
            environment = dict(str(e).partition("=")[::2] for e in environment)
        groups = lambda key: sorted(g.strip() for g in str(environment.get(key) or "").split(",") if g.strip())
        if groups("OIDC_ALLOWED_GROUPS") != admitted:
            wrong.append("Aurral admits %s, and its client %s" % (", ".join(groups("OIDC_ALLOWED_GROUPS")) or "every"
                                                                  " group", ", ".join(admitted) or "no group"))
        if not groups("OIDC_ADMIN_GROUPS") or set(groups("OIDC_ADMIN_GROUPS")) - {"gateway-admins"}:
            wrong.append("Aurral makes administrators of %s, not gateway-admins alone"
                         % (", ".join(groups("OIDC_ADMIN_GROUPS")) or "no group"))
        if str(environment.get("OIDC_DEFAULT_ROLE") or "user").strip().lower() != "user":
            wrong.append("Aurral's OIDC_DEFAULT_ROLE is not user, so every member it admits would administer it")
        issuer = str(environment.get("OIDC_ISSUER") or "")
        slug = re.fullmatch(r"https://auth\.\$\{DOMAIN(?::?[?-][^}]*)?\}/application/o/([^/]+)/", issuer)
        if not slug or slug.group(1) != aurral["app"]:
            wrong.append("Aurral asks %r for its issuer, not https://auth.${DOMAIN}/application/o/%s/, the "
                         "application access.yaml declares for its client" % (issuer, aurral["app"]))
        returns = [u.split(" ", 1)[1] for u in aurral.get("redirect_uris") or []]
        host = re.fullmatch(r"https://([a-z0-9-]+)\.[^/]+(/.*)", returns[0]) if len(returns) == 1 else None
        back = str(environment.get("OIDC_REDIRECT_URI") or "")
        if not host or not re.fullmatch(r"https://%s\.\$\{DOMAIN(?::?[?-][^}]*)?\}%s"
                                        % (host.group(1), re.escape(host.group(2))), back):
            wrong.append("Aurral returns to %r, not the one address its client allows, %s"
                         % (back, ", ".join(returns) or "none"))
        leave = str(environment.get("OIDC_LOGOUT_URL") or "")
        end = re.fullmatch(r"https://auth\.\$\{DOMAIN(?::?[?-][^}]*)?\}/application/o/([^/]+)/end-session/", leave)
        if not end or end.group(1) != aurral["app"]:
            wrong.append("Aurral signs out to %r, not https://auth.${DOMAIN}/application/o/%s/end-session/, the "
                         "page that ends its client's session in Authentik" % (leave, aurral["app"]))
        if wrong:
            print("FAIL the media VM's " + "; ".join(wrong))
        else:
            print("OK   the media VM's Aurral admits exactly the groups its client does (%s), makes gateway-admins"
                  " its administrators, asks its issuer, returns where its client allows and signs out through"
                  " its client's end-session page" % ", ".join(admitted))

# Audiobookshelf's sign-in is scripts/audiobookshelf.sh's, a file there: the
# application it names for its issuer, keys and sign-out, and the claim it
# reads roles from, which its client must give. Audiobookshelf returns to
# /auth/openid/callback on the host it is asked at, and its phone apps to
# /auth/openid/mobile-redirect (server/auth/OidcAuthStrategy.js at v3.0.1).
abs_client = clients.get("Audiobookshelf")
if abs_client:
    try:
        script = (repo / "scripts" / "audiobookshelf.sh").read_text()
    except OSError:
        script = None
    if script is None:
        print("FAIL access.yaml declares Audiobookshelf's client, and the media VM has no scripts/audiobookshelf.sh")
    else:
        wrong = []
        slugs = sorted(set(re.findall(r'AUTHENTIK \+ "([^/"]+)/', script)) - {"authorize", "token", "userinfo"})
        if slugs != [abs_client["app"]]:
            wrong.append("scripts/audiobookshelf.sh asks Authentik's application%s %s, not %s alone, the "
                         "application access.yaml declares for its client"
                         % ("s" if len(slugs) > 1 else "", ", ".join(slugs) or "none", abs_client["app"]))
        claim = re.search(r'"authOpenIDGroupClaim": "([^"]+)"', script)
        scopes = sorted({str(s).split(" ", 1)[0] for s in abs_client.get("scopes") or []})
        if not claim or claim.group(1) not in scopes:
            wrong.append("Audiobookshelf reads its roles from %s, which its client's scopes (%s) do not give, so "
                         "it turns everyone away" % (claim.group(1) if claim else "no claim", ", ".join(scopes)))
        returns = sorted(abs_client.get("redirect_uris") or [])
        if sorted(re.sub(r"^strict https://audiobooks\.[^/]+", "", r) for r in returns) != [
                "/auth/openid/callback", "/auth/openid/mobile-redirect"]:
            wrong.append("Audiobookshelf's client allows %s, not strict https://audiobooks.${DOMAIN}/auth/openid/"
                         "callback and mobile-redirect, where Audiobookshelf and its phone apps return"
                         % (", ".join(returns) or "no return"))
        if wrong:
            print("FAIL the media VM's " + "; ".join(wrong))
        else:
            print("OK   the media VM's Audiobookshelf asks its client's application, %s, reads its roles from"
                  " %s, which its client gives, and returns where its client allows" % (abs_client["app"],
                                                                                         claim.group(1)))

env = repo / ".env"
if env.is_file():
    # Jellyfin's client is declared here and configured there, and a mismatch
    # shows only as a failed sign-in. The secret is compared, never printed.
    # Its ID ships filled there, so an empty secret is a sign-in not set up yet.
    sso = {}
    for line in env.read_text().splitlines():
        m = re.match(r"\s*(JELLYFIN_SSO_[A-Z_]+)=(.*)$", line)
        if m:
            sso[m.group(1)] = m.group(2).strip()
    oidc = clients.get("Jellyfin")
    if not oidc:
        print("NOTE the media VM's Jellyfin client NOT compared: access.yaml could not be read")
    elif not sso.get("JELLYFIN_SSO_CLIENT_SECRET"):
        print("NOTE the media VM's Jellyfin sign-in is not configured yet: its JELLYFIN_SSO_CLIENT_ID is %s,"
              " and its JELLYFIN_SSO_CLIENT_SECRET this .env's JELLYFIN_OIDC_CLIENT_SECRET" % oidc["client_id"])
    else:
        wrong = []
        if sso.get("JELLYFIN_SSO_CLIENT_ID") != oidc["client_id"]:
            wrong.append("JELLYFIN_SSO_CLIENT_ID is %r, not %r" % (sso.get("JELLYFIN_SSO_CLIENT_ID"), oidc["client_id"]))
        if sso.get("JELLYFIN_SSO_CLIENT_SECRET") != os.environ["JELLYFIN_OIDC_CLIENT_SECRET"]:
            wrong.append("JELLYFIN_SSO_CLIENT_SECRET is not this .env's JELLYFIN_OIDC_CLIENT_SECRET")
        admitted = {b.split(":", 1)[1] for b in oidc["bindings"]}
        for key in ("JELLYFIN_SSO_USER_GROUP", "JELLYFIN_SSO_ADMIN_GROUP"):
            if sso.get(key) and sso[key] not in admitted:
                wrong.append("%s is %s, a group Jellyfin's application does not admit" % (key, sso[key]))
        if wrong:
            print("FAIL the media VM's " + "; ".join(wrong))
        else:
            print("OK   the media VM's Jellyfin client ID, secret and groups are the ones access.yaml declares")

    # Homarr's client likewise. Its ID ships filled there and the homarr
    # profile ships off, so an empty secret is a sign-in not set up yet.
    sso = {}
    for line in env.read_text().splitlines():
        m = re.match(r"\s*(HOMARR_SSO_CLIENT_(?:ID|SECRET))=(.*)$", line)
        if m:
            sso[m.group(1)] = m.group(2).strip()
    if not homarr:
        print("NOTE the media VM's Homarr client NOT compared: access.yaml could not be read")
    elif not sso.get("HOMARR_SSO_CLIENT_SECRET"):
        print("NOTE the media VM's Homarr sign-in is not configured there yet: its HOMARR_SSO_CLIENT_SECRET is this"
              " .env's HOMARR_OIDC_CLIENT_SECRET")
    else:
        wrong = []
        if sso.get("HOMARR_SSO_CLIENT_ID") != homarr["client_id"]:
            wrong.append("HOMARR_SSO_CLIENT_ID is %r, not %r" % (sso.get("HOMARR_SSO_CLIENT_ID"), homarr["client_id"]))
        if sso["HOMARR_SSO_CLIENT_SECRET"] != os.environ["HOMARR_OIDC_CLIENT_SECRET"]:
            wrong.append("HOMARR_SSO_CLIENT_SECRET is not this .env's HOMARR_OIDC_CLIENT_SECRET")
        if wrong:
            print("FAIL the media VM's " + "; ".join(wrong))
        else:
            print("OK   the media VM's Homarr client ID and secret are the ones access.yaml declares")

    # qui's likewise, and its issuer and return address, which it is given
    # in its environment: a mismatch shows only as a failed sign-in. With no
    # secret there, qui keeps its own password alone.
    sso = {}
    for line in env.read_text().splitlines():
        m = re.match(r"\s*(QUI_SSO_CLIENT_(?:ID|SECRET))=(.*)$", line)
        if m:
            sso[m.group(1)] = m.group(2).strip()
    qui = clients.get("qui") if clients is not None else None
    if not qui:
        print("NOTE the media VM's qui client NOT compared: access.yaml could not be read, or declares none")
    elif not sso.get("QUI_SSO_CLIENT_SECRET"):
        print("NOTE the media VM's qui signs in with its own password alone: its QUI_SSO_CLIENT_SECRET is this"
              " .env's QUI_OIDC_CLIENT_SECRET")
    else:
        wrong = []
        if sso.get("QUI_SSO_CLIENT_ID") != qui["client_id"]:
            wrong.append("QUI_SSO_CLIENT_ID is %r, not %r" % (sso.get("QUI_SSO_CLIENT_ID"), qui["client_id"]))
        if sso["QUI_SSO_CLIENT_SECRET"] != os.environ["QUI_OIDC_CLIENT_SECRET"]:
            wrong.append("QUI_SSO_CLIENT_SECRET is not this .env's QUI_OIDC_CLIENT_SECRET")
        service = next((((yaml.safe_load(open(f)) or {}).get("services") or {}).get("qui")
                        for f in sorted((repo / "stacks").glob("*.yaml"))
                        if "qui" in ((yaml.safe_load(open(f)) or {}).get("services") or {})), None) if yaml else None
        environment = (service or {}).get("environment") or {}
        issuer = str(environment.get("QUI__OIDC_ISSUER") or "")
        back = str(environment.get("QUI__OIDC_REDIRECT_URL") or "")
        slug = re.fullmatch(r"https://auth\.\$\{DOMAIN(?::?[?-][^}]*)?\}/application/o/([^/]+)/", issuer)
        if service and (not slug or slug.group(1) != qui["app"]):
            wrong.append("qui asks %r for its issuer, not https://auth.${DOMAIN}/application/o/%s/, the application "
                         "access.yaml declares for its client" % (issuer, qui["app"]))
        returns = [u.split(" ", 1)[1] for u in qui.get("redirect_uris") or []]
        host = re.fullmatch(r"https://([a-z0-9-]+)\.[^/]+(/.*)", returns[0]) if len(returns) == 1 else None
        if service and (not host or not re.fullmatch(r"https://%s\.\$\{DOMAIN(?::?[?-][^}]*)?\}%s"
                                                      % (host.group(1), re.escape(host.group(2))), back)):
            wrong.append("qui returns to %r, not the one address its client allows, %s"
                         % (back, ", ".join(returns) or "none"))
        if wrong:
            print("FAIL the media VM's " + "; ".join(wrong))
        else:
            print("OK   the media VM's qui client ID and secret are the ones access.yaml declares, and qui asks "
                  "its issuer and returns where its client allows")

    # Aurral's ID and secret likewise. With no secret there, Aurral keeps its
    # own account alone.
    sso = {}
    for line in env.read_text().splitlines():
        m = re.match(r"\s*(AURRAL_SSO_CLIENT_(?:ID|SECRET))=(.*)$", line)
        if m:
            sso[m.group(1)] = m.group(2).strip()
    aurral = clients.get("Aurral") if clients is not None else None
    if not aurral:
        print("NOTE the media VM's Aurral client NOT compared: access.yaml could not be read, or declares none")
    elif not sso.get("AURRAL_SSO_CLIENT_SECRET"):
        print("NOTE the media VM's Aurral signs in with its own account alone: its AURRAL_SSO_CLIENT_SECRET is this"
              " .env's AURRAL_OIDC_CLIENT_SECRET")
    else:
        wrong = []
        if sso.get("AURRAL_SSO_CLIENT_ID") != aurral["client_id"]:
            wrong.append("AURRAL_SSO_CLIENT_ID is %r, not %r" % (sso.get("AURRAL_SSO_CLIENT_ID"), aurral["client_id"]))
        if sso["AURRAL_SSO_CLIENT_SECRET"] != os.environ["AURRAL_OIDC_CLIENT_SECRET"]:
            wrong.append("AURRAL_SSO_CLIENT_SECRET is not this .env's AURRAL_OIDC_CLIENT_SECRET")
        if wrong:
            print("FAIL the media VM's " + "; ".join(wrong))
        else:
            print("OK   the media VM's Aurral client ID and secret are the ones access.yaml declares")

    # Audiobookshelf's likewise. With no secret there, it keeps its own
    # account alone.
    sso = {}
    for line in env.read_text().splitlines():
        m = re.match(r"\s*(AUDIOBOOKSHELF_SSO_CLIENT_(?:ID|SECRET))=(.*)$", line)
        if m:
            sso[m.group(1)] = m.group(2).strip()
    abs_client = clients.get("Audiobookshelf") if clients is not None else None
    if not abs_client:
        print("NOTE the media VM's Audiobookshelf client NOT compared: access.yaml could not be read, or declares none")
    elif not sso.get("AUDIOBOOKSHELF_SSO_CLIENT_SECRET"):
        print("NOTE the media VM's Audiobookshelf signs in with its own account alone: its"
              " AUDIOBOOKSHELF_SSO_CLIENT_SECRET is this .env's AUDIOBOOKSHELF_OIDC_CLIENT_SECRET")
    else:
        wrong = []
        if sso.get("AUDIOBOOKSHELF_SSO_CLIENT_ID") != abs_client["client_id"]:
            wrong.append("AUDIOBOOKSHELF_SSO_CLIENT_ID is %r, not %r"
                         % (sso.get("AUDIOBOOKSHELF_SSO_CLIENT_ID"), abs_client["client_id"]))
        if sso["AUDIOBOOKSHELF_SSO_CLIENT_SECRET"] != os.environ["AUDIOBOOKSHELF_OIDC_CLIENT_SECRET"]:
            wrong.append("AUDIOBOOKSHELF_SSO_CLIENT_SECRET is not this .env's AUDIOBOOKSHELF_OIDC_CLIENT_SECRET")
        if wrong:
            print("FAIL the media VM's " + "; ".join(wrong))
        else:
            print("OK   the media VM's Audiobookshelf client ID and secret are the ones access.yaml declares")
print("DONE")
MEDIAPY
)"
  parity_report media "${media}"
fi

sibling_parity apps "${APPS_REPO:-${ROOT}/../apps}" VM_APPS_HOST \
  config/templates/traefik/dynamic/apps.yaml.tmpl APPS_PROFILES 1
sibling_parity personal "${PERSONAL_REPO:-${ROOT}/../personal}" VM_PERSONAL_HOST \
  config/templates/traefik/dynamic/personal.yaml.tmpl PERSONAL_PROFILES 1

# A script asks AdGuard's API on gw_dns, at the address the stacks fix for
# it, never by its public name: through Traefik it would need Traefik, its
# certificate and the rewrite AdGuard serves for that name. Under Docker,
# whose source NAT gave this host's own connections a bridge's address,
# Traefik answered them 403, which adguard-filters.sh and lan-inventory.sh
# reported as a wrong password until they asked gw_dns.
viatraefik="$(grep -lE 'ADGUARD_URL:-https://|--resolve "?dns\.' scripts/*.sh 2>/dev/null |
              grep -vx scripts/validate.sh)"
if [[ -z "${viatraefik}" ]]; then
  pass "no script asks AdGuard's API through Traefik: each asks it on gw_dns"
else
  bad "these scripts ask AdGuard's API through Traefik, so need Traefik, its certificate and AdGuard's own rewrite to reach it: ${viatraefik//$'\n'/ }. Ask it on gw_dns, at stack_fixed_address adguardhome gw_dns"
fi

# timeout runs its command outside the terminal's foreground process group,
# and podman exec -i, podman run -i, stack_run -i and stack.sh exec read stdin.
# Run from a terminal, as setup.sh is, such a command is stopped by SIGTTIN
# the moment it reads, and lasts until timeout kills it: the authentik step's
# every probe did, taking its whole bound each time. Its stdin must be
# /dev/null or a pipe.
if ! ttyread="$(python3 - scripts/*.sh 2>&1 <<'TTYPY'
import re, sys


def command_from(text, i):
    """From i to where the shell command ends, quotes and continuations followed."""
    quote, j = None, i
    while j < len(text):
        c = text[j]
        if quote:
            if c == quote:
                quote = None
            elif c == "\\" and quote == '"':
                j += 1
        elif c in "'\"":
            quote = c
        elif c == "\\":
            j += 1
        elif c in "\n;|)" or (c == "&" and text[j - 1] not in "<>"):
            return text[i:j]
        j += 1
    return text[i:]


# What reads stdin: stack.sh exec, through a helper or not, always. Podman's
# exec and run, and stack_run, with -i alone. A flag found later in the
# command, an argument of the command run inside, counts as well.
START = re.compile(r"(\|[ \t]*)?\btimeout\b(?:[^;&\n]|\\\n)*?"
                   r"(?:\b(?:podman|pm)\s+(?:exec|run)\b|\bstack_run\b|\bstack(?:\.sh(?:\s+\S+)?)?\s+(exec)\b)")
INTERACTIVE = re.compile(r"\s(?:-[A-Za-z]*i[A-Za-z]*|--interactive(?:=true)?)(?=\s|$)")
found = []
for path in sys.argv[1:]:
    text = open(path).read()
    for m in START.finditer(text):
        line = text[text.rfind("\n", 0, m.start()) + 1:m.start()]
        if line.lstrip().startswith("#") or m.group(1):
            continue
        command = command_from(text, m.start())
        if not m.group(2) and not INTERACTIVE.search(command[m.end() - m.start():]):
            continue
        if "</dev/null" not in command:
            found.append("%s:%d" % (path, text.count("\n", 0, m.start()) + 1))
print(" ".join(found + ["DONE"]))
TTYPY
)" || [[ "${ttyread}" != *DONE ]]; then
  bad "the terminal-stdin check did not run to completion: unverified, not passed:"
  printf '%s\n' "${ttyread}" | sed 's/^/      /' | head -n 20
elif [[ "${ttyread}" == DONE ]]; then
  pass "no script runs a container command that reads stdin under timeout with the terminal on stdin"
else
  bad "these run podman exec -i or run -i, stack_run -i or stack.sh exec under timeout with the terminal on stdin, which stops them until killed: ${ttyread% DONE} (give each </dev/null)"
fi

# ---------------------------------------------------------------------------
# scripts/setup.sh is the install order. A script that is not part of it, and
# not deliberately outside it, is a step someone will forget to run.
# ---------------------------------------------------------------------------
# Deliberately not setup steps: sourced libraries, things other scripts call,
# work the schedule timers run, and operator tools.
outside=(lib.sh pg-lib.sh trusted-admin.sh alert-url.sh render.sh setup.sh gateway-ctl.sh backup.sh backup-push.sh restore.sh cache-report.sh check-tags.sh alert.sh heartbeat.sh client-check.sh lan-inventory.sh failover-ctl.sh standby-sync.sh invite.sh authentik-password.sh wg-easy-totp.sh geo-allow.sh crowdsec-summary.sh hardware-summary.sh updates-summary.sh renovate-key.sh personal-profile.sh log-prune.sh proxmox-host.sh proxmox-ssh.sh proxmox-vm.sh ssh-hold.sh wan.sh smoke.sh wake.sh weekly-reboot.sh recursion.sh)
uncovered=""
for script in scripts/*.sh; do
  base="$(basename "${script}")"
  [[ " ${outside[*]} " == *" ${base} "* ]] && continue
  grep -q "scripts/${base}" scripts/setup.sh || uncovered+="${base} "
done
if [[ -z "${uncovered}" ]]; then
  pass "setup.sh covers every installer script"
else
  bad "not referenced by setup.sh, and not listed as outside it: ${uncovered}"
fi

# The stack step recreates a service whose files changed: its render, below
# ./<service>/, and each file STATIC_READS gives it. A file a service mounts
# from config/static that the list omits reaches the running container only
# at its next restart, as acquis.yaml, unbound.conf and both socket proxies'
# configurations once did. A directory shows each file as it now is: Authentik's
# blueprints, which the worker applies as they change and the authentik step
# converges, and the household's brand, whose files the server serves as they
# are on disk.
if command -v python3 >/dev/null; then
  static_missing="$(STATIC_DIR="${ROOT}/config/static" \
                    python3 - "${RENDERED}/.compose-all.json" scripts/setup.sh 2>&1 <<'STATICPY'
import json, os, re, sys
try:
    services = json.load(open(sys.argv[1]))["services"]
except (OSError, ValueError, KeyError):
    sys.exit(print("UNREADABLE"))
block = re.search(r"^STATIC_READS=\((.*?)^\)", open(sys.argv[2]).read(), re.S | re.M)
listed = set(re.findall(r'"([^"|]+)\|([^"]+)"', block.group(1))) if block else set()
if not listed:
    sys.exit(print("UNREADABLE"))
static = os.path.realpath(os.environ["STATIC_DIR"]) + os.sep
followed = {("authentik-worker", "authentik/blueprints"), ("authentik-server", "authentik/brand")}
mounted, missing = set(), []
for name, svc in sorted(services.items()):
    for vol in svc.get("volumes") or []:
        src = os.path.abspath(vol.get("source") or "")
        if vol.get("type") != "bind" or not src.startswith(static):
            continue
        rel = src[len(static):]
        mounted.add((name, rel))
        if (name, rel) in listed | followed:
            continue
        missing.append("%s mounts config/static/%s, which STATIC_READS in setup.sh does not give it%s, so make "
                       "reload would not apply a change to it" % (name, rel, ", nor could, as a directory"
                                                                  if os.path.isdir(src) else ""))
for name, rel in sorted(listed - mounted):
    missing.append("STATIC_READS in setup.sh gives %s config/static/%s, which it does not mount, so a change to "
                   "that file recreates it for nothing" % (name, rel))
print("\n".join(missing) or "CLEAN")
STATICPY
  )"
  case "${static_missing}" in
    CLEAN) pass "every file a service mounts from config/static is in setup.sh's STATIC_READS, so make reload recreates it for a change" ;;
    UNREADABLE|"") bad "could not compare the services' static mounts with STATIC_READS: unverified, not passed" ;;
    *) while IFS= read -r line; do bad "${line}"; done <<<"${static_missing}" ;;
  esac
else
  note "python3 absent: the services' static mounts were not compared with STATIC_READS"
fi

# And every script it does name has to exist and be runnable.
while read -r referenced; do
  [[ -n "${referenced}" ]] || continue
  if [[ ! -x "${referenced}" ]]; then
    bad "setup.sh runs ${referenced}, which is missing or not executable"
  fi
done < <(grep -o 'scripts/[A-Za-z0-9_.-]*\.sh' scripts/setup.sh | sort -u)

if [[ ${fail} -eq 0 ]]; then
  echo "All checks passed."
else
  echo "Validation failed."
fi
exit "${fail}"
