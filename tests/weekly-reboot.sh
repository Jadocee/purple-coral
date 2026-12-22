#!/usr/bin/env bash
# gateway/scripts/weekly-reboot.sh run in a Debian 13 container, with
# stand-ins for systemd, the logins, SSH, apt, failover-ctl.sh and the
# internet: its usage, a Pi up under a day, each hold as --dry-run names it,
# the wait running out and a hold clearing within it, the handover and the
# reboot, a handover refused, a reboot systemd refuses and a second run. Each
# case states what it expects, and the run exits 1 if any does not hold. Run
# it when the script changes (the estate's AGENTS.md, section 6).
#
#   tests/weekly-reboot.sh   needs Podman, or Docker, and no network
#
# The script runs from a copy of the tree with the fixture's .env, its
# /proc/uptime one the case writes, and its 30-minute wait cut to 3 seconds.
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"

if [[ "${1:-}" != --inside ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  exec "${engine}" run --rm --network none -v "${ROOT}:/tree:ro" "${IMAGE}" \
    bash /tree/tests/weekly-reboot.sh --inside
fi

# --- inside the container, as root -------------------------------------------
G=/work/gateway
S="${G}/scripts/weekly-reboot.sh"
STUB=/tmp/stub
LAST=/var/lib/gateway-reboot/last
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
lacks() { ! grep -qF -- "$2" <<<"$1"; }
count() { grep -cF -- "$2" <<<"$1"; }
is() { [[ "$1" == "$2" ]]; }
run() { out="$("${S}" "$@" 2>&1)"; rc=$?; }
rebooted() { [[ -s "${STUB}/rebooted" ]]; }
called() { grep -qxF -- "failover-ctl $1" "${STUB}/failover.log" 2>/dev/null; }
outcome() { cut -d' ' -f2- "${LAST}" 2>/dev/null; }
up_for() { printf '%s.27 %s.10\n' "$1" "$1" >/work/proc/uptime; }
reset() {
  exec 7>&- 8>&-
  rm -rf "${STUB:?}" /var/lib/gateway-reboot /var/lib/gateway-restore /run/gateway
  mkdir -p "${STUB}"
  up_for $((8 * 86400 + 3600))
  cp /tree/gateway/scripts/failover-ctl.sh "${G}/scripts/failover-ctl.sh"
  stand_in_failover
}
stand_in_failover() {
  cat >"${G}/scripts/failover-ctl.sh" <<'FAILOVER'
#!/bin/bash
echo "failover-ctl $1" >>/tmp/stub/failover.log
exit "$(cat "/tmp/stub/failover-$1-rc" 2>/dev/null || echo 0)"
FAILOVER
  chmod 0755 "${G}/scripts/failover-ctl.sh"
}

mkdir -p "${G}/scripts" /work/tools /work/proc
cp /tree/gateway/scripts/weekly-reboot.sh /tree/gateway/scripts/lib.sh "${G}/scripts/"
cp /tree/gateway/compose.yaml "${G}/"
cp /tree/tools/podman.sh /work/tools/
install -m 600 /tree/tests/fixtures/gateway.env "${G}/.env"
sed -i -e 's|^PROC=/proc$|PROC=/work/proc|' -e 's|^WAIT=30$|WAIT=3|' -e 's|^MINUTE=60$|MINUTE=1|' "${S}"
for want in 'PROC=/work/proc' 'WAIT=3' 'MINUTE=1'; do
  grep -qx "${want}" "${S}" || { echo "The script no longer sets ${want%%=*} as this test rewrites it."; exit 2; }
done

for tool in systemctl who ss pgrep curl; do
  case "${tool}" in
    systemctl) body='printf "%s\n" "$*" >>/tmp/stub/systemctl.log
case "$1" in
  list-units) cat /tmp/stub/units 2>/dev/null ;;
  is-active) exit 3 ;;
  reboot)
    if [[ " $* " == *" --dry-run "* ]]; then
      [[ -e /tmp/stub/inhibit ]] || exit 0
      cat /tmp/stub/inhibit >&2
      exit 1
    fi
    echo reboot >>/tmp/stub/rebooted
    exit "$(cat /tmp/stub/reboot-rc 2>/dev/null || echo 0)" ;;
esac' ;;
    who|ss) body="cat /tmp/stub/${tool} 2>/dev/null; exit 0" ;;
    pgrep) body='[[ -e /tmp/stub/pgrep ]]' ;;
    curl) body='[[ -e /tmp/stub/offline ]] && exit 7; exit 0' ;;
  esac
  printf '#!/bin/bash\n%s\n' "${body}" >"/usr/local/sbin/${tool}"
  chmod 0755 "/usr/local/sbin/${tool}"
done

section "usage"
reset
run --help
expect "--help prints the usage and exits 0" eval '[[ ${rc} -eq 0 ]] && has "${out}" "--dry-run   say what holds it"'
run --now
expect "an unknown argument exits 2" is "${rc}" 2

section "a Pi up for under a day, or whose uptime cannot be read"
reset
up_for 7200
run
expect "exits 0" is "${rc}" 0
expect "says it has had this week's reboot" has "${out}" "No reboot: the Pi has run 2 hours, under a day"
expect "records it as skipped" is "$(outcome)" "skipped no reboot, as the Pi had run 2 hours"
expect "neither hands over nor reboots" eval '! rebooted && [[ ! -e ${STUB}/failover.log ]]'
reset
rm -f /work/proc/uptime
run
expect "an unreadable uptime exits 1" eval '[[ ${rc} -eq 1 ]] && has "${out}" "how long the Pi has run is unknown"'

section "--dry-run names every hold, and changes nothing"
reset
printf 'alex     pts/0        2026-12-20 04:40 (192.168.0.10)\nsam      tty1         2026-12-20 04:41\nalex     pts/1        2026-12-20 04:42\n' >"${STUB}/who"
printf '0 0 192.168.0.2:22 192.168.0.50:51234\n0 0 192.168.0.2:22 192.168.0.50:51240\n0 0 [::ffff:192.168.0.2]:22 [::ffff:192.168.0.51]:40000\n0 0 [fe80::2%%eth0]:22 [fe80::9%%eth0]:40001\n' >"${STUB}/ss"
touch "${STUB}/pgrep" "${STUB}/offline"
printf 'gateway-backup.service loaded activating start start Nightly backup\ngateway-reboot.service loaded activating start start Reboot\n' >"${STUB}/units"
mkdir -p /run/gateway /var/lib/gateway-restore
exec 8>/run/gateway/drill.lock
flock -n 8
: >/run/gateway/push.lock
touch /var/lib/gateway-restore/unfinished
cat >"${STUB}/inhibit" <<'INHIBIT'
Operation inhibited by "backup" (PID 42 "tar", user root), reason is "archiving".
User alex is logged in on pts/0.
Please retry operation after closing inhibitors and logging out other users.
'systemd-inhibit' can be used to list active inhibitors.
Alternatively, ignore inhibitors and users with 'systemctl reboot -i'.
INHIBIT
run --dry-run
expect "exits 0" is "${rc}" 0
expect "names each login once" has "${out}" "Held now: alex and sam are logged in."
expect "names each SSH peer once, IPv4-mapped and scoped addresses bare" \
  has "${out}" "Held now: 192.168.0.50, 192.168.0.51 and fe80::9 are connected over SSH."
expect "names a package manager" has "${out}" "Held now: a package manager runs (apt, dpkg or unattended-upgrades)."
expect "names a running gateway job, and not itself" \
  eval 'has "${out}" "Held now: gateway-backup.service runs." && lacks "${out}" "gateway-reboot.service"'
expect "names the lock held, not the one left free" \
  eval 'has "${out}" "Held now: a restore drill holds /run/gateway/drill.lock." && lacks "${out}" "push.lock"'
expect "names a restore left unfinished" has "${out}" "Held now: a restore has not finished (/var/lib/gateway-restore/unfinished)."
expect "quotes systemd's inhibitor, without the advice for a terminal" \
  eval 'has "${out}" "Held now: systemd refuses to reboot (Operation inhibited by \"backup\" (PID 42 \"tar\", user root), reason is \"archiving\")." &&
        lacks "${out}" "Please retry" && lacks "${out}" "systemd-inhibit" && lacks "${out}" "Alternatively"'
expect "names the internet" has "${out}" "Held now: the internet does not answer (Cloudflare's trace)."
expect "says how long it would wait" has "${out}" "At WEEKLY_REBOOT it waits up to 3 minutes for these to clear."
expect "records nothing, and neither hands over nor reboots" \
  eval '[[ ! -e ${LAST} ]] && ! rebooted && [[ ! -e ${STUB}/failover.log ]]'
reset
printf 'alex     pts/0        2026-12-20 04:40\n' >"${STUB}/who"
printf 'User alex is logged in on pts/0.\nPlease retry operation after closing inhibitors and logging out other users.\n' >"${STUB}/inhibit"
run --dry-run
expect "a refusal for the logins alone is the logins' hold, once" \
  eval 'has "${out}" "Held now: alex is logged in." && lacks "${out}" "systemd refuses"'
reset
printf 'Please retry operation after closing inhibitors and logging out other users.\n' >"${STUB}/inhibit"
run --dry-run
expect "a refusal with no reason given and no login still holds" has "${out}" "Held now: systemd refuses to reboot."
reset
run --dry-run
expect "with nothing held, says what it would do" \
  eval '[[ ${rc} -eq 0 ]] && has "${out}" "Nothing holds it now: it would hand DNS_VIP to the standby and reboot."'

section "the wait"
reset
touch "${STUB}/offline"
start="$(date +%s)"
run
took=$(( $(date +%s) - start ))
expect "a hold that outlasts the wait exits 0, the reboot left to next week" \
  eval '[[ ${rc} -eq 0 ]] && has "${out}" "Still held after 3 minutes, so the reboot waits for next week."'
expect "says the hold once while it does not change" is "$(count "${out}" "Held: the internet does not answer")" 1
expect "waits out the wait, and no longer" eval "(( ${took} >= 2 && ${took} <= 6 ))"
expect "records the hold" is "$(outcome)" "held held 3 minutes, as the internet does not answer (Cloudflare's trace)"
expect "neither hands over nor reboots" eval '! rebooted && [[ ! -e ${STUB}/failover.log ]]'
reset
printf 'alex     pts/0        2026-12-20 04:40\n' >"${STUB}/who"
(sleep 1.5; rm -f "${STUB}/who") &
run
wait
expect "a hold that clears within the wait goes on to the reboot" \
  eval '[[ ${rc} -eq 0 ]] && has "${out}" "Held: alex is logged in." && rebooted'

section "the reboot"
reset
cp /tree/gateway/scripts/failover-ctl.sh "${G}/scripts/failover-ctl.sh"
run
expect "with failover off, failover-ctl.sh says nothing takes DNS meanwhile" \
  has "${out}" "Failover is off, so nothing takes DNS meanwhile"
expect "reboots, and says so" eval '[[ ${rc} -eq 0 ]] && rebooted && has "${out}" "Rebooting."'
expect "asks systemd plainly, as its own check has run" \
  grep -qx 'reboot' "${STUB}/systemctl.log"
expect "records the reboot" is "$(outcome)" "rebooted rebooted, after 8 days up"
expect "keeps its record root's alone" is "$(stat -c %a /var/lib/gateway-reboot)" 700
reset
run
expect "hands DNS_VIP over before the reboot" eval 'called handover && rebooted && ! called reclaim'
reset
echo 1 >"${STUB}/failover-handover-rc"
run
expect "a handover the standby refuses still reboots, and says DNS waits" \
  eval '[[ ${rc} -eq 0 ]] && rebooted && has "${out}" "The standby did not take DNS_VIP"'
reset
echo 1 >"${STUB}/reboot-rc"
run
expect "a reboot systemd refuses exits 1 and takes DNS_VIP back" \
  eval '[[ ${rc} -eq 1 ]] && called handover && called reclaim && has "${out}" "systemd refused the reboot"'
expect "and records it as held" is "$(outcome)" "held systemd refused the reboot"
reset
mkdir -p /run/gateway
exec 7>/run/gateway/reboot.lock
flock -n 7
run
expect "a second run, while one waits, exits 1 and changes nothing" \
  eval '[[ ${rc} -eq 1 ]] && has "${out}" "Another weekly reboot is waiting already." && ! rebooted'

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
(( failed == 0 ))
