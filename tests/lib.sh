# shellcheck shell=bash disable=SC2034  # ROOT, DEV and skipped are the test's
# What the tests here share: a run inside a throwaway Debian 13, how a case
# is counted and shown, and disks on loop devices. Sourced first thing by a
# test, never run, and it changes nothing until a function is called.
#
#   section TITLE            a heading
#   expect WHAT CMD [ARG...] one case, which holds if CMD succeeds. A failure
#                            shows what shown prints: the last 15 lines of
#                            $out, unless the test defines a shown of its own.
#                            last_shown is the $out the last failure showed
#   skip WHAT                a case this container cannot run
#   has TEXT PART            TEXT holds PART, byte for byte. lacks: it does not
#   finish                   the counts, then exits 1 if any case failed
#   overlay_env FILE FROM    FROM's KEY=value lines set over FILE's own
#
# For a test that runs again in a container, given --inside there:
#
#   needs_engine             sets engine, Podman or Docker, or exits 2
#   in_debian [OPTION...]    runs this test in Debian 13 with the engine's
#                            OPTIONs, the checkout at /tree and the caller's
#                            proxy, and exits as it did
#   apt_ready                inside: Debian's lists, no service started by a
#                            package
#   apt_get WHAT ARG...      inside: installs what ARGs name, WHAT for short.
#                            Each exits 2 when Debian's archive does not answer
#   loop_begin               inside: /disks, udev's stand-in and FSTAB0, the
#                            /etc/fstab a new VM has. loop_end detaches every
#                            disk, for the test's EXIT trap
#   loop_disk NAME SIZE      a sparse disk that scans its partitions, in DEV
#   loop_undisk [LINK...]    detaches DEV, and forgets its files, its LINKs and
#                            what /etc/fstab gained
#   pci SLOT CLASS VENDOR [DRIVER]
#                            inside: a PCI device under /fake/sys

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
passed=0
failed=0
skipped=0
last_shown=""

section() { printf '\n== %s\n' "$1"; }
shown() { tail -n 15 <<<"${out}"; }
expect() {
  local what="$1"
  shift
  if "$@"; then
    passed=$((passed + 1)); printf 'PASS  %s\n' "${what}"
  else
    failed=$((failed + 1)); printf 'FAIL  %s\n' "${what}"
    [[ -z "${out:-}" ]] || shown | sed 's/^/      | /'
    last_shown="${out:-}"
  fi
}
skip() { skipped=$((skipped + 1)); printf 'SKIP  %s\n' "$1"; }
has() { grep -qF -- "$2" <<<"$1"; }
lacks() { ! grep -qF -- "$2" <<<"$1"; }
finish() {
  printf '\n%d passed, %d failed, %d skipped\n' "${passed}" "${failed}" "${skipped}"
  exit "$(( failed > 0 ))"
}

overlay_env() {
  local line key
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ "${line}" =~ ^([A-Za-z_][A-Za-z0-9_]*)= ]] || continue
    key="${BASH_REMATCH[1]}"
    sed -i "/^${key}=/d" "$1"
    printf '%s\n' "${line}" >>"$1"
  done <"$2"
}

needs_engine() {
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
}
in_debian() {
  local image="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"
  needs_engine
  "${engine}" run --rm -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY -e http_proxy -e https_proxy -e no_proxy \
    -v "${ROOT}:/tree:ro" "$@" "${image}" bash "/tree/tests/${0##*/}" --inside
  exit $?
}

apt_ready() {
  export DEBIAN_FRONTEND=noninteractive
  printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
  chmod 0755 /usr/sbin/policy-rc.d
  apt-get update -qq >/dev/null 2>&1 || { echo "apt-get update failed: is Debian's archive reachable?"; exit 2; }
}
apt_get() {
  local what="$1"
  shift
  apt-get install -y -qq --no-install-recommends "$@" >/dev/null 2>&1 ||
    { echo "apt-get could not install ${what}"; exit 2; }
}

# udev's part in a container: a node for each partition the kernel shows on
# a loop device, made again each time, since a partition's minor is handed
# out afresh.
loop_begin() {
  LOOPS=()
  FSTAB0='# UNCONFIGURED FSTAB FOR BASE SYSTEM'
  mkdir -p /disks
  cat >/usr/local/bin/udevadm <<'STUB'
#!/bin/bash
for p in /sys/class/block/loop*p*; do
  [[ -e "${p}/dev" ]] || continue
  n="/dev/${p##*/}"
  rm -f "${n}"
  mknod "${n}" b $(tr ':' ' ' <"${p}/dev")
done
STUB
  chmod 0755 /usr/local/bin/udevadm
}
loop_end() {
  local l
  for l in "${LOOPS[@]}"; do losetup -d "${l}" 2>/dev/null; done
}
loop_disk() {
  local f="/disks/$1.img"
  truncate -s "$2" "${f}"
  DEV="$(losetup -f)"
  [[ -b "${DEV}" ]] || mknod "${DEV}" b 7 "${DEV#/dev/loop}"
  losetup -P "${DEV}" "${f}" || { echo "losetup could not attach ${f}"; exit 2; }
  LOOPS+=("${DEV}")
  udevadm settle
}
loop_undisk() {
  losetup -d "${DEV}"
  rm -f /run/blkid/blkid.tab "${DEV}"p[0-9]* "$@"
  rm -f /disks/*.img
  printf '%s\n' "${FSTAB0}" >/etc/fstab
}

pci() {
  local d="/fake/sys/bus/pci/devices/$1"
  mkdir -p "${d}"
  echo "$2" >"${d}/class"
  echo "$3" >"${d}/vendor"
  [[ -z "${4:-}" ]] || ln -sfn "../../../bus/pci/drivers/$4" "${d}/driver"
}
