#!/usr/bin/env bash
# personal/tools/inbox-zero/sso.mjs, which writes the household's Authentik
# client into Inbox Zero's database at every start, on the tables the release
# makes itself. The image's build runs its tests with a stand-in for the
# database, so a release that changed a table would build, and then never
# start. Here the release the image is built from applies its migrations to
# the Postgres its stack pins, and sso.mjs's tests run beside it. The two
# containers share a network that reaches nothing. Run it when sso.mjs or
# either pin changes (the estate's AGENTS.md).
#
#   tests/inbox-sso.sh    needs Podman or Docker, and the two images, 1.3 GB
#                         pulled where absent
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
needs_engine
helpers="${ROOT}/personal/tools/inbox-zero"
app="$(sed -n 's/^FROM \(.*\) AS upstream$/\1/p' "${helpers}/Dockerfile")"
postgres="$(sed -n 's/^    image: \(docker.io\/library\/postgres:.*\)$/\1/p' "${ROOT}/personal/stacks/inbox.yaml")"
[[ -n "${app}" && -n "${postgres}" ]] || { echo "Inbox Zero's two images are not where this reads them." >&2; exit 2; }

db="estate-inbox-sso-$$"
url="postgresql://inboxzero:not-a-secret@127.0.0.1:5432/inboxzero"
trap '"${engine}" stop -t 2 "${db}" >/dev/null 2>&1' EXIT
"${engine}" run -d --rm --name "${db}" --network none --tmpfs /var/lib/postgresql -e POSTGRES_USER=inboxzero \
  -e POSTGRES_PASSWORD=not-a-secret -e POSTGRES_DB=inboxzero "${postgres}" >/dev/null || exit 2
# The image's temporary server, before this one, listens on no address.
until "${engine}" exec "${db}" pg_isready -q -h 127.0.0.1; do
  (( SECONDS < 300 )) || { echo "Postgres did not start within five minutes." >&2; exit 2; }
  sleep 1
done

in_app() {
  "${engine}" run --rm --network "container:${db}" --user 2000:2000 --read-only --tmpfs /tmp -e HOME=/tmp \
    -e "DATABASE_URL=${url}" -e "TEST_DATABASE_URL=${url}" -v "${helpers}:/opt/estate:ro" "${app}" "$@" 2>&1
}

app_tag="${app%%@*}" postgres_tag="${postgres%%@*}"
section "Inbox Zero ${app_tag##*:} on Postgres ${postgres_tag##*:}"
out="$(in_app sh docker/scripts/migrate.sh)"
expect "the release applies its own migrations" has "${out}" "migrations completed successfully"
out="$(in_app node --test --test-reporter=tap /opt/estate/test/sso.test.mjs)"
expect "sso.mjs passes its tests" has "${out}" "# fail 0"
expect "... none of them skipped, as the one with a database is in the build" has "${out}" "# skipped 0"
finish
