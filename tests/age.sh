#!/usr/bin/env bash
# age as the hosts build and use it. tools/go/Containerfile builds age and
# age-keygen at the pin tools/host-packages.txt gives, as the packages step
# and tests/sandbox.sh build do. A key from that age-keygen is post-quantum,
# an archive encrypted to its recipient opens again, and
# tools/age_recipient.py takes the recipient and refuses every other kind.
# tools/host-packages.sh --check, in a Debian 13 container, reports age on a
# VM and age-keygen on the Pi missing, at another version and at their pin.
# Without --check it goes on past an age-keygen that cannot be built, and past
# no other. Last, tests/age-key.sh runs the Pi's make age-key on the two
# commands built.
# Each case states what it expects, and the run exits 1 if any does not hold.
# Run it when age's pin, tools/go/Containerfile, how tools/host-packages.sh
# builds or the recipient check changes (the estate's AGENTS.md, section 1).
#
#   tests/age.sh             needs Podman, and Debian's archive and Go's
#                            module proxy
#   tests/age.sh --ca FILE   and trusts FILE's certificate in the build, where
#                            a proxy on the way to Go's module proxy signs its
#                            own
#
# The build runs on the host's network, as on a host, so that a proxy the
# caller's environment names is reachable.
set -uo pipefail

ca=()
case "${1:-}" in
  "") ;;
  --ca) [[ -f "${2:-}" ]] || { echo "--ca needs a certificate's file." >&2; exit 2; }
    ca=(-v "$(realpath "$2"):/etc/pki/tls/certs/estate-build-ca.pem:ro") ;;
  *) echo "usage: $0 [--ca FILE]" >&2; exit 2 ;;
esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONTAINERFILE="${ROOT}/tools/go/Containerfile"
IMAGE="$(sed -n 's/^FROM \([^ ]*\) AS build$/\1/p' "${CONTAINERFILE}")"
command -v podman >/dev/null || { echo "Podman is not installed here." >&2; exit 2; }
[[ -n "${IMAGE}" ]] || { echo "${CONTAINERFILE} names no build stage." >&2; exit 2; }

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
    [[ -z "${out:-}" ]] || tail -n 15 <<<"${out}" | sed 's/^/      | /'
  fi
}
has() { grep -qF -- "$2" <<<"$1"; }
lacks() { ! grep -qF -- "$2" <<<"$1"; }
both_said() { has "${out}" "$1" && has "${out}" "$2"; }
taken() { out="$(printf '%s\n' "$1" | python3 -I "${ROOT}/tools/age_recipient.py")"; }
refused() { ! taken "$1" && has "${out}" "$2"; }

work="$(mktemp -d)"
iid="${work}/iid"
had=1
podman image exists "${IMAGE}" || had=0
cleanup() {
  [[ -s "${iid}" ]] && podman rmi -f "$(cat "${iid}")" >/dev/null 2>&1
  (( had )) || podman rmi -f "${IMAGE}" >/dev/null 2>&1
  rm -rf -- "${work:?}"
}
trap cleanup EXIT

read -r pkg ver mod < <(awk '$1 == "go" && $2 == "age" { for (i = 5; i <= NF; i++) if ($i ~ /^mod=/) print $2, substr($3, 2), substr($i, 5) }' \
  "${ROOT}/tools/host-packages.txt")
[[ -n "${mod:-}" ]] || { echo "tools/host-packages.txt has no go line for age." >&2; exit 2; }

section "1. the build"
start=${SECONDS}
out="$(podman build --network host --layers=false --iidfile "${iid}" "${ca[@]}" \
  --build-arg "GO_PACKAGES=${mod}/cmd/${pkg}@${ver} ${mod}/cmd/age-keygen@${ver}" \
  -f "${CONTAINERFILE}" -o "type=local,dest=${work}/bin" "${ROOT}/tools/go" 2>&1)"
expect "tools/go/Containerfile built ${mod} at ${ver}" test -x "${work}/bin/age" -a -x "${work}/bin/age-keygen"
echo "the build took $(( SECONDS - start )) seconds"
out=""
[[ -x "${work}/bin/age" ]] || { printf '\n%d passed, %d failed\n' "${passed}" "${failed}"; exit 1; }
expect "... nothing but the two commands in its result" test "$(find "${work}/bin" -mindepth 1 | wc -l)" = 2
static() {
  python3 -I - "$1" <<'PY'
import struct, sys
f = open(sys.argv[1], "rb").read()
assert f[:4] == b"\x7fELF" and f[4] == 2
phoff, = struct.unpack_from("<Q", f, 32)
size, count = struct.unpack_from("<HH", f, 54)
sys.exit(any(struct.unpack_from("<I", f, phoff + i * size)[0] == 3 for i in range(count)))
PY
}
both_static() { static "$1" && static "$2"; }
expect "... each static, with no interpreter to load it" both_static "${work}/bin/age" "${work}/bin/age-keygen"
out="$("${work}/bin/age" --version)"
expect "... age saying ${ver}, as host-packages.sh reads it" test "${out}" = "${ver}"

section "2. a key, and an archive to it"
out="$("${work}/bin/age-keygen" -o "${work}/key.txt" 2>&1)"
pq="$(sed -n 's/^Public key: //p' <<<"${out}")"
expect "age-keygen makes a post-quantum key by default" test "${pq:0:7}" = age1pq1
expect "... of 1959 characters, as tools/age_recipient.py holds it" test "${#pq}" = 1959
expect "... which tools/age_recipient.py takes" taken "${pq}"
head -c 65536 /dev/urandom >"${work}/archive"
"${work}/bin/age" -r "${pq}" -o "${work}/archive.age" "${work}/archive"
out="$(head -c 4096 "${work}/archive.age" | LC_ALL=C awk '/^--- /{exit} {print}')"
expect "the archive's header has one stanza, ML-KEM-768 with X25519" \
  test "$(grep -c '^-> ' <<<"${out}")" = 1 -a "$(grep -o '^-> [a-z0-9]*' <<<"${out}")" = "-> mlkem768x25519"
expect "... and opens again with the key" bash -c '"$1" -d -i "$2" "$3" | cmp -s - "$4"' _ \
  "${work}/bin/age" "${work}/key.txt" "${work}/archive.age" "${work}/archive"

section "3. what tools/age_recipient.py refuses"
x25519=age1ej70ugnd64m254rfzmexnlz52epe4smf2n65fn0h6j2ltg05f49qfk9g0d
expect "an X25519 recipient, naming age-keygen's -pq" refused "${x25519}" "is an X25519 recipient"
swap=q
[[ "${pq:40:1}" == q ]] && swap=p
expect "a post-quantum one with a character changed" refused "${pq:0:40}${swap}${pq:41}" "a character is wrong or missing"
expect "... and one with its last character gone" refused "${pq%?}" "a character is wrong or missing"
expect "the private key's line" refused "AGE-SECRET-KEY-PQ-1QQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQ" "is a private key"
plugin="$(python3 -I - <<'PY'
C = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
G = (0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3)
def polymod(values):
    chk = 1
    for v in values:
        top, chk = chk >> 25, (chk & 0x1FFFFFF) << 5 ^ v
        for i, g in enumerate(G):
            chk ^= g if (top >> i) & 1 else 0
    return chk
hrp, data = "age1yubikey", [i % 32 for i in range(53)]
pm = polymod([ord(c) >> 5 for c in hrp] + [0] + [ord(c) & 31 for c in hrp] + data + [0] * 6) ^ 1
print(hrp + "1" + "".join(C[d] for d in data + [(pm >> 5 * (5 - i)) & 31 for i in range(6)]))
PY
)"
expect "a plugin's recipient, by its name" refused "${plugin}" "is a plugin's recipient (age1yubikey)"
expect "one with a carriage return after it, as Windows ends a line" refused "${pq}"$'\r' "a character is wrong or missing"
out="$(python3 -I "${ROOT}/tools/age_recipient.py" "${pq}" 2>&1 </dev/null)"
expect "an argument, which the process list would show" has "${out}" "the recipient on standard input"

section "4. tools/host-packages.sh --check, in Debian 13"
mkdir "${work}/host" "${work}/old"
: >"${work}/host/.env"
printf '#!/bin/sh\necho v1.3.0\n' >"${work}/old/age"
chmod 755 "${work}/old/age"
check() {
  local host="$1"
  shift
  podman run --rm --network none --user 65534:65534 -v "${ROOT}/tools:/tools:ro" -v "${work}/host:/x/${host}:ro" "$@" \
    "${IMAGE}" bash /tools/host-packages.sh "/x/${host}" --check 2>&1 | grep -E '\bage\b'
}
out="$(check media)"
expect "age missing: FAIL, naming make packages and the module" \
  has "${out}" "FAIL  age is not in /usr/local/bin, and tools/host-packages.txt pins it at ${ver}: make packages builds it from ${mod}"
out="$(check media -v "${work}/old/age:/usr/local/bin/age:ro")"
expect "age at another version: FAIL, naming both" \
  has "${out}" "FAIL  age is v1.3.0, and tools/host-packages.txt pins it at ${ver}: make packages builds it from ${mod}"
out="$(check media -v "${work}/bin/age:/usr/local/bin/age:ro")"
expect "the build in /usr/local/bin: OK, at its pin" has "${out}" "OK    age at its pin, ${ver}, built from ${mod}"
expect "... and no age-keygen asked of a VM" lacks "${out}" age-keygen
out="$(check gateway -v "${work}/bin/age:/usr/local/bin/age:ro")"
expect "the Pi without age-keygen: FAIL, naming make packages" \
  has "${out}" "FAIL  age-keygen is not in /usr/local/bin, and tools/host-packages.txt pins it at ${ver}: make packages builds it from ${mod}"
out="$(check gateway -v "${work}/bin/age:/usr/local/bin/age:ro" -v "${work}/bin/age-keygen:/usr/local/bin/age-keygen:ro")"
expect "... and with it: OK, at age's own pin" has "${out}" "OK    age-keygen at its pin, ${ver}, built from ${mod}"

section "5. a build that a registry refuses, in Debian 13"
# The two go lines alone, so that nothing is asked of apt, and a podman that
# answers as Docker Hub's limit is met.
grep '^go ' "${ROOT}/tools/host-packages.txt" >"${work}/go.txt"
printf '#!/bin/sh\n[ "$1" = build ] || exit 1\necho "toomanyrequests: planted" >&2\nexit 125\n' >"${work}/podman"
printf '#!/bin/sh\n[ "$1" = build ] || exit 1\nkill -INT 0\nsleep 1\nexit 1\n' >"${work}/podman-stopped"
chmod 755 "${work}/podman" "${work}/podman-stopped"
packages() {
  local stand="$1"
  shift
  out="$(podman run --rm --network none -v "${ROOT}/tools:/tools:ro" -v "${work}/go.txt:/tools/host-packages.txt:ro" \
    -v "${work}/host:/x/gateway:ro" -v "${work}/${stand}:/usr/local/bin/podman:ro" "$@" \
    "${IMAGE}" setsid -w bash /tools/host-packages.sh /x/gateway 2>&1)"
  rc=$?
}
packages podman -v "${work}/bin/age:/usr/local/bin/age:ro"
expect "with age at its pin, age-keygen alone is gone on without" test "${rc}" = 0
expect "... and it says so, with the registry's words and what builds it" both_said \
  "toomanyrequests: planted" "Going on without age-keygen, which make age-key alone needs. make packages builds it."
expect "... and names nothing as moved" lacks "${out}" "Moved:"
expect "... and counts age alone as built" has "${out}" ", 1 built from source at their pins"
packages podman
expect "with age missing too, it fails" test "${rc}" = 1
expect "... having gone on without nothing" lacks "${out}" "Going on without"
packages podman-stopped -v "${work}/bin/age:/usr/local/bin/age:ro"
expect "Ctrl-C at that build ends the run with 130" test "${rc}" = 130
expect "... and goes on with nothing" lacks "${out}" "Going on without"

section "6. make age-key, on the two commands built"
out=""
expect "tests/age-key.sh passes" "${ROOT}/tests/age-key.sh" "${work}/bin"

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
(( failed == 0 ))
