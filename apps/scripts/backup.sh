#!/usr/bin/env bash
# Backs up the stack's state to BACKUP_DEST, without stopping anything:
#   every SQLite database in CONFIG_ROOT through SQLite's online backup API,
#   the rest of CONFIG_ROOT as files,
#   the settings the apps read from config/static,
#   and .env, encrypted, or else the names of its variables.
#
# The state is small: PrivateBin's pastes, ConvertX's accounts and jobs,
# changedetection.io's watches and their history, and the Omada controller's
# own backups of its configuration, each with its profile.
# SearXNG and the static tools keep none. With no optional profile on, an
# archive holds the empty trees, the settings and .env, and is still one the
# drill passes.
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
# archive and does nothing. A person's run takes no option. Setup's, --first,
# comes before the Omada controller can have made a backup of its own.
nightly=0 first=0
case "${1:-}" in
  --nightly) nightly=1 ;;
  --first) first=1 ;;
  "") ;;
  *) echo "usage: $0 [--nightly | --first]" >&2; exit 2 ;;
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
# A recipient asks for .env in every archive. Without age, each would leave it
# out and the run would still succeed, so nothing would report it.
[[ -z "${BACKUP_AGE_RECIPIENT:-}" ]] || command -v age >/dev/null ||
  { echo "BACKUP_AGE_RECIPIENT is set, and age is required to encrypt .env to it: make packages builds it." >&2; exit 1; }
# Waits for the run before it, a drill or a person's backup taking minutes:
# refused, the night would have no archive. An hour is half the unit's
# TimeoutStartSec (schedule.sh), and the stamp is taken once it has the lock.
backup_lock 60
if [[ -e "${APPS_RESTORE_MARKER}" ]]; then
  echo "A restore has not finished ($(head -n 1 "${APPS_RESTORE_MARKER}")). Refusing to archive what it left." >&2
  echo "Run it again to finish it. If CONFIG_ROOT is known good without that, remove ${APPS_RESTORE_MARKER}." >&2
  exit 1
fi
# After the lock, so a run still writing tonight's archive is waited for
# and then found. A finished archive alone has the name: a .partial is not
# one.
if [[ ${nightly} -eq 1 && -n "$(find "${BACKUP_DEST}" -maxdepth 1 -name "${APPS_ARCHIVE}" -mmin -720 -print -quit 2>/dev/null)" ]]; then
  echo "An archive finished in the last 12 hours is there already: nothing to do."
  exit 0
fi

stamp="$(date +%Y%m%d-%H%M%S)"
install -d -m 0700 "${BACKUP_DEST}"
archive="${BACKUP_DEST}/apps-${stamp}.tar.gz"
stage="$(mktemp -d "${BACKUP_DEST}/.staging-XXXXXX")"
# The .partial too: no prune matches it, and one left by a full disk or a
# timeout would take the room every later night needs.
trap 'rm -rf "${stage}" "${archive}.partial"' EXIT
mkdir -p "${stage}/sqlite"

# Transient, and the bulk of the tree: ConvertX's uploads and its results,
# videos among them, which it deletes with their job after
# AUTO_DELETE_EVERY_N_HOURS (stacks/extras.yaml). It makes both directories
# again as a job needs them (src/pages/upload.tsx and src/pages/convert.tsx
# at v0.20.0), so a restore without them works, and lists the jobs of the
# last day with nothing left to download.
EXCLUDES=(convertx/uploads convertx/output)

# The Omada controller's MongoDB, live while it runs, which no tar of its files
# can copy whole, and its logs. What stands for it is the controller's own
# backups beside it in omada/data/autobackup, each written whole, which its
# wizard restores from (docs/03-services.md). None there while the profile is
# on is a failed backup, at the end, not a quiet one.
EXCLUDES+=(omada/data/db omada/logs)

python3 - "${CONFIG_ROOT}" "${stage}/sqlite" "${stage}/live.list" "${EXCLUDES[@]}" <<'SNAP'
import os, sqlite3, stat, sys, urllib.parse

src_root, out_root, live_list, *excluded = sys.argv[1:]
# tar reads CONFIG_ROOT through any link in its path, and the walk below
# follows none, so it starts where that path leads.
src_root = os.path.realpath(src_root)
skip_names = {e for e in excluded if "/" not in e}
skip_paths = {os.path.join(src_root, e) for e in excluded if "/" in e}
taken = failed = 0
live = []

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
        # shorter name.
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
            taken += 1
        except sqlite3.Error as exc:
            print(f"FAIL {os.path.relpath(path, src_root)}: {exc}", file=sys.stderr)
            failed += 1

with open(live_list, "w") as fh:
    fh.write("\n".join(live) + "\n")
print(f"sqlite: {taken} databases snapshotted, {failed} failed")
sys.exit(1 if failed else 0)
SNAP

# A database the walk did not find leaves its app in no form in the archive,
# as its live file is never tarred either: with its profile on, that is a
# failed backup, not a quiet one. Found by its header, so a profile turned off
# since keeps its database in every archive all the same.
for row in "${APPS_DATABASES[@]}"; do
  profile="${row%%|*}" db="${row#*|}"
  if profile_on "${profile}" && [[ ! -f "${stage}/sqlite/${db}" ]]; then
    echo "FAIL the ${profile} profile is on, and ${CONFIG_ROOT}/${db} holds no SQLite database to snapshot." >&2
    echo "     Its app has never started, or keeps its database elsewhere now: make up, then run this again." >&2
    exit 1
  fi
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
# began with. That is the copy this backup means to take. 2 is a failure.
# PrivateBin writes each paste once, and changedetection.io replaces each of
# its JSON files by renaming a whole new file over it (save_json_atomic,
# store/file_saving_datastore.py, and login_sessions.py at 0.71.5), so
# neither is read half-written.
tar_rc=0
tar -C "${CONFIG_ROOT}" "${tar_excludes[@]}" \
    --no-wildcards --exclude-from="${stage}/live.list" \
    -cf "${stage}/config.tar" . || tar_rc=$?
(( tar_rc <= 1 )) || exit "${tar_rc}"
rm -f "${stage}/live.list"

# What the drill holds the archive to. The profiles say which databases it
# must contain. The owners, that restore.sh's chown of every tree to PUID:PGID
# gives each tree back the owner it had, as every container with state runs
# as that account.
printf 'COMPOSE_PROFILES=%s\n' "${COMPOSE_PROFILES:-}" > "${stage}/PROFILES"
{
  printf 'account %s:%s\n' "${PUID}" "${PGID}"
  find "${CONFIG_ROOT}/" -mindepth 0 -maxdepth 1 -printf '%U:%G %m ./%P\n' | sort -k3
} > "${stage}/OWNERS"

# The settings SearXNG and PrivateBin read from the checkout. git holds what
# was committed. This is what ran, an edit never committed included.
cp -R --preserve=mode,timestamps "${ROOT}/config/static" "${stage}/static"

# .env holds every credential in the stack. With an age recipient it travels
# encrypted. Without one, only the variable names are recorded, so a restore
# knows what it has to supply.
if [[ -n "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  age -r "${BACKUP_AGE_RECIPIENT}" -o "${stage}/env.age" "${ROOT}/.env"
else
  grep -oE '^[A-Za-z_][A-Za-z0-9_]*' "${ROOT}/.env" > "${stage}/env.names"
  echo "note: .env NOT included. Set BACKUP_AGE_RECIPIENT, with age from make packages, to encrypt it into each archive."
fi

(cd "${stage}" && find . -type f ! -name MANIFEST -print0 | sort -z | xargs -0 sha256sum > MANIFEST)
tar -C "${stage}" -czf "${archive}.partial" .
mv "${archive}.partial" "${archive}"
chmod 0600 "${archive}"
echo "wrote ${archive} ($(du -h "${archive}" | cut -f1))"

# The archive just written is one of the BACKUP_KEEP, and never pruned,
# whatever the stamps of the others say. Each goes with the marker
# backup-push.sh left beside it, and a marker whose archive went while a push
# still held it open goes on its own.
mapfile -t old < <(find "${BACKUP_DEST}" -maxdepth 1 -name "${APPS_ARCHIVE}" ! -name "${archive##*/}" -printf '%f\n' |
                   sort -r | tail -n +"${BACKUP_KEEP}")
for f in "${old[@]}"; do
  rm -f "${BACKUP_DEST}/${f}" "${BACKUP_DEST}/${f}.pushed"
  echo "pruned ${f}"
done
while IFS= read -r -d '' marker; do
  [[ -e "${marker%.pushed}" ]] || rm -f "${marker}"
done < <(find "${BACKUP_DEST}" -maxdepth 1 -name "${APPS_ARCHIVE}.pushed" -print0)

# Last, so that a controller with no backup of its own, for as long as nobody
# has finished its wizard, costs no other app its archive.
if profile_on omada && ! compgen -G "${CONFIG_ROOT}/omada/data/autobackup/*" >/dev/null; then
  if (( first )); then
    echo "note: the archive holds nothing of the Omada controller yet. It makes backups of its own once its wizard is finished and its Backup Schedule is on (docs/03-services.md)."
    exit 0
  fi
  echo "FAIL the omada profile is on, and ${CONFIG_ROOT}/omada/data/autobackup holds no backup of the controller, which the archive lacks." >&2
  echo "     Turn on its Backup Schedule (docs/03-services.md), then run this again." >&2
  exit 1
fi
