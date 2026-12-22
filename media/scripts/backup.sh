#!/usr/bin/env bash
# Backs up CONFIG_ROOT to BACKUP_DEST, without stopping anything:
#   every SQLite database through SQLite's online backup API,
#   each Postgres database through pg_dump,
#   the rest of the tree as files.
#
# Never the library. It is re-obtainable, and too large to copy nightly beside
# the rest. Nothing else copies it either: the host's weekly dump leaves its
# disk out (docs/01-proxmox.md section 4).
#
# A live database file is not copied with the rest. Read in one pass while the
# application writes, it collects pages from different transactions and can
# restore to something that does not open, or, worse, to something that
# opens and is wrong.
set -euo pipefail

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
if [[ -f "${MEDIA_RESTORE_STATE}" ]]; then
  echo "A restore has not finished ($(tr '\n' ' ' < "${MEDIA_RESTORE_STATE}")). Nothing was backed up." >&2
  echo "Run it again to finish it. If CONFIG_ROOT is known good without that, remove ${MEDIA_RESTORE_STATE}." >&2
  exit 1
fi

stamp="$(date +%Y%m%d-%H%M%S)"
install -d -m 0700 "${BACKUP_DEST}"
archive="${BACKUP_DEST}/media-${stamp}.tar.gz"
stage="$(mktemp -d "${BACKUP_DEST}/.staging-XXXXXX")"
# The .partial too: no prune matches it, and one left by a full disk or a
# timeout would take the room every later night needs.
trap 'rm -rf "${stage}" "${archive}.partial"' EXIT
mkdir -p "${stage}/sqlite" "${stage}/postgres"

# Directories whose contents are caches, logs or regenerated on demand, as
# Homarr's Valkey dump is: widget caches, log history and sessions with the
# integrations (packages/redis at v2.17.1). The Postgres data directories are
# here because they are dumped instead, the all-in-one image's cluster that
# Dispatcharr's carry keeps among them, and rendered/ because every `up`
# writes it again from .env. Dispatcharr's DVR writes to /data/recordings,
# fixed at v0.35.0 (apps/channels/tasks.py): media, like the library, and
# growing while a recording runs. DATA_ROOT/recordings is mounted there, so
# on this side of the mount dispatcharr/recordings is an empty mount point.
# Ollama's models are gigabytes the ollama step pulls again, at their pinned
# digest. Audiobookshelf's streams are the segments of each transcode while
# it plays, removed when it stops.
EXCLUDES=(cache Cache logs log transcodes MediaCover ipc-socket rendered jellystat-db dispatcharr-db
          dispatcharr/db dispatcharr/recordings homarr/redis ollama/models audiobookshelf/metadata/streams)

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
        # The *arrs' log databases are large and worthless after a restore.
        if name == "logs.db":
            continue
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

running() { [[ "$(pm inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == "true" ]]; }
# A data directory is never archived as files, so a server that is not running
# leaves its database in no form in the archive: with its profile on, that is
# a failed backup, not a quiet one.
not_dumped() { echo "FAIL $1 is not running, and the $2 profile is on: its database was not dumped" >&2; exit 1; }
if running media-jellystat-db; then
  pm exec media-jellystat-db pg_dump -U jfstat -d jfstat -Fc > "${stage}/postgres/jellystat.dump"
  echo "postgres: jellystat dumped"
elif profile_on stats; then
  not_dumped media-jellystat-db stats
fi
# Over the server's own socket, which it trusts and no other container has.
if running media-dispatcharr-db; then
  pm exec media-dispatcharr-db pg_dump -U dispatch -d dispatcharr -Fc > "${stage}/postgres/dispatcharr.dump"
  echo "postgres: dispatcharr dumped"
elif profile_on iptv; then
  not_dumped media-dispatcharr-db iptv
fi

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
tar_rc=0
tar -C "${CONFIG_ROOT}" "${tar_excludes[@]}" \
    --no-wildcards --exclude-from="${stage}/live.list" \
    -cf "${stage}/config.tar" . || tar_rc=$?
(( tar_rc <= 1 )) || exit "${tar_rc}"
rm -f "${stage}/live.list"

# .env holds every credential in the stack. With an age recipient it travels
# encrypted. Without one, only the variable names are recorded, so a restore
# knows what it has to supply. A recipient age refuses: a character mistyped,
# the private key's line pasted: records the names too, and the run fails
# once the archive is written, rather than here under set -e with every
# database snapshotted and no archive at all. validate.sh checks the
# recipient, but the timer runs this without it.
env_refused=false
if [[ -n "${BACKUP_AGE_RECIPIENT:-}" ]] && ! age -r "${BACKUP_AGE_RECIPIENT}" -o "${stage}/env.age" "${ROOT}/.env"; then
  rm -f "${stage}/env.age"
  env_refused=true
fi
if [[ -z "${BACKUP_AGE_RECIPIENT:-}" ]] || ${env_refused}; then
  grep -oE '^[A-Za-z_][A-Za-z0-9_]*' "${ROOT}/.env" > "${stage}/env.names"
fi
[[ -n "${BACKUP_AGE_RECIPIENT:-}" ]] ||
  echo "note: .env NOT included. Set BACKUP_AGE_RECIPIENT, with age from make packages, to encrypt it into each archive."

(cd "${stage}" && find . -type f ! -name MANIFEST -print0 | sort -z | xargs -0 sha256sum > MANIFEST)
tar -C "${stage}" -czf "${archive}.partial" .
mv "${archive}.partial" "${archive}"
chmod 0600 "${archive}"
echo "wrote ${archive} ($(du -h "${archive}" | cut -f1))"

# The archive just written is one of the BACKUP_KEEP, and never pruned,
# whatever the stamps of the others say.
# Each with the marker backup-push.sh left beside it, and a marker whose
# archive went while a push still held it open goes on its own.
mapfile -t old < <(find "${BACKUP_DEST}" -maxdepth 1 -name "${MEDIA_ARCHIVE}" ! -name "${archive##*/}" -printf '%f\n' |
                   sort -r | tail -n +"${BACKUP_KEEP}")
for f in "${old[@]}"; do
  rm -f "${BACKUP_DEST}/${f}" "${BACKUP_DEST}/${f}.pushed"
  echo "pruned ${f}"
done
while IFS= read -r -d '' marker; do
  [[ -e "${marker%.pushed}" ]] || rm -f "${marker}"
done < <(find "${BACKUP_DEST}" -maxdepth 1 -name "${MEDIA_ARCHIVE}.pushed" -print0)

# age's own error, above, says what it refused.
if ${env_refused}; then
  echo "FAIL .env is NOT in ${archive##*/}, only its variable names: age could not encrypt it to BACKUP_AGE_RECIPIENT." >&2
  echo "     A restore from it needs .env from elsewhere. Correct the recipient. make validate checks it." >&2
  exit 1
fi
