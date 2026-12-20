#!/usr/bin/env bash
# shellcheck disable=SC2016  # expanded in the operator's shell, not here
# tools/sudo-rs.sh run in a Debian 13 container, as a host takes it: applied
# through the original sudo, used, upgraded under, refused, rolled back,
# undone and released, then through tools/host-baseline.sh, with su held to
# the group sudo. Each case states what it expects, and the run exits 1 if any
# does not hold. sudo and sudo-rs come from Debian's archive as it is that
# day, so a run tests what the hosts would install. Run it when
# tools/sudo-rs.sh or the baseline's su part changes, or sudo-rs's floor moves
# (the estate's AGENTS.md, section 6).
#
#   tests/sudo-rs.sh             needs Podman, or Docker, and Debian's archive
#                                over HTTP
#
# The container runs on the host's network so that a proxy the caller's
# environment names is reachable, and it starts nothing: policy-rc.d refuses
# every service.
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:a6a49c76a9f57125e5351d1fabd20e68b6ee5a0d4a2346dc95e793f240f081c9"

if [[ "${1:-}" != --inside ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  exec "${engine}" run --rm --network host -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY \
    -e http_proxy -e https_proxy -e no_proxy -v "${ROOT}:/tree:ro" "${IMAGE}" \
    bash /tree/tests/sudo-rs.sh --inside
fi

# --- inside the container, as root -------------------------------------------
T=/tree/tools
S="${T}/sudo-rs.sh"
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
  fi
}
has() { grep -qF -- "$2" <<<"$1"; }
setuid_root() { [[ "$(stat -c '%u %A' "$1" 2>/dev/null)" =~ ^0\ -..s ]]; }
plain_mode() { [[ -f "$1" && ! -L "$1" && "$(stat -c '%u %a' "$1")" == "0 755" ]]; }
present() { local p; for p in "$@"; do [[ "$(dpkg-query -W -f '${db:Status-Abbrev}' "${p}" 2>/dev/null)" == ?i* ]] || return 1; done; }
absent() { ! dpkg-query -W "$1" >/dev/null 2>&1; }
no_trace() { ! grep -qF selfhost-sudo-rs < <(dpkg-divert --list) && [[ -z "$(dpkg-statoverride --list /usr/bin/sudo)" ]]; }
original() { [[ ! -L /usr/bin/sudo ]] && setuid_root /usr/bin/sudo && has "$(sudo --version 2>&1)" "Sudo version 1.9"; }
switched() { has "$("${S}" --check)" "OK    sudo is sudo-rs"; }
# A command as the operator, the password in PW for sudo -S. sudo-rs prints
# an empty line after a password read from its standard input.
export PW=owner-pw
as_owner() { runuser -u owner -- env PW="${PW}" S="${S}" bash -c "$1" | tr -d '\r' | grep -v '^$'; }
rc_owner() { runuser -u owner -- env PW="${PW}" S="${S}" bash -c "$1" >/dev/null 2>&1; }

printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null 2>&1 || { echo "apt-get update failed: is Debian's archive reachable?"; exit 2; }
apt-get install -y -qq --no-install-recommends sudo bsdutils >/dev/null 2>&1 || { echo "apt-get could not install sudo"; exit 2; }
useradd -m -s /bin/bash -G sudo owner && echo "owner:${PW}" | chpasswd
useradd -m -s /bin/bash guest && echo 'guest:guest-pw' | chpasswd
passwd -l root >/dev/null
# The operator's probes, as scripts, so that no quoting is nested.
cat >/tmp/probe-umask <<'PROBE'
#!/bin/sh
umask "$1"
printf '%s\n' "$PW" | sudo -S -p '' sh -c 'umask; f=/tmp/probe.$$; touch "$f"; stat -c %a "$f"; rm -f "$f"' 2>/dev/null | paste -sd ' '
PROBE
cat >/tmp/probe-back <<'PROBE'
#!/bin/sh
printf '%s\n' "$PW" | sudo -S -p '' sh -c 'sudo -u "$SUDO_USER" id -un' 2>/dev/null
PROBE
cat >/tmp/probe-ticket <<'PROBE'
#!/bin/bash
script -qec 'sudo -k; sudo -v -p PASSWORD: && sudo -n true && echo TICKET-OK' /dev/null < <(sleep 2; printf '%s\n' "$PW"; sleep 2)
PROBE
chmod 0755 /tmp/probe-umask /tmp/probe-back /tmp/probe-ticket
echo "dpkg $(dpkg-query -W -f '${Version}' dpkg), sudo $(dpkg-query -W -f '${Version}' sudo)"

section "1. sudo-rs not installed"
expect "--check says sudo-rs is not installed" has "$("${S}" --check)" "FAIL  sudo-rs is not installed"
"${S}" >/dev/null 2>&1
expect "apply refuses with exit 1" test $? -eq 1

section "2. sudo-rs installed, not yet in place"
apt-get install -y -qq --no-install-recommends sudo-rs >/dev/null 2>&1 || { echo "apt-get could not install sudo-rs"; exit 2; }
echo "sudo-rs $(dpkg-query -W -f '${Version}' sudo-rs)"
expect "--check says sudo is not sudo-rs" has "$("${S}" --check)" "FAIL  sudo is not sudo-rs here"

section "3. applied by the operator through the original sudo"
out="$(as_owner 'echo "$PW" | sudo -S -p "" "$S" 2>&1')"
expect "it says sudo-rs is in place" has "${out}" "now. The original is kept as sudo.ws"
expect "sudo is sudo-rs" has "$(sudo --version 2>&1)" "sudo-rs 0.2"
expect "/usr/bin/sudo is the wrapper, root's and 0755" plain_mode /usr/bin/sudo
expect "sudo.ws is not setuid" eval '! setuid_root /usr/bin/sudo.ws'
expect "sudoedit is gone" test ! -e /usr/bin/sudoedit
expect "visudo is visudo-rs" test "$(readlink /usr/sbin/visudo)" = /usr/lib/cargo/bin/visudo
expect "the guard package is installed and protected" test "$(dpkg-query -W -f '${Protected}' selfhost-sudo-rs)" = yes
expect "--check passes" switched

section "4. the umask a command run as root gets, as the original gives it"
expect "the caller's 0002 becomes 0022, a file 644" test "$(as_owner '/tmp/probe-umask 0002')" = "0022 644"
expect "the caller's 0022 stays 0022" test "$(as_owner '/tmp/probe-umask 0022')" = "0022 644"
expect "the caller's 0077 stays 0077, a file 600" test "$(as_owner '/tmp/probe-umask 0077')" = "0077 600"

section "5. the operator's sudo"
expect "a command runs as root" test "$(as_owner 'echo "$PW" | sudo -S -p "" id -un 2>/dev/null')" = root
expect "SUDO_USER names the operator" has "$(as_owner 'echo "$PW" | sudo -S -p "" env 2>/dev/null')" "SUDO_USER=owner"
expect "VAR=value reaches the command" has "$(as_owner 'echo "$PW" | sudo -S -p "" FORCE=1 env 2>/dev/null')" "FORCE=1"
expect "-u runs it as another account" test "$(as_owner 'echo "$PW" | sudo -S -p "" -u nobody id -un 2>/dev/null')" = nobody
expect "-i starts root's login shell" test "$(as_owner 'echo "$PW" | sudo -S -p "" -i pwd 2>/dev/null')" = /root
expect "-l lists the grant" has "$(as_owner 'echo "$PW" | sudo -S -p "" -l 2>/dev/null')" "(ALL : ALL) ALL"
expect "root's sudo -u back to the operator, as restore.sh runs it" test "$(as_owner /tmp/probe-back)" = owner
expect "a script by a relative path, as setup's steps and the pages run them, runs as root where it was called" \
  test "$(as_owner 'mkdir -p ~/work/scripts && printf "#!/bin/sh\nid -un\npwd\n" >~/work/scripts/probe.sh && chmod 0755 ~/work/scripts/probe.sh && cd ~/work && echo "$PW" | sudo -S -p "" ./scripts/probe.sh 2>/dev/null' | paste -sd ' ')" = "root /home/owner/work"

section "6. a terminal: asked once, then sudo -n on the ticket"
expect "sudo -v asks, and sudo -n then runs" has "$(as_owner /tmp/probe-ticket)" TICKET-OK
rc_owner 'sudo -n true'
expect "with no terminal and no ticket, sudo -n refuses" test $? -ne 0

section "7. what is refused"
rc_owner 'sudo -k; echo wrong | sudo -S -p "" true'
expect "a wrong password" test $? -ne 0
runuser -u guest -- bash -c 'echo guest-pw | sudo -S -p "" true' >/dev/null 2>&1
expect "an account outside the group sudo" test $? -ne 0
visudo --check >/dev/null 2>&1
expect "visudo --check passes the policy" test $? -eq 0

section "8. applied again, now through sudo-rs"
expect "it says as before" has "$(as_owner 'echo "$PW" | sudo -S -p "" "$S" 2>&1')" "as before"

section "9. upgrades land under it"
apt-get install -y -qq --reinstall sudo >/dev/null 2>&1
expect "the original reinstalled: sudo.ws is still not setuid" eval '! setuid_root /usr/bin/sudo.ws'
expect "... and sudo is still sudo-rs" has "$(sudo --version 2>&1)" "sudo-rs"
expect "... and --check passes" switched
apt-get install -y -qq --reinstall sudo-rs >/dev/null 2>&1
expect "sudo-rs reinstalled: its sudo is still setuid root" setuid_root /usr/lib/cargo/bin/sudo
expect "... and --check passes" switched

section "10. removing either sudo, refused"
apt-get -s remove sudo-rs >/dev/null 2>&1
expect "apt-get remove sudo-rs" test $? -ne 0
apt-get -s remove sudo >/dev/null 2>&1
expect "apt-get remove sudo, which sudo-ldap would otherwise replace" test $? -ne 0
apt-get purge -y -qq selfhost-sudo-rs >/dev/null 2>&1
expect "apt-get purge of the guard" test $? -ne 0
dpkg -r sudo-rs >/dev/null 2>&1
expect "dpkg -r sudo-rs" test $? -ne 0
dpkg -r selfhost-sudo-rs >/dev/null 2>&1
expect "dpkg -r of the guard" test $? -ne 0
expect "sudo, sudo-rs and the guard are all still installed" present sudo sudo-rs selfhost-sudo-rs
expect "--check passes" switched
"${S}" >/dev/null 2>&1
expect "the next apply selects sudo-rs for install again" test "$(dpkg-query -W -f '${db:Status-Abbrev}' sudo-rs)" = "ii "

section "11. a package that depends on sudo"
mkdir -p /tmp/needs-sudo/DEBIAN
printf 'Package: needs-sudo\nVersion: 1\nArchitecture: all\nMaintainer: test <test@invalid>\nDepends: sudo\nDescription: test only\n' >/tmp/needs-sudo/DEBIAN/control
dpkg-deb -b /tmp/needs-sudo /tmp/needs-sudo.deb >/dev/null && dpkg -i /tmp/needs-sudo.deb >/dev/null 2>&1
expect "installs, its dependency met" present needs-sudo
apt-get check -qq >/dev/null 2>&1
expect "apt-get check finds nothing broken" test $? -eq 0

section "12. --undo, run through sudo-rs"
out="$(as_owner 'echo "$PW" | sudo -S -p "" "$S" --undo 2>&1')"
expect "it says the original is back" has "${out}" "sudo is the original again"
expect "the original is sudo, setuid root" original
expect "the guard is gone" absent selfhost-sudo-rs
expect "no diversion and no override is left" no_trace
expect "--check names the hold" has "$("${S}" --check)" "held there by tools/sudo-rs.sh --undo"
"${S}" >/dev/null 2>&1
expect "apply while held refuses with exit 1" test $? -eq 1
expect "... and leaves the original" original

section "13. --release, run through the original sudo"
expect "it puts sudo-rs back" has "$(as_owner 'echo "$PW" | sudo -S -p "" "$S" --release 2>&1')" "now. The original is kept as sudo.ws"
expect "--check passes" switched

section "14. a setting sudo-rs does not know"
printf 'Defaults timestamp_type=global\n' >/etc/sudoers.d/zz-unknown
chmod 0440 /etc/sudoers.d/zz-unknown
"${S}" >/dev/null 2>&1
expect "switched already: exit 1" test $? -eq 1
expect "... sudo stays sudo-rs" has "$(sudo --version 2>&1)" "sudo-rs"
expect "... and --check names the setting" has "$("${S}" --check)" "unknown setting: 'timestamp_type'"
"${S}" --undo >/dev/null 2>&1
rm -f /var/lib/selfhost-sudo-rs/held
"${S}" >/dev/null 2>&1
expect "not switched yet: refused with exit 1" test $? -eq 1
expect "... the original untouched" original
expect "... and nothing of the switch left" no_trace
rm -f /etc/sudoers.d/zz-unknown

section "15. a policy that grants the group sudo nothing"
cp -p /etc/sudoers /tmp/sudoers.orig
sed -i 's/^%sudo/#%sudo/' /etc/sudoers
"${S}" >/dev/null 2>&1
expect "refused with exit 1" test $? -eq 1
expect "... the original untouched" original
cp -p /tmp/sudoers.orig /etc/sudoers

section "16. someone else's override on /usr/bin/sudo"
dpkg-statoverride --add root sudo 4750 /usr/bin/sudo
"${S}" >/dev/null 2>&1
expect "refused with exit 1" test $? -eq 1
expect "... the override left as it was" test "$(dpkg-statoverride --list /usr/bin/sudo)" = "root sudo 4750 /usr/bin/sudo"
dpkg-statoverride --remove /usr/bin/sudo

section "17. a step that fails part-way"
dpkg-divert --package other-test --divert /usr/bin/sudoedit.other --rename --add /usr/bin/sudoedit >/dev/null
"${S}" >/dev/null 2>&1
expect "exit 1" test $? -eq 1
expect "... the original back" original
expect "... the guard gone" absent selfhost-sudo-rs
expect "... and nothing of the switch left" no_trace
dpkg-divert --package other-test --divert /usr/bin/sudoedit.other --rename --remove /usr/bin/sudoedit >/dev/null

section "18. Raspberry Pi OS's sudoers.d, and a first account with no password"
useradd -m -s /bin/bash -G sudo pi && passwd -d pi >/dev/null
printf 'Defaults timestamp_type=global\n' >/etc/sudoers.d/010_global-tty
printf 'Defaults env_keep += "NO_AT_BRIDGE"\n' >/etc/sudoers.d/010_at-export
printf 'Defaults env_keep += "DPKG_DEB_THREADS_MAX"\n' >/etc/sudoers.d/010_dpkg-threads
printf 'pi ALL=(ALL) NOPASSWD: ALL\n' >/etc/sudoers.d/010_pi-nopasswd
chmod 0440 /etc/sudoers.d/010_*
"${S}" >/dev/null 2>&1
expect "applied: exit 0" test $? -eq 0
expect "010_global-tty set aside, mode kept" test "$(stat -c %a /var/lib/selfhost-sudo-rs/010_global-tty 2>/dev/null)" = 440
expect "pi's NOPASSWD runs" test "$(runuser -u pi -- sudo -n id -un 2>/dev/null | tr -d '\r')" = root
expect "env_keep keeps NO_AT_BRIDGE" has "$(runuser -u pi -- env NO_AT_BRIDGE=1 sudo -n env 2>/dev/null)" "NO_AT_BRIDGE=1"
expect "--check passes" switched
"${S}" --undo >/dev/null 2>&1
expect "--undo puts 010_global-tty back" test -e /etc/sudoers.d/010_global-tty
"${S}" --release >/dev/null 2>&1
expect "--release switches again" switched

section "19. through tools/host-baseline.sh"
mkdir -p /work/media && printf 'HOST_REBOOT_TIME=01:30\n' >/work/media/.env && cp /work/media/.env /work/media/.env.example
out="$(SUDO_USER=owner "${T}/host-baseline.sh" /work/media 2>&1)"
expect "apply: exit 0, sudo as before" test $? -eq 0
expect "... and it says so" has "${out}" "sudo: sudo-rs"
out="$("${T}/host-baseline.sh" /work/media --check 2>&1)"
expect "--check names Debian 13" has "${out}" "OK    Debian 13 (trixie)"
expect "--check passes sudo-rs" has "${out}" "OK    sudo is sudo-rs"
"${S}" --undo >/dev/null 2>&1
rm -f /var/lib/selfhost-sudo-rs/held
printf 'Defaults timestamp_type=global\n' >/etc/sudoers.d/zz-unknown
chmod 0440 /etc/sudoers.d/zz-unknown
out="$(SUDO_USER=owner "${T}/host-baseline.sh" /work/media 2>&1)"
expect "a policy sudo-rs refuses: the step still exits 0" test $? -eq 0
expect "... with the warning" has "${out}" "WARNING: make smoke fails until sudo is sudo-rs"
expect "... and --check fails" has "$("${T}/host-baseline.sh" /work/media --check 2>&1)" "FAIL  sudo is not sudo-rs here"
rm -f /etc/sudoers.d/zz-unknown
SUDO_USER=owner "${T}/host-baseline.sh" /work/media >/dev/null 2>&1
expect "put right: the next run switches" switched

section "20. su, for the group sudo alone"
su_is() { stat -c '%U %G %a' /usr/bin/su; }
held() { has "$("${T}/host-baseline.sh" /work/media --check 2>&1)" "OK    su runs for the group sudo alone"; }
expect "su is root's, of the group sudo and 4750" test "$(su_is)" = "root sudo 4750"
expect "... under the override" test "$(dpkg-statoverride --list /usr/bin/su)" = "root sudo 4750 /usr/bin/su"
expect "--check passes it" held
expect "guest, outside sudo, cannot run su" eval '! runuser -u guest -- su --version >/dev/null 2>&1'
expect "... refused before any password" has "$(runuser -u guest -- su -c id owner 2>&1)" "Permission denied"
expect "the operator runs it" eval 'runuser -u owner -- su --version >/dev/null 2>&1'
expect "root still switches through it" test "$(su -s /bin/sh guest -c 'id -un' 2>/dev/null)" = guest
apt-get install -y -qq --reinstall util-linux >/dev/null 2>&1
expect "util-linux reinstalled: su as held" test "$(su_is)" = "root sudo 4750"
dpkg-statoverride --remove /usr/bin/su >/dev/null 2>&1
chown root:root /usr/bin/su && chmod 4755 /usr/bin/su
out="$("${T}/host-baseline.sh" /work/media --check 2>&1)"
expect "override gone, su 4755: --check fails" has "${out}" "FAIL  su is root root 4755, not root sudo 4750"
expect "... and guest runs it again" eval 'runuser -u guest -- su --version >/dev/null 2>&1'
chmod 4755 /usr/bin/su && dpkg-statoverride --add root sudo 4750 /usr/bin/su
expect "override back, file not: --check fails" eval '! held'
out="$(SUDO_USER=owner "${T}/host-baseline.sh" /work/media 2>&1)"
expect "the next apply says su is held" has "${out}" "su: for the group sudo alone"
expect "... and it is" held

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
(( failed == 0 ))
