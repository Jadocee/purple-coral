#!/usr/bin/env bash
# shellcheck disable=SC2016  # expanded in the operator's shell, not here
# tools/setup-vm.sh and the four VMs' scripts/setup.sh it drives: the order of
# their steps and how a run ends, in a Debian 13 container on no network. A
# stand-in takes the place of each script the steps run: it logs that it ran,
# then passes, exits as the case says or dies as Ctrl-C under sudo kills it.
# Proved on the media VM's: a run whose steps all pass, a step that stops the
# run with what everything after rests on, each late step failing alone and all
# of them at once, with the timers in place all the same, a stop after a late
# step failed, a reload, one step alone, a run from a later step, and what a
# run from the Pi leaves it to read. Then, on each: a stack step that gets all
# up but one service, or cannot get an image, costs no later step, one that
# puts nothing in place stops the run, and an app whose first account cannot
# be made is alone left out. On the personal VM's, an image in place moves only
# behind an archive. Then make reinstall's restore over a setup that
# went on without a step, none over one that stopped, one whose own restore
# stopped taken again, and its refusal of an archive that the backup at setup's
# end would delete before it is restored. Last, the end of the gateway's and of
# each VM's restore.sh: whole though a service does not come up, and unfinished
# where up did not do its work.
# Each case states what it expects, and the run exits 1 if any does not hold.
# Run it when a setup.sh's steps or its end, tools/setup-vm.sh,
# tools/reinstall.sh or tools/progress.sh change (the estate's AGENTS.md,
# section 6).
#
#   tests/setup-vm.sh     needs Podman, or Docker, and no network
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
[[ "${1:-}" == --inside ]] || in_debian --network none

# --- inside the container, as root -------------------------------------------
E=/opt/selfhost
M="${E}/media"
RAN=/tmp/ran
FAILS=/tmp/fails
MOVING=/tmp/moving
shown() { tail -n 25 <<<"${out}"; }

# The media VM's late steps, each with the script it runs, in the order they
# come.
LATE=(jellyfin:jellyfin-setup firstrun:firstrun downloads:downloads seeding:qbittorrent-seeding aurral:aurral audiobooks:audiobookshelf
      sso:jellyfin-sso plugins:jellyfin-plugins dashboard:homarr transcode:jellyfin-transcode ollama:ollama backup:backup)

useradd -m -s /bin/bash op
mkdir -p "${E}"
cp -R /tree/tools "${E}/"
cat >/usr/local/bin/stand-in <<'STANDIN'
#!/usr/bin/env bash
ran="$(basename "$0" .sh)${*:+ $*}"
echo "${ran}${STACK_WITHOUT:+ without ${STACK_WITHOUT}}${STACK_KEEP:+ keeping ${STACK_KEEP}}" >>/tmp/ran
# stack.sh moving says the containers alone, which setup.sh reads.
case "${ran}" in
  *" moving") cat /tmp/moving ;;
  *) echo "${ran} says what it did." ;;
esac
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
for vm in media apps personal renovate; do
  mkdir -p "${E}/${vm}/scripts"
  cp /tree/${vm}/Makefile "${E}/${vm}/"
  cp /tree/${vm}/scripts/setup.sh /tree/${vm}/scripts/lib.sh "${E}/${vm}/scripts/"
  install -m 600 "/tree/tests/fixtures/${vm}.env" "${E}/${vm}/.env"
  for f in /tree/${vm}/scripts/*.sh; do
    [[ -e "${E}/${vm}/scripts/${f##*/}" ]] || ln -s /usr/local/bin/stand-in "${E}/${vm}/scripts/${f##*/}"
  done
done
# Renovate's pull step is made of functions, and Podman is not here.
cat >>"${E}/renovate/scripts/lib.sh" <<'LIB'
stack_pull() { /usr/local/bin/pull; }
LIB
ln -s stand-in /usr/local/bin/pull
for f in host-packages data-disk stack images; do ln -sf /usr/local/bin/stand-in "${E}/tools/${f}.sh"; done
chown -R op "${E}"

# setup WHAT...: a run as op with those options, of the media VM's or, with
# VM set, another's. A case that runs the steps starts at vpn, or at validate
# where there is none, as those before it ask the host itself. fails SCRIPT
# STATUS plants a fault, and mend takes every one out again.
setup() {
  rm -f "${RAN}"
  out="$(cd "${E}/${VM:-media}" && runuser -u op -- env HOME=/home/op FROM_PI="${PI:-}" NO_BACKUP="${NO_BACKUP:-}" ./scripts/setup.sh "$@" 2>&1)"
  rc=$?
}
fails() { printf '%s\n' "$2" >"${FAILS}/${1//\//_}"; }
mend() { rm -rf "${FAILS:?}"; mkdir -p "${FAILS}"; : >"${MOVING}"; }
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
fails seed 3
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
  expect "... and the last line it alone, with what tries it again" bash -c '[[ "$1" == "  $2 "*" "@("make $2"|"make -k $2"|"./scripts/setup.sh --from $2")* && "$3" == *"What tries it again:" ]]' _ \
    "$(last)" "${step}" "$(tail -n 2 <<<"${out}" | head -n 1)"
done
mend
fails downloads 3
setup --from vpn
expect "downloads, only something outside not answering: the same, by 3" bash -c '[[ $1 == 3 && "$2" == "  downloads   make downloads" ]]' _ "${rc}" "$(last)"
mend
for pair in "${LATE[@]}"; do fails "${pair#*:}" 1; done
setup --from vpn
expect "all twelve at once: 3, with every step run, the timers' among them" bash -c '[[ $1 == 3 && "$2" == "$3" ]]' _ "${rc}" "$(order)" "${whole}"
expect "... each named at the end, in the order to try them" test "$(tail -n 12 <<<"${out}" | awk '{print $1}' | paste -sd ' ')" = \
  "jellyfin firstrun downloads seeding aurral audiobooks sso plugins dashboard transcode ollama backup"
mend
# vpn has two commands, and called as a condition would pass on the second's.
fails mullvad 1
setup --from vpn
expect "a step that stops the run stops it at its first command that fails" bash -c '[[ $1 == 1 && "$2" == mullvad ]]' _ "${rc}" "$(tail -n 1 "${RAN}")"
mend

section "a stop after a late step failed"
fails jellyfin-sso 1
fails schedule 1
setup --from vpn
expect "the timers failing: the run exits 1" test "${rc}" = 1
expect "... saying where it stopped" has "${out}" "Step 'schedule' failed. Fix it, then: ./scripts/setup.sh --from schedule"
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
fails schedule 1
setup --reload --from vpn
expect "one that stops it: what goes on from there is a reload too" test "$(last)" = "Step 'schedule' failed. Fix it, then: ./scripts/setup.sh --from schedule --reload"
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
fails "stack ${M} up" 3
setup --only stack
expect "--only stack with a service not up: 1 as well" test "${rc}" = 1
mend
fails ollama 1
setup --from sso
expect "--from sso: the steps from it alone, and 3 for one that failed" bash -c '[[ $1 == 3 && "$2" == "jellyfin-sso ${3#*jellyfin-sso }" ]]' _ "${rc}" "$(paste -sd ' ' "${RAN}")" "${whole}"
mend
expect "... with nothing left for a Pi that did not run it" test ! -e "${M}/.setup-left"
for wrong in "--onyl sso" "--only ssso" "--from ssso" "--reload --only backup" "sso"; do
  # shellcheck disable=SC2086  # each its own words
  setup ${wrong}
  expect "${wrong}: 2, with no step run" test "${rc}" = 2 -a ! -e "${RAN}"
done

section "run by the Pi's make proxmox-vm"
PI=1
fails jellyfin-sso 1
fails firstrun 1
setup --from vpn
expect "the run exits 3" test "${rc}" = 3
expect "... and leaves the Pi what to try again" test "$(cat "${M}/.setup-left" 2>/dev/null)" = \
"  firstrun    make -k firstrun downloads dashboard   # the last two read the keys it makes
  sso         make sso"
mend
setup --dry-run
expect "... which a dry run leaves there" test -s "${M}/.setup-left"
setup --from vpn
expect "a run whose steps all pass leaves nothing" test "${rc}" = 0 -a ! -e "${M}/.setup-left"
fails storage 1
setup --from vpn
expect "a step that stops the run names the Pi's command" test "$(last)" = "Step 'storage' failed. Fix it, then: make proxmox-vm VM=media, on the Pi"
PI=""
mend

section "a stack step that does not get all up"
# The scripts each VM's run takes after the units are up, or were tried.
declare -A after=(
  [media]="autobrr-account --key ${whole}"
  [apps]="convertx-account schedule backup --first"
  [personal]="wallos wealth nutrition --seed places --settle schedule backup"
)
for VM in media apps personal; do
  stack="stack ${E}/${VM}"
  from=validate
  tail_of() { sed "1,/^stack .* up\$/d" "${RAN}" | paste -sd ' '; }
  mend
  setup --from "${from}"
  expect "${VM}: every step passing, the run exits 0" test "${rc}" = 0
  expect "... each script after the stack in its order" test "$(tail_of)" = "${after[${VM}]}"
  for fault in "${stack} pull:1" "images ${E}/${VM}:1" "${stack} up:3"; do
    mend
    fails "${fault%:*}" "${fault##*:}"
    setup --from "${from}"
    expect "${VM}: ${fault%:*} exiting ${fault##*:}: the run exits 3" test "${rc}" = 3
    expect "... every script after the stack run" test "$(tail_of)" = "${after[${VM}]}"
    expect "... said as it happened" has "${out}" "Step 'stack' says above what is not in place, and the run goes on with the rest."
    expect "... and the last line stack alone, with what tries it again" bash -c '[[ "$1" == "  stack       ./scripts/setup.sh --only stack" && "$2" == *"What tries it again:" ]]' _ \
      "$(last)" "$(tail -n 2 <<<"${out}" | head -n 1)"
  done
  mend
  fails "${stack} up" 1
  setup --from "${from}"
  expect "${VM}: units that cannot be put in place stop the run with 1" test "${rc}" = 1
  expect "... nothing after it run" test "$(tail -n 1 "${RAN}")" = "${stack} up"
  mend
  fails "images ${E}/${VM}" INT
  setup --from "${from}"
  expect "${VM}: Ctrl-C in a script of the stack step's stops the run" bash -c '[[ $1 == 130 && "$2" == *"stopped at stack"* ]]' _ "${rc}" "$(bar)"
  expect "... nothing after it run" test "$(tail -n 1 "${RAN}")" = "images ${E}/${VM}"
  mend
  fails "${after[${VM}]#*schedule }" 1
  setup --from "${from}"
  expect "${VM}: no archive made: the run exits 3, and says what makes one" bash -c '[[ $1 == 3 && "$2" == "  backup      make backup" ]]' _ "${rc}" "$(last)"
done
mend
# What comes before each app's start, and the containers up leaves out where
# that fails, by the names the stacks give them.
declare -A before=(
  ["homarr --bootstrap"]="media-homarr"
  [qui-account]="media-qui"
  [autobrr-account]="media-autobrr"
  ["aurral --onboard"]="media-aurral"
  ["audiobookshelf --init"]="media-audiobookshelf"
  [dispatcharr-db]="media-dispatcharr-db media-dispatcharr-cache media-dispatcharr media-dispatcharr-celery"
)
VM=media
for script in "${!before[@]}"; do
  mend
  fails "${script}" 1
  setup --from vpn
  expect "media: ${script} failing: the run exits 3" test "${rc}" = 3
  expect "... up told to leave its app out, and no other" grep -qxF "stack ${M} up without ${before[${script}]}" "${RAN}"
  key="autobrr-account --key "
  [[ "${script}" != autobrr-account ]] || key=""
  expect "... and every script after the stack run" test "$(sed "1,/^stack .* up without /d" "${RAN}" | paste -sd ' ')" = "${key}${whole}"
done
mend
for script in "${!before[@]}"; do fails "${script}" 1; done
setup --from vpn
expect "media: all six at once: 3, up run once with each left out" bash -c '[[ $1 == 3 && "$(grep -c "^stack .* up without " "$2")" == 1 ]]' _ "${rc}" "${RAN}"
missing=""
while IFS= read -r one; do
  grep -qrx "    container_name: ${one}" /tree/media/stacks || missing+=" ${one}"
done < <(tr ' ' '\n' <<<"${before[*]}")
expect "... each a container of the stacks'" test -z "${missing}"

section "an image in place about to move"
P="stack ${E}/personal"
ahead() { sed '/^stack .* up/,$d' "${RAN}"; }
behind() { sed '1,/^stack .* up/d' "${RAN}" | paste -sd ' '; }
VM=personal setup --from validate
expect "personal: none moves: no archive before the units" bash -c '[[ $1 == 0 && "$(grep -cx backup <<<"$2")" == 0 ]]' _ "${rc}" "$(ahead)"
printf 'personal-dawarich\npersonal-ghostfolio\n' >"${MOVING}"
VM=personal setup --from validate
expect "two move: an archive last before the units, and the run exits 0" bash -c '[[ $1 == 0 && "$2" == backup ]]' _ "${rc}" "$(ahead | tail -n 1)"
expect "... each named" has "${out}" "An archive first, as each of these moves to another image: personal-dawarich personal-ghostfolio."
expect "... and up told to hold nothing back" grep -qxF "${P} up" "${RAN}"
fails backup 1
VM=personal setup --from validate
expect "no archive made: the run exits 3" test "${rc}" = 3
expect "... up told to keep both as they are" grep -qxF "${P} up keeping personal-dawarich personal-ghostfolio" "${RAN}"
expect "... every script after the stack run" test "$(behind)" = "${after[personal]}"
expect "... and stack named at the end with what tries it again" has "${out}" "  stack       ./scripts/setup.sh --only stack"
NO_BACKUP=1 VM=personal setup --only stack
expect "NO_BACKUP=1: none tried, and both move" bash -c '[[ $1 == 0 && "$2" != *backup* ]]' _ "${rc}" "$(cat "${RAN}")"
expect "... said" has "${out}" "Moving with no archive first, as NO_BACKUP=1 asks: personal-dawarich personal-ghostfolio."
mend
fails backup INT
printf 'personal-dawarich\n' >"${MOVING}"
VM=personal setup --from validate
expect "Ctrl-C in that archive stops the run" bash -c '[[ $1 == 130 && "$2" == *"stopped at stack"* ]]' _ "${rc}" "$(bar)"
expect "... with no unit moved" test "$(tail -n 1 "${RAN}")" = backup
mend
fails "${P} moving" 1
VM=personal setup --from validate
expect "what moves cannot be told: the run stops there with 1" bash -c '[[ $1 == 1 && "$2" == "$3" ]]' _ "${rc}" "$(tail -n 1 "${RAN}")" "${P} moving"
mend

sed -i 's/^HOUSEHOLD_MIRROR=.*/HOUSEHOLD_MIRROR=true/' "${E}/personal/.env"
fails "household check" 1
VM=personal setup --from validate
expect "personal: the budgets not ready for the mirror: 3, with the timers and the archive" bash -c \
  '[[ $1 == 3 && "$2" == "  household   make household" && "$3" == *" schedule backup" ]]' _ "${rc}" "$(last)" "$(paste -sd ' ' "${RAN}")"
mend
fails pull 1
VM=renovate setup --from validate
expect "renovate: no image pulled: 3, with the timers" bash -c \
  '[[ $1 == 3 && "$2" == "  pull        make pull" && "$3" == schedule ]]' _ "${rc}" "$(last)" "$(tail -n 1 "${RAN}")"
VM=""

section "make reinstall"
# reinstall.sh itself, run by root as the checkout's owner. What its phases
# would stop and remove is not here, so the engine and systemd say nothing.
mend
cp /tree/tools/reinstall.sh "${E}/tools/"
printf '#!/bin/sh\n' | tee /usr/local/bin/podman >/usr/local/bin/systemctl
chmod 0755 /usr/local/bin/podman /usr/local/bin/systemctl
ln -sf /usr/local/bin/stand-in "${M}/scripts/setup.sh"
chown -R root "${M}"
archive=/tmp/media-1.tar.gz
: >"${archive}"
unfinished=/var/lib/selfhost-reinstall/media-unfinished
reinstall() {
  rm -f "${RAN}"
  out="$("${E}/tools/reinstall.sh" "${M}" reinstall --from "${archive}" --yes "$@" 2>&1)"
  rc=$?
}
# What a whole run ends with: the restore, then a reload that meets its apps.
ended() { tail -n 2 "${RAN}" | paste -sd ' '; }
fails setup 3
fails "setup --reload" 3
reinstall --restore
expect "setup went on without a step: the archive is restored over it all the same, then a reload" \
  test "$(ended)" = "restore ${archive} setup --reload"
expect "... the run exits 3, with no reinstall left unfinished" test "${rc}" = 3 -a ! -e "${unfinished}"
expect "... and its last line sends the reader to what setup named" test "$(last)" = \
  "Setup went on without the steps it named at its end, each there with what tries it again."
reinstall
expect "... with no restore asked for: 3, and none made" bash -c '[[ $1 == 3 && "$2" == setup ]]' _ "${rc}" "$(tail -n 1 "${RAN}")"
fails setup 1
reinstall --restore
expect "setup stopped: 1, with nothing restored over it" bash -c '[[ $1 == 1 && "$2" == setup ]]' _ "${rc}" "$(tail -n 1 "${RAN}")"
expect "... and what goes on from there said last" test "$(last)" = "  make reinstall FROM=${archive} RESTORE=1"
mend
reinstall --restore
expect "that run again, setup passing: 0, restored, with none left unfinished" bash -c \
  '[[ $1 == 0 && "$2" == "restore $3 setup --reload" && ! -e "$4" ]]' _ "${rc}" "$(ended)" "${archive}" "${unfinished}"
fails "restore ${archive}" 3
reinstall --restore
expect "a restore that names a service as not up: 3, with none left unfinished" test "${rc}" = 3 -a ! -e "${unfinished}"
expect "... and what tries that service again said last" test "$(last)" = \
  "The restore is whole, but for the services it named as not up: make up tries them again."
# What restore.sh leaves where it stops once it has moved the tree aside.
half=/var/lib/selfhost-media/restore-unfinished
mkdir -p "${half%/*}"
fails "restore ${archive}" 1
reinstall --restore
expect "a restore that stops: 1, and the command that takes the whole again said last" bash -c '[[ $1 == 1 && "$2" == "$3" ]]' \
  _ "${rc}" "$(last)" "  make reinstall FROM=${archive} RESTORE=1"
mend
echo "half" >"${half}"
reinstall --restore
expect "... which that command does, past the half-made tree's mark: 0, restored, and neither mark left" bash -c \
  '[[ $1 == 0 && "$2" == "restore $3 setup --reload" && ! -e "$4" && ! -e "$5" ]]' _ "${rc}" "$(ended)" "${archive}" "${unfinished}" "${half}"
echo "by hand" >"${half}"
reinstall --restore
expect "a restore made by hand and not finished: 1, with nothing run" test "${rc}" = 1 -a ! -e "${RAN}" -a -s "${half}"
rm -f "${half:?}"
# From here on, one of the archives that the backup at setup's end counts.
dest="$(sed -n 's/^BACKUP_DEST=//p' "${M}/.env")"
mkdir -p "${dest:?}"
for day in {11..24}; do : >"${dest}/media-202612${day}-030000.tar.gz"; done
keep() { sed -i "s/^BACKUP_KEEP=.*/BACKUP_KEEP=$1/" "${M}/.env"; }
refused() { [[ "${rc}" == 1 && "$(<"${RAN}")" == validate ]]; }
restored() { [[ "${rc}" == 0 && "$(ended)" == "restore ${archive} setup --reload" ]]; }
keep 14
archive="${dest}/media-20261211-030000.tar.gz"
reinstall --restore
expect "the oldest of BACKUP_KEEP's fourteen: 1, with nothing run but the validation" refused
expect "... and the number that keeps it said last" test "$(tail -n 2 <<<"${out}")" = \
"the newest BACKUP_KEEP=14, its own among them, and 13 here are newer. Set it to 15 or
more in .env, then run this again. Nothing has been changed."
keep 15
reinstall --restore
expect "... which then does: 0, and that archive restored" restored
keep 14
archive="${dest}/media-20261212-030000.tar.gz"
reinstall --restore
expect "the next oldest: 0, restored" restored
cp "${dest}/media-20261211-030000.tar.gz" /tmp/
archive=/tmp/media-20261211-030000.tar.gz
reinstall --restore
expect "a copy of the oldest kept elsewhere: 0, restored" restored
keep 1
archive="${dest}/media-20261224-030000.tar.gz"
reinstall --restore
expect "BACKUP_KEEP=1: 1 even for the newest" refused

section "the end of the gateway's and of each VM's restore"
# From the stack's start on, once every app's data is back, or from the line $2.
state=/tmp/restore-state
mkdir -p "${E}/gateway/scripts"
ln -s /usr/local/bin/stand-in "${E}/gateway/scripts/failover-ctl.sh"
restore_end() {
  local from='\(without=()\|up=0\|restore_up\)'
  touch "${state}"
  out="$({ printf 'set -euo pipefail\nROOT=%q STACK_TOOLS=%q STACK_RESTORE=%q RESTORE_STATE=%q aside=/tmp/aside earlier="" restoring=true NO_STANDBY=0 PRERESTORE=none omada=0\n' \
             "${E}/$1" "${E}/tools" "${state}" "${state}"
           echo 'step() { echo "$1"; }; pm() { false; }; stack() { "${ROOT}/../tools/stack.sh" "${ROOT}" "$@"; }'
           [[ "$1" == gateway ]] || echo 'source "${STACK_TOOLS}/archive-vm.sh"'
           [[ "$1" != media ]] || sed -n '/^first_accounts() {/,/^}/p' "/tree/$1/scripts/lib.sh"
           sed -n "/^${2:-${from}}\$/,\$p" "/tree/$1/scripts/restore.sh"; } | bash 2>&1)"
  rc=$?
}
for vm in gateway media apps personal; do
  mend
  restore_end "${vm}"
  expect "${vm}: all up: 0, and restored" bash -c '[[ $1 == 0 && "$2" == *"Restored. "* ]]' _ "${rc}" "${out}"
  fails "stack ${E}/${vm} up" 3
  restore_end "${vm}"
  expect "${vm}: a service not up: 3, and restored all the same" bash -c '[[ $1 == 3 && "$2" == *"Restored. "* ]]' _ "${rc}" "${out}"
  [[ "${vm}" != gateway ]] || expect "... with DNS taken back from the standby" has "${out}" "failover-ctl reclaim says what it did."
  expect "... with no mark of an unfinished one" test ! -e "${state}"
  fails "stack ${E}/${vm} up" 1
  restore_end "${vm}"
  expect "${vm}: up did not do its work: 1, and not restored" bash -c '[[ $1 == 1 && "$2" != *"Restored."* ]]' _ "${rc}" "${out}"
  expect "... with the mark in place" test -e "${state}"
done
mend
fails "stack ${E}/gateway up authentik-postgres" 3
restore_end gateway 'step "Restoring the Authentik database"'
expect "gateway: its database not up, so the dump not in: 1, not the 3 of a whole one" \
  bash -c '[[ $1 == 1 && "$2" != *"Restored."* ]]' _ "${rc}" "${out}"
mend
fails "homarr --bootstrap" 1
restore_end media
expect "media: Homarr with no account: left out, and the rest restored" bash -c '[[ $1 == 0 && "$2" == *"Restored. "* ]] &&
  tail -n 1 /tmp/ran | grep -qx "stack $3 up without media-homarr"' _ "${rc}" "${out}" "${E}/media"

finish
