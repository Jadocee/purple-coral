#!/usr/bin/env bash
# Carries Authentik's database to the Postgres major stacks/identity.yaml
# pins, before the stack starts that major. setup.sh's stack step runs it, and
# make up, update and restart, and it does nothing unless an older major's
# cluster is the newest in gw_authentik_db.
#
#   ./scripts/pg-upgrade.sh              upgrade when one is due
#   ./scripts/pg-upgrade.sh --drop-old   remove the clusters and dumps an
#                                        upgrade kept
#
# The image keeps a cluster per major below the volume's root, and
# config/static/postgres/start.sh refuses a start that would make an empty
# cluster beside an older one. This is the way past that refusal: Authentik
# stopped, the old cluster dumped by its own major, the dump replayed in one
# transaction into a new cluster made under <major>/upgrade, every table's row
# count compared with the old cluster's, and only then the new cluster moved
# to <major>/docker, where the image looks. Until that move nothing the stack
# starts can see the new cluster, so a run stopped at any point leaves the old
# one as the cluster in use, and the next run starts again. The old cluster is
# kept as it was, the way back (docs/decisions.md, Postgres 19, carried
# between majors by pg-upgrade.sh).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/pg-lib.sh
source "${ROOT}/scripts/pg-lib.sh"
require_root
# A clean environment, as restore.sh drives the stack, so the model reads .env
# as the units do.
stack() { env -i PATH="${PATH}" HOME="${HOME}" "${ROOT}/../tools/stack.sh" "${ROOT}" "$@"; }

DROP_OLD=0
case "${1:-}" in
  "") ;;
  --drop-old) DROP_OLD=1 ;;
  -h|--help) sed -n '2,21p' "$0" | sed 's/^# \?//'; exit 0 ;;
  *) echo "Unknown argument: $1" >&2; exit 2 ;;
esac

VOLUME=gw_authentik_db
CONTAINER=gw-authentik-postgres
OLD_RUN=gw-pg-upgrade-old
NEW_RUN=gw-pg-upgrade-new
SECRETS="/etc/selfhost-${STACK_PROJECT}/secrets/postgres"
DUMPS=/var/lib/gateway-pg-upgrade
LOCK_DIR=/run/gateway

is_number() { [[ "$1" =~ ^[1-9][0-9]{0,3}$ ]]; }
image_major() {
  pm image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null | sed -n 's/^PG_MAJOR=//p'
}
on_volume() { pm run --rm --network none -v "${VOLUME}:/v" "${HELPER_IMAGE}" "$@"; }

PG_IMAGE="$(pg_image)"
[[ -n "${PG_IMAGE}" ]] || { echo "stacks/identity.yaml names no docker.io/library/postgres image." >&2; exit 1; }
PG_CAPS="$(pg_caps)"
[[ -n "${PG_CAPS}" ]] || { echo "stacks/identity.yaml adds authentik-postgres no capability." >&2; exit 1; }
if ! pm image exists "${PG_IMAGE}"; then
  pm pull -q "${PG_IMAGE}" >/dev/null || { echo "Cannot pull ${PG_IMAGE}, so the Postgres it runs is unknown." >&2; exit 1; }
fi
target="$(image_major "${PG_IMAGE}")"
is_number "${target}" || { echo "${PG_IMAGE} sets no PG_MAJOR." >&2; exit 1; }

names="$(pm volume ls -q)" || { echo "Cannot list Podman's volumes." >&2; exit 1; }
if ! grep -qx -- "${VOLUME}" <<<"${names}"; then
  exit 0
fi

# Each cluster's major from its directory's name and from its PG_VERSION, which
# must agree: anything else is not a cluster the image made.
mapfile -t CLUSTERS < <(on_volume sh -c '
  for f in /v/*/docker/PG_VERSION; do
    [ -f "$f" ] || continue
    d="${f%/docker/PG_VERSION}"
    d="${d##*/}"
    case "$d" in ""|*[!0-9]*) continue ;; esac
    [ "$(cat "$f")" = "$d" ] && echo "$d"
  done' | sort -n)
(( ${#CLUSTERS[@]} )) || exit 0
newest="${CLUSTERS[-1]}"
older=()
for m in "${CLUSTERS[@]}"; do
  if (( m < target )); then older+=("${m}"); fi
done

if (( newest > target )); then
  echo "gw_authentik_db holds PostgreSQL ${newest}'s cluster, newer than the ${target} stacks/identity.yaml pins." >&2
  echo "Postgres refuses to start on it (config/static/postgres/start.sh). Pin ${newest} again." >&2
  exit 1
fi

if (( newest == target )); then
  if (( DROP_OLD )); then
    for m in "${older[@]}"; do
      on_volume rm -rf -- "/v/${m}"
      rm -f -- "${DUMPS}/authentik-pg${m}-"*.sql.gz
      echo "PostgreSQL ${m}'s cluster removed from ${VOLUME}, and its dumps from ${DUMPS}."
    done
    mapfile -t aside < <(on_volume sh -c '
      for f in /v/*/docker; do
        [ -d "$f" ] || continue
        d="${f%/docker}"
        d="${d##*/}"
        case "$d" in ""|*[!0-9]*) echo "$d" ;; esac
      done')
    if (( ${#aside[@]} )); then
      echo "Left in ${VOLUME}, as a name that is not a major's number is never removed here: ${aside[*]}."
    fi
  elif (( ${#older[@]} )); then
    echo "PostgreSQL ${older[*]}'s cluster stays in ${VOLUME} beside ${target}'s, kept by the upgrade as the way back."
    echo "Once Authentik works on ${target}: sudo ./scripts/pg-upgrade.sh --drop-old"
  fi
  exit 0
fi

(( DROP_OLD )) && { echo "No upgrade has run yet: PostgreSQL ${newest}'s cluster is the one in use." >&2; exit 1; }
old="${newest}"

step() { printf '\n==> %s\n' "$1"; }
ok()   { printf '    ok    %s\n' "$1"; }

step "Carrying Authentik's database from PostgreSQL ${old} to ${target}"

install -d -m 0700 "${LOCK_DIR}"
exec 8>"${LOCK_DIR}/backup.lock"
flock -n 8 || { echo "A backup or a restore is running. Try again once it has finished." >&2; exit 1; }

[[ -s "${SECRETS}/pg_pass" ]] ||
  { echo "${SECRETS}/pg_pass is missing, and the new cluster takes its password from it: sudo ./scripts/secret-files.sh" >&2; exit 1; }

# The old cluster read by its own major: the stack's container when it runs
# that major, else a container of any image here that does.
old_image=""
if [[ "$(image_major "$(pm container inspect --format '{{.Image}}' "${CONTAINER}" 2>/dev/null)")" == "${old}" ]]; then
  old_image="$(pm container inspect --format '{{.Image}}' "${CONTAINER}")"
else
  while IFS= read -r id; do
    [[ "$(image_major "${id}")" == "${old}" ]] && { old_image="${id}"; break; }
  done < <(pm images -q --filter reference=docker.io/library/postgres)
fi
if [[ -z "${old_image}" ]]; then
  echo "No PostgreSQL ${old} image is on this host to read the old cluster with. Pull the one the" >&2
  echo "stack ran (git log -p stacks/identity.yaml names it): sudo podman pull docker.io/library/postgres:${old}-alpine" >&2
  exit 1
fi

# Room for a second copy of the cluster and its WAL, before anything stops.
size_kib="$(on_volume du -sk "/v/${old}" | cut -f1)"
free_kib="$(df -Pk "$(volume_path "${VOLUME}")" | awk 'NR == 2 { print $4 }')"
need_kib=$(( size_kib + 262144 ))
if (( free_kib < need_kib )); then
  echo "PostgreSQL ${old}'s cluster takes $(( size_kib / 1024 )) MiB, and its filesystem has $(( free_kib / 1024 )) MiB free" >&2
  echo "of the $(( need_kib / 1024 )) MiB the new one needs beside it. Nothing has been stopped." >&2
  exit 1
fi
ok "${old_image:0:12} reads the old cluster, and $(( free_kib / 1024 )) MiB is free for the new one"

# What a stop part way puts back: no staging cluster, no one-off container,
# and the units that ran before, where they still name the old major.
unit_major() {
  sed -n 's/^Image=docker\.io\/library\/postgres:\([0-9][0-9]*\).*/\1/p' "$(stack_unit_dir)/${CONTAINER}.container" 2>/dev/null
}
RUNNING=()
for u in "${CONTAINER}" gw-authentik-server gw-authentik-worker; do
  if [[ "$(pm_ctl is-active "${u}.service" 2>/dev/null)" == active ]]; then RUNNING+=("${u}.service"); fi
done
upgrade_exit() {
  local rc=$?
  trap - EXIT
  (( rc == 0 )) && return 0
  pm rm -f -i -t 30 "${OLD_RUN}" "${NEW_RUN}" >/dev/null 2>&1 || true
  on_volume rm -rf -- "/v/${target}/upgrade" >/dev/null 2>&1 || true
  echo >&2
  echo "The upgrade stopped before the new cluster was moved into place. PostgreSQL ${old}'s is untouched." >&2
  if (( ${#RUNNING[@]} )) && [[ "$(unit_major)" == "${old}" ]]; then
    if pm_ctl start "${RUNNING[@]}"; then
      echo "Authentik runs on PostgreSQL ${old} again. Fix the cause above, then run make up again." >&2
    else
      echo "Authentik could not be started again: sudo ../tools/stack.sh . up" >&2
    fi
  elif (( ${#RUNNING[@]} )); then
    echo "Authentik stays down: its units already name ${target}. Fix the cause above, then run make up again." >&2
  fi
  exit "${rc}"
}
trap upgrade_exit EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

step "Stopping Authentik, so nothing writes while the database is copied"
stack down authentik-server authentik-worker
ok "authentik-server and authentik-worker stopped"

# The row count of every table, one line each, from either cluster: the
# comparison that says the new cluster holds what the old one did.
COUNTS="select table_name || ' ' || (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from public.%I', table_name), false, true, '')))[1]::text from information_schema.tables where table_schema = 'public' and table_type = 'BASE TABLE' order by 1"
counts() {
  local out
  out="$(pg_query "$1" "${COUNTS}")" || return 1
  grep -qvE '^[a-z0-9_]+ (0|[1-9][0-9]{0,17})$' <<<"${out}" && return 1
  printf '%s\n' "${out}"
}

source_ctr="${CONTAINER}"
if [[ "$(pm container inspect --format '{{.State.Running}}' "${CONTAINER}" 2>/dev/null)" != true ||
      "$(pm container inspect --format '{{.Image}}' "${CONTAINER}" 2>/dev/null)" != "${old_image}" ]]; then
  stack down authentik-postgres
  pm rm -f -i "${OLD_RUN}" >/dev/null
  pm run -d --name "${OLD_RUN}" --network none --security-opt no-new-privileges:true \
    --cap-drop ALL --cap-add "${PG_CAPS}" -v "${VOLUME}:/var/lib/postgresql" "${old_image}" >/dev/null
  source_ctr="${OLD_RUN}"
fi
pg_ready "${source_ctr}" || { echo "PostgreSQL ${old} never became ready on the old cluster." >&2; exit 1; }
before="$(counts "${source_ctr}")" || { echo "Could not count the old cluster's rows." >&2; exit 1; }
(( $(wc -l <<<"${before}") > 50 )) || { echo "The old cluster holds $(wc -l <<<"${before}") tables, not Authentik's schema." >&2; exit 1; }

step "Dumping the old cluster"
install -d -m 0700 "${DUMPS}"
dump="${DUMPS}/authentik-pg${old}-$(date +%Y%m%d-%H%M%S).sql.gz"
(umask 077 && pm exec "${source_ctr}" pg_dump --clean --if-exists -U authentik -d authentik | gzip > "${dump}")
ok "$(wc -l <<<"${before}") tables dumped to ${dump}"
if [[ "${source_ctr}" == "${OLD_RUN}" ]]; then
  pm stop -t 60 "${OLD_RUN}" >/dev/null
  pm rm -f "${OLD_RUN}" >/dev/null
else
  stack down authentik-postgres
fi
ok "PostgreSQL ${old} stopped, its cluster left as it was"

step "Replaying it into a new PostgreSQL ${target} cluster"
on_volume rm -rf -- "/v/${target}/upgrade"
pm rm -f -i "${NEW_RUN}" >/dev/null
pm run -d --name "${NEW_RUN}" --network none --security-opt no-new-privileges:true \
  --cap-drop ALL --cap-add "${PG_CAPS}" \
  -e POSTGRES_DB=authentik -e POSTGRES_USER=authentik -e POSTGRES_PASSWORD_FILE=/run/secrets/pg_pass \
  -e "PGDATA=/var/lib/postgresql/${target}/upgrade" \
  -v "${VOLUME}:/var/lib/postgresql" \
  --mount "type=bind,source=${SECRETS},target=/run/secrets,readonly" \
  "${PG_IMAGE}" >/dev/null
pg_ready "${NEW_RUN}" || { echo "PostgreSQL ${target} never became ready on the new cluster." >&2; exit 1; }
pg_replay "${NEW_RUN}" "${dump}" || { echo "The dump did not replay. Nothing of it was committed." >&2; exit 1; }
ok "dump replayed in one transaction"
pm exec -u postgres "${NEW_RUN}" vacuumdb -h 127.0.0.1 -U authentik -d authentik --analyze-only -q
ok "planner statistics gathered, which a dump does not carry"
after="$(counts "${NEW_RUN}")" || { echo "Could not count the new cluster's rows." >&2; exit 1; }
if [[ "${after}" != "${before}" ]]; then
  echo "The new cluster's row counts differ from the old one's:" >&2
  diff <(printf '%s\n' "${before}") <(printf '%s\n' "${after}") | sed 's/^/  /' >&2 || true
  exit 1
fi
ok "every table holds as many rows as before: $(wc -l <<<"${after}") tables"
pm stop -t 60 "${NEW_RUN}" >/dev/null
[[ "$(pm container inspect --format '{{.State.ExitCode}}' "${NEW_RUN}")" == 0 ]] ||
  { echo "PostgreSQL ${target} did not shut down cleanly on the new cluster." >&2; exit 1; }
pm rm -f "${NEW_RUN}" >/dev/null

on_volume mv "/v/${target}/upgrade" "/v/${target}/docker"
trap - EXIT
ok "the new cluster moved to ${target}/docker, where the image looks"

cat <<DONE

Upgraded. The stack starts Authentik on PostgreSQL ${target} at its next up, which
setup.sh's stack step and make up run next. PostgreSQL ${old}'s cluster stays in
${VOLUME} as it was, the way back, and the dump in ${DUMPS}.
Once Authentik works on ${target}: sudo ./scripts/pg-upgrade.sh --drop-old
DONE
