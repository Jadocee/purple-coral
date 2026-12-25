# shellcheck shell=bash
# Copies each new backup off its host, encrypted, for every directory's
# scripts/backup-push.sh. Sourced as that script's last line, never executed,
# with the arguments it was given, once it has sourced its lib.sh, read .env
# and set
#
#   HOLDS     what a backup holds, in lines, printed when .env names no
#             recipient to encrypt it to
#   KEY_PAGE  the page that says what the remote's key may do
#
# The gateway, whose backups are directories, also sets LOCK_DIR and defines
# backups(), which prints each finished backup, newest first and NUL-ended.
# A backup that is a file is marked beside it, <name>.pushed, and one that is
# a directory inside it, .pushed-offbox, so either mark goes with its backup
# when backup.sh prunes it, and ls -a over BACKUP_DEST shows which left the
# host. offbox-verify.sh reads both.
#
# It is a unit of its own rather than a step at the end of backup.sh, for
# three reasons that all bite:
#
#   - A failed push inside backup.sh fails the backup's unit, and alert.sh
#     would then report it failed with a newest backup 0h old, a contradiction
#     to untangle before anyone can act. As separate units the two failures
#     say different things: the backup exists, the copy off the host did not
#     happen.
#   - backup.sh's trap deletes the staging directory. A push inside its reach
#     turns a network blip into a discarded backup.
#   - A push placed before the retention prune would skip it on failure, so a
#     bad night would also stop the pruning, and fill the disk.
#
# It never retargets BACKUP_DEST at a mounted remote. Writing the backup
# straight to the network means a link that drops mid-run leaves no local copy
# at all, and the drill then has nothing to verify.

DEST="${BACKUP_DEST:?BACKUP_DEST must be set in .env}"
LOCK_DIR="${LOCK_DIR:-/run/selfhost-${STACK_PROJECT:?}}"
FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --force) FORCE=1 ;;
    -h|--help) sed -n '2,5p' "$0" | sed 's/^# \?//'; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
  shift
done

declare -F backups >/dev/null ||
  backups() { find "${DEST}" -mindepth 1 -maxdepth 1 -type f -name "${STACK_ARCHIVE}" -print0 | sort -rz; }

mark_of() {
  if [[ -d "$1" ]]; then echo "$1/.pushed-offbox"; else echo "$1.pushed"; fi
}

# With the remote unset, schedule.sh installs neither the unit nor its timer
# and removes both if they were there. Reaching this with nothing configured
# is therefore a mistake, and it says so rather than exiting 0 having copied
# nothing: an off-box backup that silently does nothing is indistinguishable
# from one that works right up until the day the disk dies.
if [[ -z "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
  echo "BACKUP_OFFBOX_REMOTE is unset: there is nowhere to push to." >&2
  exit 1
fi

# Third-party storage is not a place this will put a backup in the clear, so
# the recipient is required here, though optional for the copies on the host.
if [[ -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  echo "BACKUP_OFFBOX_REMOTE is set but BACKUP_AGE_RECIPIENT is not." >&2
  printf '%s\n' "${HOLDS[@]}" >&2
  echo "Refusing to push it in the clear. The gateway's make age-key sets BACKUP_AGE_RECIPIENT." >&2
  exit 1
fi

for tool in rclone age; do
  command -v "${tool}" >/dev/null ||
    { echo "${tool} is not installed: make packages installs it" >&2; exit 1; }
done

# A named remote and a path, never a connection string. ':s3,...,secret_...=...:b'
# or 'b2,key=...:bucket' carries the credential in the value, and from there into
# rclone's argv for the length of the upload, where any local account reads it
# in /proc, into this unit's journal, and into the marker below. In root's
# rclone.conf it reaches none of them. The value is not repeated here for the
# same reason.
REMOTE_NAME="${BACKUP_OFFBOX_REMOTE%%:*}"
if [[ "${BACKUP_OFFBOX_REMOTE}" != *:* || -z "${REMOTE_NAME}" || "${REMOTE_NAME}" == *[,=]* ]]; then
  echo "BACKUP_OFFBOX_REMOTE must be a named rclone remote and a path, such as b2:house-backups/${STACK_PROJECT}." >&2
  echo "An inline connection string or ',key=value' override puts the credential on rclone's" >&2
  echo "command line and in the journal. Configure the remote with: sudo rclone config" >&2
  exit 1
fi

[[ -d "${DEST}" ]] || { echo "No backup directory at ${DEST}." >&2; exit 1; }

# One push at a time: two write the same staging file. So a staging file that
# exists while this holds the lock was left by a push killed outright. Its own
# lock, not backup.sh's: a long upload never makes a backup or a drill wait.
# Under /run, at 0700, where only root can make anything.
install -d -m 0700 "${LOCK_DIR}" 2>/dev/null ||
  { echo "Cannot create ${LOCK_DIR} as $(id -un): run with sudo (make backup-push does)." >&2; exit 1; }
exec 9>"${LOCK_DIR}/push.lock"
flock -n 9 || { echo "Another push is running. Try again once it has finished." >&2; exit 1; }
find "${DEST}" -mindepth 1 -maxdepth 1 -type f -name '.push-*.age' -delete

# A backup still running, a late night's or a slow one, would leave its
# archive to tomorrow's push, so this waits for the backup's lock to be free,
# up to an hour, and lets go of it at once: it holds nothing a backup or a
# drill could wait on while it uploads.
exec 8>"${LOCK_DIR}/backup.lock"
if ! flock -s -n 8; then
  echo "A backup, a drill or a restore holds ${LOCK_DIR}/backup.lock. Waiting up to 60 minutes for it to finish."
  flock -s -w 3600 8 ||
    echo "It is still held after 60 minutes. Pushing what was finished before it."
fi
exec 8>&-

# Only finished backups: a .partial, a staging directory or a file of the
# operator's is never the newest.
mapfile -d '' all < <(backups)
NEWEST="${all[0]:-}"
[[ -n "${NEWEST}" ]] || { echo "No backup found under ${DEST} to push." >&2; exit 1; }

# A typo in the remote's name otherwise only shows up as a transfer failure
# several minutes in. Captured, not piped into grep -q: under pipefail grep
# exits at the first match, rclone takes SIGPIPE, and the pipeline reports
# failure, so a remote that DOES exist would read as missing.
remotes="$(rclone listremotes)"
if ! grep -qx -- "${REMOTE_NAME}:" <<<"${remotes}"; then
  echo "rclone has no remote named '${REMOTE_NAME}'." >&2
  echo "Configure it as the same user this runs as: sudo rclone config" >&2
  echo "Known remotes: ${remotes//$'\n'/ }" >&2
  exit 1
fi

# Asked of the remote, not assumed: a probe is written beside the backups and
# this credential tries to delete it for good. --b2-hard-delete, because B2's
# default is to hide, which any key that can write may do and which keeps the
# version. Whether the key can destroy one is the question. The probe must
# still be listed afterwards.
#
# A new name every run. rclone 1.60.1's hard delete removes the newest version
# alone (backend/b2/b2.go, Remove and deleteByID), and an upload to a name
# already there adds a version beside the old ones. Under one fixed name, the
# probe a scoped key could not delete on its first night stood in for every
# probe after it: a key that could delete removed its own write, the older
# version became current, and the check passed for good (observed against a
# versioned B2 stand-in). Each run therefore leaves one probe of a few bytes,
# which the bucket's lifecycle rules can expire.
#
# What it asks: on B2, b2_delete_file_version, which needs deleteFiles. On S3,
# a DeleteObject with no version id (backend/s3/s3.go, Remove). B2's
# writeBuckets, which could set a lifecycle rule that deletes on the key's
# behalf, and S3's DeleteObjectVersion are not exercised. KEY_PAGE names each,
# and the message below claims no more than the probe.
#
# Every S3 write here passes S3_WRITE. --s3-no-check-bucket: without it rclone
# 1.60.1 asks S3 to create the bucket before its first write to one it has not
# yet seen (backend/s3/s3.go, makeBucket), a key scoped as KEY_PAGE says is
# refused, and the push stops there (observed against a MinIO stand-in).
# --s3-acl bucket-owner-full-control: rclone 1.60.1 sends every upload with a
# canned ACL, private when none is set (backend/s3/s3.go, NewFs). A bucket with
# ACLs disabled, AWS's default for a new one, refuses any ACL but this one,
# and where ACLs are on the key may set this one alone. Without it every
# upload was refused (observed against a SeaweedFS stand-in). A B2 remote
# ignores both, as an S3 one ignores --b2-hard-delete.
S3_WRITE=(--s3-no-check-bucket --s3-acl bucket-owner-full-control)
probe_delete() {
  local probe probe_rc=0 probe_left
  probe="${BACKUP_OFFBOX_REMOTE%/}/.${STACK_PROJECT}-delete-probe-$(date -u +%Y%m%dT%H%M%S%N)"
  if ! date -Is | rclone rcat "${probe}" "${S3_WRITE[@]}" --contimeout 60s --timeout 5m; then
    echo "Could not write ${probe}, so whether this credential can delete is unknown." >&2
    return 1
  fi
  rclone deletefile --b2-hard-delete "${probe}" --contimeout 60s --timeout 5m >/dev/null 2>&1 || true
  # rclone lists a missing object as a missing directory: exit 3, or nothing.
  probe_left="$(rclone lsf "${probe}" --contimeout 60s --timeout 5m 2>/dev/null)" || probe_rc=$?
  if [[ ${probe_rc} -eq 0 && -n "${probe_left}" ]]; then
    echo "This credential could not delete the probe it wrote."
  elif [[ ${probe_rc} -eq 0 || ${probe_rc} -eq 3 ]]; then
    echo "This credential deleted the probe it had just written, so root on this host, once" >&2
    echo "compromised, could delete every off-box copy the same way. Give rclone a key that" >&2
    echo "can write and list but not delete (${KEY_PAGE})." >&2
    return 1
  else
    echo "Could not tell whether the probe survived its deletion (rclone exit ${probe_rc})." >&2
    return 1
  fi
}

# Every backup newer than the newest pushed goes, oldest first, not the newest
# alone. After a night the host was off, this timer and the backup's each
# catch up after a random delay of their own (RandomizedDelaySec=, which
# systemd.timer(5) applies to a catch-up too), so the push may run before the
# day's backup and find yesterday's already pushed. Sending only the newest,
# the next night's push would then pass the day's backup over for good, as it
# would one whose push failed. Oldest first, so the newest pushed always marks
# where the next run starts. With none pushed yet, the newest alone: the first
# push after the remote is set up sends one, not BACKUP_KEEP of them.
todo=()
for backup in "${all[@]}"; do
  [[ -f "$(mark_of "${backup}")" ]] && break
  todo=("${backup}" "${todo[@]}")
done
(( ${#todo[@]} < ${#all[@]} )) || todo=("${NEWEST}")

# With nothing new, the remote is probed all the same: a re-run after a
# failed probe, or a night with no new backup, otherwise succeeded without
# asking, and its success cleared the alert's count of failures.
if (( ${#todo[@]} == 0 )); then
  if (( FORCE == 0 )); then
    echo "$(basename "${NEWEST}") has already been pushed:"
    sed 's/^/    /' "$(mark_of "${NEWEST}")"
    echo "Re-send it with --force."
    probe_delete
    exit 0
  fi
  todo=("${NEWEST}")
fi

STAGE=""
trap '[[ -z "${STAGE}" ]] || rm -f "${STAGE}"' EXIT
for backup in "${todo[@]}"; do
  NAME="$(basename "${backup}")"
  MARKER="$(mark_of "${backup}")"
  SEALED="${NAME}.age"
  [[ ! -d "${backup}" ]] || SEALED="${NAME}.tar.age"
  TARGET="${BACKUP_OFFBOX_REMOTE%/}/${SEALED}"
  # Staged with a leading dot, so no pattern takes a half-written encryption
  # for a backup, and the sweep above finds one a killed push left.
  STAGE="${DEST}/.push-${SEALED}"

  # Cleared before the attempt, not after it. --force exists for "I do not
  # trust what is up there", so a forced push that then fails must not leave a
  # marker behind claiming the backup is safely off the host.
  rm -f "${MARKER}"

  echo "Encrypting ${NAME} to ${BACKUP_AGE_RECIPIENT}"
  # What is inside is already compressed, so this only wraps it. age is
  # public-key: the private half is not on this host, so a compromise of it
  # cannot read back what it pushed.
  if [[ -d "${backup}" ]]; then
    tar cf - -C "${DEST}" "${NAME}" | age -r "${BACKUP_AGE_RECIPIENT}" -o "${STAGE}"
  else
    age -r "${BACKUP_AGE_RECIPIENT}" -o "${STAGE}" "${backup}"
  fi
  chmod 600 "${STAGE}"
  bytes="$(stat -c %s "${STAGE}")"
  sha="$(sha256sum "${STAGE}" | cut -d' ' -f1)"

  echo "Uploading ${bytes} bytes to ${TARGET}"
  # copyto, never sync. sync makes the remote mirror this host, which means a
  # wrong host deletes every off-box copy: the one thing an off-box copy
  # exists to survive. That stops this script deleting anything, and nothing
  # more: root on a compromised host reads the same rclone.conf. What keeps
  # the copies is a credential that cannot delete, with retention set on the
  # far side by another one. The probe after the uploads asks the remote
  # whether that is so.
  rclone copyto "${STAGE}" "${TARGET}" "${S3_WRITE[@]}" \
    --retries 3 --low-level-retries 10 --contimeout 60s --timeout 10m \
    --stats-one-line --stats 5m

  # rclone verifies the transfer hash on backends that expose one, but not on
  # all of them, so the object is looked at again afterwards. A push that
  # reports success and left nothing there is the failure this whole script
  # exists to prevent, and it must be able to fail. An older backup that fails
  # here stops the run before the newer ones, and leaves its marker unwritten,
  # so the next run starts from it again. The || is not decoration: rclone
  # exits 3 on a missing object, which under set -e would abort here with
  # rclone's message and never reach the comparison below.
  remote_bytes="$(rclone lsf --format s "${TARGET}" | tr -d '[:space:]')" || remote_bytes=""
  if [[ "${remote_bytes}" != "${bytes}" ]]; then
    echo "Uploaded ${bytes} bytes but the remote reports '${remote_bytes:-nothing}'." >&2
    exit 1
  fi

  cat > "${MARKER}" <<MARKER
remote=${TARGET}
pushed=$(date -Is)
bytes=${bytes}
sha256=${sha}
recipient=${BACKUP_AGE_RECIPIENT}
MARKER
  chmod 600 "${MARKER}"
  # An encrypted copy of each backup would otherwise sit beside it until the
  # last one is up.
  rm -f "${STAGE}"

  echo "Pushed ${NAME} (${bytes} bytes, sha256 ${sha:0:16}...)"
done

probe_delete
echo "Fetch one back with: rclone copyto ${TARGET} ./${SEALED}"
if [[ -d "${backup}" ]]; then
  echo "Then:                age -d -i <private-key> ${SEALED} | tar xf -"
else
  echo "Then:                age -d -i <private-key> -o ${NAME} ${SEALED}"
  echo "and prove it:        sudo ./scripts/restore.sh --drill ./${NAME}"
fi
