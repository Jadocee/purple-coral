#!/usr/bin/env bash
# shellcheck disable=SC2016  # expanded in the containers' shells, not here
# config/static/postgres/start.sh, the entrypoint of every Postgres here, on
# the images the stacks pin, PostGIS's with the rest. Each server runs as its
# stack runs it, from tools/quadlet.py over tests/fixtures/, on no network and
# in a folder of its own. A first start is killed at six moments, from
# initdb's first file, through PostGIS's own script, to the finished cluster's
# name, and the next must serve a whole cluster. The
# image alone is killed in its temporary server, where no stack's health check
# may pass, and the cluster it leaves without a database is set aside and made
# again, though it was served until its own statistics took numbers past 16384.
# A finished one keeps its identifier and its rows, whoever made it, and stays
# in place even where its database is lost. Another major's cluster,
# one from before 18, a damaged one that holds data and one that cannot be
# read are refused and left as they are. Each case states what it expects, and
# the run exits 1 if any does not hold. The cases run side by side, in about a
# minute. Run it when start.sh, a stack's Postgres or the image's pin changes
# (the estate's AGENTS.md, section 6).
#
#   sudo tests/postgres.sh    needs Podman, as root, python3 with PyYAML and
#                             the images the stacks pin, pulled where absent
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
LIMIT=180
command -v podman >/dev/null || { echo "Podman is not installed here." >&2; exit 2; }
[[ "$(id -u)" -eq 0 ]] || { echo "Run it as root (sudo $0): each server's folder belongs to its stack's account." >&2; exit 2; }

work="$(mktemp -d)"
run="estate-postgres-$$"
pulled=()
declare -A pids=()
cleanup() {
  local left
  kill "${pids[@]}" 2>/dev/null
  mapfile -t left < <(podman ps -q --filter "name=^${run}-")
  (( ${#left[@]} == 0 )) || podman stop -t 2 "${left[@]}" >/dev/null 2>&1
  (( ${#pulled[@]} == 0 )) || podman rmi "${pulled[@]}" >/dev/null 2>&1
  rm -rf -- "${work:?}"
}
trap cleanup EXIT

# Each Postgres of the stacks, from a copy of the tree that holds the fixtures'
# .env files, and tools/ with it, as each start.sh is a link to the one there:
# podman run's arguments as its unit starts it, and as the image's own
# entrypoint does, with its health check. @NAME@ and @DATA@ are given at each
# start.
mkdir "${work}"/{tree,svc,log,pid,out,data,secrets}
echo not-a-secret >"${work}/secrets/pg_pass"
(cd "${ROOT}" && git ls-files -z --cached --others --exclude-standard -- gateway media personal tools |
  tar --null -T - -cf -) | tar -xf - -C "${work}/tree"
images="$(python3 -I - "${ROOT}" "${work}" <<'PY'
import pathlib
import shutil
import sys

root, work = map(pathlib.Path, sys.argv[1:])
sys.path.insert(0, str(root / "tools"))
import quadlet

sources = {"/var/lib/postgresql": "@DATA@", "/run/secrets": str(work / "secrets")}
images = set()
for d in ("gateway", "media", "personal"):
    shutil.copy(root / "tests/fixtures" / (d + ".env"), work / "tree" / d / ".env")
    model = quadlet.build_model(work / "tree" / d, profiles=["*"])
    for name, svc in model["services"].items():
        if not str(svc.get("image")).startswith(("docker.io/library/postgres:", "docker.io/postgis/postgis:")):
            continue
        images.add(svc["image"])
        svc.update(networks=None, network_mode="none")
        for v in svc["volumes"]:
            v.update(type="bind", source=sources.get(v["target"], v["source"]))
        env = work / "svc" / (name + ".env")
        env.write_text(quadlet.env_file(svc, name))
        test = svc["healthcheck"]["test"]
        for kind, words in (("unit", quadlet.run_args(name, svc, model, str(env), run_name="@NAME@")),
                            ("image", quadlet.run_args(name, dict(svc, entrypoint=None), model, str(env), run_name="@NAME@")),
                            ("check", test[1:] if test[0] == "CMD" else ["sh", "-c", test[1]])):
            (work / "svc" / (name + "." + kind)).write_text("\0".join(words))
print("\n".join(sorted(images)))
PY
)" || { echo "tools/quadlet.py could not read the stacks." >&2; exit 2; }
[[ -n "${images}" && -z "$(sed 's/:.*//' <<<"${images}" | uniq -d)" ]] ||
  { printf 'The stacks pin one of these twice, or none:\n%s\n' "${images}" >&2; exit 2; }
for image in ${images}; do
  if ! podman image exists "${image}"; then
    podman pull -q "${image}" >/dev/null || { echo "Cannot pull ${image}." >&2; exit 2; }
    pulled+=("${image}")
  fi
done
# shellcheck disable=SC2086  # one image per word
major="$(podman image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' ${images} | sed -n 's/^PG_MAJOR=//p' | sort -u)"
[[ "${major}" =~ ^[0-9]+$ ]] || { echo "The images are not of one major:" ${major} >&2; exit 2; }

# A service's server in the foreground, on the folder given: as its unit
# starts it, or with HOW=image by the image alone.
server() { # SERVICE NAME DATA [podman run's options]
  local args
  mapfile -d '' -t args <"${work}/svc/$1.${HOW:-unit}"
  args=("${args[@]/#@NAME@/${run}-$2}")
  timeout -s KILL "${LIMIT}" podman run --rm "${@:4}" "${args[@]/#@DATA@/$3}"
}
# The same left running, its log in a file that outlives it.
up() {
  local said
  said="$(server "$1" "$2" "$3" -d --log-driver k8s-file --log-opt "path=${work}/log/$2" \
    --pidfile "${work}/pid/$2" "${@:4}" 2>&1)" || printf '%s\n' "${said}"
}
down() { podman stop -t 60 "${run}-$1" >/dev/null 2>&1; gone "$1"; }
gone() { await absent "$1"; }
absent() { ! podman container exists "${run}-$1"; }
await() {
  local end=$(( SECONDS + LIMIT ))
  until "$@"; do
    (( SECONDS < end )) || return 1
    sleep 0.01
  done
}
# Killed whole, as a stop ends once its time is up: the container's first
# process, by the number written before it started, as Podman's own kill takes
# longer than some of initdb's steps. A process without the script mounted is
# another's, given the number since.
crash() {
  local pid
  pid="$(<"${work}/pid/$1")"
  [[ -e "/proc/${pid}/root/estate/start.sh" ]] && kill -KILL "${pid}" && gone "$1"
}

checked() { # SERVICE NAME: the health check of SERVICE's stack, in NAME
  local check
  mapfile -d '' -t check <"${work}/svc/$1.check"
  podman exec -e PGOPTIONS= "${run}-$2" "${check[@]}" >/dev/null 2>&1
}
passing() { # NAME: how many of the stacks' health checks pass in it
  local f n=0
  for f in "${work}"/svc/*.check; do
    f="${f##*/}"
    checked "${f%.check}" "$1" && n=$((n + 1))
  done
  echo "${n}"
}
on_socket() { podman exec -e PGOPTIONS= "${run}-$1" pg_isready -q 2>/dev/null; }
sql() { # NAME SQL [DATABASE]: as the app's own account, in its own database
  podman exec -e PGOPTIONS= "${run}-$1" sh -c 'psql -XAtq -U "${POSTGRES_USER}" -d "${2:-${POSTGRES_DB}}" -c "$1"' _ "$2" "${3:-}" 2>&1
}
identifier() { sql "$1" "select system_identifier from pg_control_system()" "${2:-}"; }
ready() { # SERVICE NAME: its own health check passes, before it ends
  local end=$(( SECONDS + LIMIT ))
  until checked "$1" "$2"; do
    (( SECONDS < end )) && ! absent "$2" || return 1
    sleep 0.2
  done
}

# The fixtures' PUID and PGID, or what the image gives the Pi's volume.
folder() { install -d -o "${2:-2000}" -g "${2:-2000}" -m "${3:-0755}" "$1"; }
held() { (cd "$1/${major}" 2>/dev/null && echo *); }
listing() { find "$1" -printf '%i %u %m %s %T@ %P\n' | sort; }
one_line() { out="$(grep -F 'was never finished' "${work}/log/$1")"; [[ "$(wc -l <<<"${out}")" -eq 1 ]] && has "${out}" "$2"; }

# Whole: its health check passes, its database answers, with PostGIS where it
# is Dawarich's, the image's last line opens it to its app and its folder
# holds what is named and nothing else.
whole() { # SERVICE NAME DATA HELD
  local rc=0 ask="select 1"
  [[ "$1" != dawarich-db ]] || ask="select count(*) from pg_extension where extname = 'postgis'"
  ready "$1" "$2" && [[ "$(sql "$2" "${ask}")" == 1 && "$(held "$3")" == "$4" ]] &&
    grep -qx "host all all all scram-sha-256" "$3/${major}/docker/pg_hba.conf" || rc=1
  out="$(held "$3")"$'\n'"$(sql "$2" "select 1")"$'\n'"$(tail -n 12 "${work}/log/$2")"
  return "${rc}"
}
kept() { # SERVICE NAME DATA IDENTIFIER
  whole "$1" "$2" "$3" docker && [[ "$(identifier "$2")" == "$4" && "$(sql "$2" "select answer from kept")" == 42 ]]
}

killed() { # SERVICE CASE PATH WHEN: as PATH appears in its folder
  local d="${work}/data/$2"
  folder "${d}"
  up "$1" "$2-1" "${d}" &
  if await compgen -G "${d}/${major}/$3" >/dev/null && crash "$2-1"; then
    wait $!
    out="$(cd "${d}/${major}" && echo */base/*)"
    up "$1" "$2-2" "${d}"
    expect "killed $4, with ${out:-nothing}: the next start is whole ($1)" whole "$1" "$2-2" "${d}" docker
  else
    out="$(tail -n 12 "${work}/log/$2-1")"
    expect "a first start is killed $4 ($1)" false
  fi
  down "$2-2"
}

left() { # what a first start that hung left on a media VM
  local s=jellystat-db d="${work}/data/left" id
  folder "${d}"
  # post_auth_delay holds the image's first query, before it makes a database.
  HOW=image up "${s}" left-1 "${d}" -e PGOPTIONS="-c post_auth_delay=600"
  expect "the image's temporary server answers on its socket" await on_socket left-1
  out="$(passing left-1)"
  expect "... and no stack's health check passes there" test "${out}" = 0
  out="$(crash left-1 && cd "${d}/${major}/docker" && [[ -s PG_VERSION ]] && echo base/*)"
  expect "killed there, it leaves a cluster of template1, template0 and postgres alone" \
    test "${out}" = "base/1 base/4 base/5"
  HOW=image up "${s}" left-2 "${d}"
  await on_socket left-2
  out="$(sql left-2 "select 1")"
  expect "... which the image alone then serves, with no database" has "${out}" 'database "jfstat" does not exist'
  # As autovacuum does in its first minute: a long statistic takes a number.
  sql left-2 "analyze" template1 >/dev/null
  sql left-2 "checkpoint" template1 >/dev/null
  out="$(podman exec "${run}-left-2" pg_controldata | sed -n "s/^Latest checkpoint's NextOID: *//p")"
  expect "... until its own statistics have taken numbers past 16384" test "${out:-0}" -gt 16384
  down left-2

  folder "${d}/${major}/docker.unfinished"
  folder "${d}/${major}/docker.unfinished/earlier"
  up "${s}" left-3 "${d}"
  expect "start.sh makes it again, whole" whole "${s}" left-3 "${d}" "docker docker.unfinished"
  expect "... says so in one line" one_line left-3 "with no database of its own. It is now /var/lib/postgresql/${major}/docker.unfinished"
  out="$(cd "${d}/${major}/docker.unfinished" && [[ ! -e earlier ]] && echo base/*)"
  expect "... and keeps it aside, in place of an earlier one" test "${out}" = "base/1 base/4 base/5"
  out="$(passing left-3)"
  expect "every stack's health check passes on the real server" test "${out}" = "$(find "${work}/svc" -name '*.check' | wc -l)"
  id="$(identifier left-3)"
  down left-3
  up "${s}" left-4 "${d}"
  expect "... whose cluster the next start leaves alone" whole "${s}" left-4 "${d}" "docker docker.unfinished"
  expect "... the same one" test "$(identifier left-4)" = "${id}"
  down left-4
}

partial() { # SERVICE CASE LACKS: files initdb had begun, without what LACKS names
  local d="${work}/data/$2" f
  folder "${d}"
  folder "${d}/${major}"
  for f in "" /base /base/1 /global; do folder "${d}/${major}/docker${f}" 2000 0700; done
  [[ "$3" == "no PG_VERSION" ]] || echo "${major}" >"${d}/${major}/docker/PG_VERSION"
  up "$1" "$2" "${d}"
  expect "a cluster with $3: set aside and made again" whole "$1" "$2" "${d}" "docker docker.unfinished"
  expect "... named so" one_line "$2" "with $3."
  down "$2"
}

empty() { # what a start leaves that was killed before initdb's first file
  local s=nametag-db d="${work}/data/empty"
  folder "${d}"
  folder "${d}/${major}"
  folder "${d}/${major}/docker" 2000 0700
  up "${s}" empty "${d}"
  expect "an empty folder in the cluster's place: made whole, with nothing set aside" whole "${s}" empty "${d}" docker
  down empty
}

finished() { # SERVICE CASE HOW BY OWNER MODE
  local d="${work}/data/$2" id
  folder "${d}" "$5" "$6"
  HOW="$3" up "$1" "$2-1" "${d}"
  expect "a cluster made by $4 is whole ($1)" whole "$1" "$2-1" "${d}" docker
  sql "$2-1" "create table kept as select 42 as answer" >/dev/null
  id="$(identifier "$2-1")"
  down "$2-1"
  up "$1" "$2-2" "${d}"
  expect "... and the same after a stop, with its rows" kept "$1" "$2-2" "${d}" "${id}"
  crash "$2-2" && up "$1" "$2-3" "${d}"
  expect "... and after a kill" kept "$1" "$2-3" "${d}" "${id}"
  if [[ "$3" == image ]]; then
    out="$(sql "$2-3" "vacuum full pg_database")"
    down "$2-3"
    expect "... pg_database moves to a file of another number" test ! -e "${d}/${major}/docker/global/1262"
  else
    down "$2-3"
  fi
  rm -r "${d}/${major}/docker/base/16384"
  up "$1" "$2-4" "${d}"
  await on_socket "$2-4"
  out="$(held "${d}"): $(sql "$2-4" "select 1")"
  expect "... and in place still, its database's folder lost" has "${out//$'\n'/ }" 'docker: psql: error'
  down "$2-4"
}

in_postgres() { # POSTGRES_DB=postgres, which numbers no database of its own
  local s=opennutrition-db d="${work}/data/named" id
  folder "${d}"
  up "${s}" named-1 "${d}" -e POSTGRES_DB=postgres
  expect "POSTGRES_DB=postgres: whole" whole "${s}" named-1 "${d}" docker
  id="$(identifier named-1)"
  down named-1
  up "${s}" named-2 "${d}" -e POSTGRES_DB=postgres
  expect "... and finished, though it has no other database" whole "${s}" named-2 "${d}" docker
  expect "... the same one" test "$(identifier named-2)" = "${id}"
  sql named-2 "create table kept as select 42 as answer" >/dev/null
  down named-2
  up "${s}" named-3 "${d}"
  await on_socket named-3
  out="$(held "${d}") $(identifier named-3 postgres) $(sql named-3 "select answer from kept" postgres)"
  expect "rows in postgres alone are never set aside, whatever POSTGRES_DB says" test "${out}" = "docker ${id} 42"
  down named-3
}

refuses() { # DATA TEXT [podman run's options]: ends at once, having changed nothing in KEEP
  local before rc=0 keep="${KEEP:-$1}"
  before="$(listing "${keep}")"
  out="$(LIMIT=60 server ghostfolio-db refused "$1" "${@:3}" 2>&1)" || rc=$?
  down refused
  (( rc == 1 )) && has "${out}" "$2" && [[ "$(listing "${keep}")" == "${before}" ]]
}
refusals() {
  local d="${work}/data/refused" here="/var/lib/postgresql/${major}/docker" old=$((major - 1)) new=$((major + 1)) f pg
  cluster() { # FOLDER VERSION [NUMBERED...]: as much of a cluster as start.sh looks at
    local f
    for f in "${1%/*}" "$1" "$1/global" "$1/base" "$1/pg_tblspc" "${@:3}"; do folder "$f" 2000 0700; done
    echo "$2" >"$1/PG_VERSION"
  }
  folder "${d}"
  cluster "${d}/${old}/docker" "${old}"
  expect "${old}'s cluster alone: refused" refuses "${d}" "holds PostgreSQL ${old}'s cluster and ${here} none"
  cluster "${d}/${major}/docker" "${major}"
  KEEP="${d}/${old}" expect "... and beside an unfinished one" refuses "${d}" "holds PostgreSQL ${old}'s cluster and ${here} none"
  out="$(held "${d}")"
  expect "... which is set aside, out of the way of an upgrade" test "${out}" = docker.unfinished
  folder "${d}-newer"
  cluster "${d}-newer/${new}/docker" "${new}"
  expect "${new}'s cluster: refused" refuses "${d}-newer" "holds PostgreSQL ${new}'s cluster, newer than this image's ${major}"
  folder "${d}-before"
  cluster "${d}-before/data" 17
  expect "a cluster laid out as before 18: refused, as the image refuses it" refuses "${d}-before" "there appears to be PostgreSQL data in"
  folder "${d}-mount/data"
  expect "a mount at data, where images before 18 kept theirs: refused" \
    refuses "${d}-mount" "/var/lib/postgresql/data (unused mount/volume)" --tmpfs /var/lib/postgresql/data
  for f in base/16384 base/5/16385 pg_tblspc/16386 global/16387; do
    pg="${d}-${f//\//-}/${major}/docker"
    folder "${pg%/*/*}"
    cluster "${pg}" "${major}" "${pg}/${f%/*}" "${pg}/${f}"
    rm "${pg}/PG_VERSION"
    expect "a damaged cluster that holds ${f}: refused, never set aside" refuses "${pg%/*/*}" "exists but is not empty"
  done
  pg="${d}-linked/${major}/docker"
  folder "${pg%/*/*}"
  cluster "${pg}" "${major}" "${pg}/base/16384"
  rm "${pg}/PG_VERSION"
  mv "${pg}/base" "${pg%/*}/base"
  ln -s ../base "${pg}/base"
  expect "... and one whose base is a link" refuses "${pg%/*/*}" "exists but is not empty"
  folder "${d}-shut"
  cluster "${d}-shut/${major}/docker" "${major}"
  chown 0:0 "${d}-shut/${major}/docker"
  expect "a cluster its account cannot read: refused, never set aside" refuses "${d}-shut" "Permission denied"
}

try() { # CASE COMMAND...: a case beside the others, its lines kept for its turn
  local name="$1"
  shift
  "$@" >"${work}/out/${name}" 2>&1 &
  pids[${name}]=$!
}
show() {
  local name
  for name; do
    wait "${pids[${name}]}" || echo "FAIL  the case ${name} stopped part way" >>"${work}/out/${name}"
    unset "pids[${name}]"
    cat "${work}/out/${name}"
  done
}
start=${SECONDS}
try begun killed dispatcharr-db begun 'docker*/PG_VERSION' "as initdb begins"
try control killed ghostfolio-db control 'docker*/global/pg_control' "as it writes the control file"
try ended killed nametag-db ended 'docker*/base/5' "as it ends"
try made killed inbox-zero-db made 'docker*/base/16384' "as the temporary server makes the database"
try template killed dawarich-db template 'docker*/base/16385' "as PostGIS's script makes its template"
try renamed killed opennutrition-db renamed 'docker/PG_VERSION' "as the cluster takes its name"
try left left
try version partial ghostfolio-db version "no PG_VERSION"
try pg_control partial authentik-postgres pg_control "no global/pg_control"
try empty empty
try pi finished authentik-postgres pi unit start.sh 70 1777
try image finished nametag-db image image "the image alone" 2000 0755
try postgis finished dawarich-db postgis unit start.sh 2000 0755
try named in_postgres
try refused refusals

section "1. a first start cut short, then the next"
show begun control ended made template renamed
section "2. what one left before start.sh kept a cluster aside until it was finished"
show left version pg_control empty
section "3. a finished cluster"
show pi image postgis named
section "4. refused, and left as they are"
show refused

passed="$(cat "${work}"/out/* | grep -c '^PASS')"
failed="$(cat "${work}"/out/* | grep -c '^FAIL')"
printf '\n%d passed, %d failed, in %d seconds\n' "${passed}" "${failed}" "$(( SECONDS - start ))"
(( failed == 0 ))
