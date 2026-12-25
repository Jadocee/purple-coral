#!/usr/bin/env bash
# tools/host-health.sh's read of every package's files under /usr, run in a
# Debian 13 container: the first sweep, a sweep not yet due, a file changed
# and put back, what it passes over, a package removed while changed, a file
# its own package's script writes into and a sweep that outlasts a run's
# budget, resuming at the next. Then its check
# of the filesystems /etc/fstab mounts at boot. Each case
# states what it expects, and the run exits 1 if any does not hold. Packages
# come from Debian's archive as it is that day. Run it when the read changes
# (the estate's AGENTS.md, section 6).
#
#   tests/host-health.sh     needs Podman, or Docker, and Debian's archive
#                            over HTTP
#
# A dpkg of the test's own, first on PATH, logs each package dpkg --verify is
# asked for and, while /tmp/slow exists, takes half a second over each, then
# runs Debian's.
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"

if [[ "${1:-}" != --inside ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  exec "${engine}" run --rm --network host -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY \
    -e http_proxy -e https_proxy -e no_proxy -v "${ROOT}:/tree:ro" "${IMAGE}" \
    bash /tree/tests/host-health.sh --inside
fi

# --- inside the container, as root -------------------------------------------
H=/tree/tools/host-health.sh
D=/work/media
P=/var/lib/selfhost-health/packages
LOG=/tmp/verified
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
    [[ -z "${out:-}" ]] || grep -E 'under /usr|dpkg' <<<"${out}" | sed 's/^/      | /'
  fi
}
has() { grep -qF -- "$2" <<<"$1"; }
lacks() { ! grep -qF -- "$2" <<<"$1"; }
run() { : >"${LOG}"; out="$("${H}" "${D}" 2>&1)"; rc=$?; }
check() { out="$("${H}" "${D}" --check 2>&1)"; }
due() { echo 0 >"${P}/started"; }
# One run reads every package, on a slow machine too. Section 8 has the budget
# of a host.
export SWEEP_BUDGET=600
installed() { dpkg-query -W -f '${db:Status-Abbrev} ${binary:Package}\n' | awk '$1 == "ii" { print $2 }' | LC_ALL=C sort; }

printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null 2>&1 || { echo "apt-get update failed: is Debian's archive reachable?"; exit 2; }
apt-get install -y -qq --no-install-recommends less >/dev/null 2>&1 || { echo "apt-get could not install less"; exit 2; }
cat >/usr/local/sbin/dpkg <<'WRAP'
#!/bin/sh
if [ "$1" = --verify ]; then
  echo "$2" >>/tmp/verified
  [ -e /tmp/slow ] && sleep 0.5
fi
exec /usr/bin/dpkg "$@"
WRAP
chmod 0755 /usr/local/sbin/dpkg
mkdir -p "${D}"
printf 'HEALTH_DISK_PCT=100\nHEALTH_MEM_PCT=0\nHEALTH_TEMP_C=999\nHEALTH_PIDS_PCT=100\n' >"${D}/.env"
echo "dpkg $(dpkg-query -W -f '${Version}' dpkg), $(installed | wc -l) packages"

section "1. before any run"
check
expect "--check notes the first read under way" has "${out}" "note  the first read of every file dpkg installed under /usr is under way"

section "2. the first sweep"
run
expect "it exits 0" test "${rc}" -eq 0
expect "every package read once" test "$(sort "${LOG}")" = "$(installed | sort)"
expect "the sweep is finished" test -e "${P}/finished" -a ! -e "${P}/next"
expect "it says every file matched" has "${out}" "OK    every file dpkg installed under /usr matched its checksum at the last weekly read, finished"
expect "the state is root's alone" test "$(stat -c %a "${P}/changed")" = 700

section "3. a run within the week"
run
expect "no package read" test ! -s "${LOG}"
expect "still OK" has "${out}" "OK    every file dpkg installed under /usr matched"

section "4. a file changed under /usr"
printf 'x' >>/usr/bin/tac
run
expect "not seen before the next sweep" has "${out}" "OK    every file dpkg installed under /usr matched"
due
run
expect "the sweep finds it: exit 1" test "${rc}" -eq 1
expect "... naming the file and its package" has "${out}" "FAIL  1 file under /usr differs from what dpkg installed: /usr/bin/tac (coreutils)."
expect "... and the fix" has "${out}" "sudo apt-get install --reinstall coreutils puts them back"
check
expect "--check fails it without reading" has "${out}" "FAIL  1 file under /usr differs"
run
expect "the next run reads coreutils again, and no other" test "$(cat "${LOG}")" = coreutils
expect "... and fails again" test "${rc}" -eq 1
printf 'x' >>/usr/bin/less
due
run
expect "two files, two packages" has "${out}" "FAIL  2 files under /usr differ from what dpkg installed: /usr/bin/tac (coreutils) and /usr/bin/less (less)."

section "5. put back, or removed"
apt-get install -y -qq --reinstall coreutils >/dev/null 2>&1
apt-get remove -y -qq less >/dev/null 2>&1
run
expect "reinstalled and removed: exit 0" test "${rc}" -eq 0
expect "... nothing held" test -z "$(ls -A "${P}/changed")"
expect "... and OK" has "${out}" "OK    every file dpkg installed under /usr matched"

section "6. what it passes over"
printf '# x\n' >>/etc/login.defs
printf 'x' >>/etc/debian_version
rm -f /usr/share/doc/coreutils/copyright
due
run
expect "a configuration file, a file outside /usr and a missing one: exit 0" test "${rc}" -eq 0
expect "... none named" lacks "${out}" "FAIL  "
expect "dpkg itself sees all three, and nothing else" test "$(/usr/bin/dpkg --verify | wc -l)" -eq 3

section "7. a file its own package's script writes into"
# rpi-usb-gadget 1.0 as Raspberry Pi OS ships it: g_ether.conf with
# <serial>, which its postinst replaces with the board's serial number.
G=/usr/lib/modprobe.d/g_ether.conf
mkdir -p /tmp/gadget/DEBIAN /tmp/gadget/usr/lib/modprobe.d
printf 'Package: rpi-usb-gadget\nVersion: 1.0.4\nArchitecture: all\nMaintainer: Test <test@example.test>\nDescription: stand-in\n' \
  >/tmp/gadget/DEBIAN/control
printf '#!/bin/sh\nset -e\nsed -i "s/<serial>/10000000abcdef12/g" %s\n' "${G}" >/tmp/gadget/DEBIAN/postinst
chmod 0755 /tmp/gadget/DEBIAN/postinst
printf 'options g_ether idVendor=0x2E8A idProduct=0x0013 iManufacturer="Raspberry Pi Ltd." bcdDevice=0x0100 iProduct="Raspberry Pi USB Gadget" iSerialNumber=<serial>\n' \
  >/tmp/gadget/usr/lib/modprobe.d/g_ether.conf
dpkg-deb --build --root-owner-group /tmp/gadget /tmp/gadget.deb >/dev/null
dpkg -i /tmp/gadget.deb >/dev/null
due
run
expect "the serial number its postinst wrote: exit 0" test "${rc}" -eq 0
expect "... the file not named" lacks "${out}" "g_ether.conf"
expect "... though dpkg itself sees its checksum differ" eval '[[ "$(/usr/bin/dpkg --verify rpi-usb-gadget)" == ??5*" ${G}" ]]'
sed -i 's/idVendor=0x2E8A/idVendor=0x1D6B/' "${G}"
due
run
expect "another change to it: exit 1" test "${rc}" -eq 1
expect "... naming it and its package" \
  has "${out}" "FAIL  1 file under /usr differs from what dpkg installed: ${G} (rpi-usb-gadget)."
dpkg -i /tmp/gadget.deb >/dev/null
run
expect "installed again, the next run passes it" eval '(( rc == 0 )) && [[ ! -e "${P}/changed/rpi-usb-gadget" ]]'
dpkg --purge rpi-usb-gadget >/dev/null

section "8. a sweep longer than a run's budget"
touch /tmp/slow
unset SWEEP_BUDGET
due
start=${SECONDS}
run
first="$(cat "${LOG}")"
expect "the first run stops at its budget, about 20 seconds" test $((SECONDS - start)) -lt 38
expect "... and keeps its place" test -s "${P}/next"
expect "... after reading packages in order" test "${first}" = "$(installed | head -n "$(wc -l <<<"${first}")")"
expect "... and before the one it keeps" test "$(cat "${P}/next")" = "$(installed | sed -n "$(( $(wc -l <<<"${first}") + 1 ))p")"
all="${first}"
for _ in 1 2 3 4 5 6; do
  [[ -e "${P}/next" ]] || break
  run
  all+=$'\n'"$(cat "${LOG}")"
done
expect "later runs finish the sweep" test ! -e "${P}/next"
expect "every package read once in the sweep" test "$(sed '/^$/d' <<<"${all}" | sort)" = "$(installed | sort)"
expect "... and the next sweep waits a week" eval '(( $(cat "${P}/started") > $(date +%s) - 300 ))'
rm -f /tmp/slow
export SWEEP_BUDGET=600

section "9. a filesystem /etc/fstab mounts at boot, not mounted"
cp /etc/fstab /tmp/fstab.orig
mkdir -p /srv/library
printf '%s\n' 'LABEL=media /srv/library ext4 defaults,noatime,nofail 0 2' \
  'LABEL=spare /srv/spare ext4 defaults,noauto 0 0' '/dev/tree /tree ext4 defaults 0 0' >>/etc/fstab
run
expect "a nofail mount whose disk is missing: exit 1" test "${rc}" -eq 1
expect "... naming it" has "${out}" "FAIL  /srv/library is not mounted, though /etc/fstab mounts it at boot"
expect "... and not one marked noauto" lacks "${out}" "/srv/spare"
expect "... nor one that is mounted" lacks "${out}" "/tree is not mounted"
cp /tmp/fstab.orig /etc/fstab
run
expect "with it gone from fstab: exit 0" test "${rc}" -eq 0

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
(( failed == 0 ))
