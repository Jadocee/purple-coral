#!/usr/bin/env bash
# Makes CONFIG_ROOT/dispatcharr-db, the directory stacks/vpn.yaml's
# dispatcharr-db keeps its cluster in, and first carries into it the database
# the all-in-one image kept in CONFIG_ROOT/dispatcharr/db. setup.sh's stack
# step runs it, as do make up, restart and update, and once the directory
# exists it does nothing more than hand Django's secret to PUID (below).
#
#   ./scripts/dispatcharr-db.sh              make it, carrying the old database
#   ./scripts/dispatcharr-db.sh --drop-old   remove the old cluster and the dump
#                                            the carry kept
#
# Nothing else makes the directory but restore.sh, whose archive never holds
# the old cluster. A stack started without this finds it missing, and Podman
# refuses to start the database, rather than let an empty one take the old
# one's place. The carry stops Dispatcharr and starts the old cluster with the
# release that wrote it, in a container with no network, to dump it. The
# pinned Postgres makes a new cluster in a staging directory, the dump is
# replayed into it in one transaction, and every table's row count is
# compared with the old one's. Only then is the staging directory renamed
# dispatcharr-db. A run stopped at any point leaves no dispatcharr-db, so the
# next starts again. The old cluster stays as it was, the way back
# (docs/decisions.md, Dispatcharr in modular mode, its Postgres its own).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

DROP_OLD=0
case "${1:-}" in
  "") ;;
  --drop-old) DROP_OLD=1 ;;
  -h|--help) sed -n '2,22p' "$0" | sed 's/^# \?//'; exit 0 ;;
  *) echo "Unknown argument: $1" >&2; exit 2 ;;
esac

CONFIG_ROOT="$(realpath -ms "${CONFIG_ROOT:?CONFIG_ROOT must be set in .env}")"
NEW="${CONFIG_ROOT}/dispatcharr-db"
OLD="${CONFIG_ROOT}/dispatcharr/db"
STAGE="${CONFIG_ROOT}/.dispatcharr-db.carry"
DUMPS=/var/lib/selfhost-media/dispatcharr-db
OLD_RUN=media-dispatcharr-carry-old
NEW_RUN=media-dispatcharr-carry-new
WEB=media-dispatcharr

if [[ -L "${NEW}" || ( -e "${NEW}" && ! -d "${NEW}" ) ]]; then
  echo "${NEW} is not a directory, and Dispatcharr's Postgres keeps its cluster there." >&2
  exit 1
fi

if (( DROP_OLD )); then
  [[ -d "${NEW}" ]] || { echo "No carry has run yet: ${OLD} holds Dispatcharr's only database." >&2; exit 1; }
  if [[ -e "${OLD}" ]]; then
    rm -rf -- "${OLD:?}"
    echo "The all-in-one image's cluster removed from ${OLD}."
  fi
  rm -f -- "${DUMPS}"/dispatcharr-pg*.dump
  echo "Nothing the carry kept is left."
  exit 0
fi

# Celery runs as PUID and reads Django's secret from /data/jwt, which the web's
# entrypoint makes as root, mode 0600, and only while it is missing
# (docker/entrypoint.sh and docker/entrypoint.celery.sh at v0.35.1). Made here
# first, or handed to PUID where the web made it, it is read by both: the web
# reads it as root. Celery would otherwise start with an empty secret, which
# Django refuses. The web writes the folder as root in its container, so
# nothing in it is followed: the folder and the secret are opened without
# following a link, a new secret is made under a name that must not exist
# and renamed into place, and its owner and mode are set on what was opened.
install -d -o "${PUID}" -g "${PGID}" -m 0750 "${CONFIG_ROOT}/dispatcharr"
PUID="${PUID}" PGID="${PGID}" python3 -I - "${CONFIG_ROOT}" <<'SECRET'
import errno, os, secrets, stat, sys
root = sys.argv[1]
uid, gid = int(os.environ["PUID"]), int(os.environ["PGID"])
path = root + "/dispatcharr/jwt"
def refuse(why):
    sys.exit("%s %s, and Django's secret is kept there. Nothing was changed through it." % (path, why))
top = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
try:
    folder = os.open("dispatcharr", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=top)
except OSError:
    sys.exit("%s/dispatcharr is a link or a file, not a directory. Nothing was changed through it." % root)
try:
    fd = os.open("jwt", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
except FileNotFoundError:
    fd = None
except OSError as exc:
    refuse("is a link" if exc.errno == errno.ELOOP else "could not be opened (%s)" % exc.strerror)
if fd is not None and not stat.S_ISREG(os.fstat(fd).st_mode):
    refuse("is not a file")
if fd is None or os.fstat(fd).st_size == 0:
    try:
        try:
            os.unlink("jwt.new", dir_fd=folder)
        except FileNotFoundError:
            pass
        fd = os.open("jwt.new", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
        os.write(fd, (secrets.token_urlsafe(64) + "\n").encode())
        os.fsync(fd)
        os.rename("jwt.new", "jwt", src_dir_fd=folder, dst_dir_fd=folder)
    except OSError as exc:
        refuse("could not be made (%s)" % exc.strerror)
    print("made Django's secret for Dispatcharr in %s" % path)
os.fchown(fd, uid, gid)
os.fchmod(fd, 0o600)
SECRET

if [[ -d "${NEW}" ]]; then
  if [[ -s "${OLD}/PG_VERSION" ]]; then
    echo "The all-in-one image's cluster stays in ${OLD}, kept by the carry as the way back."
    echo "Once Dispatcharr works on its own Postgres: sudo ./scripts/dispatcharr-db.sh --drop-old"
  fi
  exit 0
fi

# One carry, backup, drill or restore at a time: the backup dumps the
# database and a restore replaces the tree.
backup_lock 0
if [[ -e "${STAGE}" ]]; then
  rm -rf -- "${STAGE:?}"
  echo "swept ${STAGE}, left by a carry stopped part way"
fi

if [[ ! -s "${OLD}/PG_VERSION" ]]; then
  install -d -o "${PUID}" -g "${PGID}" -m 0750 "${NEW}"
  echo "made ${NEW}, empty: Dispatcharr's Postgres makes its cluster there at its first start"
  exit 0
fi

step() { printf '\n==> %s\n' "$1"; }
ok()   { printf '    ok    %s\n' "$1"; }
is_number() { [[ "$1" =~ ^[1-9][0-9]{0,3}$ ]]; }
image_of() {
  sed -n "s/^[[:space:]]*image:[[:space:]]*\\($1[^[:space:]]*\\)\$/\\1/p" "${ROOT}"/stacks/*.yaml | sort -u
}
have_image() {
  pm image exists "$1" || pm pull -q "$1" >/dev/null ||
    { echo "Cannot pull $1." >&2; return 1; }
}

# Podman ends a pull at Ctrl-C with 1, which would read as one that failed.
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

old="$(cat "${OLD}/PG_VERSION")"
is_number "${old}" || { echo "${OLD}/PG_VERSION names no major: it is not a cluster Postgres made." >&2; exit 1; }
PG_IMAGE="$(image_of 'docker\.io\/library\/postgres:')"
APP_IMAGE="$(image_of 'ghcr\.io\/dispatcharr\/dispatcharr:')"
for want in PG_IMAGE APP_IMAGE; do
  if [[ -z "${!want}" || "${!want}" == *$'\n'* ]]; then
    echo "The stacks pin $(grep -c . <<<"${!want}") ${want/_IMAGE/} images, not one." >&2
    exit 1
  fi
  have_image "${!want}" || exit 1
done
target="$(pm image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "${PG_IMAGE}" | sed -n 's/^PG_MAJOR=//p')"
is_number "${target}" || { echo "${PG_IMAGE} sets no PG_MAJOR." >&2; exit 1; }

step "Carrying Dispatcharr's database from the all-in-one image's PostgreSQL ${old} to ${target}"

# The old cluster read by its own build, whose locale it was made in:
# Ubuntu's, which no Alpine image has. The pinned release first, then any
# media-dispatcharr build of the image's still here.
reader=""
mapfile -t built < <(pm images --format '{{.Repository}}:{{.Tag}}' --filter reference=localhost/media-dispatcharr 2>/dev/null)
for img in "${APP_IMAGE}" "${built[@]}"; do
  if pm run --rm --network none --entrypoint /bin/sh "${img}" -c "test -x /usr/lib/postgresql/${old}/bin/postgres" 2>/dev/null; then
    reader="${img}"
    break
  fi
done
if [[ -z "${reader}" ]]; then
  echo "No image here holds PostgreSQL ${old}'s server to read ${OLD} with. Pull the Dispatcharr release" >&2
  echo "the all-in-one stack ran (git log -p stacks/vpn.yaml names it), then run this again." >&2
  exit 1
fi
BIN="/usr/lib/postgresql/${old}/bin"
owner="$(stat -c '%u:%g' "${OLD}")"
[[ "${owner%%:*}" != 0 ]] || { echo "${OLD} belongs to root, and Postgres runs as no root account." >&2; exit 1; }

# Room for the dump and the new cluster beside the old one, before anything
# stops.
size_kib="$(du -sk "${OLD}" | cut -f1)"
free_kib="$(df -Pk "${CONFIG_ROOT}" | awk 'NR == 2 { print $4 }')"
need_kib=$(( size_kib * 2 + 262144 ))
if (( free_kib < need_kib )); then
  echo "The old cluster takes $(( size_kib / 1024 )) MiB, and CONFIG_ROOT's filesystem has $(( free_kib / 1024 )) MiB free" >&2
  echo "of the $(( need_kib / 1024 )) MiB its dump and the new cluster need beside it. Nothing has been stopped." >&2
  exit 1
fi
ok "${reader} reads the old cluster, and $(( free_kib / 1024 )) MiB is free for the new one"

# What a stop part way puts back: no staging directory, no one-off container,
# and the all-in-one container where it ran and its unit is still the
# all-in-one one. A unit that waits for media-dispatcharr-db would wait for
# a database that cannot start.
was_running=false
[[ "$(pm_ctl is-active "${WEB}.service" 2>/dev/null)" == active ]] && was_running=true
carry_exit() {
  local rc=$?
  trap - EXIT
  (( rc == 0 )) && return 0
  pm rm -f -i -t 30 "${OLD_RUN}" "${NEW_RUN}" >/dev/null 2>&1 || true
  rm -rf -- "${STAGE:?}"
  echo >&2
  echo "The carry stopped before ${NEW} was made. The all-in-one image's cluster is untouched." >&2
  if ${was_running} && ! grep -qs 'media-dispatcharr-db' "$(stack_unit_dir)/${WEB}.container"; then
    if pm_ctl start "${WEB}.service"; then
      echo "Dispatcharr runs on it again. Fix the cause above, then run make up again." >&2
    else
      echo "Dispatcharr could not be started again: make up" >&2
    fi
  fi
  exit "${rc}"
}
trap carry_exit EXIT

step "Stopping Dispatcharr, so nothing writes while the database is copied"
for unit in "${WEB}" media-dispatcharr-celery; do
  pm_ctl stop "${unit}.service" 2>/dev/null || true
  if [[ "$(pm container inspect --format '{{.State.Running}}' "${unit}" 2>/dev/null)" == true ]]; then
    echo "${unit} still runs with its unit stopped: stop it, then run this again." >&2
    exit 1
  fi
done
ok "Dispatcharr stopped"

# Every table's row count, one line each: the comparison that says the new
# cluster holds what the old one did. The answer is data from a database a
# dump built, so the search path is pinned and every line is checked.
COUNTS="select table_name || ' ' || (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from public.%I', table_name), false, true, '')))[1]::text from information_schema.tables where table_schema = 'public' and table_type = 'BASE TABLE' order by 1"
counts() {
  local out
  out="$(timeout 120 podman exec -e PGOPTIONS='-c search_path=pg_catalog' "$1" \
           "$2" -X -h "$3" -p 5432 -tAq -v ON_ERROR_STOP=1 -U dispatch -d dispatcharr -c "${COUNTS}" </dev/null)" || return 1
  grep -qvE '^[a-z0-9_]+ (0|[1-9][0-9]{0,17})$' <<<"${out}" && return 1
  printf '%s\n' "${out}"
}
ready() {
  local deadline=$(( SECONDS + 180 ))
  while (( SECONDS < deadline )); do
    [[ "$(timeout 15 podman exec "$@" -X -p 5432 -tAq -U dispatch -d dispatcharr -c 'select 1' </dev/null 2>/dev/null)" == 1 ]] &&
      return 0
    sleep 1
  done
  return 1
}

pm rm -f -i "${OLD_RUN}" >/dev/null
pm run -d --name "${OLD_RUN}" --network none --security-opt no-new-privileges:true --cap-drop ALL \
  --user "${owner}" -v "${OLD}:/var/lib/aio" --entrypoint "${BIN}/postgres" "${reader}" \
  -D /var/lib/aio -c listen_addresses= -c unix_socket_directories=/tmp -c port=5432 >/dev/null
ready "${OLD_RUN}" "${BIN}/psql" -h /tmp || { echo "PostgreSQL ${old} never became ready on the old cluster." >&2; exit 1; }
before="$(counts "${OLD_RUN}" "${BIN}/psql" /tmp)" || { echo "Could not count the old cluster's rows." >&2; exit 1; }
(( $(wc -l <<<"${before}") > 20 )) ||
  { echo "The old cluster holds $(wc -l <<<"${before}") tables, not Dispatcharr's schema." >&2; exit 1; }

step "Dumping the old cluster"
install -d -m 0700 "${DUMPS}"
dump="${DUMPS}/dispatcharr-pg${old}-$(date +%Y%m%d-%H%M%S).dump"
(umask 077 && pm exec "${OLD_RUN}" "${BIN}/pg_dump" -h /tmp -p 5432 -U dispatch -d dispatcharr -Fc > "${dump}")
ok "$(wc -l <<<"${before}") tables dumped to ${dump}"
pm stop -t 60 "${OLD_RUN}" >/dev/null
[[ "$(pm container inspect --format '{{.State.ExitCode}}' "${OLD_RUN}")" == 0 ]] ||
  { echo "PostgreSQL ${old} did not shut down cleanly on the old cluster." >&2; exit 1; }
pm rm -f "${OLD_RUN}" >/dev/null
ok "PostgreSQL ${old} stopped, its cluster left as it was"

step "Replaying it into a new PostgreSQL ${target} cluster"
install -d -o "${PUID}" -g "${PGID}" -m 0750 "${STAGE}"
pm rm -f -i "${NEW_RUN}" >/dev/null
# As the stack's dispatcharr-db makes it: the password read from this
# environment by name, never a command line, and loopback asking for it. Its
# root read-only as well, /dev/shm with it, where initdb then picks the System
# V shared memory the stack's server needs: with POSIX's, written into
# postgresql.conf, that server would stop at its first start.
export POSTGRES_PASSWORD="${DISPATCHARR_DB_PASSWORD:?DISPATCHARR_DB_PASSWORD must be set in .env}"
export PGPASSWORD="${DISPATCHARR_DB_PASSWORD}"
pm run -d --name "${NEW_RUN}" --network none --security-opt no-new-privileges:true --cap-drop ALL \
  --read-only --read-only-tmpfs=false --tmpfs /tmp --tmpfs /var/run/postgresql:mode=2775,U \
  --user "${PUID}:${PGID}" -e POSTGRES_USER=dispatch -e POSTGRES_DB=dispatcharr -e POSTGRES_PASSWORD \
  -e POSTGRES_INITDB_ARGS=--auth-host=scram-sha-256 -v "${STAGE}:/var/lib/postgresql" "${PG_IMAGE}" >/dev/null
# Over TCP, which the entrypoint's temporary server never listens on, so
# only the real server answers.
ready -e PGPASSWORD "${NEW_RUN}" psql -h 127.0.0.1 ||
  { echo "PostgreSQL ${target} never became ready on the new cluster." >&2; exit 1; }
# --clean, so a public schema the dump makes again, as one an earlier
# restore emptied by dropping it, replaces the empty one initdb made.
pm exec -i "${NEW_RUN}" pg_restore -U dispatch -d dispatcharr --clean --if-exists --single-transaction \
  --exit-on-error < "${dump}" ||
  { echo "The dump did not replay. Nothing of it was committed." >&2; exit 1; }
ok "dump replayed in one transaction"
pm exec "${NEW_RUN}" vacuumdb -U dispatch -d dispatcharr --analyze-only -q
ok "planner statistics gathered, which a dump does not carry"
after="$(counts "${NEW_RUN}" psql /var/run/postgresql)" || { echo "Could not count the new cluster's rows." >&2; exit 1; }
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

mv -T -- "${STAGE}" "${NEW}"
trap - EXIT
ok "the new cluster moved to ${NEW}, where the stack's dispatcharr-db looks"

cat <<DONE

Carried. The stack starts Dispatcharr on PostgreSQL ${target} at its next up, which
setup.sh's stack step and make up run next. The all-in-one image's cluster stays in
${OLD} as it was, the way back, and the dump in ${DUMPS}.
Once Dispatcharr works on its own Postgres: sudo ./scripts/dispatcharr-db.sh --drop-old
DONE
