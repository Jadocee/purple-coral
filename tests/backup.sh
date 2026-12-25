#!/usr/bin/env bash
# The archive a VM's nightly backup makes, by tools/archive-vm.sh and
# tools/sqlite-archive.py, on a tree of its own with a stand-in for Podman:
# whole, its drill, and what is written the night one database cannot be
# copied. Each case states what it expects, and the run exits 1 if any does
# not hold. Run it when either file changes (the estate's AGENTS.md, section 1).
#
#   tests/backup.sh      needs python3 with sqlite3 and GNU tar
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
work="$(mktemp -d)"
trap 'rm -rf -- "${work:?}"' EXIT
conf="${work}/config" dest="${work}/backup"
mkdir -p "${conf}/one" "${conf}/two" "${conf}/pages" "${dest}"
printf 'TOKEN=secret\n' >"${work}/.env"

# What a VM's lib.sh gives, with nothing of a host in it.
cat >"${work}/lib.sh" <<LIB
set -euo pipefail
ROOT="${work}" CONFIG_ROOT="${conf}" BACKUP_DEST="${dest}" BACKUP_KEEP=2 STACK_TOOLS="${ROOT}/tools"
STACK_PROJECT=demo STACK_RESTORE="${work}/unfinished" BACKUP_AGE_RECIPIENT=
STACK_ARCHIVE="\$(sed -n 's/^STACK_ARCHIVE="\(.*\)"\$/\1/p' "${ROOT}/tools/host-lib.sh")"
STACK_ARCHIVE="demo-\${STACK_ARCHIVE#*-}"
require_root() { :; }
load_env() { :; }
require_backup_dest() { :; }
backup_lock() { :; }
profile_on() { [[ " \${ON:-} " == *" \$1 "* ]]; }
pm() {
  case "\$1" in
    inspect) echo "\${UP:-true}" ;;
    exec) echo dump; [[ -z "\${DUMP_FAILS:-}" ]] ;;
  esac
}
source "${ROOT}/tools/archive-vm.sh"
LIB
cat >"${work}/backup.sh" <<'RUN'
source "$(dirname "$0")/lib.sh"
backup_begin "$@"
EXCLUDES=(cache)
backup_sqlite --owners "${stage}/OWNERS" --tree one --tree two
backup_postgres demo-db user db main
backup_files 1
backup_env optional
backup_end
RUN
cat >"${work}/restore.sh" <<'RUN'
source "$(dirname "$0")/lib.sh"
restore_begin "$@"
echo "unpacked"
restore_proven
RUN
run() { out="$(env "$@" 2>&1)"; rc=$?; }
backup() { run "$@" bash "${work}/backup.sh"; }
whole() { find "${dest}" -name 'demo-*.tar.gz' ! -name '*.incomplete.*' | sort; }
part() { find "${dest}" -name 'demo-*.incomplete.tar.gz' | sort; }
lists() { tar -xzOf "$1" ./config.tar | tar -t; }
# The archives are named by the second.
later() { read -rt 1.1 _ <> <(:); }
sql() { python3 -I -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.executescript(sys.argv[2]); c.close()' "$@"; }
sql "${conf}/one/app.db" "create table t (n); insert into t values (1);"
sql "${conf}/two/app.db" "create table t (n); insert into t values (2);"
printf 'SQLite format 3\0a page a stranger served\n' >"${conf}/pages/fetched"
echo kept >"${conf}/one/settings"

section "a whole night"
backup
expect "exit 0" test "${rc}" -eq 0
expect "one archive, none incomplete" test "$(whole | wc -l) $(part | wc -l)" = "1 0"
expect "both databases copied" has "${out}" "2 databases snapshotted, 0 failed"
expect "a file that only begins like one is archived as a file" has "$(lists "$(whole)")" "./pages/fetched"
expect "... and said so" has "${out}" "begins like a database"
expect "no live database in config.tar" lacks "$(lists "$(whole)")" "app.db"
run bash "${work}/restore.sh" --drill
expect "its drill passes" has "${out}" "drill passed"
first="$(whole)"

section "one SQLite database that cannot be copied"
later
head -c 4096 /dev/urandom | dd of="${conf}/two/app.db" bs=1 seek=100 conv=notrunc status=none
backup
expect "the backup fails" test "${rc}" -eq 1
expect "... naming the file" has "${out}" "FAIL two/app.db"
expect "the rest is written, as an incomplete archive" test "$(whole | wc -l) $(part | wc -l)" = "1 1"
expect "... holding the other database" has "$(tar -tzf "$(part)")" "./sqlite/one/app.db"
expect "... and the files, less the live database" lacks "$(lists "$(part)")" "two/app.db"
expect "... and what it lacks" has "$(tar -xzOf "$(part)" ./LACKS)" "SQLite"
run bash "${work}/restore.sh" --drill "$(part)"
expect "a drill of it fails" test "${rc}" -eq 1
run bash "${work}/restore.sh" "$(part)"
expect "a restore of it by name says what is missing and goes on" has "${out}" "note: this archive lacks"
expect "... having unpacked it" has "${out}" "unpacked"
run bash "${work}/restore.sh" --drill
expect "a drill of the newest takes the whole one" has "${out}" "drill passed: ${first##*/}"

section "night after night"
for _ in 1 2 3 4; do later; backup DUMP_FAILS=1; done
expect "a Postgres dump that fails is named" has "$(tar -xzOf "$(part | tail -n 1)" ./LACKS)" "main's database"
expect "... and is not in the archive" lacks "$(tar -tzf "$(part | tail -n 1)")" "main.dump"
expect "three incomplete archives are kept" test "$(part | wc -l)" -eq 3
expect "the whole one is still there" test -f "${first}"
backup UP=false
expect "a server that is down costs its database alone" has "$(tar -xzOf "$(part | tail -n 1)" ./LACKS)" "main's database"
run bash "${work}/backup.sh" --nightly
expect "a timer's second run is spared by the whole one alone" has "${out}" "nothing to do"

section "once it is mended"
rm -f -- "${conf:?}/two/app.db"
sql "${conf}/two/app.db" "create table t (n);"
later
backup
expect "exit 0" test "${rc}" -eq 0
expect "the incomplete ones are pruned" test "$(whole | wc -l) $(part | wc -l)" = "2 0"
expect "no staging directory is left" test -z "$(find "${dest}" -name '.staging-*')"

finish
