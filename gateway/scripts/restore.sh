#!/usr/bin/env bash
# Restores a backup, or proves one can be restored without touching the running
# gateway.
#
#   ./scripts/restore.sh --drill              verify the newest backup
#   ./scripts/restore.sh --drill --from DIR   verify a specific one
#   ./scripts/restore.sh --from DIR --yes     actually restore it
#       add --no-standby                      ...even when no standby can take DNS
#
# The drill is the point. An untested backup is a belief, not a recovery plan,
# and the failure it hides, an Authentik dump that cannot be replayed, is
# only discovered on the day it is needed. Run it from a timer, weekly.
#
# A real restore stops AdGuard, so it hands DNS_VIP to the standby first and
# refuses when the standby does not answer: without it every LAN client loses
# DNS for the whole restore, which has to be asked for with --no-standby. With
# failover off there is no standby to ask, and the restore says so and goes on.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/pg-lib.sh
source "${ROOT}/scripts/pg-lib.sh"
require_root
load_env "${ROOT}/.env"
# load_env exports each value as the file spells it, and the stack's model
# takes an exported value over its own reading of .env, where '$$' is '$'. So
# the stack is driven here in a clean environment, as in validate.sh:
# otherwise Authentik's database is restored under a password the next
# `make up` does not send.
stack() { env -i PATH="${PATH}" HOME="${HOME}" "${ROOT}/../tools/stack.sh" "${ROOT}" "$@"; }

DEST="${BACKUP_DEST:-/srv/backup/gateway}"
FROM=""
DRILL=0
ASSUME_YES=0
NO_STANDBY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --drill) DRILL=1 ;;
    --yes|-y) ASSUME_YES=1 ;;
    --no-standby) NO_STANDBY=1 ;;
    --from) FROM="${2:?--from needs a directory}"; shift ;;
    --dest) DEST="${2:?--dest needs a directory}"; shift ;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
  shift
done

# backup.sh's definition of a generation. See there.
GENERATION='[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]'
LOCK_DIR=/run/gateway
# Present from the moment a real restore sets the live database aside until
# the gateway is back up. While it exists the database may be the empty one a
# failed replay left, so backup.sh refuses to dump it.
RESTORE_STATE=/var/lib/gateway-restore/unfinished
PRERESTORE=gw_authentik_db_prerestore

if [[ -z "${FROM}" ]]; then
  # backup.sh creates this tree as root at mode 0700, so an operator running the
  # drill unprivileged cannot read it. Say that, rather than reporting no backup:
  # under pipefail a denied find used to kill the script before any message.
  # Only here: --from names its own directory, and on a rebuilt Pi recovering
  # from the off-box copy, BACKUP_DEST does not exist yet.
  [[ -d "${DEST}" ]] || { echo "No backup directory at ${DEST}." >&2; exit 1; }
  if [[ ! -r "${DEST}" || ! -x "${DEST}" ]]; then
    echo "Cannot read ${DEST} as $(id -un): the backup tree is root-owned." >&2
    echo "Run this with sudo (make backup, make drill and make restore all do)." >&2
    exit 1
  fi
  mapfile -d '' generations < <(find "${DEST}" -mindepth 1 -maxdepth 1 -type d -name "${GENERATION}" \
                                  -exec test -f '{}/MANIFEST' ';' -print0 | sort -rz)
  FROM="${generations[0]:-}"
  [[ -n "${FROM}" ]] || { echo "No backup found under ${DEST}." >&2; exit 1; }
fi

# Resolved once, to an absolute path. Podman reads a -v source that does not
# start with / or . as a volume name and creates it empty, so a bare relative
# --from passed every check below and then emptied gw_traefik_acme with the
# stack down. Every bind of it is a --mount, which refuses a missing path, with
# the field quoted for a path that holds a comma.
from_arg="${FROM}"
FROM="$(realpath -e -- "${from_arg}" 2>/dev/null)" && [[ -d "${FROM}" ]] || {
  echo "No backup directory at ${from_arg}, or none $(id -un) can reach: run with sudo." >&2
  exit 1
}
FROM_MOUNT="type=bind,\"src=${FROM//\"/\"\"}\",dst=/backup,readonly"
if [[ ! -r "${FROM}" ]]; then
  echo "Cannot read ${FROM} as $(id -un): run with sudo." >&2
  exit 1
fi
[[ -f "${FROM}/MANIFEST" ]] || { echo "${FROM} has no MANIFEST, not a backup." >&2; exit 1; }

# A drill waits for another drill: both name the same throwaway container and
# volume, and each removed the other's at its start, failing a sound backup at
# high priority. A real restore takes backup.sh's lock instead, so the nightly
# dump never runs against a database half way through being replaced. Under
# /run, where only root can create it.
install -d -m 0700 "${LOCK_DIR}" 2>/dev/null ||
  { echo "Cannot create ${LOCK_DIR} as $(id -un): run with sudo." >&2; exit 1; }
if [[ ${DRILL} -eq 1 ]]; then
  exec 8>"${LOCK_DIR}/drill.lock"
  if ! flock -n 8; then
    echo "Another drill is running. Waiting up to 20 minutes for it to finish."
    flock -w 1200 8 || { echo "The other drill still holds ${LOCK_DIR}/drill.lock." >&2; exit 1; }
  fi
else
  exec 8>"${LOCK_DIR}/backup.lock"
  flock -n 8 || { echo "A backup or another restore is running. Try again once it has finished." >&2; exit 1; }
fi

# Every MANIFEST value is data the backup supplied: off the device, whoever could
# write to the remote. Each is read once, first line only, with control
# characters stripped before it reaches a terminal, and none is evaluated or
# used as a path. A number is checked as one before any comparison, because
# [[ -gt ]] evaluates its operands as arithmetic and so runs a $(...) inside
# them, as root: shown with a forged postgres_major and a forged count(*).
manifest() {
  awk -v key="$1=" 'index($0, key) == 1 { print substr($0, length(key) + 1); exit }' "${FROM}/MANIFEST" |
    tr -d '\000-\010\013-\037\177'
}
is_number() { [[ "$1" =~ ^(0|[1-9][0-9]{0,17})$ ]]; }

mapfile -t VOLUMES < <(manifest volumes | tr ' ' '\n' | sed '/^$/d')
PG_IMAGE="$(pg_image)"
[[ -n "${PG_IMAGE}" ]] ||
  { echo "stacks/identity.yaml names no docker.io/library/postgres image for the dump to replay into." >&2; exit 1; }
PG_CAPS="$(pg_caps)"
[[ -n "${PG_CAPS}" ]] || { echo "stacks/identity.yaml adds authentik-postgres no capability." >&2; exit 1; }
# The mount target moves with the major: 18 refuses to start with a volume at
# 16's /var/lib/postgresql/data. Read from the same file as the image, so a
# drill cannot pair one major's image with another's path.
PG_MOUNT="$(pg_mount)"
: "${PG_MOUNT:=/var/lib/postgresql}"

fail=0
step() { printf '\n==> %s\n' "$1"; }
ok()   { printf '    ok    %s\n' "$1"; }
note() { printf '    note  %s\n' "$1"; }
err()  { printf '    FAIL  %s\n' "$1"; fail=1; }
# What a backup of a gateway set up never lacks: a drill fails on it, while
# later generations still hold it, and a restore says it and goes on.
lost() {
  if [[ ${DRILL} -eq 1 ]]; then err "$1"; else printf '    WARN  %s\n' "$1"; fi
}

echo "Backup:   ${FROM}"
tr -d '\000-\010\013-\037\177' < "${FROM}/MANIFEST" | sed 's/^/          /'

step "Verifying checksums"
if (cd "${FROM}" && sha256sum --quiet -c SHA256SUMS); then
  ok "every artefact matches SHA256SUMS"
else
  err "checksum mismatch: the backup is damaged"
  exit 1
fi

# A volume name is a path component below and a volume or bind source to
# Podman, so only one backup.sh writes is taken. Read from backup.sh's own
# list, not restated. A pattern alone passed gw_authentik_db_prerestore, so a forged
# MANIFEST could overwrite the copy a restore keeps as its way back (shown with
# one). '/etc' would have bound the host's /etc and emptied it.
mapfile -t BACKED_UP < <(sed -n '/^VOLUMES=(/,/^)/s/^[[:space:]]*\(gw_[a-z0-9_]*\)[[:space:]]*$/\1/p' \
                           "${ROOT}/scripts/backup.sh")
[[ ${#BACKED_UP[@]} -gt 0 ]] || err "cannot read the volume list from scripts/backup.sh, so no volume is taken"
known_volume() {
  local v
  for v in "${BACKED_UP[@]}"; do [[ "$1" == "${v}" ]] && return 0; done
  return 1
}

step "Checking each volume archive is readable"
RESTORE_VOLUMES=()
for vol in "${VOLUMES[@]}"; do
  if ! known_volume "${vol}"; then
    err "the MANIFEST names '${vol//[^a-z0-9_]/?}', a volume backup.sh does not write. Refusing it"
    continue
  fi
  archive="${FROM}/${vol}.tar.gz"
  if [[ ! -f "${archive}" ]]; then
    err "${vol}: archive missing"
    continue
  fi
  # The listing is captured rather than piped. `tar tzf ... | grep -q PATTERN`
  # inverts under pipefail: grep exits at the first match, tar takes SIGPIPE and
  # exits 141, and the pipeline reports failure, so an archive that DOES carry
  # the thing being looked for reads as clean. That is the wrong way round for
  # every assertion below.
  #
  # Whether tar lists it is the test, not how much it holds: an empty volume
  # archives as './' alone, and gw_authentik_templates is one on a default
  # install, since nothing writes Authentik's /templates.
  if ! listing="$(tar tzf "${archive}")" || [[ -z "${listing}" ]]; then
    err "${vol}: tar cannot list the archive, or finds nothing in it. The backup is damaged"
    continue
  fi
  mapfile -t members <<<"${listing}"
  entries=${#members[@]}
  if [[ "${listing}" == ./ ]]; then
    note "${vol}: the volume was empty when this backup was taken"
  else
    ok "${vol}: ${entries}+ entries"
  fi

  RESTORE_VOLUMES+=("${vol}")

  # What each of the two cannot be without on a gateway set up: a drill that
  # passed them over would go on until no generation held them.
  must=""
  case "${vol}" in
    gw_adguard_conf) must=AdGuardHome.yaml ;;
    gw_traefik_acme) must=acme.json ;;
  esac
  [[ -z "${must}" || $'\n'"${listing}"$'\n' == *$'\n'"./${must}"$'\n'* ]] ||
    lost "${vol}: the archive holds no ${must}"

  # backup.sh excludes each live SQLite database from its archive and snapshots
  # it separately. If an exclusion is ever dropped, the archive silently goes
  # back to carrying a torn copy that restores and is wrong, so the absence is
  # asserted here rather than trusted.
  sqlite_in_volume=""
  case "${vol}" in
    gw_crowdsec_data) sqlite_in_volume=crowdsec.db ;;
    gw_wg_easy)       sqlite_in_volume=wg-easy.db ;;
  esac
  if [[ -n "${sqlite_in_volume}" ]]; then
    hot=0
    for member in "${members[@]}"; do
      if [[ "${member}" == *"${sqlite_in_volume}"* ]]; then hot=1; break; fi
    done
    if [[ "${hot}" -eq 1 ]]; then
      err "${vol}: archive carries a hot copy of ${sqlite_in_volume}. See backup.sh"
    else
      ok "${vol}: no hot copy of ${sqlite_in_volume} in the archive"
    fi
  fi
done

# ---------------------------------------------------------------------------
# The CrowdSec database is beside the archives, not inside one: a rollback-
# journal SQLite database copied while the LAPI writes produces a file that
# opens and is wrong. Checked in both modes, because a real restore should
# refuse a damaged snapshot as readily as a drill should report one.
# ---------------------------------------------------------------------------
step "Checking the CrowdSec database snapshot"
manifest_db="$(manifest crowdsec_db)"
if [[ -z "${manifest_db}" ]]; then
  err "MANIFEST has no crowdsec_db line, which backup.sh always writes: the backup is damaged"
elif [[ "${manifest_db}" == absent* ]]; then
  lost "no CrowdSec database existed when this backup was taken"
elif [[ ! -f "${FROM}/crowdsec.db" ]]; then
  err "MANIFEST records '${manifest_db}' but crowdsec.db is not in the backup"
# 2>&1 because every verdict below is reported through sys.exit(), which writes
# to stderr, without it a failing check would set fail=1 and print no reason.
elif ! summary="$(python3 - "${FROM}/crowdsec.db" 2>&1 <<'VERIFY'
import sqlite3, sys

# mode=ro: a snapshot has no journal to replay, and a verification step has no
# business being able to write to the thing it is verifying. It also cannot
# create a missing file, so a wrong path fails here instead of reporting an
# empty database as sound.
try:
    con = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)

    verdict = con.execute("PRAGMA integrity_check").fetchone()[0]
    if verdict != "ok":
        sys.exit(f"integrity_check: {verdict}")

    violations = con.execute("PRAGMA foreign_key_check").fetchall()
    if violations:
        sys.exit(f"foreign_key_check: {len(violations)} violations")

    present = {r[0] for r in con.execute(
        "select name from sqlite_master where type = 'table'")}
    # The four the gateway cannot be rebuilt without: who is banned, why, which
    # agent reported it, and which bouncers are registered to enforce it.
    missing = {"alerts", "decisions", "machines", "bouncers"} - present
    if missing:
        sys.exit("tables missing: " + ", ".join(sorted(missing)))

    counts = {t: con.execute(f"select count(*) from {t}").fetchone()[0]
              for t in ("decisions", "machines", "bouncers")}
except sqlite3.Error as exc:
    # A torn copy usually fails here rather than at integrity_check: it does not
    # open at all. Reported as one line, because a traceback in the drill output
    # buries the six other checks around it.
    sys.exit(f"{type(exc).__name__}: {exc}")

print("%d tables, with %d decisions, %d machines and %d bouncers" % (
    len(present), counts["decisions"], counts["machines"], counts["bouncers"]))
VERIFY
)"; then
  err "crowdsec.db is not restorable: ${summary}"
else
  ok "crowdsec.db: ${summary}"
fi

# wg-easy's database, the same way: beside the archive, verified in both modes.
# It holds the server's private key and every peer's, so a backup that cannot
# replay it cannot bring back a single tunnel.
step "Checking the wg-easy database snapshot"
manifest_wg="$(manifest wg_easy_db)"
if [[ -z "${manifest_wg}" ]]; then
  err "MANIFEST has no wg_easy_db line, which backup.sh always writes: the backup is damaged"
elif [[ "${manifest_wg}" == absent* ]]; then
  lost "no wg-easy database existed when this backup was taken, so it holds no tunnel"
elif [[ ! -f "${FROM}/wg-easy.db" ]]; then
  err "MANIFEST records '${manifest_wg}' but wg-easy.db is not in the backup"
elif ! wg_summary="$(python3 - "${FROM}/wg-easy.db" 2>&1 <<'VERIFY'
import sqlite3, sys

try:
    con = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
    verdict = con.execute("PRAGMA integrity_check").fetchone()[0]
    if verdict != "ok":
        sys.exit(f"integrity_check: {verdict}")
    present = {r[0] for r in con.execute(
        "select name from sqlite_master where type = 'table'")}
    missing = {"general_table", "users_table", "interfaces_table", "clients_table",
               "user_configs_table", "hooks_table"} - present
    if missing:
        sys.exit("tables missing: " + ", ".join(sorted(missing)))
    users = con.execute("select count(*) from users_table").fetchone()[0]
    step = con.execute("select setup_step from general_table").fetchone()[0]
    clients = con.execute("select count(*) from clients_table").fetchone()[0]
    # The migration seeds '---default---'. Startup() replaces it with a real
    # key only after setup has been marked done.
    keyed = con.execute("select count(*) from interfaces_table where name = 'wg0' "
                        "and private_key not in ('', '---default---') and length(private_key) = 44").fetchone()[0]
except sqlite3.Error as exc:
    sys.exit(f"{type(exc).__name__}: {exc}")

# A database whose setup never finished restores a wizard that creates the
# administrator for whoever reaches it first. One with no server key restores
# a tunnel no peer can reach.
if users == 0 or step != 0:
    sys.exit(f"setup incomplete (setup_step {step}, {users} users): it would restore an open setup wizard")
if keyed == 0:
    sys.exit("no interface private key")
print(f"{users} user(s), {clients} peer(s), server key present")
VERIFY
)"; then
  err "wg-easy.db is not restorable: ${wg_summary}"
else
  ok "wg-easy.db: ${wg_summary}"
fi

# .env's half cannot be opened here, the age key is not on the Pi, so what can
# be proved is that env.age is the file backup.sh wrote.
step "Checking the .env half of the backup"
manifest_env="$(manifest env)"
if [[ "${manifest_env}" == encrypted* ]]; then
  if [[ ! -f "${FROM}/env.age" ]]; then
    err "MANIFEST records .env as ${manifest_env}, but env.age is not in the backup"
  elif grep -q '  \./env\.age$' "${FROM}/SHA256SUMS"; then
    ok "env.age, ${manifest_env}, matches SHA256SUMS"
  else
    err "env.age is outside SHA256SUMS, where backup.sh puts it: the backup is damaged"
  fi
else
  note ".env is not in this backup (${manifest_env:-no env line}). Keep it somewhere deliberately"
fi

# A real restore compares this with the image's major before it stops anything,
# so a value it would refuse fails the drill too.
dump_pg="$(manifest postgres_major)"
if [[ -n "${dump_pg}" ]] && ! is_number "${dump_pg}"; then
  err "MANIFEST's postgres_major is not a number. backup.sh never writes one like it"
fi

# ---------------------------------------------------------------------------
# The Postgres half, shared by the drill and the real restore so that the
# weekly drill proves the path a restore takes: a cluster the image has just
# initialised on an empty volume, a readiness test that cannot be fooled, the
# dump replayed in one transaction, and the same assertions on the result.
# ---------------------------------------------------------------------------

# pg_ready, pg_replay and pg_query are pg-lib.sh's, shared with pg-upgrade.sh.
# Every answer pg_query gives here must be a number before it is compared.
pg_verify() {
  local tables count name
  tables="$(pg_query "$1" "select count(*) from information_schema.tables where table_schema = 'public'")" || tables=""
  if ! is_number "${tables}"; then
    err "could not count the restored tables"
  elif (( tables > 50 )); then
    ok "${tables} tables present"
  else
    err "only ${tables} tables restored: expected the full Authentik schema"
  fi

  for name in authentik_core_user authentik_core_application authentik_flows_flow; do
    count="$(pg_query "$1" "select count(*) from public.${name}")" || count=""
    if [[ -z "${count}" ]]; then
      err "${name}: table absent"
    elif ! is_number "${count}"; then
      err "${name}: its row count came back as something other than a number"
    elif (( count == 0 )); then
      err "${name}: restored but empty"
    else
      ok "${name}: ${count} rows"
    fi
  done
}

# Replays the dump into a throwaway instance and asserts Authentik's own tables
# come back populated. Nothing running is touched: the drill's whole Postgres
# half, and a real restore's first, before it stops anything.
THROWAWAY_CONTAINER=""
THROWAWAY_VOLUME=""
cleanup_throwaway() {
  # -v: when the image and the mount disagree, the image's own VOLUME lands
  # on an anonymous volume, which would otherwise be left behind every week.
  pm rm -f -v "${THROWAWAY_CONTAINER}" >/dev/null 2>&1 || true
  pm volume rm -f "${THROWAWAY_VOLUME}" >/dev/null 2>&1 || true
}
throwaway_replay() {
  THROWAWAY_CONTAINER="$1"
  THROWAWAY_VOLUME="$2"
  trap cleanup_throwaway EXIT
  # Only the holder of this mode's lock can own these, so any that exist now
  # were left by a run that was killed.
  cleanup_throwaway

  step "Replaying the Authentik dump into a throwaway ${PG_IMAGE}"
  pm volume create "${THROWAWAY_VOLUME}" >/dev/null
  pm run -d --name "${THROWAWAY_CONTAINER}" \
    --network none \
    --security-opt no-new-privileges:true \
    --cap-drop ALL --cap-add "${PG_CAPS}" \
    -e POSTGRES_DB=authentik \
    -e POSTGRES_USER=authentik \
    -e POSTGRES_PASSWORD=drill \
    -v "${THROWAWAY_VOLUME}:${PG_MOUNT}" \
    "${PG_IMAGE}" >/dev/null

  if ! pg_ready "${THROWAWAY_CONTAINER}"; then
    err "the throwaway database never became ready"
    return 1
  fi
  if pg_replay "${THROWAWAY_CONTAINER}" "${FROM}/authentik.sql.gz"; then
    ok "dump replayed without error, in one transaction"
  else
    err "the dump could not be replayed: this backup would not restore"
    return 1
  fi

  step "Asserting the restored database is actually usable"
  pg_verify "${THROWAWAY_CONTAINER}"

  cleanup_throwaway
  trap - EXIT
}

# ---------------------------------------------------------------------------
# Drill. Nothing running is touched.
# ---------------------------------------------------------------------------
if [[ ${DRILL} -eq 1 ]]; then
  throwaway_replay gw-restore-drill-postgres gw_restore_drill_db

  if [[ ${fail} -eq 0 ]]; then
    echo
    echo "Drill passed: ${FROM} can be restored."
  else
    echo
    echo "Drill FAILED: ${FROM} would not restore cleanly."
  fi
  exit "${fail}"
fi

# ---------------------------------------------------------------------------
# Real restore. Destructive, and stops the gateway while it runs.
# ---------------------------------------------------------------------------
[[ ${fail} -eq 0 ]] || { echo "Refusing to restore from a backup that failed verification."; exit 1; }

# The live database is never replayed over. The dump's --clean drops only the
# objects it names, so a table a later Authentik added stayed behind: with a
# foreign key into a dumped table the replay stopped at that table's primary
# key, every drop before it already committed and the stack down (reproduced on
# 18.6), and without one, the next migrate met a relation that already existed.
# So it is copied aside, emptied for the image to initialise, and the dump goes
# into that. The drill's path. The copy is the way back if the replay fails,
# and is never overwritten: one already there is either an earlier restore's,
# kept until someone removes it, or this restore's own from an attempt that did
# not finish, which is the one to keep.
#
# Absent is told apart from unanswered: a failed `podman volume inspect` read
# as absent would skip the copy and then empty a volume that exists.
volume_exists() {
  local names
  names="$(pm volume ls -q)" || { echo "Cannot list Podman's volumes. Nothing has been changed." >&2; exit 1; }
  grep -qx -- "$1" <<<"${names}"
}
DB_EXISTS=0
volume_exists gw_authentik_db && DB_EXISTS=1
MOVE_ASIDE=${DB_EXISTS}
if [[ -f "${RESTORE_STATE}" ]]; then
  MOVE_ASIDE=0
  db_plan="An earlier restore did not finish ($(sed -n 's/^started=//p' "${RESTORE_STATE}")). What it left in
gw_authentik_db is discarded"
  if volume_exists "${PRERESTORE}"; then
    db_plan+=", and the database from before it stays in ${PRERESTORE}."
  else
    db_plan+=", and no copy of the database from before it exists."
  fi
elif volume_exists "${PRERESTORE}"; then
  echo "${PRERESTORE} already exists: the database an earlier restore replaced, or an" >&2
  echo "unfinished copy of it. Nothing has been stopped. Once you no longer need it:" >&2
  echo "  sudo podman volume rm ${PRERESTORE}" >&2
  exit 1
elif [[ ${MOVE_ASIDE} -eq 1 ]]; then
  db_plan="The current database is kept in ${PRERESTORE}."
else
  db_plan="There is no current database to keep."
fi

# Podman must be able to bind the backup before anything stops. A path it
# cannot see used to fail at the first volume, with the stack already down.
if ! pm run --rm --network none --mount "${FROM_MOUNT}" "${HELPER_IMAGE}" test -f /backup/MANIFEST; then
  echo "Podman cannot read ${FROM}. Nothing has been stopped." >&2
  exit 1
fi

cat <<WARN

This will REPLACE the contents of these volumes with the backup:

  ${RESTORE_VOLUMES[*]}

and the Authentik database with the backup's dump. ${db_plan}
The gateway will be down for the duration, and any change made since
${FROM##*/} is lost.
WARN

if [[ ${ASSUME_YES} -ne 1 ]]; then
  read -r -p "Type 'restore' to proceed: " answer
  [[ "${answer}" == "restore" ]] || { echo "Aborted."; exit 1; }
fi

# A dump taken from a newer Authentik than the one about to receive it is not
# restorable: upstream supports no downgrade, and nothing else here would stop
# it. The replay itself succeeds and leaves the schema ahead of the code.
# Same or older is fine. The container migrates forward on start. The drill
# replays into a throwaway Postgres and never meets this, so it gates only a
# real restore.
dump_tag="$(manifest authentik_tag)"
authentik_pin="$(pin_tag identity.yaml ghcr.io/goauthentik/server)"
if [[ -n "${dump_tag}" && "${dump_tag}" != "${authentik_pin}" ]]; then
  if [[ "$(printf '%s\n%s\n' "${dump_tag}" "${authentik_pin}" | sort -V | tail -n1)" == "${dump_tag}" ]]; then
    echo "This backup's Authentik dump is from ${dump_tag}, but stacks/identity.yaml pins the older ${authentik_pin}." >&2
    echo "Authentik does not support downgrading. Move its pin there to ${dump_tag} (or newer) first." >&2
    exit 1
  fi
  echo "Note: the dump is from Authentik ${dump_tag} and ${authentik_pin} will migrate it forward on start."
fi

# wg-easy's schema migrates forward only, and nothing in it refuses an older
# image, so a database from a newer tag is refused here, before anything stops.
wg_pin="$(pin_tag access.yaml ghcr.io/wg-easy/wg-easy)"
wg_dump="$(manifest wg_easy_tag)"
if [[ -f "${FROM}/wg-easy.db" && -z "${wg_pin}" ]]; then
  echo "Cannot read the wg-easy tag from stacks/access.yaml. Refusing rather than skipping the downgrade check." >&2
  exit 1
fi
if [[ -n "${wg_dump}" && -n "${wg_pin}" && "${wg_dump}" != "${wg_pin}" &&
      "$(printf '%s\n%s\n' "${wg_dump}" "${wg_pin}" | sort -V | tail -n1)" == "${wg_dump}" ]]; then
  echo "This backup's wg-easy database is from ${wg_dump}, but the stack pins the older ${wg_pin}." >&2
  echo "Its schema does not migrate backwards. Pin ${wg_dump} or newer first." >&2
  exit 1
fi

# pg_dump output replays into the same major or a newer one, never an older
# one: 18's dump sets transaction_timeout, which 16 rejects. Refused here,
# before the stack stops and gw_authentik_db is set aside, rather than at the
# replay, which comes after both. dump_pg is a number by now: verification
# failed it otherwise.
image_pg="$(sed -n 's/^docker\.io\/library\/postgres:\([0-9][0-9]*\).*/\1/p' <<<"${PG_IMAGE}")"
if [[ -n "${dump_pg}" && -n "${image_pg}" ]] && (( dump_pg > image_pg )); then
  echo "This backup's dump was written by PostgreSQL ${dump_pg}, but the stack runs ${PG_IMAGE}." >&2
  echo "A dump does not replay into an older major. Set the image to postgres:${dump_pg} or newer first." >&2
  exit 1
fi

# The drill's replay first, while the gateway still runs: past this point a
# dump that does not replay leaves it down. A name of its own, under the
# backup lock this restore holds, so a drill running beside it is not
# disturbed.
throwaway_replay gw-restore-check-postgres gw_restore_check_db
if [[ ${fail} -ne 0 ]]; then
  echo "The dump fails the drill's checks, so it would not restore. Nothing has been stopped." >&2
  exit 1
fi

# Authentik's Postgres makes the empty cluster below with the password in its
# file, which Authentik reads too: written now, from this .env, while a refusal
# still leaves the gateway running.
if ! "${ROOT}/scripts/secret-files.sh"; then
  echo "The secret files could not be written from .env (above). Nothing has been stopped." >&2
  exit 1
fi

# A new card holds no image, and the units' own start neither builds one nor
# waits long for a pull. So each comes first, and one that is here already will
# do while the internet is away.
stack pull || echo "      Not every image could be pulled (above). Those that are here already will do." >&2
env -i PATH="${PATH}" HOME="${HOME}" "${ROOT}/../tools/images.sh" "${ROOT}" ||
  echo "      Not every image of this directory's own could be pulled or built (above)." >&2
missing=()
images="$(env -i PATH="${PATH}" HOME="${HOME}" python3 "${ROOT}/../tools/quadlet.py" config "${ROOT}" --images)"
while IFS= read -r image; do
  [[ -z "${image}" ]] || pm image exists "${image}" || missing+=("${image}")
done <<<"${images}"
if [[ ${#missing[@]} -gt 0 ]]; then
  echo "These images are not on this Pi, so the restored services could not start: ${missing[*]}" >&2
  echo "Nothing has been stopped. Mend the way to the internet and run this again." >&2
  exit 1
fi

# Whatever stops the restore part way says where the old database is and what
# a second run does with it, and that DNS may still be with the standby.
restore_exit() {
  local rc=$?
  if [[ ${rc} -ne 0 && -f "${RESTORE_STATE}" ]]; then
    echo >&2
    # Only for the message. Nothing is decided on this inspect.
    if pm volume inspect "${PRERESTORE}" >/dev/null 2>&1; then
      echo "The restore stopped part way. The database from before it is in ${PRERESTORE}." >&2
    else
      echo "The restore stopped part way. There was no database before it to keep." >&2
    fi
    echo "Fix the cause, then run it again. It keeps that copy and starts the database from empty:" >&2
    echo "  sudo ./scripts/restore.sh --from ${FROM} --yes" >&2
    echo "To go back to the old database instead: docs/01-install.md, Backup and restore." >&2
  fi
  if grep -qsx 1 /etc/keepalived/handover; then
    echo "DNS is still with the standby: make reclaim once this Pi is healthy again." >&2
  fi
}
trap restore_exit EXIT
# Killed by a signal, bash runs that trap with $? 0 and so says nothing. Exiting
# with the signal's own code says it (Ctrl-C, a lost session, a stop).
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Stopping the stack takes AdGuard with it. Handed over, the standby answers the
# LAN throughout. If anything below fails, it keeps answering, and the exit
# message says how to take DNS back once this Pi is sound.
FAILOVER=1
[[ -z "${DNS_VIP:-}" && -z "${STANDBY_LAN_IP:-}" ]] && FAILOVER=0
if [[ ${FAILOVER} -eq 0 ]]; then
  NO_STANDBY=1
  echo
  echo "Failover is off, so no standby takes DNS: LAN DNS is down until the stack is back."
elif [[ ${NO_STANDBY} -eq 1 ]]; then
  echo
  echo "--no-standby: DNS_VIP is not handed over. LAN DNS is down until the stack is back."
else
  step "Handing DNS to the standby"
  if ! "${ROOT}/scripts/failover-ctl.sh" handover; then
    echo "The standby has not taken DNS_VIP, so the LAN would have no DNS for the whole" >&2
    echo "restore. Fix the standby (docs/07-standby.md), or accept the outage with --no-standby." >&2
    exit 1
  fi
fi

step "Stopping the stack"
stack down

# First, because it is the step most likely to fail for want of space: until
# the copy is whole nothing has been changed, and `make up` brings back the
# gateway as it was. The state file is written only after it, so a second run
# never takes a partial copy for the database to keep.
step "Setting the Authentik database aside"
[[ ${DB_EXISTS} -eq 1 ]] || pm volume create gw_authentik_db >/dev/null
if [[ ${MOVE_ASIDE} -eq 1 ]]; then
  pm volume create "${PRERESTORE}" >/dev/null
  if ! pm run --rm --network none -v gw_authentik_db:/from:ro -v "${PRERESTORE}:/to" \
         "${HELPER_IMAGE}" cp -a /from/. /to/; then
    echo "Could not copy gw_authentik_db aside, so nothing has been changed: make up brings the" >&2
    echo "gateway back. Remove the partial copy before trying again: sudo podman volume rm ${PRERESTORE}" >&2
    exit 1
  fi
  ok "gw_authentik_db copied to ${PRERESTORE}"
elif [[ -f "${RESTORE_STATE}" ]]; then
  ok "not copied: an earlier restore did not finish, and the copy it made is the one to keep"
fi
install -d -m 0700 "${RESTORE_STATE%/*}"
printf 'from=%s\nstarted=%s\n' "${FROM}" "$(date -Is)" > "${RESTORE_STATE}"
pm run --rm --network none -v gw_authentik_db:/data "${HELPER_IMAGE}" \
  sh -c 'rm -rf /data/..?* /data/.[!.]* /data/* && [ -z "$(ls -A /data)" ]'
ok "gw_authentik_db emptied for the image to initialise"

step "Restoring volumes"
for vol in "${RESTORE_VOLUMES[@]}"; do
  pm volume inspect "${vol}" >/dev/null 2>&1 || pm volume create "${vol}" >/dev/null

  pm run --rm --network none \
    -v "${vol}:/data" \
    --mount "${FROM_MOUNT}" \
    "${HELPER_IMAGE}" \
    sh -c 'test -f "/backup/$1.tar.gz" && rm -rf /data/..?* /data/.[!.]* /data/* &&
           tar xzf "/backup/$1.tar.gz" -C /data' sh "${vol}"
  ok "${vol}"

  # tar restores the volume root's mode from the archive, and a backup taken
  # before host-prep.sh set 0700 carries 0755, which AdGuard warns about.
  if [[ "${vol}" == gw_adguard_work ]]; then
    pm run --rm --network none -v "${vol}:/data" "${HELPER_IMAGE}" chmod 0700 /data
  fi

  # Likewise Authentik's. A backup taken before stacks/identity.yaml mounted it
  # nocopy holds the media link copied in from the image, which would put
  # uploads back in the container's own layer. The repair is host-prep.sh's.
  if [[ "${vol}" == gw_authentik_media ]]; then
    pm run --rm --network none -v "${vol}:/data" "${HELPER_IMAGE}" \
      sh -c 'if [ -L /data/media ]; then rm -f /data/media; fi && chown 1000:1000 /data'
  fi

  # The archive above deliberately has no crowdsec.db in it, so putting the
  # snapshot back is part of restoring this volume rather than an extra. Without
  # it the agent starts on an empty database: every ban is gone and every
  # bouncer, the Traefik plugin and the host firewall bouncer both, has to be
  # re-registered by hand before anything is enforced again.
  if [[ "${vol}" == gw_crowdsec_data && -f "${FROM}/crowdsec.db" ]]; then
    pm run --rm --network none \
      -v "${vol}:/data" \
      --mount "${FROM_MOUNT}" \
      "${HELPER_IMAGE}" \
      sh -c 'cp /backup/crowdsec.db /data/crowdsec.db && chmod 600 /data/crowdsec.db'
    ok "${vol}: crowdsec.db restored from the SQLite snapshot"
  fi

  # Likewise wg-easy. The archive keeps wg0.conf, but wg-easy rewrites that
  # from its database on every start, so without the snapshot it is rewritten
  # from nothing.
  if [[ "${vol}" == gw_wg_easy && -f "${FROM}/wg-easy.db" ]]; then
    pm run --rm --network none \
      -v "${vol}:/data" \
      --mount "${FROM_MOUNT}" \
      "${HELPER_IMAGE}" \
      sh -c 'cp /backup/wg-easy.db /data/wg-easy.db && chmod 600 /data/wg-easy.db'
    ok "${vol}: wg-easy.db restored from the SQLite snapshot"
  fi
done

step "Restoring the Authentik database"
# Its own 3, for a service not up, would say here that the restore is whole.
stack up authentik-postgres || exit 1
if ! pg_ready gw-authentik-postgres; then
  err "Postgres never became ready: the volumes are restored but the database is not."
  echo "      Investigate with: ../tools/stack.sh . logs authentik-postgres" >&2
  exit 1
fi
if ! pg_replay gw-authentik-postgres "${FROM}/authentik.sql.gz"; then
  err "the dump could not be replayed. Nothing of it was committed"
  exit 1
fi
ok "dump replayed in one transaction"
pg_verify gw-authentik-postgres
if [[ ${fail} -ne 0 ]]; then
  echo "The restored database fails the drill's own checks. The gateway stays down." >&2
  exit 1
fi

step "Bringing the gateway back up"
# Every volume and the database are back by now, so a service that up names as
# not up leaves the restore finished all the same.
up=0
stack up || up=$?
(( up == 0 || up == 3 )) || exit "${up}"
rm -f "${RESTORE_STATE}"

if [[ ${NO_STANDBY} -eq 0 ]]; then
  step "Taking DNS back from the standby"
  "${ROOT}/scripts/failover-ctl.sh" reclaim ||
    echo "      Could not clear the handover flag. Run 'make reclaim'." >&2
fi

cat <<'DONE'

Restored. Three things are not in the backup and may need attention:

  - .env, unless BACKUP_AGE_RECIPIENT was set when the backup was taken
    (decrypt with: (umask 077 && age -d -i <key> -o .env env.age), which
    creates it readable by its owner alone)
  - the router's configuration, which lives on the router: router.age, when
    MANIFEST records one, is its last export (age -d -i <key> router.age >
    router.cfg, then restore it in the router's UI, docs/05-router.md §11)
  - what lives outside the stack: the host firewall, the bouncer, the floating
    DNS address, Uptime Kuma's monitors and the timers, the nightly backup's
    and every alert's among them. This makes them all:
    make reload

And, with failover on, push the restored AdGuard settings to the standby, which
also proves the restored AdGuard still accepts ADGUARD_USER/ADGUARD_PASSWORD.
On a new card, first copy the standby's tls/adguard.crt to the path
STANDBY_ADGUARD_CERT names, which the backup does not hold (docs/07-standby.md
§8 step 4):

  make standby-sync
DONE

if pm volume inspect "${PRERESTORE}" >/dev/null 2>&1; then
  cat <<KEPT

The database this restore replaced is in ${PRERESTORE}. Remove it once
Authentik works on the restored one, as the next restore refuses while it exists:

  sudo podman volume rm ${PRERESTORE}
KEPT
fi
exit "${up}"
