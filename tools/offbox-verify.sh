#!/usr/bin/env bash
# Reads back the newest copy a host's backup-push.sh sent off it, and checks
# it is still there and still the bytes that left: the size and SHA-256 the
# push recorded in its marker.
#
#   tools/offbox-verify.sh <dir>     gateway, media, apps or personal
#
# Run twice a month by each host's <host>-offbox-verify.timer, which its
# schedule.sh installs beside the push, and by make backup-verify in each
# directory. The push checks the size the remote reports just after its
# upload. This asks again weeks later and reads every byte, as only a restore
# otherwise would.
# An object expired by a lifecycle rule, replaced or truncated, and a key that
# can no longer read, fail here, not on the day the archive is needed.
#
# It cannot prove the copy decrypts. No host keeps the private key, so that
# drill is the operator's, on a machine that holds it, with the commands each
# directory's backup page gives.
#
# The copy is streamed through sha256sum, never written, so it needs no room
# and leaves nothing behind.
set -euo pipefail

dir="$(cd "${1:?usage: tools/offbox-verify.sh <dir>}" && pwd)"
host="$(basename "${dir}")"
[[ -f "${dir}/.env" ]] || { echo "No ${dir}/.env." >&2; exit 1; }
# The value .env gives a key, the last line's, as each host's load_env reads it.
env_value() { sed -n "s/^$1=//p" "${dir}/.env" | tail -n1; }

# The gateway's backup.sh defaults it. Each VM's validate.sh requires it.
dest="$(env_value BACKUP_DEST)"
dest="${dest:-/srv/backup/${host}}"
if [[ -z "$(env_value BACKUP_OFFBOX_REMOTE)" ]]; then
  echo "BACKUP_OFFBOX_REMOTE is unset in ${dir}/.env: nothing is pushed, so nothing can be read back." >&2
  exit 1
fi
command -v rclone >/dev/null || { echo "rclone is not installed: make packages installs it" >&2; exit 1; }
[[ -d "${dest}" ]] || { echo "No backup directory at ${dest}." >&2; exit 1; }

# The marker each push writes: beside its archive on a VM, in its
# generation's directory on the Pi. The newest by when it was written.
newest="$(find "${dest}" -mindepth 1 -maxdepth 2 -type f -regextype posix-extended \
  \( -regex '.*/[a-z]+-[0-9]{8}-[0-9]{6}\.tar\.gz\.pushed' -o -regex '.*/[0-9]{8}-[0-9]{6}/\.pushed-offbox' \) \
  -printf '%T@ %p\n' | sort -n | tail -n1)"
if [[ -z "${newest}" ]]; then
  echo "Nothing in ${dest} has been pushed yet, so there is nothing to read back."
  echo "make smoke fails while that is so. The push's next run makes the first copy."
  exit 0
fi
marker="${newest#* }"
field() { sed -n "s/^$1=//p" "${marker}" | tail -n1; }
remote="$(field remote)"
bytes="$(field bytes)"
sha="$(field sha256)"
pushed="$(field pushed)"

# The same rule the push holds its remote to, so a marker edited to carry a
# connection string puts no credential on rclone's command line.
name="${remote%%:*}"
if [[ "${remote}" != *:* || -z "${name}" || "${name}" == *[,=]* ]] ||
   [[ ! "${bytes}" =~ ^[0-9]+$ || ! "${sha}" =~ ^[0-9a-f]{64}$ ]]; then
  echo "${marker} is not as backup-push.sh writes one: no remote by name, or no size and checksum." >&2
  exit 1
fi

echo "Reading back ${remote}, pushed ${pushed:-at an unrecorded time}, ${bytes} bytes"
# rclone exits 3 for a missing object, and lists none. Either is a copy gone.
listed="$(rclone lsf --format s "${remote}" --contimeout 60s --timeout 5m | tr -d '[:space:]')" || listed=""
if [[ "${listed}" != "${bytes}" ]]; then
  echo "The remote lists ${listed:-nothing} for ${remote}, not the ${bytes} bytes pushed." >&2
  exit 1
fi
if ! got="$(rclone cat "${remote}" --contimeout 60s --timeout 10m | sha256sum | cut -d' ' -f1)"; then
  echo "Could not read ${remote} back: the key may no longer read, or the transfer failed." >&2
  exit 1
fi
if [[ "${got}" != "${sha}" ]]; then
  echo "${remote} reads back as sha256 ${got}, not the ${sha} pushed: it is not the copy that left." >&2
  exit 1
fi
echo "${remote} reads back whole: ${bytes} bytes, sha256 ${sha:0:16}..., as pushed."
echo "To prove it restores, on a machine that holds the private key: fetch it, age -d it, and drill it."
