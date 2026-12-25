#!/usr/bin/env python3
"""The SQLite databases of a VM's CONFIG_ROOT: copied into an archive by
backup.sh, held to it by a drill, and put back by restore.sh, through
archive-vm.sh. As root, over trees the containers write. Standard library only.

  sqlite-archive.py snapshot [--owners FILE] [--skip NAME] [--tree DIR] ROOT OUT LIVE
                             [EXCLUDED...]
      copies each database under ROOT to its place under OUT through SQLite's
      online backup API, and lists the live files in LIVE as tar patterns.
      EXCLUDED is a name at any depth, or with a / a path under ROOT. A
      database named NAME is listed and not copied, so it is in no form in
      the archive. With --tree, once for each DIR under ROOT, a database is
      looked for there alone, and a file elsewhere that begins like one is
      noted and archived as the plain file it is: a stranger may have sent it.
  sqlite-archive.py check [--owners FILE] [--least N] OUT
      opens each copy and runs integrity_check. Fewer than N copies, 1
      unless given, is a failure too
  sqlite-archive.py place [--owners FILE] OUT ROOT
      puts each copy where its live database was, in a tree unpacked there

With --owners, snapshot records each database's owner and mode in FILE, a
line of uid, gid, octal mode and path, check holds the copies and the lines to
each other, and place gives each database back what its line says. Without,
place leaves each as root's, for the caller to chown.

Exits 1 when a database cannot be copied, does not pass or cannot be put
back, naming each on stderr.
"""
import argparse
import os
import shutil
import sqlite3
import stat
import sys
import urllib.parse


def fail(rel, why):
    print(f"FAIL {rel}: {why}", file=sys.stderr)


def read_only(path, more=""):
    """mode=ro: the plain form creates a missing file, so a wrong path would
    yield an empty database that passes every check. Quoted, or a ? or # in
    the path starts the URI's query or fragment, dropping mode=ro with the
    rest, and %XX is decoded."""
    return sqlite3.connect(f"file:{urllib.parse.quote(path)}?mode=ro{more}", uri=True, timeout=100)


def owner_lines(path):
    """{path: (uid, gid, mode)} from an OWNERS file."""
    owned = {}
    with open(path, encoding="utf-8", errors="surrogateescape") as fh:
        for line in fh:
            uid, gid, mode, rel = line.rstrip("\n").split(" ", 3)
            owned[rel] = int(uid), int(gid), int(mode, 8)
    return owned


def copies(out):
    return sorted("./" + os.path.relpath(os.path.join(at, name), out) for at, _, files in os.walk(out) for name in files)


def open_files():
    files = {}
    for n in os.listdir("/proc/self/fd"):
        try:
            st = os.stat(int(n))
        except OSError:
            continue
        files[int(n)] = (st.st_dev, st.st_ino)
    return files


def database(name, dirfd):
    """The stat of a regular file whose header is SQLite's, else None. A
    regular file only: opening a named pipe waits for a writer, and with it
    the whole backup."""
    try:
        if not stat.S_ISREG(os.lstat(name, dir_fd=dirfd).st_mode):
            return None
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dirfd)
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        return st if stat.S_ISREG(st.st_mode) and os.pread(fd, 16, 0) == b"SQLite format 3\x00" else None
    except OSError:
        return None
    finally:
        os.close(fd)


def snapshot(args):
    """Each app's account owns its tree, so it can swap a database there for a
    link to another app's between a check by name and SQLite's open, which
    follows links: the other database would be archived under its name, and a
    restore would hand it over. The tree is therefore walked by descriptor and
    never through a link, each file is judged by a descriptor of its own, and
    SQLite, which takes only a path, must then hold that same file."""
    # tar reads CONFIG_ROOT through any link in its path, and the walk below
    # follows none, so it starts where that path leads.
    root = os.path.realpath(args.root)
    names = {e for e in args.excluded if "/" not in e}
    paths = {os.path.join(root, e) for e in args.excluded if "/" in e}
    taken = failed = 0
    live, owners = [], []
    for at, dirs, files, dirfd in os.fwalk(root, follow_symlinks=False):
        dirs[:] = [d for d in dirs if d not in names and os.path.join(at, d) not in paths]
        for name in files:
            st = database(name, dirfd)
            if st is None:
                continue
            path = os.path.join(at, name)
            rel = "./" + os.path.relpath(path, root)
            if args.tree and rel.split("/")[1] not in args.tree:
                print(f"note: {rel[2:]!r} begins like a database, where no app here keeps one, so it is archived as a file")
                continue
            # LIVE is one tar pattern a line: tar 1.35 reads it on newlines
            # even with --null (src/names.c), and gnulib's add_exclude_fp trims
            # white space from each line's end. The part of a name after a
            # newline would leave out every file of that name, in every
            # directory. A name trimmed would archive the live database and
            # leave out a file of the shorter name. OWNERS is read a line at a
            # time as well.
            if "\n" in rel or rel != rel.rstrip(" \t\n\v\f\r"):
                fail(repr(rel[2:]), "a newline or trailing white space in its path")
                failed += 1
                continue
            live += [rel + suffix for suffix in ("", "-wal", "-shm", "-journal")]
            if name in args.skip:
                continue
            dest = os.path.join(args.out, rel[2:])
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            try:
                before = open_files()
                src = read_only(path)
                # SQLite opens the database file as it connects, and its
                # journal or WAL only as it reads.
                held = {f for n, f in open_files().items() if before.get(n) != f}
                dst = sqlite3.connect(dest)
                src.backup(dst, pages=-1)
                verdict = dst.execute("PRAGMA quick_check").fetchone()[0]
                dst.close()
                src.close()
                if held != {(st.st_dev, st.st_ino)}:
                    os.remove(dest)
                    raise sqlite3.DatabaseError("SQLite opened another file by its name, through a link or a rename"
                                                " in its tree, so its copy was dropped")
                if verdict != "ok":
                    raise sqlite3.DatabaseError(verdict)
                owners.append(f"{st.st_uid} {st.st_gid} {stat.S_IMODE(st.st_mode):o} {rel}\n")
                taken += 1
            except sqlite3.Error as exc:
                fail(rel[2:], exc)
                failed += 1
    with open(args.live, "w", encoding="utf-8", errors="surrogateescape") as fh:
        fh.write("\n".join(live) + "\n")
    if args.owners:
        with open(args.owners, "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.writelines(owners)
    print(f"sqlite: {taken} databases snapshotted, {failed} failed")
    return failed


def check(args):
    """A copy is whole in its one file and nothing else opens it, which
    immutable=1 says. Opened without, one that was in WAL mode gains a -wal
    and a -shm beside it, which place would put back as databases."""
    bad, found = 0, copies(args.out)
    for rel in found:
        try:
            db = read_only(os.path.join(args.out, rel), "&immutable=1")
            verdict = db.execute("PRAGMA integrity_check").fetchone()[0]
            tables = db.execute("SELECT count(*) FROM sqlite_master WHERE type='table'").fetchone()[0]
            db.close()
            if verdict != "ok" or tables == 0:
                raise sqlite3.DatabaseError(f"{verdict}, {tables} tables")
        except sqlite3.Error as exc:
            fail(rel[2:], exc)
            bad += 1
    print(f"sqlite: {len(found) - bad} databases open and pass integrity_check")
    if len(found) < args.least:
        fail("sqlite/", f"{len(found)} databases, and every archive holds at least {args.least}")
        bad += 1
    if args.owners:
        try:
            owned = set(owner_lines(args.owners))
        except (OSError, ValueError) as exc:
            fail("OWNERS", f"does not read as owner lines: {exc}")
            return 1
        # A restore that met a copy without a line would leave it root's, and
        # its container locked out of it.
        for rel in sorted(set(found) - owned):
            fail(rel, "has no owner in OWNERS")
        for rel in sorted(owned - set(found)):
            fail("OWNERS", f"names {rel}, which the archive does not hold")
        bad += len(owned ^ set(found))
    return bad


def place(args):
    """Walked by descriptor and never through a link: the tree is as the
    containers left it, links included. Without --owners, a copy and any
    folder the tree lacks are made with the umask's mode, as anything new
    is: a copy's own is backup.sh's, not the live file's."""
    owned = owner_lines(args.owners) if args.owners else None
    top, placed = os.open(args.root, os.O_RDONLY | os.O_DIRECTORY), 0
    for rel in copies(args.out) if owned is None else owned:
        *above, name = rel[2:].split("/")
        fd = os.dup(top)
        try:
            for part in above:
                if owned is None:
                    try:
                        os.mkdir(part, 0o777, dir_fd=fd)
                    except FileExistsError:
                        pass
                below = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                os.close(fd)
                fd = below
            # config.tar left out the live file and its journals, so nothing is
            # there. Something that is was not put there by this restore.
            out = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                          0o666 if owned is None else 0o600, dir_fd=fd)
        except OSError as exc:
            fail(rel[2:], f"{exc.strerror}, so its snapshot was not put back")
            return 1
        finally:
            os.close(fd)
        with open(os.path.join(args.out, rel), "rb") as src, os.fdopen(out, "wb") as dst:
            shutil.copyfileobj(src, dst)
            if owned is not None:
                uid, gid, mode = owned[rel]
                os.fchown(dst.fileno(), uid, gid)
                os.fchmod(dst.fileno(), mode)
        placed += 1
    print(f"sqlite: {placed} databases put back")
    return 0


parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
commands = parser.add_subparsers(dest="command", required=True)
for run, names in ((snapshot, ("root", "out", "live")), (check, ("out",)), (place, ("out", "root"))):
    command = commands.add_parser(run.__name__)
    command.set_defaults(run=run)
    command.add_argument("--owners")
    for name in names:
        command.add_argument(name)
    if run is check:
        command.add_argument("--least", type=int, default=1)
    if run is snapshot:
        command.add_argument("--skip", action="append", default=[])
        command.add_argument("--tree", action="append", default=[])
        command.add_argument("excluded", nargs="*")
args = parser.parse_args()
sys.exit(1 if args.run(args) else 0)
