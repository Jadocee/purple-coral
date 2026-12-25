#!/usr/bin/env bash
# Backs up CONFIG_ROOT to BACKUP_DEST, without stopping anything:
#   every SQLite database through SQLite's online backup API: Actual's
#   accounts and budgets, Wallos's and linkding's.
#   every Postgres database through pg_dump, each read in one transaction
#   (scripts/lib.sh, PERSONAL_DATABASES).
#   The rest of the tree as files, each with the owner it had,
#   .env, encrypted to BACKUP_AGE_RECIPIENT.
#
# The archive stays on this host, on the data disk from its HDD where the VM
# has one, for undoing a mistake made in an app. backup-push.sh copies it off
# the VM, which is what survives the host (docs/05-operations.md, Backups).
#
# A live database file is not copied with the rest. Read in one pass while the
# application writes, it collects pages from different transactions and can
# restore to something that does not open, or, worse, to something that
# opens and is wrong.
set -euo pipefail

# The timer runs this twice a night, the second time an hour after the
# first, as --nightly. Where TZ keeps daylight saving, the first time does
# not exist on the night the clocks go forward, and systemd skips it, so the
# second run is that night's backup. Any other night it finds tonight's
# archive and does nothing. A person's run takes no option.
nightly=0
case "${1:-}" in
  --nightly) nightly=1 ;;
  "") ;;
  *) echo "usage: $0 [--nightly]" >&2; exit 2 ;;
esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"
require_backup_dest
# The timer runs this without validate.sh, and to the prune at the end 0 or
# an empty value would mean keeping no archive, tonight's included.
[[ "${BACKUP_KEEP:-}" =~ ^[1-9][0-9]*$ ]] ||
  { echo "BACKUP_KEEP='${BACKUP_KEEP:-}' is not a positive number of archives to keep. Nothing was written." >&2; exit 1; }
python3 -c 'import sqlite3' 2>/dev/null || { echo "python3 with sqlite3 is required." >&2; exit 1; }
# .env goes into every archive encrypted, and only so: it holds the single
# sign-on secrets and the key that opens Ghostfolio's data, and
# validate.sh fails an empty recipient, or one age would refuse. The timer
# runs without validate.sh, though, and a night without an archive is worse
# than one without .env, so a run that cannot encrypt it: no recipient, no
# age, or a recipient age refuses: still writes the archive, with only the
# variable names, and then fails, saying why.
env_left_out=""
if [[ -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  env_left_out="BACKUP_AGE_RECIPIENT is empty"
elif ! command -v age >/dev/null; then
  env_left_out="age is not installed (make packages builds it)"
fi
# Waits for the run before it, a drill or a person's backup taking minutes:
# refused, the night would have no archive. An hour is half the unit's
# TimeoutStartSec (schedule.sh), and the stamp is taken once it has the lock.
backup_lock 60

# restore.sh writes this when it moves CONFIG_ROOT aside and removes it once
# the stack is back. In between, the tree is half a restore, and its archive
# would become the newest and, night by night, prune the good ones.
RESTORE_STATE=/var/lib/selfhost-personal/restore-unfinished
if [[ -f "${RESTORE_STATE}" ]]; then
  echo "A restore has not finished ($(tr '\n' ' ' < "${RESTORE_STATE}")). Nothing was backed up." >&2
  echo "Run it again to finish it. If CONFIG_ROOT is known good without that, remove ${RESTORE_STATE}." >&2
  exit 1
fi
# After the lock, so a run still writing tonight's archive is waited for
# and then found. A finished archive alone has the name: a .partial is not
# one.
if [[ ${nightly} -eq 1 && -n "$(find "${BACKUP_DEST}" -maxdepth 1 -name 'personal-*.tar.gz' -mmin -720 -print -quit 2>/dev/null)" ]]; then
  echo "An archive finished in the last 12 hours is there already: nothing to do."
  exit 0
fi

stamp="$(date +%Y%m%d-%H%M%S)"
install -d -m 0700 "${BACKUP_DEST}"
archive="${BACKUP_DEST}/personal-${stamp}.tar.gz"
stage="$(mktemp -d "${BACKUP_DEST}/.staging-XXXXXX")"
# The .partial too: no prune matches it, and one left by a full disk or a
# timeout would take the room every later night needs.
trap 'rm -rf "${stage}" "${archive}.partial"' EXIT
mkdir -p "${stage}/sqlite" "${stage}/postgres"

# Directories whose contents are caches, logs or made again on demand:
# household/budgets is the household job's copy of the two budgets, which it
# downloads again from Actual, whose own copy is archived. household/feeds
# holds Up transactions waiting to be imported, which the next fetch reads
# from Up again. The database data directories are here because they are
# dumped instead. A bare name is left out at any depth. One with a / only
# where it stands under CONFIG_ROOT.
EXCLUDES=(cache Cache logs log ghostfolio-db inbox-zero-db nametag-db opennutrition-db household/budgets household/feeds)

# Each snapshot's owner and mode go into OWNERS, one line each, so a restore
# gives it back the account its container writes as: linkding's 33 and
# Wallos's 82, as the VM numbers them (scripts/lib.sh, PERSONAL_IMAGE_OWNED),
# the stack's for the rest. config.tar records every other file's itself.
python3 - "${CONFIG_ROOT}" "${stage}/sqlite" "${stage}/live.list" "${stage}/OWNERS" "${EXCLUDES[@]}" <<'SNAP'
import os, sqlite3, stat, sys, urllib.parse

src_root, out_root, live_list, owners_file, *excluded = sys.argv[1:]
# tar reads CONFIG_ROOT through any link in its path, and the walk below
# follows none, so it starts where that path leads.
src_root = os.path.realpath(src_root)
skip_names = {e for e in excluded if "/" not in e}
skip_paths = {os.path.join(src_root, e) for e in excluded if "/" in e}
taken = failed = 0
live, owners = [], []

def open_files():
    files = {}
    for n in os.listdir("/proc/self/fd"):
        try:
            st = os.stat(int(n))
        except OSError:
            continue
        files[int(n)] = (st.st_dev, st.st_ino)
    return files

# Each app's account owns its tree, so it can swap a database there for a link
# to another app's between a check by name and SQLite's open, which follows
# links: the other database would be archived under its name, and a restore
# would hand it over. The tree is therefore walked by descriptor and never
# through a link, each file is judged by a descriptor of its own, and SQLite,
# which takes only a path, must then hold that same file.
for dirpath, dirnames, filenames, dirfd in os.fwalk(src_root, follow_symlinks=False):
    dirnames[:] = [d for d in dirnames
                   if d not in skip_names and os.path.join(dirpath, d) not in skip_paths]
    for name in filenames:
        path = os.path.join(dirpath, name)
        # A regular file only: opening a named pipe waits for a writer, and
        # with it the whole backup.
        try:
            if not stat.S_ISREG(os.lstat(name, dir_fd=dirfd).st_mode):
                continue
            fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dirfd)
        except OSError:
            continue
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or os.pread(fd, 16, 0) != b"SQLite format 3\x00":
                continue
        except OSError:
            continue
        finally:
            os.close(fd)
        checked = (st.st_dev, st.st_ino)
        rel = "./" + os.path.relpath(path, src_root)
        # live.list is one tar pattern a line: tar 1.35 reads it on newlines
        # even with --null (src/names.c), and gnulib's add_exclude_fp trims
        # white space from each line's end. The part of a name after a newline
        # would leave out every file of that name, in every directory. A name
        # trimmed would archive the live database and leave out a file of the
        # shorter name. OWNERS is read a line at a time as well.
        if "\n" in rel or rel != rel.rstrip(" \t\n\v\f\r"):
            print(f"FAIL {os.path.relpath(path, src_root)!r}: a newline or trailing white space in its path", file=sys.stderr)
            failed += 1
            continue
        live += [rel + suffix for suffix in ("", "-wal", "-shm", "-journal")]
        dest = os.path.join(out_root, os.path.relpath(path, src_root))
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        try:
            # mode=ro: the plain form creates a missing file, so a wrong path
            # would yield an empty database that passes every check below.
            # Quoted, or a ? or # in the path starts the URI's query or
            # fragment, dropping mode=ro with the rest, and %XX is decoded.
            uri = f"file:{urllib.parse.quote(path)}?mode=ro"
            before = open_files()
            src = sqlite3.connect(uri, uri=True, timeout=100)
            # SQLite opens the database file as it connects, and its journal
            # or WAL only as it reads.
            main = {f for n, f in open_files().items() if before.get(n) != f}
            dst = sqlite3.connect(dest)
            src.backup(dst, pages=-1)
            verdict = dst.execute("PRAGMA quick_check").fetchone()[0]
            dst.close()
            src.close()
            if main != {checked}:
                os.remove(dest)
                raise sqlite3.DatabaseError("SQLite opened another file by its name, through a link or a rename"
                                            " in its tree, so its copy was dropped")
            if verdict != "ok":
                raise sqlite3.DatabaseError(verdict)
            owners.append(f"{st.st_uid} {st.st_gid} {stat.S_IMODE(st.st_mode):o} {rel}")
            taken += 1
        except sqlite3.Error as exc:
            print(f"FAIL {os.path.relpath(path, src_root)}: {exc}", file=sys.stderr)
            failed += 1

with open(live_list, "w") as fh:
    fh.write("\n".join(live) + "\n")
with open(owners_file, "w") as fh:
    fh.write("".join(line + "\n" for line in owners))
print(f"sqlite: {taken} databases snapshotted, {failed} failed")
sys.exit(1 if failed else 0)
SNAP

running() { [[ "$(pm inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == "true" ]]; }
# A data directory is never archived as files, so a server that is not running
# leaves its database in no form in the archive: for one the stack always
# runs, or whose profile is on, that is a failed backup, not a quiet one.
for row in "${PERSONAL_DATABASES[@]}"; do
  IFS='|' read -r container engine user db name profile <<<"${row}"
  if ! running "${container}"; then
    if [[ -z "${profile}" ]]; then
      echo "FAIL ${container} is not running: its database was not dumped" >&2; exit 1
    elif profile_on "${profile}"; then
      echo "FAIL ${container} is not running, and the ${profile} profile is on: its database was not dumped" >&2; exit 1
    fi
    data="${CONFIG_ROOT}/${container#personal-}"
    if [[ -n "$(ls -A "${data}" 2>/dev/null)" ]]; then
      echo "note: ${container} is not running and the ${profile} profile is off, so the database in"
      echo "      ${data} is in no archive from this one on."
    fi
    continue
  fi
  case "${engine}" in
    postgres)
      pm exec "${container}" pg_dump -U "${user}" -d "${db}" -Fc > "${stage}/postgres/${name}.dump" ||
        { echo "FAIL pg_dump in ${container} failed" >&2; exit 1; }
      echo "postgres: ${name} dumped"
      ;;
    *)
      echo "FAIL ${container}: no way to dump a database of engine '${engine}' (scripts/lib.sh)" >&2; exit 1 ;;
  esac
done

tar_excludes=()
for e in "${EXCLUDES[@]}"; do
  if [[ "${e}" == */* ]]; then
    tar_excludes+=("--exclude=./${e}")
  else
    tar_excludes+=("--exclude=${e}")
  fi
done
# The live database files are left out by exact path: exactly the ones the
# snapshot step found, so a *.db file that is not SQLite is still archived.
# Nothing is stopped, so a plain file can change, shrink or go while tar reads
# it: GNU tar 1.35 exits 1 for those alone (src/create.c), archiving the rest,
# and a file that shrank as what it had read, padded with zeros to the size it
# began with. 2 is a failure. One such file here is a budget's snapshot,
# Actual's file-*.blob, which it rewrites in place, though only when a
# budget is made, reset or uploaded whole, never as it syncs, and a pass
# that read one mid-rewrite holds it torn. So a pass tar ends with 1 is read
# again a minute on, twice at most, long after such a rewrite ends, and the
# first pass that saw no change is the one kept. Three that each saw one
# keep the third, and tar's warnings in the log name each file.
#
# Owners by number: they are the containers' accounts as the VM numbers
# them, the account's subordinate IDs among them, which no name gives.
for pass in 1 2 3; do
  if (( pass > 1 )); then
    echo "a file changed while tar read it, so the tree is read again in a minute (pass ${pass} of 3)"
    sleep 60
  fi
  tar_rc=0
  tar -C "${CONFIG_ROOT}" --numeric-owner "${tar_excludes[@]}" \
      --no-wildcards --exclude-from="${stage}/live.list" \
      -cf "${stage}/config.tar" . || tar_rc=$?
  (( tar_rc == 1 )) || break
done
(( tar_rc <= 1 )) || exit "${tar_rc}"
rm -f "${stage}/live.list"

# age's own error, above, says what it refused.
if [[ -z "${env_left_out}" ]] && ! age -r "${BACKUP_AGE_RECIPIENT}" -o "${stage}/env.age" "${ROOT}/.env"; then
  rm -f "${stage}/env.age"
  env_left_out="age could not encrypt it to BACKUP_AGE_RECIPIENT (make validate checks the recipient)"
fi
if [[ -n "${env_left_out}" ]]; then
  grep -oE '^[A-Za-z_][A-Za-z0-9_]*' "${ROOT}/.env" > "${stage}/env.names"
fi

(cd "${stage}" && find . -type f ! -name MANIFEST -print0 | sort -z | xargs -0 sha256sum > MANIFEST)
tar -C "${stage}" -czf "${archive}.partial" .
mv "${archive}.partial" "${archive}"
chmod 0600 "${archive}"
echo "wrote ${archive} ($(du -h "${archive}" | cut -f1))"

# The archive just written is one of the BACKUP_KEEP, and never pruned,
# whatever the stamps of the others say. backup-push.sh's mark that an
# archive went off the VM goes with it, and one whose archive is gone too.
mapfile -t old < <(find "${BACKUP_DEST}" -maxdepth 1 -name 'personal-*.tar.gz' ! -name "${archive##*/}" -printf '%f\n' |
                   sort -r | tail -n +"${BACKUP_KEEP}")
for f in "${old[@]}"; do
  rm -f "${BACKUP_DEST}/${f}" "${BACKUP_DEST}/${f}.pushed"
  echo "pruned ${f}"
done
while IFS= read -r -d '' mark; do
  [[ -e "${mark%.pushed}" ]] || rm -f "${mark}"
done < <(find "${BACKUP_DEST}" -maxdepth 1 -name 'personal-*.tar.gz.pushed' -print0)

if [[ -n "${env_left_out}" ]]; then
  echo "FAIL .env is NOT in ${archive##*/}, only its variable names: ${env_left_out}." >&2
  echo "     A restore from it needs .env from elsewhere. Set a valid BACKUP_AGE_RECIPIENT and run make packages." >&2
  exit 1
fi
