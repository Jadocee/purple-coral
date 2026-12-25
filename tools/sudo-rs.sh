#!/usr/bin/env bash
# sudo is sudo-rs on every host (2026-11-23). sudo-rs is
# a memory-safe sudo, written in Rust, from Debian's own archive. Debian 13
# installs it beside the original, as sudo-rs, so this script puts it in the
# original's place and leaves the original unable to run anything as root.
#
#   tools/sudo-rs.sh             apply, as root: tools/host-baseline.sh runs it
#   tools/sudo-rs.sh --check     report: tools/host-baseline.sh --check reads it
#   tools/sudo-rs.sh --undo      put the original back, and hold it there
#   tools/sudo-rs.sh --release   end that hold, then apply
#
# It changes nothing until sudo-rs reads this host's policy without a word on
# its standard error, and the policy lets root, each member of the group sudo
# and the account running this run commands as root. Then:
#   - a package of its own, selfhost-sudo-rs, built here with no files,
#     depends on sudo and sudo-rs and is protected, so apt and dpkg refuse to
#     remove either while sudo is sudo-rs. Removing sudo-rs would leave sudo
#     with nothing to run, and removing the original would take the policy and
#     the PAM files that sudo-rs reads.
#   - dpkg diverts /usr/bin/sudo, /usr/sbin/visudo and /usr/bin/sudoedit to
#     their .ws names, so an upgrade of the original lands there.
#   - /usr/sbin/visudo becomes a link to sudo-rs's own, and /usr/bin/sudo a
#     wrapper of two commands that runs sudo-rs's. sudo-rs 0.2.5 runs a
#     command with its caller's umask, where the original adds 022 to it, so
#     that nothing run as root makes a file its group or others can write.
#     Debian 13 gives an account's logins the umask 002, so the wrapper adds
#     022 as the original did. It runs as its caller, so it raises no one.
#     sudo-rs 0.2.7 sets the umask itself, and the wrapper is then merely
#     redundant.
#     No sudoedit takes the old one's place, as sudo-rs 0.2.5 has none.
#   - sudo.ws loses its setuid bit. A dpkg-statoverride keeps it off through
#     every upgrade of the original. It is on /usr/bin/sudo, the name dpkg
#     looks an override up by, wherever a diversion puts the file.
#   - On Raspberry Pi OS, /etc/sudoers.d/010_global-tty moves to
#     /var/lib/selfhost-sudo-rs. Its one setting, timestamp_type, is unknown
#     to sudo-rs 0.2.5, which would say so at every run, and dpkg does not
#     put back a configuration file that was taken away.
# It then reads the policy again, runs a command through the new sudo to see
# the umask it gets, and puts the original back if anything is not as it
# should be.
#
# The original package stays installed. Raspberry Pi OS's raspinfo depends on
# it, and rpi-eeprom on raspinfo through raspi-utils, so removing it would
# take the Pi's bootloader updates with it. Its /etc/sudoers and its PAM files
# stay its own, and sudo-rs reads both.
#
# Exit status: 0 when sudo is sudo-rs and reads the policy cleanly. 1 when
# something is to be put right and nothing is broken: sudo is still the
# original, held there, or sudo-rs complains of the policy. 2 for a usage
# error. 3 when a step failed and the original could not be confirmed back.
# --check prints OK and FAIL lines, as the smoke tests do, and exits 0.
set -uo pipefail

PKG=selfhost-sudo-rs
PKG_VERSION=1
RS=/usr/lib/cargo/bin
STATE=/var/lib/selfhost-sudo-rs
HELD="${STATE}/held"
GLOBAL_TTY=/etc/sudoers.d/010_global-tty
# As dpkg-statoverride --list prints it.
OVERRIDE="root root 755 /usr/bin/sudo"
# Each path dpkg diverts, where it goes, and what takes its place: a link to
# sudo-rs's own, the wrapper below, or nothing.
DIVERTED=(
  "/usr/bin/sudo|/usr/bin/sudo.ws|wrapper"
  "/usr/sbin/visudo|/usr/sbin/visudo.ws|${RS}/visudo"
  "/usr/bin/sudoedit|/usr/bin/sudoedit.ws|"
)

mode="${1:-apply}"
case "${mode}" in
  apply | --check | --undo | --release) ;;
  *) echo "usage: tools/sudo-rs.sh [--check | --undo | --release]" >&2; exit 2 ;;
esac
[[ $EUID -eq 0 ]] || { echo "Run as root: dpkg-divert and sudo-rs -l -U need it." >&2; exit 2; }

# Installed, whatever it is selected for: a removal dpkg refused leaves it
# selected for removal, and installed.
installed() { [[ "$(dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null)" == ?i* ]]; }
setuid_root() { [[ "$(stat -Lc '%u %A' "$1" 2>/dev/null)" =~ ^0\ -..s ]]; }
version() { dpkg-query -W -f='${Version}' "${1:-sudo-rs}" 2>/dev/null; }
override() { dpkg-statoverride --list /usr/bin/sudo 2>/dev/null; }
# A file's first line, without the full stop it may end on.
first_line() { head -n1 "$1" | sed -E 's/[[:space:].]+$//'; }

# /usr/bin/sudo while sudo is sudo-rs.
wrapper() {
  cat <<'WRAPPER'
#!/bin/sh
# Written by tools/sudo-rs.sh, which keeps it: sudo is sudo-rs on this host.
# sudo-rs 0.2.5 runs a command with its caller's umask, where the original adds
# 022 to it, so that nothing run as root makes a file its group or others can
# write. This adds it, then runs sudo-rs.
umask g-w,o-w
exec /usr/lib/cargo/bin/sudo "$@"
WRAPPER
}

# Whether what takes a diverted path's place is there.
in_place() {
  case "$2" in
    "") [[ ! -e "$1" && ! -L "$1" ]] ;;
    wrapper) [[ -f "$1" && ! -L "$1" && "$(stat -c '%u %a' "$1")" == "0 755" ]] && cmp -s "$1" <(wrapper) ;;
    *) [[ -L "$1" && "$(readlink "$1")" == "$2" ]] ;;
  esac
}

# What takes a diverted path's place, put there. The wrapper is written beside
# it and moved over, so no run of sudo finds half of it.
put_in_place() {
  local tmp
  case "$2" in
    "") ;;
    wrapper)
      tmp="$(mktemp "$1.XXXXXX")" || return 1
      if ! { wrapper >"${tmp}" && chmod 0755 "${tmp}" && mv -f "${tmp}" "$1"; }; then
        rm -f "${tmp:?}"
        return 1
      fi
      ;;
    *) ln -sfn "$2" "$1" ;;
  esac
}

# What took a diverted path's place, removed, if it is this script's.
take_away() {
  case "$2" in
    "") ;;
    wrapper) [[ -f "$1" && ! -L "$1" ]] && grep -q '^# Written by tools/sudo-rs.sh' < <(sed -n 2p "$1") && rm -f "${1:?}" ;;
    *) [[ -L "$1" && "$(readlink "$1")" == "$2" ]] && rm -f "${1:?}" ;;
  esac
  return 0
}

# root, each member of the group sudo, and the account that ran this through
# sudo.
accounts() {
  local u
  for u in root ${SUDO_USER:-} $(getent group sudo | cut -d: -f4 | tr ',' ' '); do
    [[ -n "${u}" ]] && echo "${u}"
  done | sort -u
}

# Whether sudo-rs reads the policy without a word on its standard error, and
# lets each of those accounts run commands as root. If not, it prints why and
# returns 1.
policy_read() {
  local u out err why=""
  err="$(mktemp)" || { echo "mktemp could not make a file for sudo-rs's errors"; return 1; }
  for u in $(accounts); do
    if ! out="$("${RS}/sudo" -l -U "${u}" 2>"${err}")"; then
      why="sudo-rs could not list what ${u} may run ($(first_line "${err}"))"
    elif [[ -s "${err}" ]]; then
      why="sudo-rs complained of the policy ($(first_line "${err}"))"
    elif ! grep -qE '^[[:space:]]+\((ALL|root)( : [^)]*)?\)' <<<"${out}"; then
      why="the policy, as sudo-rs reads it, lets ${u} run nothing as root"
    fi
    [[ -z "${why}" ]] || break
  done
  rm -f "${err:?}"
  [[ -z "${why}" ]] || { echo "${why}"; return 1; }
}

# selfhost-sudo-rs, built and installed: no files, only the dependencies and
# the protection that keep sudo working. The dependencies carry versions, so
# that sudo-ldap, which provides sudo without one, cannot stand in for the
# original and apt cannot swap one for the other.
install_guard() {
  local dir rc
  dir="$(mktemp -d)" || return 1
  install -d -m 0755 "${dir}/pkg" "${dir}/pkg/DEBIAN"
  cat >"${dir}/pkg/DEBIAN/control" <<CONTROL
Package: ${PKG}
Version: ${PKG_VERSION}
Architecture: all
Maintainer: tools/sudo-rs.sh <root@localhost>
Depends: sudo (>= 1.9), sudo-rs (>= 0.2)
Protected: yes
Section: admin
Priority: optional
Description: keeps sudo-rs, this host's sudo, and the original installed
 tools/sudo-rs.sh made sudo-rs this host's sudo. Removing sudo-rs would leave
 sudo with nothing to run, and removing the original would take the policy and
 the PAM files sudo-rs reads, so this package holds both. tools/sudo-rs.sh
 --undo puts the original back and removes it.
CONTROL
  dpkg-deb --root-owner-group -b "${dir}/pkg" "${dir}/${PKG}.deb" >/dev/null &&
    dpkg -i "${dir}/${PKG}.deb" >/dev/null
  rc=$?
  rm -rf "${dir:?}"
  return "${rc}"
}

# Whether every part of the switch is in place.
switched() {
  local e path to own
  installed "${PKG}" && [[ "$(version "${PKG}")" == "${PKG_VERSION}" ]] || return 1
  for e in "${DIVERTED[@]}"; do
    IFS='|' read -r path to own <<<"${e}"
    [[ "$(dpkg-divert --listpackage "${path}" 2>/dev/null)" == "${PKG}" ]] || return 1
    in_place "${path}" "${own}" || return 1
  done
  [[ "$(override)" == "${OVERRIDE}" ]] && ! setuid_root /usr/bin/sudo.ws && [[ ! -e "${GLOBAL_TTY}" ]]
}

# Whether the original is sudo again, setuid root, with nothing of the switch
# left.
original_back() {
  [[ -f /usr/bin/sudo && ! -L /usr/bin/sudo ]] && setuid_root /usr/bin/sudo &&
    ! grep -qF " by ${PKG}" < <(dpkg-divert --list 2>/dev/null) &&
    [[ "$(override)" != "${OVERRIDE}" ]] && ! installed "${PKG}"
}

# Every part of the switch reversed, however much of it was done. The
# override goes first, so no upgrade of the original from then on comes out
# without its setuid bit.
undo() {
  local e path to own
  [[ "$(override)" == "${OVERRIDE}" ]] && dpkg-statoverride --remove /usr/bin/sudo >/dev/null
  for e in "${DIVERTED[@]}"; do
    IFS='|' read -r path to own <<<"${e}"
    [[ "$(dpkg-divert --listpackage "${path}" 2>/dev/null)" == "${PKG}" ]] || continue
    take_away "${path}" "${own}"
    dpkg-divert --package "${PKG}" --remove --rename --divert "${to}" "${path}" >/dev/null
  done
  if [[ -f /usr/bin/sudo && ! -L /usr/bin/sudo ]]; then
    chown root:root /usr/bin/sudo
    chmod 4755 /usr/bin/sudo
  fi
  if [[ -e "${STATE}/${GLOBAL_TTY##*/}" && ! -e "${GLOBAL_TTY}" ]]; then
    mv -f "${STATE}/${GLOBAL_TTY##*/}" "${GLOBAL_TTY}"
  fi
  if dpkg-query -W "${PKG}" >/dev/null 2>&1; then
    dpkg --force-remove-protected --purge "${PKG}" >/dev/null 2>&1
  fi
}

if [[ "${mode}" == --check ]]; then
  ok()  { printf 'OK    %s\n' "$1"; }
  bad() { printf 'FAIL  %s\n' "$1"; }
  if [[ -e "${HELD}" ]]; then
    bad "sudo is the original, held there by tools/sudo-rs.sh --undo on $(date -r "${HELD}" +%F). tools/sudo-rs.sh --release, as root, puts sudo-rs back"
  elif ! installed sudo-rs; then
    bad "sudo-rs is not installed, so sudo is still the original. Setup's packages step installs it, and its host step puts it in sudo's place"
  elif ! setuid_root "${RS}/sudo"; then
    bad "${RS}/sudo is not setuid root, so sudo-rs can run nothing as root. apt-get install --reinstall sudo-rs puts it right"
  elif ! switched; then
    bad "sudo is not sudo-rs here, or only in part. Setup's host step puts it in place (tools/sudo-rs.sh)"
  elif ! why="$(policy_read)"; then
    bad "${why}. Put the policy right with visudo, which reads it as sudo-rs does"
  else
    ok "sudo is sudo-rs $(version), and the original, kept as sudo.ws, is not setuid"
  fi
  exit 0
fi

if [[ "${mode}" == --undo ]]; then
  undo
  if original_back; then
    install -d -m 0700 "${STATE}"
    date -Is >"${HELD}"
    echo "sudo is the original again, and setup's host step leaves it so until"
    echo "tools/sudo-rs.sh --release, run as root, puts sudo-rs back in its place."
    exit 0
  fi
  echo "The original sudo is not back as it should be. dpkg-divert --list, dpkg-statoverride --list" >&2
  echo "and ls -l /usr/bin/sudo* show what is left." >&2
  exit 3
fi

# --- apply ---------------------------------------------------------------------
[[ "${mode}" == --release ]] && rm -f "${HELD:?}"
if [[ -e "${HELD}" ]]; then
  echo "sudo stays the original, as tools/sudo-rs.sh --undo left it on $(date -r "${HELD}" +%F)." >&2
  echo "tools/sudo-rs.sh --release, run as root, puts sudo-rs back in its place." >&2
  exit 1
fi
if ! installed sudo || ! installed sudo-rs || ! setuid_root "${RS}/sudo"; then
  echo "sudo stays the original: sudo and sudo-rs are not both installed, with sudo-rs setuid root." >&2
  echo "Setup's packages step installs them." >&2
  exit 1
fi
held_as="$(override)"
if [[ -n "${held_as}" && "${held_as}" != "${OVERRIDE}" ]]; then
  echo "sudo stays the original: dpkg-statoverride holds /usr/bin/sudo as '${held_as}'," >&2
  echo "which is not this script's to replace." >&2
  exit 1
fi
# Each removal dpkg refused, put back to installed.
keep_selected() { printf '%s install\n' sudo sudo-rs "${PKG}" | dpkg --set-selections 2>/dev/null; }
if switched; then
  keep_selected
  if why="$(policy_read)"; then
    echo "sudo: sudo-rs $(version), as before."
    exit 0
  fi
  echo "sudo is sudo-rs, but ${why}." >&2
  echo "Put the policy right with visudo, which reads it as sudo-rs does." >&2
  exit 1
fi

# The one setting of the Pi's that sudo-rs does not know is set aside first,
# so the proof reads the policy as sudo-rs will.
moved=0
if [[ -e "${GLOBAL_TTY}" ]]; then
  install -d -m 0700 "${STATE}" && mv -f "${GLOBAL_TTY}" "${STATE}/" && moved=1
fi
if ! why="$(policy_read)"; then
  (( moved )) && mv -f "${STATE}/${GLOBAL_TTY##*/}" "${GLOBAL_TTY}"
  echo "sudo stays the original: ${why}." >&2
  echo "Put the policy right with visudo, then run setup's host step again." >&2
  exit 1
fi

fail() {
  echo "sudo-rs did not take sudo's place: $1. The original goes back." >&2
  undo
  original_back && exit 1
  echo "The original sudo is not back as it should be. dpkg-divert --list, dpkg-statoverride --list" >&2
  echo "and ls -l /usr/bin/sudo* show what is left." >&2
  exit 3
}
if ! installed "${PKG}" || [[ "$(version "${PKG}")" != "${PKG_VERSION}" ]]; then
  install_guard || fail "dpkg could not install ${PKG}, which keeps sudo-rs and the original installed"
fi
for e in "${DIVERTED[@]}"; do
  IFS='|' read -r path to own <<<"${e}"
  dpkg-divert --package "${PKG}" --add --rename --divert "${to}" "${path}" >/dev/null ||
    fail "dpkg-divert could not move ${path} to ${to}"
  put_in_place "${path}" "${own}" || fail "what takes the place of ${path} could not be put there"
done
# For the original's file, which dpkg unpacks to sudo.ws. Not with --update,
# which would set the mode of whatever /usr/bin/sudo is when it runs.
if [[ "$(override)" != "${OVERRIDE}" ]]; then
  dpkg-statoverride --add root root 0755 /usr/bin/sudo ||
    fail "dpkg-statoverride could not hold the original at mode 0755"
fi
chmod 0755 /usr/bin/sudo.ws || fail "sudo.ws kept its setuid bit"

switched || fail "a part of the switch is not in place"
keep_selected
# sudo-rs prints its version on its standard error.
grep -q '^sudo-rs ' < <(/usr/bin/sudo --version 2>&1) || fail "/usr/bin/sudo does not run sudo-rs"
why="$(policy_read)" || fail "${why}"
# Root runs sudo without a password. The caller's umask here is Debian's 002.
got="$(umask 0002 && /usr/bin/sudo -n /bin/sh -c umask </dev/null 2>/dev/null | tr -d '\r')"
[[ "${got}" == 0022 ]] || fail "a command run through sudo got the umask '${got}', not 0022"
echo "sudo: sudo-rs $(version) now. The original is kept as sudo.ws, without its setuid bit."
echo "sudo-rs keeps its own record of a password, so the next sudo asks for yours again."
