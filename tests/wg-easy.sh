#!/usr/bin/env bash
# gateway/scripts/wg-easy-config.sh --first-start, which the stack step runs
# before it waits for every unit, over wg-easy itself: the image the stacks
# pin, started as its unit starts it but on no network, and started again each
# time it exits. On a new volume the image alone exits at each start, over the
# hooks it seeds. The flag has it make its database, empties those hooks and
# leaves it up, and a second run says nothing and stops nothing. One after a
# run stopped in the middle waits for what wg-easy had begun. Hooks an install
# cut short or an older release left are emptied too, and any that somebody
# set are kept, until a run with no flag. Where wg-easy makes no database it
# says why, and the stack step goes on. Each case states what it expects, and
# the run exits 1 if any does not hold. Run it when the script, wg-easy's pin
# or its service in stacks/access.yaml changes (the estate's AGENTS.md,
# section 1).
#
#   sudo tests/wg-easy.sh   needs Podman, as root, python3 with PyYAML and the
#                           image the stacks pin, pulled where absent
#
# systemctl, the volume's place and each script the stack step runs beside it
# are stand-ins, so that nothing here reaches a gateway this machine runs.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[[ $EUID -eq 0 ]] || { echo "Run it as root (sudo $0), as the script it runs asks for." >&2; exit 2; }
PODMAN="$(command -v podman)" || { echo "Podman is not installed here." >&2; exit 2; }

work="$(mktemp -d)"
export WORK="${work}" PODMAN NAME="estate-wg-easy-$$"
pulled=""
cleanup() {
  "${PODMAN}" stop -t 5 "${NAME}" >/dev/null 2>&1 && "${PODMAN}" rm "${NAME}" >/dev/null 2>&1
  [[ -z "${pulled}" ]] || "${PODMAN}" rmi "${pulled}" >/dev/null 2>&1
  rm -rf -- "${work:?}"
}
trap cleanup EXIT

passed=0
failed=0
section() { printf '\n== %s\n' "$1"; }
expect() {
  local what="$1"
  shift
  if "$@"; then
    passed=$((passed + 1)); printf 'PASS  %s\n' "${what}"
  else
    failed=$((failed + 1)); printf 'FAIL  %s\n' "${what}"
    [[ -z "${out:-}" ]] || sed 's/^/      | /' <<<"${out}" | tail -n 15
  fi
}
has() { grep -qF -- "$2" <<<"$1"; }
is() { [[ "$1" == "$2" ]] || { out+=$'\n'"got  $1"$'\n'"want $2"; return 1; }; }

# --- the tree, and what stands in for the host ---------------------------------
mkdir -p "${work}"/{tree,bin,volume}
(cd "${ROOT}" && git ls-files -z --cached --others --exclude-standard -- gateway tools |
  tar --null -T - -cf -) | tar -xf - -C "${work}/tree"
G="${work}/tree/gateway"
install -m 600 "${ROOT}/tests/fixtures/gateway.env" "${G}/.env"
image="$(python3 -I - "${ROOT}" "${work}" <<'PY'
import pathlib
import sys

root, work = map(pathlib.Path, sys.argv[1:])
sys.path.insert(0, str(root / "tools"))
import quadlet

model = quadlet.build_model(work / "tree/gateway", profiles=["*"])
svc = model["services"]["wg-easy"]
svc.update(network_mode="none")
for v in svc["volumes"]:
    v.update(type="bind", source=str(work / "volume"))
(work / "env").write_text(quadlet.env_file(svc, "wg-easy"))
(work / "args").write_text("\0".join(quadlet.run_args("wg-easy", svc, model, str(work / "env"), run_name="@NAME@")))
print(svc["image"])
PY
)" || { echo "tools/quadlet.py could not read the stacks." >&2; exit 2; }
if ! "${PODMAN}" image exists "${image}"; then
  "${PODMAN}" pull -q "${image}" >/dev/null || { echo "Cannot pull ${image}." >&2; exit 2; }
  pulled="${image}"
fi

# systemd's part: the unit there only once it was put in place, and started
# again each time it exits. A kernel without WireGuard's module takes the
# image's own wireguard-go, which needs the TUN device.
cat >"${work}/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
echo "systemctl $*" >>"${WORK}/log"
[[ "$2" == gw-wg-easy.service ]] || exit 0
[[ -e "${WORK}/in-place" ]] || { echo "Unit gw-wg-easy.service not found." >&2; exit 5; }
case "$1" in
  start)
    [[ ! -e "${WORK}/broken" ]] || exit 0
    "${PODMAN}" container exists "${NAME}" && exit 0
    mapfile -d '' -t args <"${WORK}/args"
    tun=(); [[ ! -c /dev/net/tun ]] || tun=(--device /dev/net/tun)
    "${PODMAN}" run -d --restart=always "${tun[@]}" "${args[@]/#@NAME@/${NAME}}" >/dev/null ;;
  stop)
    ! "${PODMAN}" container exists "${NAME}" || { "${PODMAN}" stop -t 15 "${NAME}" && "${PODMAN}" rm "${NAME}"; } >/dev/null ;;
esac
STUB
cat >"${work}/bin/podman" <<'STUB'
#!/usr/bin/env bash
case "$1 $2 ${!#}" in
  "volume inspect gw_wg_easy") echo "${WORK}/volume" ;;
  *) exit 1 ;;
esac
STUB
# A wait costs nothing where the case is that nothing comes.
cat >"${work}/bin/sleep" <<'STUB'
#!/usr/bin/env bash
[[ -e "${WORK}/nothing-comes" ]] || exec /usr/bin/sleep "$@"
STUB
# A script beside it, which logs its call. WG_HOST in its environment is .env
# exported, which the stacks' model would take over its own reading of .env.
cat >"${work}/bin/stub" <<STUB
#!/usr/bin/env bash
echo "\${0##*/} \$*\${WG_HOST:+ under .env}" >>"${work}/log"
[[ "\${0##*/} \${!#}" != "stack.sh install" ]] || : >"${work}/in-place"
STUB
chmod 755 "${work}"/bin/*
cp "${work}/bin/stub" "${work}/tree/tools/stack.sh"

run() { # the script, with what stands in for the host
  : >"${work}/log"
  out="$(PATH="${work}/bin:${PATH}" WG_EASY_API=http://127.0.0.1:9/api "${G}/scripts/wg-easy-config.sh" "$@" 2>&1)"
  rc=$?
}
unit() { PATH="${work}/bin:${PATH}" systemctl "$1" gw-wg-easy.service; }
new_volume() {
  unit stop 2>/dev/null
  rm -rf -- "${work:?}/volume" "${work:?}/in-place" "${work:?}/broken" "${work:?}/nothing-comes"
  mkdir "${work}/volume"
}
sql() { # the database read or written as the script does, its rows a line each
  python3 -I - "${work}/volume/wg-easy.db" "$@" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1], timeout=20)
with con:
    for row in con.execute(sys.argv[2], sys.argv[3:]).fetchall():
        print("|".join(map(str, row)))
PY
}
hooks() { sql "select pre_up || post_up || pre_down || post_down from hooks_table"; }
up() { "${PODMAN}" exec "${NAME}" ip link show wg0 >/dev/null 2>&1; }
restarts() { "${PODMAN}" container inspect -f '{{.RestartCount}}' "${NAME}" 2>/dev/null; }
within() { # SECONDS COMMAND...
  local end=$(( SECONDS + $1 ))
  shift
  until "$@"; do (( SECONDS < end )) || return 1; sleep 0.5; done
}
# Up, and not once started again for as long as three of its failing starts took.
stays_up() {
  within 60 up || return 1
  local before
  before="$(restarts)"
  sleep "${1:-10}"
  up && [[ "$(restarts)" == "${before}" ]]
}
again_and_again() { [[ "$(restarts)" -ge 3 ]]; }

section "the image alone, on a new volume"
new_volume
: >"${work}/in-place"
began=${SECONDS}
unit start
expect "it exits at each start" within 180 again_and_again
three=$(( SECONDS - began ))
out="$("${PODMAN}" logs "${NAME}" 2>&1)"
expect "... at its hooks' iptables" has "${out}" "iptables"
seeded="$(sql "select post_up, post_down from hooks_table")"

section "--first-start on a new volume"
new_volume
run --first-start
expect "it exits 0" is "${rc}" 0
expect "... and says what it did" eval 'has "${out}" "hooks emptied" && has "${out}" "routing table set to off, was auto"'
expect "... its unit put in place first" is "$(head -n 2 "${work}/log" | tr '\n' ' ')" \
  "stack.sh ${G} install systemctl start gw-wg-easy.service "
expect "the hooks are empty, the routing table off and the wizard closed" is \
  "$(hooks)|$(sql "select routing_table from interfaces_table")|$(sql "select setup_step from general_table")" "|off|0"
expect "admin is made, with .env's port and host" is \
  "$(sql "select username from users_table")|$(sql "select host, port from user_configs_table")" \
  "admin|$(sed -n 's/^WG_HOST=//p' "${G}/.env")|$(sed -n 's/^WG_PORT=//p' "${G}/.env")"
expect "wg0 is up, and wg-easy stays up" stays_up "${three}"

section "once more"
run --first-start
expect "it exits 0 and says nothing" is "${rc}|${out}" "0|"
expect "... with nothing put in place, stopped or started" is "$(<"${work}/log")" ""

section "hooks somebody set"
sql "update hooks_table set post_up = ?" "nft add table inet mine" >/dev/null
run --first-start
expect "it exits 0 and says nothing" is "${rc}|${out}" "0|"
expect "... and leaves them, with nothing stopped" is "$(hooks)|$(<"${work}/log")" "nft add table inet mine|"
sql "update hooks_table set post_up = ? || post_up, post_down = ?" "${seeded%%|*} " "${seeded##*|}" >/dev/null
run --first-start
expect "one put after those wg-easy seeds is left with them" eval '[[ -z "${out}" ]] && has "$(hooks)" "nft add table inet mine"'
unit stop
: >"${work}/nothing-comes"
run
expect "a run with no flag empties them, as the vpn step does" is "$(hooks)" ""

section "a run stopped while wg-easy was making its database"
new_volume
: >"${work}/in-place"
unit start
within 60 test -s "${work}/volume/wg-easy.db"
run --first-start
expect "the next one waits for it, then empties its hooks" is \
  "${rc}|$(hooks)|$(sql "select setup_step from general_table")|$(sql "select username from users_table")" "0||0|admin"
expect "... and wg-easy stays up" stays_up "${three}"

section "the hooks wg-easy seeds, left by an install cut short or an older release"
for how in "as its first start leaves them" "with IPv6's, as before that" "naming wg0, as an older release did"; do
  new_volume
  : >"${work}/in-place"
  unit start
  within 60 eval '[[ "$(sql "select setup_step from general_table" 2>/dev/null)" == 0 ]]' || true
  unit stop
  case "${how}" in
    with*) sql "update hooks_table set post_up = post_up || ' ' || replace(replace(post_up, 'iptables', 'ip6tables'), 'ipv4Cidr', 'ipv6Cidr'),
                post_down = post_down || ' ' || replace(replace(post_down, 'iptables', 'ip6tables'), 'ipv4Cidr', 'ipv6Cidr')" ;;
    naming*) sql "update hooks_table set post_up = replace(post_up, '{{interface}}', 'wg0'), post_down = replace(post_down, '{{interface}}', 'wg0')" ;;
  esac
  rm "${work}/in-place"
  run --first-start
  expect "${how}: emptied, the unit put in place first" is "${rc}|$(hooks)|$(head -n 1 "${work}/log")" "0||stack.sh ${G} install"
done
expect "... and wg-easy stays up" stays_up "${three}"

section "a wg-easy that makes no database"
new_volume
: >"${work}/broken"
: >"${work}/nothing-comes"
run --first-start
expect "it exits 1 and says why" eval '[[ ${rc} -eq 1 ]] && has "${out}" "has not made its database in 3 minutes" && has "${out}" "may not stay up"'
expect "... and leaves it started" is "$(tail -n 1 "${work}/log")" "systemctl start gw-wg-easy.service"
rm "${work}/broken"
printf '#!/bin/bash\nexit 1\n' >"${work}/tree/tools/stack.sh"
run --first-start
expect "a unit that cannot be put in place is said too" eval '[[ ${rc} -eq 1 ]] && has "${out}" "may not stay up"'

section "setup's stack step"
for s in "${work}"/tree/tools/{stack,images}.sh "${G}"/scripts/{secret-files,pg-upgrade}.sh; do cp "${work}/bin/stub" "${s}"; done
stack_step() { # STATUS: with a --first-start that ends in it
  { cat "${work}/bin/stub"; echo "exit $1"; } >"${G}/scripts/wg-easy-config.sh"
  : >"${work}/log"
  out="$(PATH="${work}/bin:${PATH}" "${G}/scripts/setup.sh" --only stack 2>&1 </dev/null)"
  rc=$?
  ran="$(grep -E '^(pg-upgrade|wg-easy-config)[.]sh|^stack[.]sh .* up$' "${work}/log" | sed 's/ $//' | tr '\n' ',')"
}
stack_step 1
expect "it goes on to up where that fails" is "${ran}" "pg-upgrade.sh,wg-easy-config.sh --first-start,stack.sh ${G} up,"
stack_step 130
expect "Ctrl-C there ends it" is "${rc}|${ran}" "130|pg-upgrade.sh,wg-easy-config.sh --first-start,"

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
[[ ${failed} -eq 0 ]]
