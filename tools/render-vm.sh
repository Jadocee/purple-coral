#!/bin/sh
# Renders config/templates/<tree>/**/*.tmpl into <OUT>/<tree>/...
#
# Runs unchanged in the config-render container whenever a unit that reads
# its output starts, and on the host from firewall.sh and validate.sh, so the
# list of variables a template may use exists in exactly one place.
#
# Two guards, both evaluated against COMPOSE_PROFILES:
#   '# profile: NAME' on a template's first line renders the whole file only
#   while NAME is enabled, and deletes its output while it is not.
#   '#% if NAME', an optional '#% else' and '#% end', each on a line of its
#   own, keep or drop the lines between. They do not nest.
set -eu

SRC="${RENDER_SRC:-/templates}"
OUT="${RENDER_OUT:-/out}"
TREES="${RENDER_TREES:-decluttarr unpackerr janitorr slskd soularr}"

# Adding a ${VAR} to a template requires adding it here, and to the
# config-render environment in stacks/automation.yaml if a container-side tree
# uses it. validate.sh fails when either drifts.
VARS='LAN_IF PI_LAN_IP ADMIN_SUBNET DNS_SERVERS VPN_ENDPOINT_PORT
SONARR_API_KEY RADARR_API_KEY LIDARR_API_KEY BOOKSHELF_API_KEY
QBITTORRENT_API_KEY
DECLUTTARR_TEST_RUN JANITORR_DRY_RUN
JELLYFIN_API_KEY SEERR_API_KEY JELLYSTAT_API_KEY
JANITORR_JELLYFIN_USER JANITORR_JELLYFIN_PASSWORD
ARR_USER ARR_PASSWORD
SLSKD_API_KEY SLSKD_SOULSEEK_USERNAME SLSKD_SOULSEEK_PASSWORD
AURRAL_SLSKD_API_KEY
SABNZBD_API_KEY
VM_APPS_HOST PUID APPS_PORTS OMADA_DEVICES OMADA_PORTS OMADA_UDP_PORTS VM_PERSONAL_HOST PERSONAL_PORTS STACK_UID'

profiles=",$(printf '%s' "${COMPOSE_PROFILES:-}" | tr -d ' '),"
enabled() { case "${profiles}" in *",$1,"*) return 0 ;; *) return 1 ;; esac; }

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
script="${work}/subst.sed"
list="${work}/templates"

# Only variables that are set AND non-empty are substituted. Anything else is
# left as a literal ${VAR} and reported below, so a template that needs a
# token nobody has created yet fails the render instead of writing an empty
# credential into a configuration file.
: > "${script}"
for v in ${VARS}; do
  eval "value=\${${v}:-}"
  # shellcheck disable=SC2154  # value is assigned by the eval above
  [ -n "${value}" ] || continue
  printf 's|${%s}|%s|g\n' "${v}" "$(printf '%s' "${value}" | sed 's/[\\&|]/\\&/g')" >> "${script}"
done

status=0
umask 077

for tree in ${TREES}; do
  [ -d "${SRC}/${tree}" ] || continue
  find "${SRC}/${tree}" -type f -name '*.tmpl' | sort > "${list}"

  while IFS= read -r tmpl; do
    rel="${tmpl#"${SRC}"/}"
    out_rel="${rel%.tmpl}"
    dest="${OUT}/${out_rel}"

    guard="$(sed -n '1s/^#[[:space:]]*profile:[[:space:]]*//p' "${tmpl}")"
    if [ -n "${guard}" ] && ! enabled "${guard}"; then
      rm -f "${dest}"
      printf 'skipped  %s (profile %s is off)\n' "${out_rel}" "${guard}"
      continue
    fi

    mkdir -p "$(dirname "${dest}")"
    staged="${dest}.rendering"
    # Two steps, not a pipe: a POSIX pipeline reports only its last command,
    # so a failed guard would otherwise read as a successful render.
    if ! awk -v profiles="${profiles}" '
      function fail(msg) { printf "ERROR    %s line %d: %s\n", FILENAME, NR, msg > "/dev/stderr"; bad = 1; exit 1 }
      /^#% if [A-Za-z0-9_-]+$/ { if (open) fail("#% if inside #% if"); open = 1; keep = index(profiles, "," $3 ",") > 0; next }
      /^#% else$/             { if (!open) fail("#% else outside #% if"); keep = !keep; next }
      /^#% end$/              { if (!open) fail("#% end outside #% if"); open = 0; next }
      /^#%/                   { fail("unknown directive: " $0) }
      !open || keep           { print }
      END { if (!bad && open) { printf "ERROR    %s: #%% if never closed\n", FILENAME > "/dev/stderr"; exit 1 } }
    ' "${tmpl}" > "${work}/filtered" || ! sed -f "${script}" "${work}/filtered" > "${staged}"; then
      rm -f "${staged}"
      status=1
      continue
    fi

    leftover="$(grep -o '\${[A-Za-z_][A-Za-z0-9_]*}' "${staged}" | sort -u || true)"
    if [ -n "${leftover}" ]; then
      for name in $(printf '%s\n' "${leftover}" | tr -d '${}'); do
        # shellcheck disable=SC2086  # deliberate word splitting over the list
        if printf '%s\n' ${VARS} | grep -qx "${name}"; then
          printf 'ERROR    %s needs ${%s}, which is empty or unset\n' "${out_rel}" "${name}" >&2
        else
          printf 'ERROR    %s uses ${%s}, which is absent from VARS in render.sh\n' "${out_rel}" "${name}" >&2
        fi
      done
      rm -f "${staged}"
      status=1
      continue
    fi

    # A render that changes nothing leaves the file as it was, so its time
    # says when it last changed, which each up compares with its reader's
    # start (STACK_RENDERED in ../../tools/podman.sh). Otherwise it is
    # renamed into place only once it passes, so a broken template never
    # replaces a working file that something is reading.
    if [ -f "${dest}" ] && cmp -s "${staged}" "${dest}"; then
      rm -f "${staged}"
      printf 'kept     %s (unchanged)\n' "${out_rel}"
      continue
    fi
    chmod 0600 "${staged}"
    mv -f "${staged}" "${dest}"
    printf 'rendered %s\n' "${out_rel}"
  done < "${list}"

  # Output with no template behind it is stale: a template that was deleted
  # must not leave its last render in force.
  if [ -d "${OUT}/${tree}" ]; then
    find "${OUT}/${tree}" -type f ! -name '*.rendering' | sort |
      while IFS= read -r existing; do
        rel_out="${existing#"${OUT}"/}"
        [ -f "${SRC}/${rel_out}.tmpl" ] || { rm -f "${existing}"; printf 'removed  %s (no template)\n' "${rel_out}"; }
      done
  fi
done

exit "${status}"
