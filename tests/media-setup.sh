#!/usr/bin/env bash
# shellcheck disable=SC2016  # expanded in the operator's shell, not here
# media/scripts/setup.sh, its order and how a run ends, in a Debian 13
# container on no network. A stand-in takes the place of each script its steps
# run: it logs that it ran, then passes, exits as the case says or dies as
# Ctrl-C under sudo kills it. Proved: a run whose steps all pass, a step that
# stops the run with what everything after rests on, each late step failing
# alone and all of them at once, with the timers and the first archive in
# place all the same, a stop after a late step failed, a reload, one step
# alone, a run from a later step, and what a run from the Pi leaves it to
# read. Each case states what it expects, and the run exits 1 if any does not
# hold. Run it when setup.sh's steps or its end, or tools/progress.sh, change
# (the estate's AGENTS.md, section 6).
#
#   tests/media-setup.sh     needs Podman, or Docker, and no network
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"

if [[ "${1:-}" != --inside ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  exec "${engine}" run --rm --network none -v "${ROOT}:/tree:ro" "${IMAGE}" \
    bash /tree/tests/media-setup.sh --inside
fi

# --- inside the container, as root -------------------------------------------
M=/opt/selfhost/media
RAN=/tmp/ran
FAILS=/tmp/fails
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
    [[ -z "${out:-}" ]] || tail -n 25 <<<"${out}" | sed 's/^/      | /'
  fi
}
has() { grep -qF -- "$2" <<<"$1"; }
lacks() { ! grep -qF -- "$2" <<<"$1"; }

# The late steps, each with the script it runs, in the order they come.
LATE=(firstrun:firstrun downloads:downloads seeding:qbittorrent-seeding aurral:aurral audiobooks:audiobookshelf
      sso:jellyfin-sso plugins:jellyfin-plugins dashboard:homarr transcode:jellyfin-transcode ollama:ollama)

useradd -m -s /bin/bash op
mkdir -p "${M}/scripts" "${M%/*}/tools"
cp /tree/media/scripts/setup.sh /tree/media/scripts/lib.sh "${M}/scripts/"
cp /tree/media/Makefile "${M}/"
cp /tree/tools/podman.sh /tree/tools/progress.sh "${M%/*}/tools/"
install -m 600 /tree/tests/fixtures/media.env "${M}/.env"
cat >/usr/local/bin/stand-in <<'STANDIN'
#!/usr/bin/env bash
ran="$(basename "$0" .sh)${*:+ $*}"
echo "${ran}" >>/tmp/ran
echo "${ran} says what it did."
fault="/tmp/fails/${ran//\//_}"
[[ -e "${fault}" ]] || exit 0
how="$(<"${fault}")"
[[ "${how}" != INT ]] || kill -INT $$
echo "FAIL  ${ran}, for the reason it gives here" >&2
exit "${how}"
STANDIN
# A failure is the step's own from the first command that fails: sudo -k, say.
cat >/usr/local/bin/sudo <<'SUDO'
#!/bin/sh
[ "$1" != -n ] || exit 0
exec "$@"
SUDO
chmod 0755 /usr/local/bin/stand-in /usr/local/bin/sudo
for f in /tree/media/scripts/*.sh; do
  [[ -e "${M}/scripts/${f##*/}" ]] || ln -s /usr/local/bin/stand-in "${M}/scripts/${f##*/}"
done
for f in host-packages stack images; do ln -s /usr/local/bin/stand-in "${M%/*}/tools/${f}.sh"; done
chown -R op "${M%/*}"

# setup WHAT...: a run as op with those options. A case that runs the steps
# starts at vpn, as those before it ask the host itself. fails SCRIPT STATUS
# plants a fault, and mend takes every one out again.
setup() {
  rm -f "${RAN}"
  out="$(cd "${M}" && runuser -u op -- env HOME=/home/op FROM_PI="${PI:-}" ./scripts/setup.sh "$@" 2>&1)"
  rc=$?
}
fails() { printf '%s\n' "$2" >"${FAILS}/${1//\//_}"; }
mend() { rm -rf "${FAILS:?}"; mkdir -p "${FAILS}"; }
# The scripts run once the stack is up, in the order they ran.
order() { sed -n '/^jellyfin-setup$/,$p' "${RAN}" | paste -sd ' '; }
last() { tail -n 1 <<<"${out}"; }
bar() { grep '==> ' <<<"${out}" | tail -n 1; }
mend

# --- the order ---------------------------------------------------------------
section "the order"
setup --list
expect "--list names backup last, after schedule" test "$(awk '{print $1}' <<<"${out}" | tail -n 2 | paste -sd ' ')" = "schedule backup"
setup --dry-run
expect "--dry-run runs nothing and exits 0" test "${rc}" = 0 -a ! -e "${RAN}"
expect "... every step named" test "$(grep -c '==> ' <<<"${out}")" = "$(( $(setup --list; wc -l <<<"${out}") + 1 ))"
setup --dry-run --reload
expect "a reload takes no archive, since a running stack has one" lacks "${out}" "  backup"
for pair in "${LATE[@]}"; do
  expect "make ${pair%%:*} is a target of media/Makefile" grep -q "^${pair%%:*}:" "${M}/Makefile"
done

section "every step passes"
whole="jellyfin-setup firstrun downloads qbittorrent-seeding aurral audiobookshelf jellyfin-sso jellyfin-plugins homarr jellyfin-transcode ollama schedule backup"
setup --from vpn
expect "the run exits 0" test "${rc}" = 0
expect "... each late step's script in its order, then the timers' and the archive's" test "$(order)" = "${whole}"
expect "... the bar full" has "$(bar)" "100%"
expect "... and what comes next said last" test "$(last)" = \
  "Next: sudo make smoke proves the result, and its daily timer runs it from now on."

section "a step with everything after resting on it"
fails "stack ${M} up" 7
setup --from vpn
expect "the run stops there with 1, whatever the step's own status" test "${rc}" = 1
expect "... nothing after it run" test "$(tail -n 1 "${RAN}")" = "stack ${M} up"
expect "... and what goes on from there said" test "$(last)" = "Step 'stack' failed. Fix it, then: ./scripts/setup.sh --from stack"
mend
fails jellyfin-setup 3
setup --from vpn
expect "a step before the late ones that exits 3 stops the run with 1" test "${rc}" = 1
expect "... no late step run after it" bash -c '! grep -qx firstrun "$1"' _ "${RAN}"
mend

section "a late step that fails"
for pair in "${LATE[@]}"; do
  step="${pair%%:*}" script="${pair#*:}"
  mend
  fails "${script}" 1
  setup --from vpn
  expect "${step}: the run exits 3" test "${rc}" = 3
  expect "... every step after it run, the timers and the archive among them" test "$(order)" = "${whole}"
  expect "... said as it happened" has "${out}" "Step '${step}' failed, as it says above, and the run goes on without it."
  expect "... the last bar short of full" bash -c '[[ "$1" == *"done, but for 1 of its steps" && "$1" != *"100%"* ]]' _ "$(bar)"
  expect "... and the last line it alone, with what tries it again" bash -c '[[ "$1" == "  $2 "*" make $2"* && "$3" == *"What tries it again:" ]]' _ \
    "$(last)" "${step}" "$(tail -n 2 <<<"${out}" | head -n 1)"
done
mend
fails downloads 3
setup --from vpn
expect "downloads, only something outside not answering: the same, by 3" bash -c '[[ $1 == 3 && "$2" == "  downloads   make downloads" ]]' _ "${rc}" "$(last)"
mend
for pair in "${LATE[@]}"; do fails "${pair#*:}" 1; done
setup --from vpn
expect "all ten at once: 3, with the timers and the archive" bash -c '[[ $1 == 3 && "$2" == "$3" ]]' _ "${rc}" "$(order)" "${whole}"
expect "... each named at the end, in the order to try them" test "$(tail -n 10 <<<"${out}" | awk '{print $1}' | paste -sd ' ')" = \
  "firstrun downloads seeding aurral audiobooks sso plugins dashboard transcode ollama"
mend

section "a stop after a late step failed"
fails jellyfin-sso 1
fails backup 1
setup --from vpn
expect "the first archive failing: the run exits 1" test "${rc}" = 1
expect "... saying where it stopped" has "${out}" "Step 'backup' failed. Fix it, then: ./scripts/setup.sh --from backup"
expect "... with the late step named after it" test "$(last)" = "  sso         make sso"
mend
fails jellyfin-sso INT
setup --from vpn
expect "Ctrl-C in a late step stops the run, which counts it as no failure of the step's" bash -c '[[ $1 == 130 && "$2" == *"stopped at sso"* ]]' _ "${rc}" "$(bar)"
expect "... nothing after it run" test "$(tail -n 1 "${RAN}")" = jellyfin-sso
mend

section "a reload"
setup --reload --from vpn
expect "all passing: 0, the timers written again and no archive made" bash -c '[[ $1 == 0 && "$2 backup" == "$3" ]]' _ "${rc}" "$(order)" "${whole}"
fails jellyfin-sso 1
setup --reload --from vpn
expect "a late step failing: 3, with the timers written again" bash -c '[[ $1 == 3 && "$2 backup" == "$3" ]]' _ "${rc}" "$(order)" "${whole}"
mend

section "one step alone, or from one"
fails jellyfin-sso 1
setup --only sso
expect "--only sso failing: a plain failure, 1" test "${rc}" = 1
expect "... nothing said of a run that goes on" lacks "${out}" "goes on without it"
mend
fails downloads 3
setup --only downloads
expect "--only downloads exiting 3: 1, as nothing else was in place by it" test "${rc}" = 1
mend
fails ollama 1
setup --from sso
expect "--from sso: the steps from it alone, and 3 for one that failed" bash -c '[[ $1 == 3 && "$2" == "jellyfin-sso ${3#*jellyfin-sso }" ]]' _ "${rc}" "$(paste -sd ' ' "${RAN}")" "${whole}"
mend

section "run by the Pi's make proxmox-vm"
PI=1
fails jellyfin-sso 1
fails firstrun 1
setup --from vpn
expect "the run exits 3" test "${rc}" = 3
expect "... and leaves the Pi what to try again" test "$(cat "${M}/.setup-left" 2>/dev/null)" = \
"  firstrun    make firstrun, then make downloads and make dashboard, which read the keys it makes
  sso         make sso"
mend
setup --from vpn
expect "a run whose steps all pass leaves nothing" test "${rc}" = 0 -a ! -e "${M}/.setup-left"
fails storage 1
setup --from vpn
expect "a step that stops the run names the Pi's command" test "$(last)" = "Step 'storage' failed. Fix it, then: make proxmox-vm VM=media, on the Pi"
PI=""

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
(( failed == 0 ))
