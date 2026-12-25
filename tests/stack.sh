#!/usr/bin/env bash
# tools/stack.sh up over services planted to fail, in a box of the sandbox's
# image, so under the hosts' systemd, Podman, crun and journal: as root, then
# rootless as a service account. A command that exits at once, one crun
# refuses to start, one that dies between two looks, one that never turns
# healthy, with and without a service that waits for it, one whose server
# takes its health check's connection and never answers, a one-shot that fails
# when it runs again and one that logs its own secret are each named with the
# lines that say why. One that stays up at its third start passes, and one
# changed while it was still starting is restarted. One whose image is not
# here, or that up is told to leave out, is left out or as it was, with each
# that needs it, and one that never starts is given up, while all else is
# waited for until it is up. What the next up moves to another image is told,
# and stays where up is told to keep it. First, by themselves, what
# tools/stack-why.py
# hides, what it leaves as it is and what it takes from AppArmor's records.
# Then tools/images.sh past a download that fails once, one that fails each
# time and a registry that says nothing. A second up waits for the first, one
# cut short leaves no secret behind, and what it had not restarted yet the
# next one does. An up of one service leaves another's change alone. A
# registry that refuses for its limit, or answers nothing, is asked for no
# other image, and none is asked twice for the same one. The files of an image
# that a rootless service runs under a user of its own are copied for it once,
# before its unit starts or before a one-off run of it, and by that start
# where the copy fails. A down returns once every container has stopped, and
# passes where none is installed. A prune removes the image a pin moved away
# from and no other, and a one-off run that is stopped leaves no secret in a
# file. Each case states what it expects, and the
# run exits 1 if any does not hold. Run it when tools/stack.sh's up or down,
# the units' install or the wait in tools/podman.sh, health_cmd in
# tools/quadlet.py, tools/stack-why.py or tools/images.sh changes (the
# estate's AGENTS.md, section 1).
#
#   sudo tests/stack.sh   needs root's Podman and the image tests/sandbox.sh
#                         build makes, and no network
#
# This machine's kernel may have no AppArmor, and its log is shared by every
# box, so AppArmor's records come from a stand-in for journalctl, which hands
# every other question on.
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
if [[ "${1:-}" != --inside ]]; then
  IMAGE=localhost/estate-sandbox:trixie
  BOX="estate-stack-$$"
  [[ $EUID -eq 0 ]] || { echo "Run it as root: a box is a privileged container." >&2; exit 2; }
  podman image exists "${IMAGE}" || { echo "No box image yet: tests/sandbox.sh build" >&2; exit 2; }
  work="$(mktemp -d)"
  trap 'rm -rf -- "${work:?}"' EXIT
  # With it, tests/sandbox/boot.sh lifts the limits the box's Podman cannot set.
  echo 'BOX_NETWORK=none' >"${work}/box.env"
  podman run -d --rm --name "${BOX}" --hostname plant --privileged --systemd=always --network none \
    -v /var/lib/containers -v /var/lib/plant -v /var/lib/plant2 -v /var/lib/plant3 \
    -v "${work}/box.env:/etc/estate-sandbox/box.env:ro" -v "${work}:/run/plant" \
    -v "${ROOT}:/tree:ro" "${IMAGE}" >/dev/null || exit 2
  # Only now, as a box of that name before was another run's.
  trap 'podman stop -t 10 "${BOX}" >/dev/null 2>&1; rm -rf -- "${work:?}"' EXIT
  for _ in $(seq 180); do
    case "$(podman exec "${BOX}" systemctl is-system-running --wait 2>/dev/null)" in running | degraded) break ;; esac
    sleep 1
  done
  podman exec -i "${BOX}" systemd-run --pipe --quiet --wait --collect -p KillMode=process \
    bash /tree/tests/stack.sh --inside
  rc=$?
  # Podman's exec gives 0 for a box that is stopped under it.
  [[ -e "${work}/ended" ]] || { echo "The box went away before the test ended." >&2; exit 2; }
  exit "${rc}"
fi

# --- inside the box, as root --------------------------------------------------
PLANT=/opt/plant
SECRET='correct horse+battery/staple'
shown() { cat <<<"${out}"; }
is() { [[ "$1" == "$2" ]]; }
# Whether the output has a line like each pattern, and whether it has none of
# the texts.
like() { local one; for one in "$@"; do grep -qE -- "${one}" <<<"${out}" || return 1; done; }
lacks() { local one; for one in "$@"; do ! grep -qF -- "${one}" <<<"${out}" || return 1; done; }

section "1. what is hidden, what is left and what AppArmor's records say"
out="$(python3 -I - 2>&1 <<'PY'
import importlib.util, json, os, sys, tempfile, time
from urllib.parse import quote, quote_plus

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("why", "/tree/tools/stack-why.py")
why = importlib.util.module_from_spec(spec)
spec.loader.exec_module(why)
faults = 0


def check(what, got, want):
    global faults
    if got != want:
        faults += 1
        print("%s\n  got   %r\n  want  %r" % (what, got, want))


value = "a+b/c=d e'f\"g\\h&i%j$k#l~m-n_o.p,q<r>s"
with tempfile.TemporaryDirectory() as folder:
    env = os.path.join(folder, "planted.env")
    with open(env, "w", encoding="utf-8") as f:
        print("DB_PASSWORD=" + value, "SHORT_KEY=wxyz", "QUOTED_TOKEN='value in quotes'", "AUTH__METHOD=external",
              "WG_KEY_FILE=/run/secrets/key", "DATABASE_URL=postgres://app:pl%40nted-one@db/app",
              "ALERT_URL=https://ntfy.example/planted-topic", "VALKEY_HOST=valkey-server", sep="\n", file=f)
    secrets = why.secrets_in([env, os.path.join(folder, "missing.env")])
in_json = json.dumps(value)[1:-1]
for how, spelt in (("as it is", value), ("percent-encoded", quote(value, safe="")),
                   ("percent-encoded but its slash", quote(value)), ("in a form", quote_plus(value)), ("in JSON", in_json),
                   ("in .NET's JSON", in_json.replace("+", "\\u002B").replace("&", "\\u0026")),
                   ("escaped for a shell", "".join(c if c.isalnum() else "\\" + c for c in value))):
    check("the environment's value " + how, why.hide("got %s here" % spelt, secrets), "got [hidden] here")
for line, want in (
        ("wxyz but not wxyzz", "[hidden] but not wxyzz"),
        ("value in quotes", "[hidden]"),
        ("pl@nted-one and pl%40nted-one", "[hidden] and [hidden]"),
        ("https://ntfy.example/planted-topic and planted-topic", "[hidden] and [hidden]"),
        ("postgres://app:other@db/app refused", "postgres://app:[hidden]@db/app refused"),
        ("password=other for app", "password=[hidden] for app"),
        ('{"api_key": "other", "user": "app"}', '{"api_key": "[hidden]", "user": "app"}'),
        ('"db_password" => "other"', '"db_password" => "[hidden]"'),
        ("Authorization: Bearer aB3dE5fG7", "Authorization: Bearer [hidden]"),
        ("session key: aB3dE5fG7", "session key: [hidden]"),
        ("A temporary password for this session: aB3dE5fG7.", "A temporary password for this session: [hidden]"),
        ("peer 9afwSPyv002uPNRBqSiW3MZfmzrqE+u8K+gq7J+UqjA= added", "peer [hidden] added"),
        ("ping 3f2504e0-4f89-11d3-9a0c-0305e82c3301", "ping [hidden]")):
    check("hidden", why.hide(line, secrets), want)
for line in ('FATAL:  password authentication failed for user "app"', "Error: connect ECONNREFUSED 127.0.0.1:5432",
             "secret: not found", "Error: token expired", "external at valkey-server, key at /run/secrets/key",
             "could not read secret: /run/secrets/pg_pass: permission denied",
             'crun: {"msg":"error executing hook `/usr/bin/nvidia-cdi-hook` (exit code: 1)","level":"error"}',
             "docker.io/library/postgres@sha256:6b82e2d3451fb17269ec8993e3aaad8e02f8d729c8c207a0a3cb83a3e938b6b8 not found",
             "Cannot find module '/app/node_modules/better-sqlite3/build/Release/better_sqlite3.node'",
             "no such table: ServerSettings_ConfigurationProviderDefaults"):
    check("left as it is", why.hide(line, secrets), line)

long = why.tail(["starts " + "ab " * 200 + "ends"], secrets)[0]
check("a long line keeps its two ends, in 200 characters", (long[:6], long[-4:], len(long)), ("starts", "ends", 200))
check("escapes, blank lines, rules and frames go, and a repeat is counted",
      why.tail(["\x1b[31m12:00:01 up\x1b[0m", "", "-----", "12:00:09 up\r\n", "Error: x\n    at y (z.js:1)"], secrets),
      ["12:00:09 up (2 times)", "Error: x"])
check("a Go program's trace goes, and its reason stays",
      why.tail(["fatal error: newosproc", "", "runtime stack:", "runtime.throw({0x1b27ff0?, 0x7ffd144e0?})",
                "\t/usr/local/go/src/runtime/panic.go:1101 +0x48 fp=0x7f", "goroutine 1 gp=0x4000002380 m=0 [running]:",
                "runtime.systemstack_switch()", "\t/usr/local/go/src/runtime/asm_arm64.s:201 +0x8", "main.(*server).run(...)",
                "main.main()", "created by runtime.gcenable in goroutine 1", "r0      0x0", "rip    0x46ecc1"], secrets),
      ["fatal error: newosproc"])
check("what Node lists as undefined of an error goes, and the error stays",
      why.tail(['error: database "app" does not exist', "    at y (z.js:1) {", "  code: '3D000',", "  where: undefined,",
                "  routine: undefined", "}"], secrets),
      ['error: database "app" does not exist', "code: '3D000',"])
began = time.monotonic()
why.tail(["." * (1 << 17) + " done"], secrets)
check("a line of 128 KiB of dots takes no time", time.monotonic() - began < 5, True)
check("ten lines at most", why.tail(["line " + c * 2 for c in "abcdefghijkl"], secrets), ["line " + c * 2 for c in "cdefghijkl"])

record = ('audit: type=1400 audit(1798181633.552:161): apparmor="DENIED" operation="%s" class="%s" profile="p" pid=%d comm=%s '
          'requested_mask="%s" denied_mask="%s" %s')
why.journal = lambda *_: [
    record % ("signal", "signal", 10, '"db"', "send", "send", 'signal=urg peer="p//&crun"'),
    record % ("signal", "signal", 99, '"db"', "send", "send", 'signal=usr1 peer="p//&crun"'),
    record % ("open", "file", 10, "64622031", "r", "r", 'name="/etc/x"'),
    record % ("signal", "signal", 11, '"db"', "send", "send", 'signal=int peer="p//&crun"'),
    record % ("signal", "signal", 98, '"web"', "send", "send", 'signal=int peer="p//&crun"')]
seen = [["a", "10", "db"], ["a", "10", "db 1"], ["b", "11", "db"]]
check("a unit's own refusals, by pid or, where no look saw that, by name", why.denials("a", seen, 0),
      "The kernel's log holds 3 AppArmor denials for it: db was refused signal urg, usr1 (send) with peer p//&crun and "
      "db 1 was refused open /etc/x (r).")
check("nothing for a unit it holds none of", why.denials("c", seen, 0), "")
sys.exit(faults > 0)
PY
)"
expect "every line comes out as written here" is "$?" 0
out=""

# --- the stacks: pl under root's Podman and rl under the account's -------------
mkdir -p "${PLANT}/bin" "${PLANT}/state"
ln -s /tree/tools "${PLANT}/tools"
cat >"${PLANT}/plant.sh" <<'SH'
case "$1" in
  exits) echo "config: /etc/app.conf is missing" >&2; echo "giving up"; exit 3 ;;
  dies) echo "listening on 8080"; sleep 3; echo "Error: lost the queue" >&2; exit 1 ;;
  pulls) sleep 6; echo "Error: no key" >&2; exit 1 ;;
  never | held) echo "waiting for the database"; exec sleep 3600 ;;
  renders) [ ! -e /state/rendered ] || { echo "template: VM_HOST is not set" >&2; exit 1; }; echo >/state/rendered ;;
  settles)
    n="$(cat /state/starts 2>/dev/null || echo 0)"
    echo $((n + 1)) >/state/starts
    [ "$n" -ge 2 ] || exit 1
    exec sleep 3600 ;;
  tells)
    # conmon logs a line this long in pieces of 8192, and one ends in the
    # middle of the secret.
    printf '%040950d%s ends a long line\n' 0 "$DB_PASSWORD"
    echo "connecting with $DB_PASSWORD"
    echo "postgres://app:correct%20horse%2Bbattery%2Fstaple@db/app refused"
    echo "session key: aB3dE5fG7hI9"
    exit 1 ;;
esac
SH
for p in pl rl; do
  mkdir -p "${PLANT}/${p}/scripts"
  cat >"${PLANT}/${p}/scripts/lib.sh" <<LIB
STACK_PROJECT=${p} STACK_ROOTLESS=$([[ ${p} == pl ]] && echo 0 || echo 1) STACK_ENV_DIR=/etc/selfhost-${p}/env
STACK_ACCOUNT=plant STACK_UID=2345
source ${PLANT}/tools/podman.sh
STACK_STALL="\${PLANT_STALL:-\${STACK_STALL}}"
LIB
  printf 'PLANT_PASSWORD=%s\n' "${SECRET}" >"${PLANT}/${p}/.env"
  cat >"${PLANT}/${p}/compose.yaml" <<YAML
name: ${p}
x-planted: &planted
  image: sb.test/plant
  network_mode: none
  restart: unless-stopped
  environment:
    DB_PASSWORD: \${PLANT_PASSWORD}
  volumes:
    - ${PLANT}/plant.sh:/plant.sh:ro
    - ${PLANT}/state:/state
x-unwell: &unwell
  <<: *planted
  healthcheck:
    test: ["CMD", "/bin/sh", "-c", "echo 'no answer on 5432' >&2; exit 1"]
    interval: 1s
    timeout: 3s
    retries: 2
    start_period: 1s
services:
YAML
  # A service: its name, what it is like, its command and any more lines.
  service() {
    printf '  %s:\n    <<: *%s\n    container_name: %s\n    command: [%s]\n' "$1" "$2" "${p}-$1" "$3"
    shift 3
    (( $# == 0 )) || printf '    %s\n' "$@"
  } >>"${PLANT}/${p}/compose.yaml"
  service refused planted '"/bin/nosuch"'
  for one in exits dies pulls settles tells; do service "${one}" planted '"/bin/sh", "/plant.sh", "'"${one}"'"'; done
  service renders planted '"/bin/sh", "/plant.sh", "renders"' 'restart: "no"'
  service uses planted '"/bin/sleep", "3600"' 'depends_on: {renders: {condition: service_completed_successfully}}'
  # A unit's start waits for health only where another service does.
  service sick unwell '"/bin/sh", "/plant.sh", "never"'
  # Podman ends no check that hangs, so the units give curl their timeout.
  service mute unwell '"/bin/sh", "/plant.sh", "never"' 'healthcheck:' \
    '  test: ["CMD", "curl", "-fsS", "--unix-socket", "/state/mute.sock", "http://mute/"]' \
    '  interval: 1s' '  timeout: 3s' '  retries: 2' '  start_period: 1s'
  service never unwell '"/bin/sh", "/plant.sh", "never"'
  service waits planted '"/bin/sleep", "3600"' 'depends_on: {never: {condition: service_healthy}}'
  # Not healthy until it is defined anew.
  service turns unwell '"/bin/sh", "/plant.sh", "never"'
  service follows planted '"/bin/sleep", "3600"' 'depends_on: {turns: {condition: service_healthy}}'
  # Restarted with the one that shares its fate, which takes ten seconds to stop.
  service held planted '"/bin/sh", "/plant.sh", "held"' \
    'healthcheck: {test: ["CMD", "/bin/sh", "-c", "exit 0"], interval: 1s, timeout: 3s, retries: 2, start_period: 1s}'
  service shares planted '"/bin/sleep", "3600"' 'depends_on: {held: {condition: service_healthy, restart: true}}'
  # Twenty seconds to turn healthy, where a service of the estate has 300.
  d="/etc/systemd/$([[ ${p} == pl ]] && echo system || echo user)/${p}-never.service.d"
  mkdir -p "${d}"
  printf '[Service]\nTimeoutStartSec=20\n' >"${d}/planted.conf"
done
# Each start eight seconds long, so that a look finds it between its second
# failure and its third start.
mkdir -p /etc/systemd/system/pl-settles.service.d
printf '[Service]\nExecStartPre=/bin/sleep 8\n' >/etc/systemd/system/pl-settles.service.d/planted.conf
# A first start of 50 seconds, as one that pulls its image has.
mkdir -p /etc/systemd/system/pl-pulls.service.d
printf '[Service]\nExecStartPre=/bin/sh -c "[ -e %s/pulled ] || { sleep 50; echo >%s/pulled; }"\n' "${PLANT}" "${PLANT}" \
  >/etc/systemd/system/pl-pulls.service.d/planted.conf

# An image of a shell, sleep, cat and curl, made from the box's own.
image="$(mktemp -d)"
chmod 755 "${image}"
mkdir "${image}/bin"
for one in dash sleep cat curl; do
  cp "$(command -v "${one}")" "${image}/bin/"
  while read -r lib; do install -D "${lib}" "${image}${lib}"; done < <(ldd "$(command -v "${one}")" | grep -o '/[^ ]*')
done
mv "${image}/bin/dash" "${image}/bin/sh"
prepare() (
  set -e
  ROOT="${PLANT}/$1"
  # shellcheck source=/dev/null
  source "${ROOT}/scripts/lib.sh"
  [[ "$1" == pl ]] ||
    DNS_SERVERS=192.0.2.53 stack_account_prepare "${STACK_ACCOUNT}" "/var/lib/${STACK_ACCOUNT}" "${STACK_UID}" "${STACK_UID}"
  tar -C "${image}" -cf - . | pm import -q - sb.test/plant
  [[ "$1" != rk ]] || pm tag sb.test/plant "sb.test/$1:1"
  [[ "$1" == r[hk] ]] || "${PLANT}/tools/stack.sh" "${ROOT}" install
)
# One stack each way with images that are not here: one made here, one pulled,
# and one that a service in place moves to. Its profile broken adds one that
# never starts, one that requires it and one that takes 25 seconds to turn
# healthy.
for p in ph rh; do
  mkdir -p "${PLANT}/${p}/scripts" "${PLANT}/${p}/built"
  cat >"${PLANT}/${p}/scripts/lib.sh" <<LIB
STACK_PROJECT=${p} STACK_ROOTLESS=$([[ ${p} == ph ]] && echo 0 || echo 1) STACK_ENV_DIR=/etc/selfhost-${p}/env
STACK_ACCOUNT=plant2 STACK_UID=2346
source ${PLANT}/tools/podman.sh
LIB
  echo 'MOVES=sb.test/plant' >"${PLANT}/${p}/.env"
  echo 'FROM scratch' >"${PLANT}/${p}/built/Dockerfile"
  cat >"${PLANT}/${p}/compose.yaml" <<YAML
name: ${p}
x-planted: &planted
  image: sb.test/plant
  network_mode: none
  restart: unless-stopped
  command: ["/bin/sleep", "3600"]
services:
  steady: {<<: *planted, container_name: ${p}-steady}
  moves: {<<: *planted, container_name: ${p}-moves, image: "\${MOVES}", environment: {IMAGE: "\${MOVES}"}}
  made: {<<: *planted, container_name: ${p}-made, image: "plant-made:1", build: {context: ./built}}
  pulled: {<<: *planted, container_name: ${p}-pulled, image: "sb.test/${p}:1"}
  requires: {<<: *planted, container_name: ${p}-requires, depends_on: {made: {condition: service_started, restart: true}}}
  wants: {<<: *planted, container_name: ${p}-wants, depends_on: {made: {condition: service_started}}}
  breaks:
    <<: *planted
    container_name: ${p}-breaks
    profiles: [broken]
    command: ["/bin/sh", "-c", "echo 'no key is set' >&2; exit 3"]
    healthcheck: {test: ["CMD", "/bin/sh", "-c", "exit 0"], interval: 1s, timeout: 3s}
  beyond: {<<: *planted, container_name: ${p}-beyond, profiles: [broken], depends_on: {breaks: {condition: service_healthy, restart: true}}}
  late:
    <<: *planted
    container_name: ${p}-late
    profiles: [broken]
    command: ["/bin/sh", "-c", "sleep 25; echo >/ready; exec sleep 3600"]
    healthcheck: {test: ["CMD", "/bin/sh", "-c", "[ -e /ready ]"], interval: 1s, timeout: 3s, start_period: 2m}
YAML
done
# Two rootless services that share an image and a user of their own, for whom
# Podman copies the image's files. Each start notes how many copies the store
# holds by then.
mkdir -p "${PLANT}/rk/scripts" "${PLANT}/full"
sed 's/STACK_PROJECT=rh/STACK_PROJECT=rk/; s/selfhost-rh/selfhost-rk/; s/plant2/plant3/; s/2346/2347/' "${PLANT}/rh/scripts/lib.sh" \
  >"${PLANT}/rk/scripts/lib.sh"
: >"${PLANT}/rk/.env"
owned() {
  local p=rk one
  printf 'name: %s\nservices:\n' "${p}" >"${PLANT}/${p}/compose.yaml"
  for one in owns beside; do
    echo "  ${one}: {image: 'sb.test/${p}:1', user: '$1:$1', container_name: ${p}-${one}, network_mode: none, command: [/bin/sleep, '$2']}"
  done >>"${PLANT}/${p}/compose.yaml"
}
cat >"${PLANT}/copies.py" <<'PY'
import json, os
with open(os.path.expanduser("~plant3/.local/share/containers/storage/overlay-images/images.json"), encoding="utf-8") as f:
    print(sum(len(i.get("mapped-layers") or []) for i in json.load(f)))
PY
for one in owns beside; do
  mkdir -p "/etc/systemd/user/rk-${one}.service.d"
  printf '[Service]\nExecStartPre=/bin/sh -c "python3 -I %s/copies.py >>/var/lib/plant3/%s.copies"\n' "${PLANT}" "${one}" \
    >"/etc/systemd/user/rk-${one}.service.d/planted.conf"
done
for p in pl rl rh rk; do
  out="$(prepare "${p}" 2>&1)" || { printf '%s\n' "The box could not be planted:" "${out}"; exit 2; }
done
out=""

# The server that never answers: systemd's socket takes each connection for a
# sleep.
systemd-run --quiet --unit=plant-mute --socket-property=ListenStream="${PLANT}/state/mute.sock" \
  --socket-property=SocketMode=0666 sleep infinity 2>/dev/null

# AppArmor's records, for the reader of pl-never's alone: four of its first
# container's process, one of a process of that name no look saw and one of
# another's.
cat >"${PLANT}/bin/journalctl" <<SH
#!/bin/bash
[[ " \$* " != *" _TRANSPORT=kernel "* ]] || exec cat ${PLANT}/kernel.json
exec /usr/bin/journalctl "\$@"
SH
chmod 755 "${PLANT}/bin/journalctl"
: >"${PLANT}/kernel.json"
denied() {
  printf '{"_TRANSPORT":"kernel","MESSAGE":"audit: type=1400 audit(1798181633.552:161): apparmor=\\"DENIED\\" operation=\\"signal\\" class=\\"signal\\" profile=\\"containers-default-0.62.2\\" pid=%s comm=\\"%s\\" requested_mask=\\"send\\" denied_mask=\\"send\\" signal=%s peer=\\"containers-default-0.62.2//&crun\\""}\n' "$@"
}
(
  for _ in $(seq 300); do
    pid="$(podman container inspect -f '{{.State.Pid}}' pl-never 2>/dev/null)"
    [[ "${pid:-0}" == 0 ]] || break
    sleep 0.2
  done
  { for one in urg usr1 urg urg; do denied "${pid}" sleep "${one}"; done
    denied 4194303 sleep urg; denied 4194302 postgres int; } >"${PLANT}/kernel.json"
) &

# Each service of its own up, all at once, so that none's failure ends the
# wait for another. For the one that never turns healthy, up is given only the
# one that waits for it.
up() {
  local p="${1%-*}" service="${1#*-}"
  case "$1" in
    pl-never) PATH="${PLANT}/bin:${PATH}" ;;
    pl-sick | pl-mute) export PLANT_STALL=60 ;;
  esac
  [[ "${service}" != never ]] || service=waits
  timeout 1500 "${PLANT}/tools/stack.sh" "${PLANT}/${p}" up "${service}" >"${PLANT}/$1.log" 2>&1
  echo "$?" >>"${PLANT}/$1.rc"
}
for one in pl-exits pl-refused pl-never pl-sick pl-mute pl-dies pl-pulls pl-settles pl-tells rl-exits rl-refused rl-never; do up "${one}" & done
{ up pl-uses; up pl-uses; } &

# Up with three images missing, with a service then in place moved to another
# that is not here and one made to need a new one whose image is not, with all
# of them here, with three it is told to leave out and with one that never
# starts. Check, once up has left what it could not move and once all is here.
missing() {
  local p="$1" lib="source ${PLANT}/$1/scripts/lib.sh"
  whole() {
    timeout 1500 "${PLANT}/tools/stack.sh" "${PLANT}/${p}" up >"${PLANT}/${p}-$1.log" 2>&1
    echo "$?" >"${PLANT}/${p}-$1.rc"
  }
  asked() {
    "${PLANT}/tools/stack.sh" "${PLANT}/${p}" check >"${PLANT}/${p}-$1.log" 2>&1
    echo "$?" >"${PLANT}/${p}-$1.rc"
  }
  id() { ROOT="${PLANT}/${p}" bash -c "${lib}; pm ps --format '{{.Names}} {{.ID}}' --filter name=^${p}-" | sort; }
  whole new
  id >"${PLANT}/${p}-new.ids"
  echo "MOVES=sb.test/${p}:2" >"${PLANT}/${p}/.env"
  sed -i "s|^  steady: .*|  steady: {<<: *planted, container_name: ${p}-steady, depends_on: {joins: {condition: service_started, restart: true}}}\n  joins: {<<: *planted, container_name: ${p}-joins, image: \"sb.test/${p}:3\"}|" "${PLANT}/${p}/compose.yaml"
  whole moved
  asked behind
  id >"${PLANT}/${p}-moved.ids"
  ROOT="${PLANT}/${p}" bash -c "${lib}; for i in localhost/plant-made:1 sb.test/${p}:{1,2,3}; do pm tag sb.test/plant \$i; done"
  whole here
  asked current
  id >"${PLANT}/${p}-here.ids"
  # What comes before the move of two to another image failed, one that runs
  # and one that does not, and then did not.
  "${PLANT}/tools/stack.sh" "${PLANT}/${p}" down wants
  echo 'MOVES=sb.test/plant' >"${PLANT}/${p}/.env"
  sed -i "s|container_name: ${p}-wants,|& image: \"sb.test/${p}:3\",|" "${PLANT}/${p}/compose.yaml"
  "${PLANT}/tools/stack.sh" "${PLANT}/${p}" moving >"${PLANT}/${p}-moving.log" 2>&1
  echo "$?" >"${PLANT}/${p}-moving.rc"
  images() { ROOT="${PLANT}/${p}" bash -c "${lib}; pm container inspect -f '{{.ImageName}}' ${p}-moves ${p}-wants" | sed 's/:latest$//' | xargs; }
  STACK_KEEP="${p}-moves ${p}-wants" whole kept
  id >"${PLANT}/${p}-kept.ids"
  images >"${PLANT}/${p}-kept.images"
  whole went
  id >"${PLANT}/${p}-went.ids"
  images >"${PLANT}/${p}-went.images"
  # What comes before the start of three failed: one that runs, whose unit has
  # changed, and two that do not, a third requiring one of them.
  "${PLANT}/tools/stack.sh" "${PLANT}/${p}" down made wants
  sed -i "s|container_name: ${p}-steady,|& command: [\"/bin/sleep\", \"3601\"],|" "${PLANT}/${p}/compose.yaml"
  STACK_WITHOUT="${p}-made ${p}-steady ${p}-wants" whole barred
  id >"${PLANT}/${p}-barred.ids"
  # An up of another service after it, as a script of a later step runs one.
  timeout 1500 "${PLANT}/tools/stack.sh" "${PLANT}/${p}" up moves >"${PLANT}/${p}-one.log" 2>&1
  echo "$?" >"${PLANT}/${p}-one.rc"
  id >"${PLANT}/${p}-one.ids"
  ROOT="${PLANT}/${p}" bash -c "${lib}; ls \"\$(stack_unit_dir)\"" >"${PLANT}/${p}-one.units"
  # One by hand, of the whole stack, which names none to leave out.
  whole hand
  id >"${PLANT}/${p}-hand.ids"
  echo 'COMPOSE_PROFILES=broken' >>"${PLANT}/${p}/.env"
  STACK_WITHOUT='' whole broken
  id >"${PLANT}/${p}-broken.ids"
}
for p in ph rh; do missing "${p}" & done

# Images made here from a server that answers 503 once, or each time, and one
# on an image that a registry refuses for its limit.
mkdir -p "${PLANT}/pi/scripts" "${PLANT}"/pi/{never,once,plain,limited}
sed 's/STACK_PROJECT=pl/STACK_PROJECT=pi/; s/selfhost-pl/selfhost-pi/' "${PLANT}/pl/scripts/lib.sh" >"${PLANT}/pi/scripts/lib.sh"
echo 'IMAGE_REGISTRY=127.0.0.1:9/none' >"${PLANT}/pi/.env"
printf 'name: pi\nservices:\n' >"${PLANT}/pi/compose.yaml"
for one in never once plain; do
  printf '  %s: {image: "plant-%s:1", build: {context: ./%s}}\n' "${one}" "${one}" "${one}" >>"${PLANT}/pi/compose.yaml"
  printf 'FROM scratch\nADD http://127.0.0.1:8998/%s /file\n' "${one}" >"${PLANT}/pi/${one}/Dockerfile"
done
echo '  limited: {image: "plant-limited:1", build: {context: ./limited}}' >>"${PLANT}/pi/compose.yaml"
echo 'FROM limits.test:8998/limited-base:1' >"${PLANT}/pi/limited/Dockerfile"
for one in holds limits; do
  echo "127.0.0.1 ${one}.test" >>/etc/hosts
  printf '[[registry]]\nlocation = "%s.test:8998"\ninsecure = true\n' "${one}" >>/etc/containers/registries.conf.d/planted.conf
done
# It is a registry too, which holds nothing: it answers for one image after ten
# seconds, for one never and for any limited with its limit on pulls.
cat >"${PLANT}/server.py" <<'PY'
import http.server
import time
asked = []


class Server(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        asked.append(self.path)
        print(self.path, flush=True)
        if self.path.startswith("/v2/"):
            return self.registry(self.path.split("/")[2])
        if self.path == "/stalls":
            time.sleep(300)
        ok = self.path in ("/plain", "/quiet1", "/quiet2") or self.path == "/once" and asked.count("/once") > 1
        self.send_response(200 if ok else 503)
        self.end_headers()
        self.wfile.write(b"a file\n" if ok else b"")

    def registry(self, image):
        time.sleep({"slow": 10, "stalls": 300}.get(image, 0))
        code, why = (200, "") if not image else (429, "TOOMANYREQUESTS") if image.startswith("limited") else (404, "MANIFEST_UNKNOWN")
        self.send_response(code)
        self.send_header("Docker-Distribution-Api-Version", "registry/2.0")
        self.send_header("Content-Type", "application/json")
        if code == 429:
            self.send_header("Retry-After", "0")
        self.end_headers()
        self.wfile.write(b"{}" if not why else b'{"errors": [{"code": "%s", "message": "none"}]}' % why.encode())

    def log_message(self, *_):
        pass


class Registry(http.server.ThreadingHTTPServer):
    # One that hung up while it waited, which is no line of what was asked.
    def handle_error(self, *_):
        pass


Registry(("127.0.0.1", 8998), Server).serve_forever()
PY
# One more, whose download never answers, stopped as Ctrl-C at a terminal stops
# it: the signal reaches the whole process group.
mkdir -p "${PLANT}/pj/scripts" "${PLANT}/pj/stalls"
cp "${PLANT}/pi/.env" "${PLANT}/pj/"
cp "${PLANT}/pi/scripts/lib.sh" "${PLANT}/pj/scripts/"
printf 'name: pj\nservices:\n  stalls: {image: "plant-stalls:1", build: {context: ./stalls}}\n' >"${PLANT}/pj/compose.yaml"
printf 'FROM scratch\nADD http://127.0.0.1:8998/stalls /file\n' >"${PLANT}/pj/stalls/Dockerfile"
# Three whose registry takes the request and says no more, as does the one the
# last's base image comes from.
mkdir -p "${PLANT}/pq/scripts" "${PLANT}"/pq/{quiet1,quiet2,silent}
cp "${PLANT}/pi/scripts/lib.sh" "${PLANT}/pq/scripts/"
echo 'STACK_PULL_LIMIT=10' >>"${PLANT}/pq/scripts/lib.sh"
echo 'IMAGE_REGISTRY=holds.test:8998/stalls' >"${PLANT}/pq/.env"
printf 'name: pq\nservices:\n' >"${PLANT}/pq/compose.yaml"
for one in quiet1 quiet2 silent; do
  printf '  %s: {image: "plant-%s:1", build: {context: ./%s}}\n' "${one}" "${one}" "${one}" >>"${PLANT}/pq/compose.yaml"
  printf 'FROM scratch\nADD http://127.0.0.1:8998/%s /file\n' "${one}" >"${PLANT}/pq/${one}/Dockerfile"
done
echo 'FROM holds.test:8998/stalls/base:1' >"${PLANT}/pq/silent/Dockerfile"
cat >"${PLANT}/stop.py" <<'PY'
import os, signal, subprocess, sys, time
log, awaited = sys.argv[1:3]
run = subprocess.Popen(sys.argv[3:], start_new_session=True,
                       preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
for _ in range(300):
    if awaited in open(log).read().split("\n"):
        break
    time.sleep(0.2)
time.sleep(1)
os.killpg(run.pid, signal.SIGINT)
try:
    sys.exit(run.wait(20))
except subprocess.TimeoutExpired:
    os.killpg(run.pid, signal.SIGKILL)
    sys.exit("twenty seconds after the signal it still ran")
PY
# A Podman that has no room for a copy made ahead, and is itself in all else.
cat >"${PLANT}/full/podman" <<'SH'
#!/bin/bash
[[ "$1" != --storage-opt ]] || { echo "Error: creating container storage: no space left on device" >&2; exit 125; }
exec /usr/bin/podman "$@"
SH
chmod 755 "${PLANT}/full/podman"
stack_rk() {
  timeout 1500 "${PLANT}/tools/stack.sh" "${PLANT}/rk" "${@:2}" >"${PLANT}/rk-$1.log" 2>&1
  echo "$? $(python3 -I "${PLANT}/copies.py")" >"${PLANT}/rk-$1.rc"
}
{
  owned 1234 3600
  stack_rk first up
  owned 1234 3601
  stack_rk second up
  owned 1235 3601
  PATH="${PLANT}/full:${PATH}" stack_rk full up
  owned 1236 3601
  stack_rk once run owns /bin/sh -c 'echo ran'
} &
python3 -I "${PLANT}/server.py" >"${PLANT}/server.log" 2>&1 &
server=$!
# No wait below waits for it.
disown "${server}"
{
  timeout 1500 "${PLANT}/tools/images.sh" "${PLANT}/pi" >"${PLANT}/pi.log" 2>&1
  echo "$?" >"${PLANT}/pi.rc"
  python3 -I "${PLANT}/stop.py" "${PLANT}/server.log" /stalls "${PLANT}/tools/images.sh" "${PLANT}/pj" >"${PLANT}/pj.log" 2>&1
  echo "$?" >"${PLANT}/pj.rc"
} &
{
  timeout 1500 "${PLANT}/tools/images.sh" "${PLANT}/pq" >"${PLANT}/pq.log" 2>&1
  echo "$?" >"${PLANT}/pq.rc"
} &

# A stack whose images come from that registry, by two of its names, so that
# the limit of the one is not the other's.
mkdir -p "${PLANT}"/p{t,e}/scripts "${PLANT}/pt-tmp"
for one in pt pe; do
  sed "s/STACK_PROJECT=pl/STACK_PROJECT=${one}/; s/selfhost-pl/selfhost-${one}/" "${PLANT}/pl/scripts/lib.sh" >"${PLANT}/${one}/scripts/lib.sh"
done
echo 'STACK_PULL_LIMIT="${PLANT_PULL_LIMIT:-${STACK_PULL_LIMIT}}"' >>"${PLANT}/pt/scripts/lib.sh"
# What web is told, then any services beside it.
defined() {
  printf 'TURN=%s\nPLANT_PASSWORD=%s\n' "$1" "${SECRET}" >"${PLANT}/pt/.env"
  shift
  cat >"${PLANT}/pt/compose.yaml" <<YAML
name: pt
x-planted: &planted
  image: sb.test/plant
  network_mode: none
  restart: unless-stopped
  command: ["/bin/sleep", "3600"]
  environment: {TURN: "\${TURN}", DB_PASSWORD: "\${PLANT_PASSWORD}"}
  healthcheck: {test: ["CMD", "/bin/sh", "-c", "exit 0"], interval: 1s, timeout: 3s}
services:
YAML
  printf '  %s\n' "$@" >>"${PLANT}/pt/compose.yaml"
}
web='web: {<<: *planted, container_name: pt-web}'
turn() { podman container inspect -f '{{.Id}} {{range .Config.Env}}{{println .}}{{end}}' pt-web 2>/dev/null | grep -oE '^[0-9a-f]{12}|TURN=.*' | xargs; }
turns() {
  local c
  for c in pt-app pt-base pt-web; do
    echo "${c}: $(podman container inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "${c}" 2>/dev/null | sed -n 's/^TURN=//p')"
  done | xargs
}
stack_pt() {
  timeout 1500 "${PLANT}/tools/stack.sh" "${PLANT}/pt" "${@:2}" >"${PLANT}/pt-$1.log" 2>&1
  echo "$?" >"${PLANT}/pt-$1.rc"
  turn >"${PLANT}/pt-$1.turn"
}
{
  # The first has made its render, and waits ten seconds for an image, as the
  # second starts with a later one.
  defined first "${web}" 'slow: {<<: *planted, container_name: pt-slow, image: "holds.test:8998/slow:1"}'
  stack_pt first up &
  for _ in $(seq 300); do ! grep -qx /v2/slow/manifests/1 "${PLANT}/server.log" || break; sleep 0.2; done
  defined second "${web}"
  stack_pt second up web
  wait "$!"
  turn >"${PLANT}/pt-both.turn"
  # One put in place by a run that restarted nothing, as one cut short had.
  defined third "${web}"
  stack_pt placed install
  stack_pt third up
  # Cut short while it waits for an image, with a folder for what it leaves.
  defined fourth "${web}" 'stalls: {<<: *planted, container_name: pt-stalls, image: "holds.test:8998/stalls:1"}'
  TMPDIR="${PLANT}/pt-tmp" timeout 100 python3 -I "${PLANT}/stop.py" "${PLANT}/server.log" /v2/stalls/manifests/1 \
    "${PLANT}/tools/stack.sh" "${PLANT}/pt" up >"${PLANT}/pt-cut.log" 2>&1
  { grep -rlF "${SECRET}" "${PLANT}/pt-tmp"; flock -n /run/selfhost-pt.lock true || echo "the lock is held"; } >"${PLANT}/pt-cut.left" 2>&1
  # One in place that is to wait for one with no image, and that one by name.
  defined third 'web: {<<: *planted, container_name: pt-web, depends_on: {gone: {condition: service_started}}}' \
    'gone: {<<: *planted, container_name: pt-gone, image: "holds.test:8998/gone:1"}' \
    'also: {<<: *planted, container_name: pt-also, image: "holds.test:8998/gone:1"}'
  stack_pt gone up
  stack_pt named up gone
  defined third "${web}" 'a: {<<: *planted, container_name: pt-a, image: "limits.test:8998/limited-a:1"}' \
    'b: {<<: *planted, container_name: pt-b, image: "limits.test:8998/limited-b:1"}'
  stack_pt limited pull
  defined third "${web}" 'a: {<<: *planted, container_name: pt-a, image: "holds.test:8998/stalls:2"}' \
    'b: {<<: *planted, container_name: pt-b, image: "holds.test:8998/unasked:1"}'
  PLANT_PULL_LIMIT=8 stack_pt endless pull
  # Three changed, and an up of one that waits for another.
  pair=('base: {<<: *planted, container_name: pt-base}'
    'app: {<<: *planted, container_name: pt-app, depends_on: {base: {condition: service_started}}}')
  defined fifth "${web}" "${pair[@]}"
  stack_pt five up
  defined sixth "${web}" "${pair[@]}"
  stack_pt app up app
  turns >"${PLANT}/pt-app.turns"
  stack_pt rest up
  turns >"${PLANT}/pt-rest.turns"
  # A stack with nothing in place, whose one image cannot be had.
  printf 'name: pe\nservices:\n  gone: {image: "holds.test:8998/gone:1", container_name: pe-gone, network_mode: none, command: ["/bin/sleep", "3600"]}\n' \
    >"${PLANT}/pe/compose.yaml"
  : >"${PLANT}/pe/.env"
  timeout 100 "${PLANT}/tools/stack.sh" "${PLANT}/pe" up >"${PLANT}/pe.log" 2>&1
  echo "$?" >"${PLANT}/pe.rc"
} &
wait
kill "${server}"
told() { out="$(cat "${PLANT}/$1.log")"; rc="$(cat "${PLANT}/$1.rc")"; }
often='\([0-9]+ times\)$'

cases() {
  local p="$1" journal="$2" name
  for name in "${p}-exits" "${p}-refused" "${p}-never"; do
    told "${name}"
    expect "${name}: up exits 3" is "${rc}" 3
    expect "... and names it, with the commands that show its logs" like \
      "^${name} (keeps failing to start|failed, and systemd has stopped).*: sudo journalctl CONTAINER_NAME=${name} -n 100 shows its log, and ${journal//NAME/${name}} its unit.s\.$"
  done
  told "${p}-exits"
  expect "${p}-exits: what it logged, each line once with how often" like \
    "^    config: /etc/app\.conf is missing ${often}" "^    giving up ${often}"
  expect "... and how its unit's starts ended" like \
    "^    ${p}-exits\.service: Main process exited, code=exited, status=3/.* ${often}"
  told "${p}-refused"
  expect "${p}-refused: what crun said, from its unit's journal" like '^    Error: crun: executable file .*/bin/nosuch.* not found'
  expect "... and no log, as it never ran" lacks "Its log ends"
  told "${p}-never"
  expect "${p}-never: found, though up was given only the one that waits for it" like \
    "^Not up and healthy after .*: ${p}-never \([a-z ]+, restarted 2 times\)"
  expect "... its log, and that its start ran out of time" like \
    "^    waiting for the database" "^    ${p}-never\.service: start-post operation timed out"
  expect "... and what its health check said" like '^  Its last failed health check exited 1:$' '^    no answer on 5432$'
}

# The whole stack stopped, one of whose services takes ten seconds to.
stops() {
  local p="$1" list="source ${PLANT}/$1/scripts/lib.sh; pm ps --format '{{.Names}}' --filter name=^$1-"
  out="$(ROOT="${PLANT}/${p}" bash -c "${list}" | grep -cE -e '-(held|shares)$')"
  expect "${p}: with the one that is slow to stop running" is "${out}" 2
  out="$(timeout 300 "${PLANT}/tools/stack.sh" "${PLANT}/${p}" down 2>&1)"
  expect "... down passes" is "$?" 0
  out="$(ROOT="${PLANT}/${p}" bash -c "${list}")"
  expect "... and has left none running by then" is "${out}" ""
}

section "2. under root's Podman"
cases pl 'sudo journalctl -u NAME\.service'
expect "... and what AppArmor refused it, another process's refusal left out" like \
  '^  The kernel.s log holds 5 AppArmor denials for it: sleep was refused signal urg, usr1 \(send\) with peer containers-default-0\.62\.2//&crun\.$'
told pl-sick
expect "pl-sick: up exits 3 once nothing has come up for long enough" is "${rc}" 3
expect "... and names it, with what its health check said" like '^Not up and healthy after .*: pl-sick \(unhealthy\)$' \
  '^pl-sick is not up yet: sudo journalctl' '^    no answer on 5432$'
told pl-mute
expect "pl-mute: up fails, and names it unhealthy, not starting" like '^Not up and healthy after .*: pl-mute \(unhealthy\)$'
expect "... with what its health check said, which nothing but its own limit ended" like \
  '^    curl: \(28\) Operation timed out after 3[0-9]+ milliseconds'
told pl-uses
expect "pl-uses: up passes, then fails with the one-shot it runs again" is "${rc}" $'0\n1'
expect "... and names the one-shot, with its last words" like '^pl-renders failed when it ran again: sudo journalctl' \
  '^    template: VM_HOST is not set$'
expect "... once, though its unit's journal has them too" is "$(grep -c 'VM_HOST is not set' <<<"${out}")" 1
told pl-dies
expect "pl-dies: up exits 3, though its unit is active between two failures" is "${rc}" 3
expect "... and names it, with its last words" like '^pl-dies keeps failing to start' "^    Error: lost the queue ${often}"
told pl-pulls
expect "pl-pulls: up exits 3, though its first start took longer than the settle" is "${rc}" 3
expect "... and names it, with its last words" like '^pl-pulls keeps failing to start' "^    Error: no key ${often}"
told pl-settles
expect "pl-settles: up passes once its third start has lasted" is "${rc}" 0
expect "... and says nothing of it" lacks journalctl
told pl-tells
expect "pl-tells: its secret hidden where it logs it, across the pieces of a long line too" like \
  "^    connecting with \[hidden\] ${often}" "^    0+ \.\.\. 0+\[hidden\] ends a long line ${often}"
expect "... in an address, and one the host never gave it" like \
  "^    postgres://app:\[hidden\]@db/app refused ${often}" "^    session key: \[hidden\] ${often}"
expect "... and no part of either anywhere" lacks horse battery staple aB3dE5

# A start queued for a unit whose own is still under way joins it, and would
# leave the container of the old definition there until its 300 seconds end.
timeout 1500 "${PLANT}/tools/stack.sh" "${PLANT}/pl" up follows >/dev/null 2>&1 &
for _ in $(seq 300); do
  [[ "$(podman container inspect -f '{{.State.Running}}' pl-turns 2>/dev/null)" != true ]] || break
  sleep 0.2
done
sed -i "s/echo 'no answer on 5432' >&2; exit 1/exit 0/" "${PLANT}/pl/compose.yaml"
out="$(timeout 1500 "${PLANT}/tools/stack.sh" "${PLANT}/pl" up turns follows 2>&1)"
expect "pl-turns, changed while it was still starting: up passes" is "$?" 0
expect "... as it restarts it" like '^Restarting what changed: pl-turns$'
wait

# A restart queued for one waits until those that stop with it have stopped,
# and finds it active and healthy until then.
timeout 1500 "${PLANT}/tools/stack.sh" "${PLANT}/pl" up shares >/dev/null 2>&1
before="$(podman container inspect -f '{{.Id}}' pl-held 2>&1)"
sed -i 's/"held"\]/"held", "anew"]/' "${PLANT}/pl/compose.yaml"
out="$(timeout 1500 "${PLANT}/tools/stack.sh" "${PLANT}/pl" up held 2>&1)"
expect "pl-held, changed while one that stops with it runs: up passes" is "$?" 0
after="$(podman container inspect -f '{{.Id}}' pl-held 2>/dev/null)" || after=""
expect "... only once its new container is healthy" [ -n "${after}" -a "${after}" != "${before}" ]

stops pl

section "3. rootless, as a service account"
cases rl 'sudo journalctl _SYSTEMD_USER_UNIT=NAME\.service \+ USER_UNIT=NAME\.service'
timeout 1500 "${PLANT}/tools/stack.sh" "${PLANT}/rl" up shares >/dev/null 2>&1
stops rl

section "4. an image that is not here"
for p in ph rh; do
  told "${p}-new"
  expect "${p}: a first up starts all it can and exits 3" is "${rc}" 3
  expect "... naming each service left out, with its image" like \
    "^${p}-made is left out, as its image is not here: localhost/plant-made:1$" \
    "^could not pull sb\.test/${p}:1: " "^${p}-pulled is left out, as its image is not here: sb\.test/${p}:1$" \
    "^${p}-requires is left out with ${p}-made, which it needs$" \
    "^Not started, or left as it was, for want of its image: ${p}-made ${p}-pulled ${p}-requires\."
  expect "... and the rest run, the one that only waits for it too" is \
    "$(cut -d ' ' -f 1 "${PLANT}/${p}-new.ids" | xargs)" "${p}-moves ${p}-steady ${p}-wants"
  told "${p}-moved"
  expect "${p}: moved to an image that is not here, a service in place exits 3 too" is "${rc}" 3
  expect "... and is said to stay, as does one that is to need a new one with no image" like \
    "^${p}-moves stays as it is, as its new image is not here: sb\.test/${p}:2$" \
    "^${p}-joins is left out, as its image is not here: sb\.test/${p}:3$" \
    "^${p}-steady stays as it is, as its new unit needs ${p}-joins, which is left out$"
  expect "... every container the same" is "$(cat "${PLANT}/${p}-moved.ids")" "$(cat "${PLANT}/${p}-new.ids")"
  told "${p}-behind"
  expect "${p}: check then exits 1" is "${rc}" 1
  expect "... and names what is behind, a file of secrets by its name alone" like \
    "/${p}-moves\.container is not as \.env and this checkout give it:$" "^/etc/selfhost-${p}/env/${p}-moves\.env is not as \.env gives it\.$" \
    "/${p}-joins\.container is missing\.$"
  expect "... with no line of it" lacks "IMAGE="
  told "${p}-here"
  expect "${p}: with every image here, up passes" is "${rc}" 0
  expect "... and restarts the one that moves" like "^Restarting what changed: .*${p}-moves"
  expect "... and runs all seven" is "$(cut -d ' ' -f 1 "${PLANT}/${p}-here.ids" | xargs)" \
    "${p}-joins ${p}-made ${p}-moves ${p}-pulled ${p}-requires ${p}-steady ${p}-wants"
  told "${p}-current"
  expect "... and check then finds nothing behind" is "${rc}" 0
  told "${p}-moving"
  expect "${p}: moving names the two whose image differs, and those alone" is "${rc} ${out}" "0 ${p}-moves"$'\n'"${p}-wants"
  told "${p}-kept"
  expect "${p}: told to keep both, up exits 3" is "${rc}" 3
  expect "... naming them" like \
    "^Left on the image it has, as what comes before its move failed above: ${p}-moves ${p}-wants\. make up tries that again\.$"
  expect "... the one that ran the same container, and the other started, both on the image they had" is \
    "$(grep -e -moves "${PLANT}/${p}-kept.ids") $(cat "${PLANT}/${p}-kept.images")" \
    "$(grep -e -moves "${PLANT}/${p}-here.ids") sb.test/${p}:2 sb.test/plant"
  expect "... and every other container the same" is "$(grep -v -e -wants "${PLANT}/${p}-kept.ids")" \
    "$(grep -v -e -wants "${PLANT}/${p}-here.ids")"
  told "${p}-went"
  expect "${p}: told no more, up moves both and passes" is "${rc} $(cat "${PLANT}/${p}-went.images")" \
    "0 sb.test/plant sb.test/${p}:3"
  told "${p}-barred"
  expect "${p}: told to leave three out, up exits 3" is "${rc}" 3
  expect "... the one that runs said to stay, and the others out, with one that needs one of them" like \
    "^${p}-steady stays as it is, as what comes before its start failed$" \
    "^${p}-made is left out, as what comes before its start failed$" "^${p}-wants is left out, as what comes before its start failed$" \
    "^${p}-requires is left out with ${p}-made, which it needs$" \
    "^Not started, or left as it was, as what comes before its start failed above: ${p}-made ${p}-steady ${p}-wants ${p}-requires\. make up tries that again\.$"
  expect "... no image said to be missing" lacks "for want of its image"
  expect "... and the containers of the rest, and of the one that stays, the same" is "$(cat "${PLANT}/${p}-barred.ids")" \
    "$(grep -v -e -made -e -requires -e -wants "${PLANT}/${p}-went.ids")"
  told "${p}-one"
  expect "${p}: an up of another service after it passes, and starts none of them" is \
    "${rc} $(cat "${PLANT}/${p}-one.ids")" "0 $(cat "${PLANT}/${p}-barred.ids")"
  out="$(cat "${PLANT}/${p}-one.units")"
  expect "... nor puts back a unit of theirs, which the next boot would start" lacks "${p}-made" "${p}-requires" "${p}-wants"
  told "${p}-hand"
  expect "${p}: so does an up by hand that names none of them, which exits 3" is \
    "${rc} $(cat "${PLANT}/${p}-hand.ids")" "3 $(cat "${PLANT}/${p}-barred.ids")"
done

section "5. one service that never starts, among others"
for p in ph rh; do
  told "${p}-broken"
  expect "${p}: up exits 3" is "${rc}" 3
  expect "... having waited for the slow one, and named the broken one and the one that requires it alone" like \
    "^Not up and healthy after [0-9]+:[0-9]{2}: ${p}-b(reaks|eyond) \([^)]*\), ${p}-b(reaks|eyond) \([^)]*\)$|^Not up and healthy after [0-9]+:[0-9]{2}: ${p}-beyond \([^)]*\)$"
  expect "... with why" like "^${p}-breaks (keeps failing to start|failed, and systemd has stopped)" "^    no key is set ${often}" \
    "^All else is up\."
  expect "... and the slow one runs beside the seven, those left out before among them" is \
    "$(cut -d ' ' -f 1 "${PLANT}/${p}-broken.ids" | grep -v -e -breaks | xargs)" \
    "${p}-joins ${p}-late ${p}-made ${p}-moves ${p}-pulled ${p}-requires ${p}-steady ${p}-wants"
done

section "6. an image made here"
told pi
expect "a build whose download fails each time fails the run" is "${rc}" 1
expect "... and is named, after three tries" like '^never: plant-never:1 could not be built' \
  '^The build failed, as above\. It is tried again in 10 seconds\.$' '^The build failed, as above\. It is tried again in 30 seconds\.$'
out="$(grep -v '^/v2/' "${PLANT}/server.log" | sort | uniq -c | xargs)"
expect "... the server asked three times, twice for the one that failed once and once for the rest" is "${out}" \
  "3 /never 2 /once 1 /plain 1 /quiet1 1 /quiet2 1 /stalls"
told pi
expect "one whose base image a registry refuses for its limit is named" like '^limited: plant-limited:1 could not be built'
expect "... and not tried again, unlike the one that failed" is "$(grep -c 'It is tried again in 10 seconds' <<<"${out}")" 2
told pj
expect "Ctrl-C at a build ends the run with 130, and it is not tried again" is "${rc} $(grep -c 'tried again' <<<"${out}")" "130 0"
told pq
expect "a registry that takes the request and says no more holds up no build" like \
  '^quiet1: building plant-quiet1:1 here, the registry did not answer \(nothing came of it in 0 minutes\)' \
  '^quiet2: building plant-quiet2:1 here, the registry did not answer \(nothing came of it in 0 minutes\)'
expect "... and it is asked for the first alone" is "$(grep -oE '/v2/stalls/plant-[a-z0-9]+/' "${PLANT}/server.log" | sort -u)" /v2/stalls/plant-quiet1/
expect "... while one whose base image it holds is named, and not tried again" is \
  "${rc} $(grep -c '^silent: plant-silent:1 could not be built' <<<"${out}") $(grep -c 'tried again in' <<<"${out}")" "1 1 0"
out="$(podman images --format '{{.Repository}}:{{.Tag}}' | grep '^localhost/plant-' | sort | xargs)"
expect "... and the others are here" is "${out}" \
  "localhost/plant-made:1 localhost/plant-once:1 localhost/plant-plain:1 localhost/plant-quiet1:1 localhost/plant-quiet2:1"

section "7. two at once, one cut short and a registry that refuses"
told pt-second
expect "an up while another runs says that it waits, and passes" is "${rc}" 0
expect "... having waited" like "^Another up or install of pt's runs, so this one waits for it\.$"
expect "... and its own definition is the one that runs, not the one the first had rendered" is \
  "$(cut -d ' ' -f 2 "${PLANT}/pt-both.turn")" TURN=second
told pt-placed
expect "an install restarts nothing" is "${rc} $(cat "${PLANT}/pt-placed.turn")" "0 $(cat "${PLANT}/pt-both.turn")"
told pt-third
expect "... and the next up restarts what it changed" like '^Restarting what changed: pt-web$'
expect "... which then runs as defined" is "${rc} $(cut -d ' ' -f 2 "${PLANT}/pt-third.turn")" "0 TURN=third"
out="$(cat "${PLANT}/pt-cut.log")"
expect "Ctrl-C during a pull ends the run" lacks "still ran"
out="$(cat "${PLANT}/pt-cut.left")"
expect "... and leaves no secret of its render, nor the lock held" is "${out}" ""
told pt-gone
expect "an image two services name is asked for once" is "$(grep -c '^could not pull holds\.test:8998/gone:1: ' <<<"${out}")" 1
expect "... and each is left out" like '^pt-gone is left out, as its image is not here: holds\.test:8998/gone:1$' \
  '^pt-also is left out, as its image is not here: holds\.test:8998/gone:1$'
expect "... while one that runs, and is now to wait for it, runs on as it was" is "${rc} $(cat "${PLANT}/pt-gone.turn")" \
  "3 $(cat "${PLANT}/pt-third.turn")"
expect "... and is said to" like '^pt-web stays as it is, as its new unit needs pt-gone, which is left out$'
told pt-named
expect "one left out, asked for by name, is named for want of its image and is no error" like \
  '^Not started, or left as it was, for want of its image: pt-gone\.'
expect "... with 3" is "${rc}" 3
told pt-limited
expect "a registry that refuses for its limit fails the pull" is "${rc}" 1
expect "... named with what it said, and the next image for the same reason" like \
  '^could not pull limits\.test:8998/limited-a:1: .*(toomanyrequests|too many requests)' \
  '^could not pull limits\.test:8998/limited-b:1: limits\.test:8998 refuses or does not answer, as above$'
expect "... for which it is not asked" is "$(grep -c '/limited-b/' "${PLANT}/server.log")" 0
told pt-endless
expect "so does one that never answers, at the limit of a pull" like \
  '^could not pull holds\.test:8998/stalls:2: nothing came of it in 0 minutes$' \
  '^could not pull holds\.test:8998/unasked:1: holds\.test:8998 refuses or does not answer, as above$'
expect "... and it is asked for no other" is "$(grep -c '/unasked/' "${PLANT}/server.log")" 0
told pt-app
expect "an up of one service restarts it and what it waits for" like '^Restarting what changed: pt-(app pt-base|base pt-app)$'
expect "... and leaves another's change alone" is "${rc} $(cat "${PLANT}/pt-app.turns")" "0 pt-app: sixth pt-base: sixth pt-web: fifth"
told pt-rest
expect "... which the next up takes" like '^Restarting what changed: pt-web$'
expect "... with nothing else left behind" is "${rc} $(cat "${PLANT}/pt-rest.turns")" "0 pt-app: sixth pt-base: sixth pt-web: sixth"
told pe
expect "a stack of which nothing could be put in place fails with 1" is "${rc}" 1
out="$(timeout 300 "${PLANT}/tools/stack.sh" "${PLANT}/pe" down 2>&1)"
expect "... and down finds nothing to stop there" is "$?|${out}" "0|"

section "8. an image's files, copied for the user a rootless service runs as"
copying() { grep -c "copying its image's files" "${PLANT}/rk-$1.log"; }
starts() { sed -sn "$1p" /var/lib/plant3/{beside,owns}.copies | sort -n | xargs; }
told rk-first
expect "a first up says that it copies them, once for two services with one image and user" is "${rc} $(copying first)" "0 1 1"
expect "... and has them copied before either's unit starts" is "$(starts 1)" "1 1"
told rk-second
expect "a second, which starts both again, copies nothing and says nothing of it" is \
  "$(copying first) $(copying second) ${rc} $(starts 2)" "1 0 0 1 1 1"
told rk-full
expect "one that fails to copy them says so once, and passes as a unit's own start does it" is \
  "$(grep -c '^rk-beside: that failed, so its own start tries it: .*no space left on device$' <<<"${out}") ${rc} $(starts 3 | cut -d ' ' -f 1)" "1 0 2 1"
told rk-once
expect "a one-off for another user has them copied before it runs, says so and uses that copy" is \
  "${rc} $(copying once) ${out##*$'\n'}" "0 3 1 ran"

section "9. what an update leaves behind"
for p in pl rl; do
  mkdir -p "${PLANT}/old-${p}"
  date >"${PLANT}/old-${p}/older"
  old="$(tar -C "${PLANT}/old-${p}" -cf - . | "${PLANT}/tools/stack.sh" "${PLANT}/${p}" podman import -q - "sb.test/plant:${p}")"
  date +%N >"${PLANT}/old-${p}/older"
  tar -C "${PLANT}/old-${p}" -cf - . | "${PLANT}/tools/stack.sh" "${PLANT}/${p}" podman import -q - "other.test/kept:${p}" >/dev/null
  out="$("${PLANT}/tools/stack.sh" "${PLANT}/${p}" prune 2>&1)"
  expect "${p}: prune removes the image a pin moved away from" is "$?|${out%%,*}" "0|1 images no pin names any more removed"
  for one in "${old} 1" "other.test/kept:${p} 0" "sb.test/plant 0"; do
    "${PLANT}/tools/stack.sh" "${PLANT}/${p}" podman image exists "${one% *}"
    rc=$?
    expect "... and $([[ ${one#* } == 1 ]] && echo "it is gone" || echo "${one% *} stays")" is "${rc}" "${one#* }"
  done
done
export TMPDIR="${PLANT}/tmp-run"
mkdir -p "${TMPDIR}"
"${PLANT}/tools/stack.sh" "${PLANT}/pl" run held >/dev/null 2>&1 &
run=$!
for _ in {1..60}; do [[ ! -s "$(ls "${TMPDIR}"/tmp.* 2>/dev/null | head -n 1)" ]] || break; sleep 0.5; done
expect "a one-off run has its environment in a file" is "$(find "${TMPDIR}" -type f | wc -l)" 1
sleep 2
pkill -TERM -P "${run}"
kill -TERM "${run}" 2>/dev/null
wait "${run}" 2>/dev/null
for _ in {1..40}; do [[ -n "$(find "${TMPDIR}" -type f)" ]] || break; sleep 0.5; done
expect "... which goes when the run is stopped" is "$(find "${TMPDIR}" -type f | wc -l)" 0
unset TMPDIR

: >/run/plant/ended
finish
