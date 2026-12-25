#!/usr/bin/env bash
# The packages each host runs outside its containers, at the versions
# tools/host-packages.txt gives them: the gateway's CrowdSec firewall bouncer
# and the media VM's NVIDIA container toolkit at an exact version from each
# vendor's repository and held there, and Debian's own, Podman's among them,
# at or above a floor, which unattended-upgrades keeps them above
# (tools/host-baseline.sh). OpenSSH's come from Debian's backports for the
# release, the rest from the release.
# age is built from its Go module's source at an exact version
# (tools/go/Containerfile).
#
#   tools/host-packages.sh <dir>                  apply. Each setup.sh's packages step
#   tools/host-packages.sh <dir> --check          report. Each smoke.sh reads it
#   tools/host-packages.sh <dir> --pin <package>  print the version it is pinned at
#   tools/host-packages.sh <dir> --sources        write the sources and the pin
#                                                 alone, installing nothing:
#                                                 tests/ssh.sh and the sandbox's
#                                                 image run it
#
# <dir> is a host's directory: its name, gateway, standby, media, apps or
# personal, chooses its lines, and its .env decides those with when=.
#
# Applied:
#   - each vendor's apt source, in deb822 under the name its own instructions
#     give the file, signed by the key committed in tools/apt-keys/, so that
#     nothing fetched decides what is trusted. Any other source for the same
#     repository, as an install by hand left, is moved to
#     /var/backups/selfhost-apt: apt refuses one repository under two keys.
#   - while the list names a package from backports for this host, Debian's
#     backports suite for the release, trixie-backports, signed by Debian's
#     own archive key, and a pin at 990 for the source packages those lines
#     name. The suite's NotAutomatic keeps every other package of it out of
#     reach, and its ButAutomaticUpgrades, with the origin
#     tools/host-baseline.sh gives unattended-upgrades, keeps the pinned ones
#     moving. A host the list names none for has both taken away.
#   - Debian's packages, backports' among them: each one missing installed,
#     each under its floor upgraded, without the packages they only
#     recommend.
#   - the vendors' packages at their pins, in one transaction, then held.
#   - each command from a Go module not at its pin, built in a throwaway
#     container by tools/go/Containerfile and installed in /usr/local/bin,
#     which comes before /usr/bin on every PATH the hosts' scripts run with.
#   - on a host whose sources name Raspberry Pi's archive, its keyring at
#     2025.1+rpt1 or later, the first to bind the archive's key by SHA-512,
#     which apt 3.0 requires.
#   apt-get update runs only when a source changed or a version wanted is not
#   in the lists apt already holds, so a run with nothing to move stays off
#   the network. Another apt holding the lock, as the daily update does just
#   after a boot, is waited for.
#
# Refused: a host with Docker's engine, which would filter and forward its
# containers' traffic beside Podman's, as the estate installs on a clean
# Debian alone, and a pinned package that is newer than its pin, which wants
# the pin moved, not a downgrade nobody chose.
#
# --check prints OK, FAIL and note lines, as the smoke tests do, and needs no
# root. As root, as smoke runs it, it also asks podman info, as the stacks
# run Podman, whether the binaries it runs are Debian's packages' own.
set -uo pipefail

TOOLS="$(cd "$(dirname "$0")" && pwd)"
LIST="${TOOLS}/host-packages.txt"
KEYS="${TOOLS}/apt-keys"
BACKUPS=/var/backups/selfhost-apt

usage() {
  echo "usage: tools/host-packages.sh <dir> [--check | --pin <package> | --sources]" >&2
  exit 2
}
[[ $# -ge 1 ]] || usage
dir="$(cd "$1" 2>/dev/null && pwd)" || { echo "No such directory: $1" >&2; exit 2; }
mode="${2:-apply}"
case "${mode}" in
  apply | --check | --sources) [[ $# -le 2 ]] || usage ;;
  --pin) [[ $# -eq 3 ]] || usage ;;
  *) usage ;;
esac
host="${dir##*/}"
case "${host}" in
  gateway | standby | media | apps | personal | renovate) ;;
  *) echo "${dir} is not a host's directory: gateway, standby, media, apps, personal or renovate." >&2; exit 2 ;;
esac

# The value .env gives a key, the last line's, as each host's load_env reads it.
env_value() { sed -n "s/^$1=//p" "${dir}/.env" 2>/dev/null | tail -n1; }

list_error() {
  echo "tools/host-packages.txt, line $1: $2." >&2
  exit 2
}

# This host's lines, as source|package|relation|version|step|module, in
# order, and the source packages its backports lines name, which the pin
# opens.
entries=()
backports=()
n=0
while read -r src pkg ver hosts extra; do
  n=$((n + 1))
  [[ -z "${src}" || "${src}" == \#* ]] && continue
  [[ -n "${hosts}" ]] || list_error "${n}" "it names no hosts"
  IFS=, read -ra named <<<"${hosts}"
  for h in "${named[@]}"; do
    case "${h}" in
      all | gateway | standby | media | apps | personal | renovate) ;;
      *) list_error "${n}" "no host is called '${h}'" ;;
    esac
  done
  case "${src}" in crowdsec | nvidia | debian | backports | go) ;; *) list_error "${n}" "no source is called '${src}'" ;; esac
  case "${ver}" in
    '>='?*) rel=ge; ver="${ver#>=}" ;;
    '='?*) rel=eq; ver="${ver#=}" ;;
    *) list_error "${n}" "'${ver}' is neither =<version> nor >=<version>" ;;
  esac
  floor=0
  [[ "${src}" == debian || "${src}" == backports ]] && floor=1
  [[ "${floor}" == 1 && "${rel}" == ge || "${floor}" == 0 && "${rel}" == eq ]] ||
    list_error "${n}" "${src}'s packages take $( (( floor )) && echo 'a floor, >=' || echo 'an exact version, =')"
  when="" by="" srcpkg="" mod=""
  read -ra kvs <<<"${extra}"
  for kv in "${kvs[@]}"; do
    case "${kv}" in
      when=?*) when="${kv#when=}" ;;
      by=?*) by="${kv#by=}" ;;
      src=?*) srcpkg="${kv#src=}" ;;
      mod=?*) mod="${kv#mod=}" ;;
      *) list_error "${n}" "'${kv}' is none of when=<VAR>[=<value>], by=<step>, src=<source package> and mod=<module>" ;;
    esac
  done
  if [[ "${src}" == go ]]; then
    [[ "${mod}" =~ ^[a-z0-9.-]+\.[a-z]+(/[A-Za-z0-9._-]+)*$ ]] ||
      list_error "${n}" "a command from Go names its module, mod=<module>, whose cmd/${pkg} is built"
    [[ "${ver}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || list_error "${n}" "a Go module's version is v<major>.<minor>.<patch>"
    [[ -z "${by}" ]] || list_error "${n}" "a command from Go is built at the packages step, so by= is not for it"
  elif [[ -n "${mod}" ]]; then
    list_error "${n}" "mod= is for go's lines alone"
  fi
  if [[ "${src}" == backports ]]; then
    [[ "${srcpkg}" =~ ^[a-z0-9][a-z0-9.+-]+$ ]] ||
      list_error "${n}" "a package from backports names its source package, src=<name>, which the pin opens"
  elif [[ -n "${srcpkg}" ]]; then
    list_error "${n}" "src= is for backports' lines alone"
  fi
  [[ "${hosts}" == all || ",${hosts}," == *",${host},"* ]] || continue
  if [[ "${mode}" == --pin ]]; then
    [[ "${pkg}" == "$3" ]] || continue
    [[ "${rel}" == eq ]] || { echo "$3 has a floor on ${host}, not a pin: ${ver}" >&2; exit 1; }
    echo "${ver}"
    exit 0
  fi
  if [[ "${when}" == *=* ]]; then
    [[ "$(env_value "${when%%=*}")" == "${when#*=}" ]] || continue
  else
    [[ -z "${when}" || -n "$(env_value "${when}")" ]] || continue
  fi
  entries+=("${src}|${pkg}|${rel}|${ver}|${by}|${mod}")
  [[ "${src}" != backports || " ${backports[*]} " == *" ${srcpkg} "* ]] || backports+=("${srcpkg}")
done <"${LIST}"
if [[ "${mode}" == --pin ]]; then
  echo "tools/host-packages.txt pins no $3 for ${host}." >&2
  exit 1
fi

codename="$(. /etc/os-release 2>/dev/null && echo "${VERSION_CODENAME:-}")"
arch="$(dpkg --print-architecture 2>/dev/null)"

# Every host runs Debian 13: Debian itself on the VMs, and Raspberry Pi OS on
# the Pis (the estate's AGENTS.md, section 6). Each floor in
# tools/host-packages.txt is one of its builds, and the backports suite is
# named for the release, so on another every floor reads as missing and the
# suite is the wrong one. Refused before anything is written.
RELEASE=trixie
release_name="$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-}")"

# A package's installed version, in have, empty unless it is installed and
# configured, and held is 1 while dpkg holds it.
pkg_state() {
  local st
  st="$(dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null)"
  have="" held=0
  [[ "${st:1:2}" == "i " ]] && have="$(dpkg-query -W -f='${Version}' "$1" 2>/dev/null)"
  [[ "${st:0:1}" == h ]] && held=1
  return 0
}

# The version a command built from a Go module reports, as go install
# stamps it, or nothing while it is not built.
GO_BIN=/usr/local/bin
go_version() { "${GO_BIN}/$1" --version 2>/dev/null | head -n 1; return 0; }

# Builds <module>/cmd/<command>@<version>, each argument one, in a throwaway
# container of tools/go/Containerfile, on the host's own network, as the
# Pi's firewall forwards nothing for a build, and installs the commands in
# GO_BIN. What the build pulled and made is removed after it.
go_build() {
  local out log iid base had=1 rc=0 f
  command -v podman >/dev/null || { echo "Podman is missing, and $* is built in a container of it." >&2; return 1; }
  base="$(sed -n 's/^FROM \([^ ]*\) AS build$/\1/p' "${TOOLS}/go/Containerfile")"
  podman image exists "${base}" || had=0
  out="$(mktemp -d)" log="$(mktemp)" iid="$(mktemp)"
  podman build --network host --layers=false --iidfile "${iid}" --build-arg "GO_PACKAGES=$*" \
    -f "${TOOLS}/go/Containerfile" -o "type=local,dest=${out}" "${TOOLS}/go" >"${log}" 2>&1 || rc=$?
  [[ -s "${iid}" ]] && podman rmi -f "$(cat "${iid}")" >/dev/null 2>&1
  (( had )) || podman rmi -f "${base}" >/dev/null 2>&1
  if (( rc == 0 )); then
    for f in "${out}"/*; do
      install -m 0755 -o root -g root "${f}" "${GO_BIN}/.${f##*/}.new" && mv -f "${GO_BIN}/.${f##*/}.new" "${GO_BIN}/${f##*/}" || rc=1
    done
  else
    echo "The build of $* failed. podman build's last lines:" >&2
    tail -n 15 "${log}" | sed 's/^/  /' >&2
  fi
  rm -rf -- "${out:?}" "${log:?}" "${iid:?}"
  return "${rc}"
}

# A vendor's repository, by the names its own instructions give its files.
source_def() {
  case "$1" in
    crowdsec)
      LABEL="CrowdSec's repository"
      KEYRING=/etc/apt/keyrings/crowdsec_crowdsec-archive-keyring.asc
      SRCFILE=/etc/apt/sources.list.d/crowdsec_crowdsec.sources
      URI=https://packagecloud.io/crowdsec/crowdsec/any/
      SUITE=any COMPONENT=main
      HOSTRE='packagecloud\.io/crowdsec/crowdsec'
      ;;
    nvidia)
      LABEL="NVIDIA's repository for its container toolkit"
      KEYRING=/etc/apt/keyrings/nvidia-container-toolkit-keyring.asc
      SRCFILE=/etc/apt/sources.list.d/nvidia-container-toolkit.sources
      URI="https://nvidia.github.io/libnvidia-container/stable/deb/${arch}/"
      SUITE=/ COMPONENT=""
      HOSTRE='nvidia\.github\.io/libnvidia-container'
      ;;
  esac
}
# A flat repository, NVIDIA's, names its directory as the suite and no
# components.
source_text() {
  printf '%s\n' \
    "# Written by tools/host-packages.sh at each run of setup's packages step: what" \
    "# is installed from here, and at what version, is tools/host-packages.txt's." \
    "Types: deb" "URIs: ${URI}" "Suites: ${SUITE}"
  [[ -z "${COMPONENT}" ]] || echo "Components: ${COMPONENT}"
  printf '%s\n' "Architectures: ${arch}" "Signed-By: ${KEYRING}"
}
# Debian's backports for the release, as Debian's own sources name its
# archive: over HTTP, whose indexes apt checks against Debian's archive key,
# as it does the release's. Their pin, and the key that signs them, which
# debian-archive-keyring installs as .pgp since trixie, and as .gpg before.
BP_SOURCE=/etc/apt/sources.list.d/debian-backports.sources
BP_PIN=/etc/apt/preferences.d/selfhost-backports
debian_keyring() {
  local k=/usr/share/keyrings/debian-archive-keyring
  if [[ -e "${k}.pgp" || ! -e "${k}.gpg" ]]; then echo "${k}.pgp"; else echo "${k}.gpg"; fi
}
backports_text() {
  printf '%s\n' \
    "# Written by tools/host-packages.sh at each run of setup's packages step:" \
    "# Debian's backports for this release, from which ${BP_PIN}" \
    "# lets apt take what tools/host-packages.txt names, and nothing else." \
    "Types: deb" "URIs: http://deb.debian.org/debian/" "Suites: ${codename}-backports" \
    "Components: main" "Signed-By: $(debian_keyring)"
}
pin_text() {
  local names=() s
  for s in "${backports[@]}"; do names+=("src:${s}"); done
  printf '%s\n' \
    "# Written by tools/host-packages.sh at each run of setup's packages step:" \
    "# the source packages tools/host-packages.txt takes from ${codename}-backports," \
    "# at 990, which every build of theirs newer than the release's wins." \
    "# The suite's NotAutomatic keeps the rest of it out of apt's reach." \
    "Package: ${names[*]}" "Pin: release n=${codename}-backports" "Pin-Priority: 990"
}

# Raspberry Pi's archive, which Raspberry Pi OS names in its own sources for
# the Pi's kernel and firmware. apt 3.0 refuses a key bound by SHA-1 from
# 2026-02-01 (/usr/share/apt/default-sequoia.config), and every keyring before
# 2025.1+rpt1 binds the archive's key so. apt then cannot fetch the newer
# keyring from the archive it no longer trusts, so the package is fetched once
# by its URL and SHA-256, after which apt keeps it current.
RPI_HOSTRE='archive\.raspberrypi\.(com|org)'
RPI_KEYRING=raspberrypi-archive-keyring
RPI_KEYRING_MIN=2025.1+rpt1
RPI_KEYRING_URL="https://archive.raspberrypi.com/debian/pool/main/r/${RPI_KEYRING}/${RPI_KEYRING}_${RPI_KEYRING_MIN}_all.deb"
RPI_KEYRING_SHA256=2e727149d7acb8cc7f604e66d0049161039c8aa1eaf1175e54f9e69d963d60e4
rpi_sources() {
  grep -lsE "^[^#]*${RPI_HOSTRE}" /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources
  return 0
}
# Succeeds while a source names the archive and its keyring is older than
# RPI_KEYRING_MIN, leaving the installed version in have.
rpi_keyring_old() {
  [[ -n "$(rpi_sources)" ]] || return 1
  pkg_state "${RPI_KEYRING}"
  [[ -z "${have}" ]] || ! dpkg --compare-versions "${have}" ge "${RPI_KEYRING_MIN}"
}

# The process holding apt's or dpkg's lock, as "PID (name)", or nothing. apt
# and dpkg lock by fcntl, which /proc/locks lists by the file's inode.
LOCK_WAIT=1800
apt_holder() {
  local f ino pid
  for f in /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock; do
    ino="$(stat -c %i "${f}" 2>/dev/null)" || continue
    pid="$(awk -v ino="${ino}" '$2 == "POSIX" { n = split($6, d, ":"); if (d[n] == ino && $5 > 0) { print $5; exit } }' /proc/locks 2>/dev/null)"
    [[ -n "${pid}" ]] || continue
    echo "${pid} ($(cat "/proc/${pid}/comm" 2>/dev/null || echo gone))"
    return 0
  done
  return 0
}
# Waits up to LOCK_WAIT seconds for another apt, as the daily update just
# after a boot runs, saying once what it waits on. One that has held the lock
# for over an hour, longer than the daily update takes, is not waited for.
wait_for_apt() {
  local who pid age cmd hours waited=0
  who="$(apt_holder)"
  [[ -n "${who}" ]] || return 0
  pid="${who%% *}"
  age="$(ps -o etimes= -p "${pid}" 2>/dev/null | tr -d ' ')"
  cmd="$(ps -o args= -p "${pid}" 2>/dev/null)"
  [[ -n "${cmd}" ]] && who="${pid} (${cmd})"
  if (( ${age:-0} > 3600 )); then
    hours=$((age / 3600))
    (( hours == 1 )) && hours="1 hour" || hours="${hours} hours"
    cat >&2 <<STUCK
Process ${who} has held apt's lock for ${hours}. The daily update
takes minutes, so this is an upgrade run by hand or one that is stuck, often
on a question with no terminal to answer it. Nothing was installed. See what
it is doing with:
  ps -o pid,stat,etime,args --ppid ${pid}
  sudo tail -n 30 /var/log/apt/term.log
Let it finish, or stop it with sudo kill ${pid} and finish what dpkg began
with sudo dpkg --configure -a. Then run this again.
STUCK
    return 1
  fi
  echo "Process ${who} holds apt's lock, as the daily update does just after a boot. Waiting for it to finish, for up to $((LOCK_WAIT / 60)) minutes."
  while [[ -n "${who}" ]]; do
    if (( waited >= LOCK_WAIT )); then
      echo "Process ${who} still holds apt's lock after $((LOCK_WAIT / 60)) minutes. See what it is doing with ps -fp ${who%% *}, then run this again." >&2
      return 1
    fi
    sleep 5
    waited=$((waited + 5))
    who="$(apt_holder)"
  done
  echo "apt's lock is free after ${waited} seconds."
}

# The packages dpkg left unpacked or half configured, as an install or an
# upgrade stopped part way leaves them.
dpkg_unfinished() {
  dpkg --audit 2>/dev/null | sed -n 's/^ \([^ ]\+\).*/\1/p' | sort -u | paste -sd ' '
}

# Every other file that names the repository on a line not commented out.
other_sources() {
  local f
  for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
    [[ -f "${f}" && "${f}" != "${SRCFILE}" ]] || continue
    grep -qsE "^[^#]*${HOSTRE}" "${f}" && echo "${f}"
  done
  return 0
}

# Docker's engine, from its own repository or Debian's.
docker_left() {
  local pkg st
  for pkg in docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin \
             docker-ce-rootless-extras docker.io docker-cli docker-compose containerd; do
    st="$(dpkg-query -W -f='${db:Status-Abbrev}' "${pkg}" 2>/dev/null)"
    [[ -n "${st}" && "${st:1:1}" != [nc] ]] && echo "${pkg}"
  done
  return 0
}

# Podman as the stacks run it, as root or as the account a rootless host's
# lib.sh names (tools/podman.sh), from Debian's packages throughout: podman
# info names the package behind each binary it runs, so a build under
# /usr/local, or a runtime or seccomp profile set in a containers.conf, shows
# where the floors above cannot see it. Root, as smoke runs it. The account's
# UID is lib.sh's STACK_UID where it sets one, as Renovate's VM does with no
# PUID in its .env, else .env's PUID.
engine_check() {
  # shellcheck disable=SC2034  # read by tools/podman.sh, sourced next
  local ROOT="${dir}" STACK_ROOTLESS=0 STACK_UID="" who=root rc=0 bin by err info rows=0 list="" i v
  local label want_name want_pkg name path pkg
  local -a found=()
  local failed=0
  fail_engine() { failed=$((failed + 1)); bad "$1"; }
  command -v podman >/dev/null || return 0
  grep -qE '^STACK_PROJECT=[^ ]+ STACK_ROOTLESS=1 ' "${dir}/scripts/lib.sh" 2>/dev/null && STACK_ROOTLESS=1
  # shellcheck disable=SC2034  # read by tools/podman.sh, sourced next
  STACK_UID="$(sed -n -E 's/^STACK_UID=([0-9]+)$/\1/p' "${dir}/scripts/lib.sh" 2>/dev/null | tail -n 1)"
  # shellcheck source=/dev/null
  source "${TOOLS}/podman.sh"
  owned_by() { dpkg-query -S "$1" 2>/dev/null | sed -n '1s/:.*//p'; }
  bin="$(command -v podman)"
  by="$(owned_by "$(readlink -f "${bin}")")"
  [[ "${by}" == podman ]] ||
    fail_engine "podman on PATH is ${bin}, which ${by:-no package} installed, not Debian's podman, so the stacks' scripts run it rather than /usr/bin/podman: remove it"
  err="$(mktemp)"
  if [[ "${STACK_ROOTLESS}" == 1 ]]; then
    if who="$(stack_account 2>"${err}")"; then
      info="$(as_account timeout 60 podman info --format json 2>"${err}")" || rc=$?
    else
      who="the stacks' account" rc=1
    fi
  else
    info="$(timeout 60 podman info --format json 2>"${err}")" || rc=$?
  fi
  if (( rc )) || [[ -z "${info}" ]]; then
    fail_engine "podman info failed as ${who} ($(grep -v 'level=warning' "${err}" | head -n 1 | cut -c1-200)), so which engine the stacks run is unchecked"
    rm -f -- "${err}"
    return 0
  fi
  rm -f -- "${err}"
  while IFS=$'\x1f' read -r label want_name want_pkg name path pkg; do
    rows=$((rows + 1))
    if [[ "${label}" == seccomp ]]; then
      by="$(owned_by "${path}")"
      if [[ "${name}" != True ]]; then
        fail_engine "Podman finds no seccomp in this kernel (podman info), so containers run without a syscall filter"
      elif [[ "${path}" == unconfined ]]; then
        fail_engine "containers run without a seccomp profile, as a containers.conf sets seccomp_profile = \"unconfined\" (podman info): take it out, and Podman applies containers-common's"
      elif [[ "${by}" != golang-github-containers-common ]]; then
        fail_engine "containers run with the seccomp profile ${path}, which ${by:-no package} installed, not containers-common, whose floor tools/host-packages.txt holds (podman info): take seccomp_profile out of the containers.conf that sets it"
      fi
      continue
    fi
    if [[ -n "${want_name}" && "${name}" != "${want_name}" ]]; then
      fail_engine "Podman's ${label} is ${name:-unset}, not ${want_name}, whose package tools/host-packages.txt holds at its floor (podman info): take the setting that names it out of the containers.conf that sets it"
    elif [[ "${pkg%%_*}" != "${want_pkg}" ]]; then
      by="no package installed"
      [[ -z "${pkg}" ]] || by="is ${pkg%%_*}'s, not ${want_pkg}'s"
      fail_engine "Podman runs its ${label} from ${path:-nowhere}, which ${by} (podman info), so ${want_pkg}'s floor in tools/host-packages.txt is not what runs: remove it, or the containers.conf setting that names it, and Podman runs Debian's"
    else
      v="${pkg#*_}"
      found+=("${want_pkg} ${v%_*}")
    fi
  done < <(ROOTLESS="${STACK_ROOTLESS}" python3 -I -c '
import json, os, sys
h = json.load(sys.stdin)["host"]
oci, net = h.get("ociRuntime") or {}, h.get("networkBackendInfo") or {}
dns, pasta, sec = net.get("dns") or {}, h.get("pasta") or {}, h.get("security") or {}
rows = [("OCI runtime", "crun", "crun", oci.get("name"), oci.get("path"), oci.get("package")),
        ("conmon", "", "conmon", "", (h.get("conmon") or {}).get("path"), (h.get("conmon") or {}).get("package")),
        ("network backend", "netavark", "netavark", h.get("networkBackend"), net.get("path"), net.get("package")),
        ("containers\x27 DNS", "", "aardvark-dns", "", dns.get("path"), dns.get("package"))]
if os.environ["ROOTLESS"] == "1":
    rows.append(("rootless network", "pasta", "passt", h.get("rootlessNetworkCmd"), pasta.get("executable"), pasta.get("package")))
rows.append(("seccomp", "", "", bool(sec.get("seccompEnabled")), sec.get("seccompProfilePath"), ""))
for r in rows:
    r = ["" if x == "Unknown" else "True" if x is True else str(x or "") for x in r]
    print("\x1f".join(x.replace("\x1f", " ").replace("\n", " ") for x in r))
' <<<"${info}" 2>/dev/null)
  if (( ! rows )); then
    fail_engine "podman info's report could not be read as ${who}, so which engine the stacks run is unchecked"
    return 0
  fi
  for i in "${!found[@]}"; do
    if (( i == 0 )); then list="${found[i]}"
    elif (( i == ${#found[@]} - 1 )); then list+=" and ${found[i]}"
    else list+=", ${found[i]}"
    fi
  done
  [[ -n "${list}" ]] && (( ! failed )) &&
    ok "Podman runs Debian's build throughout, as ${who} (podman info): ${list}, each from its package, and containers-common's seccomp profile"
  return 0
}

vendors=()
for e in "${entries[@]}"; do
  src="${e%%|*}"
  [[ "${src}" == debian || "${src}" == backports || "${src}" == go || " ${vendors[*]} " == *" ${src} "* ]] ||
    vendors+=("${src}")
done

if [[ "${mode}" == --check ]]; then
  ok()  { printf 'OK    %s\n' "$1"; }
  bad() { printf 'FAIL  %s\n' "$1"; }

  if [[ "${codename}" != "${RELEASE}" ]]; then
    bad "this host runs ${release_name:-a release /etc/os-release does not name}, and every floor in tools/host-packages.txt is a build of Debian 13 (${RELEASE}), so none is checked here: install the host again from nothing on Debian 13"
    exit 0
  fi

  if [[ -z "$(apt_holder)" ]]; then
    left="$(dpkg_unfinished)"
    [[ -z "${left}" ]] ||
      bad "dpkg left packages half done (${left}), as an install or upgrade stopped part way does: run sudo dpkg --configure -a, then sudo apt full-upgrade"
  fi

  for src in "${vendors[@]}"; do
    source_def "${src}"
    if [[ ! -e "${KEYRING}" ]]; then
      bad "${KEYRING}, ${LABEL}'s key, is missing: make packages installs it from tools/apt-keys/${src}.asc"
    elif ! cmp -s "${KEYS}/${src}.asc" "${KEYRING}"; then
      bad "${KEYRING} is not the key tools/apt-keys/${src}.asc holds, so apt checks ${LABEL} against another: make packages installs it"
    elif ! cmp -s <(source_text) "${SRCFILE}"; then
      bad "${SRCFILE} is not the source tools/host-packages.sh writes for ${LABEL}: make packages writes it"
    fi
    while IFS= read -r f; do
      bad "${f} names ${LABEL} as well as ${SRCFILE}: apt fails on one repository under two keys, and warns of one listed twice. Make packages moves it aside"
    done < <(other_sources)
  done

  if (( ${#backports[@]} )); then
    if ! cmp -s <(backports_text) "${BP_SOURCE}"; then
      bad "${BP_SOURCE} is not the source tools/host-packages.sh writes for Debian's backports, from which ${backports[*]} come: make packages writes it"
    elif ! cmp -s <(pin_text) "${BP_PIN}"; then
      bad "${BP_PIN} is not the pin tools/host-packages.sh writes, so apt does not take ${backports[*]} from ${codename}-backports: make packages writes it"
    fi
  elif [[ -e "${BP_SOURCE}" || -e "${BP_PIN}" ]]; then
    bad "${BP_SOURCE} or ${BP_PIN} is still here, and tools/host-packages.txt takes nothing from backports for ${host}: make packages takes them away"
  fi

  if rpi_keyring_old; then
    bad "${RPI_KEYRING} is ${have:-not installed}, older than ${RPI_KEYRING_MIN}, so apt refuses Raspberry Pi's archive, whose key it binds by SHA-1, and the Pi's kernel and firmware stop moving: make packages installs it"
  elif [[ -n "$(rpi_sources)" ]]; then
    ok "${RPI_KEYRING} at ${have}, whose key apt accepts for Raspberry Pi's archive"
  fi

  left="$(docker_left | paste -sd ' ')"
  [[ -z "${left}" ]] ||
    bad "Docker's engine is installed (${left}): the estate runs on Podman alone, on a clean Debian"

  floors=0
  for e in "${entries[@]}"; do
    IFS='|' read -r src pkg rel ver by mod <<<"${e}"
    if [[ "${src}" == go ]]; then
      have="$(go_version "${pkg}")"
      if [[ "${have}" == "${ver}" ]]; then
        ok "${pkg} at its pin, ${ver}, built from ${mod}"
      elif [[ -z "${have}" ]]; then
        bad "${pkg} is not in ${GO_BIN}, and tools/host-packages.txt pins it at ${ver}: make packages builds it from ${mod}"
      else
        bad "${pkg} is ${have}, and tools/host-packages.txt pins it at ${ver}: make packages builds it from ${mod}"
      fi
      continue
    fi
    pkg_state "${pkg}"
    if [[ "${rel}" == ge ]]; then
      if [[ -z "${have}" ]]; then
        bad "${pkg} is not installed, and tools/host-packages.txt asks for ${ver} or later: make packages installs it"
      elif ! dpkg --compare-versions "${have}" ge "${ver}"; then
        bad "${pkg} is ${have}, under its floor in tools/host-packages.txt, ${ver}: make packages upgrades it"
      else
        floors=$((floors + 1))
      fi
      continue
    fi
    how="make packages"
    [[ -z "${by}" ]] || how="setup's ${by} step"
    if [[ -z "${have}" ]]; then
      bad "${pkg} is not installed, and tools/host-packages.txt pins it at ${ver}: ${how} installs it"
    elif [[ "${have}" != "${ver}" ]]; then
      bad "${pkg} is ${have}, and tools/host-packages.txt pins it at ${ver}: ${how} moves it there"
    elif (( ! held )); then
      bad "${pkg} is at its pin, ${ver}, but not held there, so an upgrade by hand would move it: ${how} holds it"
    else
      ok "${pkg} at its pin, ${ver}, and held"
    fi
  done
  (( floors )) && ok "${floors} of Debian's packages at or above their floors in tools/host-packages.txt"
  [[ $EUID -ne 0 ]] || engine_check
  exit 0
fi

# --- apply ---------------------------------------------------------------------
[[ $EUID -eq 0 ]] || { echo "Run as root: apt and dpkg need it." >&2; exit 1; }
export DEBIAN_FRONTEND=noninteractive
[[ -n "${codename}" && -n "${arch}" ]] ||
  { echo "Neither /etc/os-release nor dpkg says which release and architecture this is." >&2; exit 1; }
if [[ "${codename}" != "${RELEASE}" ]]; then
  # What an earlier run wrote for this release would pin apt to its backports.
  for f in "${BP_SOURCE}" "${BP_PIN}"; do
    if grep -qs '^# Written by tools/host-packages.sh' "${f}"; then
      rm -f -- "${f:?}" && echo "Took away ${f}, which an earlier run wrote for ${codename}."
    fi
  done
  echo "This host runs ${release_name:-a release /etc/os-release does not name}." >&2
  echo "Every host in the estate runs Debian 13 (${RELEASE}), and each floor in" >&2
  echo "tools/host-packages.txt is one of its builds, so nothing here would meet them." >&2
  echo "Install the host again from nothing on Debian 13: on a Pi, Raspberry Pi" >&2
  echo "Imager's Raspberry Pi OS Lite (64-bit), under Raspberry Pi OS (other), and" >&2
  echo "not one of its Legacy images, which are Debian 12. Nothing was installed." >&2
  exit 1
fi
APT=(apt-get -y -q -o DPkg::Lock::Timeout=60
     -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

# Podman is never installed beside Docker: the host would have two engines,
# each filtering the other's traffic.
left="$(docker_left | paste -sd ' ')"
if [[ "${mode}" == apply && -n "${left}" ]]; then
  echo "Docker's engine is installed (${left}). The estate runs on Podman alone and" >&2
  echo "installs on a clean Debian 13: install this host again from nothing." >&2
  exit 1
fi

# Nothing is installed over an install or upgrade that stopped part way.
if [[ "${mode}" == apply ]]; then
  wait_for_apt || exit 1
  left="$(dpkg_unfinished)"
fi
if [[ "${mode}" == apply && -n "${left}" ]]; then
  cat >&2 <<UNFINISHED
dpkg left these packages unpacked or half configured, as an install or an
upgrade stopped part way leaves them: ${left}
Nothing was installed. Finish what dpkg began, then bring the rest level:
  sudo dpkg --configure -a
  sudo apt full-upgrade
Then run this again.
UNFINISHED
  exit 1
fi

need_update=0
for src in "${vendors[@]}"; do
  source_def "${src}"
  while IFS= read -r f; do
    if [[ "${f}" == /etc/apt/sources.list ]]; then
      echo "/etc/apt/sources.list names ${LABEL}, which ${SRCFILE} now holds under its own key," >&2
      echo "and apt refuses the two together: remove that line, then run this again." >&2
      exit 1
    fi
    if grep -qvE "${HOSTRE}" < <(sed 's/#.*//' "${f}" | grep -oE 'https?://[^][:space:]]+'); then
      echo "${f} names ${LABEL} and other repositories, and apt refuses ${LABEL} there beside" >&2
      echo "${SRCFILE} under another key: take its lines out of ${f}, then run this again." >&2
      exit 1
    fi
    install -d -m 0755 "${BACKUPS}"
    mv -f "${f}" "${BACKUPS}/${f##*/}.$(date +%Y%m%d%H%M%S)"
    echo "Moved ${f}, an earlier source for ${LABEL}, to ${BACKUPS}."
    need_update=1
  done < <(other_sources)
  if ! cmp -s "${KEYS}/${src}.asc" "${KEYRING}"; then
    install -d -m 0755 "${KEYRING%/*}"
    install -m 0644 -o root -g root "${KEYS}/${src}.asc" "${KEYRING}"
    echo "Installed ${KEYRING}, ${LABEL}'s key, from tools/apt-keys/${src}.asc."
    need_update=1
  fi
  if ! cmp -s <(source_text) "${SRCFILE}"; then
    tmp="$(mktemp /etc/apt/.selfhost-source.XXXXXX)"
    source_text >"${tmp}"
    chmod 0644 "${tmp}"
    mv -f "${tmp}" "${SRCFILE}"
    echo "Wrote ${SRCFILE}."
    need_update=1
  fi
done

# Debian's backports and their pin, while the list names a package from them
# for this host, and neither while it names none.
put_file() {
  local tmp
  tmp="$(mktemp "${1%/*}/.selfhost-apt.XXXXXX")"
  cat >"${tmp}"
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "$1"
  echo "Wrote $1."
}
if (( ${#backports[@]} )); then
  [[ -s "$(debian_keyring)" ]] ||
    { echo "$(debian_keyring), Debian's archive key, is missing: apt-get install debian-archive-keyring" >&2; exit 1; }
  if ! cmp -s <(backports_text) "${BP_SOURCE}"; then
    backports_text | put_file "${BP_SOURCE}"
    need_update=1
  fi
  if ! cmp -s <(pin_text) "${BP_PIN}"; then
    install -d -m 0755 "${BP_PIN%/*}"
    pin_text | put_file "${BP_PIN}"
    need_update=1
  fi
else
  for f in "${BP_SOURCE}" "${BP_PIN}"; do
    [[ -e "${f}" ]] || continue
    rm -f -- "${f}"
    echo "Took away ${f}: tools/host-packages.txt takes nothing from backports for ${host}."
    need_update=1
  done
fi

# Raspberry Pi's keyring, while the one installed binds the archive's key by
# SHA-1, from the package fetched by URL and checked by SHA-256.
if rpi_keyring_old; then
  command -v curl >/dev/null ||
    { echo "curl is missing, and ${RPI_KEYRING} ${RPI_KEYRING_MIN} is fetched with it: apt-get install curl, then run this again." >&2; exit 1; }
  echo "${RPI_KEYRING} is ${have:-not installed}, whose key apt refuses for Raspberry Pi's archive as bound by SHA-1. Installing ${RPI_KEYRING_MIN}."
  kdir="$(mktemp -d)"
  chmod 0755 "${kdir}"
  if ! curl -fsSL --retry 3 -o "${kdir}/keyring.deb" "${RPI_KEYRING_URL}"; then
    rm -rf -- "${kdir:?}"
    echo "Could not fetch ${RPI_KEYRING_URL}." >&2
    exit 1
  fi
  if [[ "$(sha256sum "${kdir}/keyring.deb" | cut -d' ' -f1)" != "${RPI_KEYRING_SHA256}" ]]; then
    rm -rf -- "${kdir:?}"
    echo "${RPI_KEYRING_URL} is not the package whose SHA-256 tools/host-packages.sh holds, so nothing was installed." >&2
    exit 1
  fi
  chmod 0644 "${kdir}/keyring.deb"
  wait_for_apt || exit 1
  rc=0
  "${APT[@]}" install "${kdir}/keyring.deb" || rc=$?
  rm -rf -- "${kdir:?}"
  (( rc == 0 )) || { echo "apt-get could not install ${RPI_KEYRING} ${RPI_KEYRING_MIN}. Its output above says why." >&2; exit 1; }
  need_update=1
fi

updated=0
update_lists() {
  (( updated )) && return 0
  updated=1
  local log
  wait_for_apt || exit 1
  log="$(mktemp)"
  echo "Fetching apt's package lists"
  if ! apt-get update -q -o DPkg::Lock::Timeout=60 >"${log}" 2>&1 || grep -qE '^(E|W):' "${log}"; then
    echo "apt-get update reported problems. Going on with what it could fetch:" >&2
    grep -E '^(E|W):' "${log}" | sed 's/^/  /' >&2
  fi
  rm -f "${log}"
}
(( need_update )) && update_lists
if [[ "${mode}" == --sources ]]; then
  echo "Sources: written, and nothing installed (--sources)."
  exit 0
fi

# Each Debian package missing or under its floor, and each vendor package not
# at its pin. A pin a package has moved past is refused before anything runs.
declare -A floor=()
debian_want=() vendor_want=() go_want=() moves=() newer=() hold=()
for e in "${entries[@]}"; do
  IFS='|' read -r src pkg rel ver by mod <<<"${e}"
  if [[ "${src}" == go ]]; then
    have="$(go_version "${pkg}")"
    [[ "${have}" == "${ver}" ]] && continue
    go_want+=("${mod}/cmd/${pkg}@${ver}")
    moves+=("${pkg} ${have:-(not built)} -> ${ver}")
    continue
  fi
  pkg_state "${pkg}"
  if [[ "${rel}" == ge ]]; then
    [[ -n "${have}" ]] && dpkg --compare-versions "${have}" ge "${ver}" && continue
    floor["${pkg}"]="${ver}"
    debian_want+=("${pkg}")
    moves+=("${pkg} ${have:-(not installed)} -> ${ver} or later")
    continue
  fi
  [[ -z "${by}" ]] || continue
  hold+=("${pkg}")
  [[ "${have}" == "${ver}" ]] && continue
  if [[ -n "${have}" ]] && dpkg --compare-versions "${have}" gt "${ver}"; then
    newer+=("${pkg}=${ver}")
    echo "${pkg} is ${have}, newer than its pin in tools/host-packages.txt, ${ver}." >&2
    continue
  fi
  vendor_want+=("${pkg}=${ver}")
  moves+=("${pkg} ${have:-(not installed)} -> ${ver}")
done
if (( ${#newer[@]} )); then
  cat >&2 <<NEWER
Nothing was installed. Move the pin, as Renovate proposes once the release is
in the repository, or take the host back to it:

  sudo apt-get install --allow-downgrades --allow-change-held-packages ${newer[*]}
NEWER
  exit 1
fi

# Lists that hold every version wanted, fetched again at most once.
missing_versions() {
  local pkg cand
  for pkg in "${debian_want[@]}"; do
    cand="$(apt-cache policy "${pkg}" 2>/dev/null | sed -n 's/^[[:space:]]*Candidate:[[:space:]]*//p')"
    if [[ -z "${cand}" || "${cand}" == "(none)" ]] || ! dpkg --compare-versions "${cand}" ge "${floor[${pkg}]}"; then
      echo "${pkg}, at ${floor[${pkg}]} or later (apt offers ${cand:-nothing})"
    fi
  done
  for pkg in "${vendor_want[@]}"; do
    apt-cache show "${pkg}" >/dev/null 2>&1 || echo "${pkg%%=*} ${pkg#*=}"
  done
}
if (( ${#debian_want[@]} + ${#vendor_want[@]} )); then
  gone="$(missing_versions)"
  if [[ -n "${gone}" ]] && (( ! updated )); then
    update_lists
    gone="$(missing_versions)"
  fi
  if [[ -n "${gone}" ]]; then
    echo "apt's sources offer none of these, so nothing was installed:" >&2
    sed 's/^/  /' <<<"${gone}" >&2
    echo "A pin its vendor has not published, or a source that did not update, says why." >&2
    exit 1
  fi
fi

(( ${#debian_want[@]} + ${#vendor_want[@]} )) && { wait_for_apt || exit 1; }
if (( ${#debian_want[@]} )); then
  echo "From the Debian archive and its backports: ${debian_want[*]}"
  # netavark's package enables a unit under firewalld, which no host runs, and
  # systemctl says so in two lines at each install or upgrade of it. apt hands
  # on dpkg's output in its own, so those two lines are dropped from it there.
  "${APT[@]}" install --no-install-recommends "${debian_want[@]}" |
    grep --line-buffered -vE "^(Created symlink '?/etc/systemd/system/firewalld\.service\.wants/netavark-firewalld-reload\.service|Unit [^ ]+/netavark-firewalld-reload\.service is added as a dependency to a non-existent unit firewalld\.service\.)"
  rc=${PIPESTATUS[0]}
  (( rc == 0 )) || { echo "apt-get could not install ${debian_want[*]}. Its output above says why." >&2; exit 1; }
fi

if (( ${#vendor_want[@]} )); then
  echo "From the vendors' repositories: ${vendor_want[*]}"
  rc=0
  "${APT[@]}" install --allow-change-held-packages "${vendor_want[@]}" || rc=$?
  (( rc == 0 )) || { echo "apt-get could not install ${vendor_want[*]}. Its output above says why." >&2; exit 1; }
fi
(( ${#hold[@]} )) && apt-mark hold "${hold[@]}" >/dev/null

if (( ${#go_want[@]} )); then
  echo "Built from source, in a container of Podman: ${go_want[*]}"
  go_build "${go_want[@]}" || { echo "Nothing built was installed in ${GO_BIN}." >&2; exit 1; }
fi

# What the list asks of this host, read back from dpkg, and from each built
# command's own --version.
short=()
for e in "${entries[@]}"; do
  IFS='|' read -r src pkg rel ver by mod <<<"${e}"
  [[ -z "${by}" ]] || continue
  if [[ "${src}" == go ]]; then
    have="$(go_version "${pkg}")"
    [[ "${have}" == "${ver}" ]] || short+=("${pkg} ${have:-not built}, wanted ${ver} from ${mod}")
    continue
  fi
  pkg_state "${pkg}"
  if [[ "${rel}" == ge ]]; then
    [[ -n "${have}" ]] && dpkg --compare-versions "${have}" ge "${ver}" && continue
  else
    [[ "${have}" == "${ver}" ]] && (( held )) && continue
  fi
  if [[ "${rel}" == ge ]]; then wanted=">=${ver}"; else wanted="=${ver}, held"; fi
  short+=("${pkg} ${have:-not installed}, wanted ${wanted}")
done
if (( ${#short[@]} )); then
  echo "Still not as tools/host-packages.txt asks:" >&2
  printf '  %s\n' "${short[@]}" >&2
  exit 1
fi
if (( ${#moves[@]} )); then
  echo "Moved:"
  printf '  %s\n' "${moves[@]}"
fi
pins=0 floors=0 built=0
for e in "${entries[@]}"; do
  IFS='|' read -r src pkg rel ver by mod <<<"${e}"
  [[ -n "${by}" ]] && continue
  if [[ "${src}" == go ]]; then built=$((built + 1))
  elif [[ "${rel}" == eq ]]; then pins=$((pins + 1))
  else floors=$((floors + 1)); fi
done
summary="Packages: ${pins} at their pins and held, ${floors} at or above their floors"
(( built )) && summary+=", ${built} built from source at their pins"
echo "${summary} (tools/host-packages.txt)."
