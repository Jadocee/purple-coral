# shellcheck shell=bash
# The gateway's helpers for Authentik's Postgres and the pins a backup records,
# shared by backup.sh, restore.sh, pg-upgrade.sh, smoke.sh and validate.sh.
# Sourced after lib.sh, never executed. Kept
# out of lib.sh, which the standby holds byte for byte and runs no Postgres.

# Authentik's Postgres image, as stacks/identity.yaml pins it: what a restore
# replays into and what pg-upgrade.sh carries a cluster to.
pg_image() {
  sed -n 's/^[[:space:]]*image:[[:space:]]*\(docker\.io\/library\/postgres:[^[:space:]]*\)$/\1/p' \
    "${ROOT}/stacks/identity.yaml" | head -n1
}

# Where that image's volume is mounted, and the tag a stack pins an image at.
# A line neither can read gives nothing, which each caller refuses.
pg_mount() {
  sed -n 's/^[[:space:]]*-[[:space:]]*authentik-db:\(\/[^[:space:]:]*\).*$/\1/p' "${ROOT}/stacks/identity.yaml" | head -n1
}
pin_tag() {  # pin_tag STACK IMAGE
  sed -nE 's|^[[:space:]]*image:[[:space:]]*'"${2//./\\.}"':([^@[:space:]]+)(@sha256:[0-9a-f]{64})?$|\1|p' \
    "${ROOT}/stacks/$1" | head -n1
}

# The capabilities stacks/identity.yaml adds back to Authentik's Postgres,
# joined for podman run's --cap-add. Each run here of that image drops the
# rest as the service does, so neither can hold more than the other.
pg_caps() {
  awk '
    /^  [a-z]/ { svc = ($1 == "authentik-postgres:") }
    svc && /^    cap_add:/ { list = 1; next }
    list && /^      - [A-Z_]+$/ { printf "%s%s", sep, $2; sep = ","; next }
    list { exit }
  ' "${ROOT}/stacks/identity.yaml"
}

# Over TCP, never the socket. On an empty volume the entrypoint runs initdb,
# then a temporary server that listens on the socket alone, creates the
# database and stops with a fast shutdown before the real server starts
# (docker-entrypoint.sh, docker_temp_server_start, at 18.6 and at 19.0).
# pg_isready on the socket answered that temporary server, and a query
# straight after it met 'database "authentik" does not exist': three times in
# three on 18.6. Only the real server listens on 127.0.0.1, which the image's
# pg_hba trusts, and it must answer a query in the database the dump goes into.
pg_ready() {
  local deadline=$(( SECONDS + 180 ))
  while (( SECONDS < deadline )); do
    if timeout 15 podman exec "$1" pg_isready -q -h 127.0.0.1 -U authentik -d authentik </dev/null &&
       [[ "$(timeout 15 podman exec "$1" psql -X -h 127.0.0.1 -tAq -U authentik -d authentik \
               -c 'select 1' </dev/null 2>/dev/null)" == 1 ]]; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# A dump replayed in one transaction (-1), so a replay that stops part way
# commits nothing. As postgres rather than root, so a psql meta-command in a
# forged dump runs with no more than the database's own rights.
pg_replay() {
  gzip -dc "$2" |
    pm exec -i -u postgres "$1" \
      psql -X -h 127.0.0.1 -1 -v ON_ERROR_STOP=1 -q -U authentik -d authentik >/dev/null
}

# What comes back is data from a database a dump may have just built. The
# search path is pinned, so a role setting in a dump cannot put its own
# count() first, but a login event trigger in one still can (shown on 18.6):
# what stops a payload is that every answer is checked before it is used.
pg_query() {
  timeout 60 podman exec -u postgres -e PGOPTIONS='-c search_path=pg_catalog' "$1" \
    psql -X -h 127.0.0.1 -tAq -v ON_ERROR_STOP=1 -U authentik -d authentik -c "$2" </dev/null 2>/dev/null
}
