#!/bin/sh
# Renders config/templates/<tree>/**/*.tmpl into <OUT>/<tree>/...
#
# Runs unchanged inside the config-render container and on the host from
# dmz-setup.sh, bouncer-setup.sh, failover-setup.sh and validate.sh, so the list
# of substitutable variables exists in exactly one place. Anything that reaches
# a config file from .env passes through here.
set -eu

SRC="${RENDER_SRC:-/templates}"
OUT="${RENDER_OUT:-/out}"
TREES="${RENDER_TREES:-traefik squid vector crowdsec}"

# Adding a ${VAR} to a template requires adding it here. validate.sh fails the
# build if the two drift apart.
VARS='DOMAIN ACME_EMAIL
LAN_IF LAN_SUBNET PI_LAN_IP ROUTER_IP ADMIN_SUBNET TRUSTED_ADMIN_LAN ADMIN_PEERS
DNS_VIP STANDBY_LAN_IP
WG_SUBNET WG_PORT WG_HOST
DMZ_IF DMZ_VLAN_ID DMZ_SUBNET DMZ_PI_IP DMZ_WEB_HOST DMZ_API_HOST
IOT_SUBNET
DOCKER_SUBNET
SQUID_CACHE_MB SQUID_MAX_OBJECT_MB
PROXMOX_HOST PROXMOX_CA PROXMOX_QUIET_HOURS VM_APPS_HOST VM_MEDIA_HOST VM_PERSONAL_HOST VM_RENOVATE_HOST VM_HOSTS VM_CLIENT_IPS
CROWDSEC_BOUNCER_KEY CROWDSEC_FIREWALL_BOUNCER_KEY
LOG_REMOTE_URL LOG_REMOTE_TOKEN
SECURITY_CONTACT SECURITY_EXPIRES
NTFY_UPSTREAM
WEEKLY_REBOOT ROUTER_REBOOT
EMAIL_ALIAS_DOMAIN
DNS_CLIENTS'

# Derived here, never set in .env: the VMs whose addresses are set, for what
# names every VM at once. The gateway's nft set of them and Traefik's
# refusal of them. Each VM is optional (the gateway's docs/08-proxmox.md
# §13), so either list can be empty, as it always is on the standby, and what
# uses it then renders nothing that names one. A new VM joins this loop as
# well as the gateway's validate.sh vms (its invariant 15).
VM_HOSTS=""
VM_CLIENT_IPS=""
for v in VM_MEDIA_HOST VM_APPS_HOST VM_PERSONAL_HOST VM_RENOVATE_HOST; do
  eval "a=\${${v}-}"
  # shellcheck disable=SC2154  # a is assigned by the eval above
  [ -n "${a}" ] || continue
  VM_HOSTS="${VM_HOSTS:+${VM_HOSTS}, }${a}"
  VM_CLIENT_IPS="${VM_CLIENT_IPS:+${VM_CLIENT_IPS} || }ClientIP(\`${a}\`)"
done
export VM_HOSTS VM_CLIENT_IPS

# Rendered output that carries a credential. Everything else stays readable
# because Squid drops privileges and could not read a root-owned 0600 file.
is_secret() {
  case "$1" in
    bouncer/*|traefik/crowdsec-lapi-key|vector/remote.yaml) return 0 ;;
    *) return 1 ;;
  esac
}

# A template may also hold blocks, each from a line '# block requires: VAR
# [VAR...]' to a line '# end block', or with 'requires-any:' in place of
# 'requires:', each mark alone on its line. A block is left out unless every
# variable it names is set, or with requires-any one of them, so one file can
# keep what a feature adds beside what it always holds. '# block profile: VAR
# NAME' is kept while VAR, a list with commas as COMPOSE_PROFILES is, holds
# NAME. The marks are never rendered. A block that nests, is left open, or
# names nothing fails the render, as a guard that read otherwise would leave in
# what it meant to keep out.
blocks() {
  awk '
    function want(kind, names,    n, i, list, any) {
      n = split(names, list, /[ \t]+/)
      if (kind == "profile") {
        named = n == 2
        any = "," ENVIRON[list[1]] ","
        gsub(/[ \t]/, "", any)
        return index(any, "," list[2] ",") > 0
      }
      any = 0
      for (i = 1; i <= n; i++) {
        if (list[i] == "") continue
        named++
        if ((list[i] in ENVIRON) && ENVIRON[list[i]] != "") any = 1
        else if (kind == "requires") return 0
      }
      return kind == "requires" ? 1 : any
    }
    /^[ \t]*# block (requires(-any)?|profile):/ {
      if (open) { print "a block opens inside another, at line " NR > "/dev/stderr"; bad = 1; exit }
      line = $0
      sub(/^[ \t]*# block /, "", line)
      kind = line
      sub(/:.*/, "", kind)
      names = line
      sub(/^[^:]*:[ \t]*/, "", names)
      named = 0
      keep = want(kind, names)
      if (!named) { print "a block does not name what keeps it, at line " NR > "/dev/stderr"; bad = 1; exit }
      open = NR
      next
    }
    /^[ \t]*# end block[ \t]*$/ {
      if (!open) { print "a block closes that never opened, at line " NR > "/dev/stderr"; bad = 1; exit }
      open = 0
      next
    }
    !open || keep { print }
    END {
      if (!bad && open) { print "the block opened at line " open " never closes" > "/dev/stderr"; bad = 1 }
      exit bad
    }
  ' "$1"
}

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
script="${work}/subst.sed"
list="${work}/templates"

# Only variables that are actually set are substituted. An unset one is left in
# place as a literal ${VAR} and reported below, so a stack that forgets to pass
# a variable fails the render instead of silently blanking a subnet.
: > "${script}"
for v in ${VARS}; do
  eval "present=\${${v}+set}"
  [ "${present:-}" = set ] || continue
  eval "value=\${${v}}"
  # shellcheck disable=SC2154  # value is assigned by the eval above
  printf 's|${%s}|%s|g\n' "${v}" "$(printf '%s' "${value}" | sed 's/[\\&|]/\\&/g')" >> "${script}"
done

status=0

for tree in ${TREES}; do
  [ -d "${SRC}/${tree}" ] || continue
  find "${SRC}/${tree}" -type f -name '*.tmpl' | sort > "${list}"

  while IFS= read -r tmpl; do
    rel="${tmpl#"${SRC}"/}"
    out_rel="${rel%.tmpl}"
    dest="${OUT}/${out_rel}"

    # A template may declare `# requires: VAR [VAR...]` on its first line. If
    # any named variable is empty the template is not rendered at all, and any
    # previous output is removed so a disabled feature cannot linger.
    guard="$(sed -n '1s/^#[[:space:]]*requires:[[:space:]]*//p' "${tmpl}")"
    skip=0
    for g in ${guard}; do
      eval "gv=\${${g}-}"
      [ -n "${gv}" ] || skip=1
    done
    if [ "${skip}" -eq 1 ]; then
      rm -f "${dest}"
      printf 'skipped  %s (requires %s)\n' "${out_rel}" "${guard}"
      continue
    fi

    # Rendered to a sibling and renamed only once it passes. Writing straight
    # to ${dest} meant a template that failed the check below had already
    # replaced the live configuration with the broken output, and Traefik
    # watches its dynamic directory.
    mkdir -p "$(dirname "${dest}")"
    staged="${dest}.rendering"
    if ! blocks "${tmpl}" > "${work}/kept" 2> "${work}/blocks.err"; then
      printf 'ERROR    %s: %s\n' "${out_rel}" "$(cat "${work}/blocks.err")" >&2
      status=1
      continue
    fi
    sed -f "${script}" "${work}/kept" > "${staged}"

    leftover="$(grep -o '\${[A-Za-z_][A-Za-z0-9_]*}' "${staged}" | sort -u || true)"
    if [ -n "${leftover}" ]; then
      for name in $(printf '%s\n' "${leftover}" | tr -d '${}'); do
        # shellcheck disable=SC2086  # deliberate word splitting over the list
        if printf '%s\n' ${VARS} | grep -qx "${name}"; then
          printf 'ERROR    %s uses ${%s}, which is not set in this environment\n' \
            "${out_rel}" "${name}" >&2
        else
          printf 'ERROR    %s uses ${%s}, which is absent from VARS in render.sh\n' \
            "${out_rel}" "${name}" >&2
        fi
      done
      rm -f "${staged}"
      status=1
      continue
    fi

    if is_secret "${out_rel}"; then
      chmod 0600 "${staged}"
    else
      chmod 0644 "${staged}"
    fi
    mv -f "${staged}" "${dest}"
    printf 'rendered %s\n' "${dest}"
  done < "${list}"

  # Anything left in the output tree with no template behind it is stale.
  # Without this, deleting a router template leaves the rendered file in the
  # volume and Traefik keeps serving the route it was supposed to remove.
  # Dotfiles are left alone: config/rendered/crowdsec/.gitkeep is tracked.
  if [ -d "${OUT}/${tree}" ]; then
    find "${OUT}/${tree}" -type f ! -name '.*' ! -name '*.rendering' | sort |
      while IFS= read -r existing; do
      rel_out="${existing#"${OUT}"/}"
      if [ ! -f "${SRC}/${rel_out}.tmpl" ]; then
        rm -f "${existing}"
        printf 'pruned   %s\n' "${rel_out}"
      fi
    done
  fi
done

exit "${status}"
