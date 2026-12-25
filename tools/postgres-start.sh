#!/bin/sh
# The entrypoint of every Postgres in the estate, run ahead of the image's own
# (docker-entrypoint.sh), for three things it does not do.
#
# It refuses a start that would make an empty cluster beside a full one. From
# 18 the image keeps its cluster in PGDATA, /var/lib/postgresql/<major>/docker,
# so a new major's image on an old major's data finds no cluster of its own
# and initialises one, silently: the app then migrates an empty database and
# looks like a working install with every row gone. It refuses an older major
# beside a newer cluster too, which would start on the data as it stood before
# the upgrade. It looks below /var/lib/postgresql, where every stack mounts the
# volume, whatever PGDATA says, so an image older than 18, whose PGDATA is
# .../data, is refused there as well. A directory that is not a major's number
# is not looked at, so a cluster set aside is renamed out of the way.
#
# It serves a cluster only once it is finished. The image runs initdb in
# PGDATA, then makes POSTGRES_DB in a temporary server, and takes any
# PG_VERSION it finds there for a finished cluster, so a first start cut short
# leaves a server with no database, or one that never starts, for good. Here
# the image's own docker-ensure-initdb.sh makes the cluster beside PGDATA, and
# only a finished one takes that name. One in PGDATA that was never finished,
# as the image alone leaves it, is renamed out of the way, and never where
# anything was made in it after initdb.
#
# It sizes the server to its host. PG_MEMORY_PERCENT, set in the stack, is the
# share of the host's memory, or of the container's limit where that is
# smaller, this server plans for. Never below the image's own defaults, which
# suit a small database already, and a later -c in the stack's command wins
# over every value here. The rest is the same everywhere (the estate's
# docs/decisions.md, Every Postgres starts through one start script).
set -eu

say() { printf 'start.sh: %s\n' "$*" >&2; }

if [ "${1:-}" != postgres ]; then
  exec docker-entrypoint.sh "$@"
fi
shift
case "${1:-}" in
  -V | --version | '-?' | --help | --describe-config) exec docker-entrypoint.sh postgres "$@" ;;
esac

# What the cluster in PGDATA lacks where it was never finished. It fails where
# there is none, where it was finished and where it cannot be read whole.
# Postgres numbers what is made after initdb from 16384 (FirstNormalObjectId),
# so a database, a tablespace or a table of such a number is somebody's data,
# whatever else is missing, and so is a shared catalog written anew. The file
# initdb gave pg_database (1262) names each database that was made, so one it
# names was there, wherever a damaged filesystem has put it. The control file's
# next number says nothing: autovacuum's statistics of the catalogs take it
# past 16384 in the first minute of a server left without its database.
unfinished() (
  cd "${PGDATA}" 2>/dev/null && [ -n "$(ls -A)" ] || exit 1
  own="${POSTGRES_DB:-${POSTGRES_USER:-postgres}}"
  numbered="$(find -L . -maxdepth 3 \( -path './base/*' -o -path './global/*' -o -path './pg_tblspc/*' \) ! -name '*[!0-9]*')" || exit 1
  for path in ${numbered}; do
    [ "${path##*/}" -lt 16384 ] || exit 1
  done
  if [ "${own}" != postgres ] && [ -e global/1262 ]; then
    named=0
    grep -aqF -- "${own}" global/1262 || named=$?
    [ "${named}" -eq 1 ] || exit 1
  fi
  if [ ! -s PG_VERSION ]; then
    echo "no PG_VERSION"
  elif [ ! -s global/pg_control ]; then
    echo "no global/pg_control"
  elif [ "${own}" != postgres ]; then
    echo "no database of its own"
  else
    exit 1
  fi
)

if lacks="$(unfinished)"; then
  rm -rf -- "${PGDATA:?}.unfinished"
  mv -T -- "${PGDATA}" "${PGDATA}.unfinished"
  say "${PGDATA} held a cluster that was never finished, with ${lacks}. It is now ${PGDATA}.unfinished, in place of any before it."
fi

major="${PG_MAJOR:?the image sets PG_MAJOR}"
for version in /var/lib/postgresql/*/docker/PG_VERSION; do
  [ -f "${version}" ] || continue
  dir="${version%/docker/PG_VERSION}"
  case "${dir##*/}" in
    '' | *[!0-9]*) continue ;;
  esac
  [ "${dir##*/}" -eq "${major}" ] && continue
  if [ "${dir##*/}" -gt "${major}" ]; then
    say "refusing to start: ${dir}/docker holds PostgreSQL ${dir##*/}'s cluster, newer than this image's ${major}."
    say "Starting would serve the data as it stood before the upgrade. Pin ${dir##*/} again, or rename ${dir} to go back."
    exit 1
  fi
  if [ ! -s "${PGDATA}/PG_VERSION" ]; then
    say "refusing to start: ${dir}/docker holds PostgreSQL ${dir##*/}'s cluster and ${PGDATA} none."
    say "Starting would make an empty cluster in its place. Carry the data to ${major} first (the estate's docs/decisions.md, Every Postgres starts through one start script)."
    exit 1
  fi
done

mib() { echo $(( $1 / 1048576 )); }
clamp() {
  if [ "$1" -lt "$2" ]; then echo "$2"; elif [ "$1" -gt "$3" ]; then echo "$3"; else echo "$1"; fi
}

host=$(( $(sed -n 's/^MemTotal:[[:space:]]*\([0-9]*\) kB$/\1/p' /proc/meminfo) * 1024 ))
limit="$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)"
case "${limit}" in
  '' | *[!0-9]*) ;;
  *) if [ "${limit}" -lt "${host}" ]; then host="${limit}"; fi ;;
esac
percent="${PG_MEMORY_PERCENT:-10}"
case "${percent}" in
  '' | *[!0-9]* | 0*)
    say "PG_MEMORY_PERCENT is '${percent}', not a whole number from 1 to 100: 10 is used."
    percent=10
    ;;
esac
if [ "${percent}" -gt 100 ]; then percent=100; fi
budget=$(( $(mib "${host}") * percent / 100 ))
connections=100

shared=$(clamp $(( budget / 4 )) 128 8192)
cache=$(clamp $(( budget * 3 / 4 )) $(( shared * 2 )) 65536)
maintenance=$(clamp $(( budget / 16 )) 64 1024)
work=$(clamp $(( (budget - shared) / connections )) 4 64)

set -- \
  -c "shared_buffers=${shared}MB" \
  -c "effective_cache_size=${cache}MB" \
  -c "maintenance_work_mem=${maintenance}MB" \
  -c "work_mem=${work}MB" \
  -c "max_connections=${connections}" \
  -c wal_compression=lz4 \
  -c checkpoint_timeout=15min \
  -c random_page_cost=1.1 \
  -c jit=off \
  "$@"

say "$(mib "${host}") MiB, ${percent}% planned for: shared_buffers ${shared}MB, effective_cache_size ${cache}MB, maintenance_work_mem ${maintenance}MB, work_mem ${work}MB"

if [ ! -e "${PGDATA}" ] || rmdir -- "${PGDATA}" 2>/dev/null; then
  # The image looks for a cluster where it kept one before 18 only while
  # PGDATA is its own, so it is asked before PGDATA is another folder.
  bash -c '. docker-entrypoint.sh; docker_setup_env; docker_error_old_databases'
  rm -rf -- "${PGDATA:?}.making"
  PGDATA="${PGDATA}.making" docker-ensure-initdb.sh postgres "$@"
  # The one file the image writes after initdb and never syncs, then the new
  # name, so a power cut leaves neither a cluster that refuses its app nor
  # one that took data as .making, which the next start removes.
  sync "${PGDATA}.making/pg_hba.conf"
  mv -T -- "${PGDATA}.making" "${PGDATA}"
  sync "${PGDATA%/*}"
fi
exec docker-entrypoint.sh postgres "$@"
