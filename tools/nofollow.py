"""A file below a folder a container writes, as root opens it: each folder
from the one above it and the file itself with O_NOFOLLOW, so that no link the
container puts there takes root elsewhere on the host. read() takes a regular
file alone, to the size it had when opened and no more than LIMIT. sqlite()
keeps a connection only once SQLite, which takes a path and follows a link in
it, holds the very file checked. unix() connects to the socket file itself.
For the scripts that open a container's files as root: the gateway's
heartbeat.sh, backup.sh, wg-easy-config.sh, wg-easy-totp.sh and smoke.sh, the
media VM's setup.sh and firstrun.sh, the apps VM's setup.sh, the personal VM's
smoke.sh and notices.py and tools/reinstall.sh. Standard library only.
"""
import errno
import os
import socket
import sqlite3
import stat
import urllib.parse

LIMIT = 64 << 20


def _open(root, parts, flags):
    path = os.path.join(root, *parts)
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        for name in parts[:-1]:
            below = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = below
        return os.open(parts[-1], flags | os.O_NOFOLLOW, dir_fd=fd), path
    except OSError as exc:
        if exc.errno in (errno.ELOOP, errno.ENOTDIR):
            raise OSError(exc.errno, "it or a folder on the way is a link or a file, and root follows no link"
                                     " a container could put there", path) from None
        raise
    finally:
        os.close(fd)


def _regular(root, parts):
    # O_NONBLOCK: a FIFO would hold the open until something wrote to it.
    fd, path = _open(root, parts, os.O_RDONLY | os.O_NONBLOCK)
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode):
        os.close(fd)
        raise OSError(errno.EINVAL, "it is not a regular file", path)
    return fd, st, path


def read(root, *parts, limit=LIMIT):
    """The bytes of root/parts, a regular file of at most limit bytes."""
    fd, st, path = _regular(root, parts)
    try:
        if st.st_size > limit:
            raise OSError(errno.EFBIG, "it is larger than %d MiB" % (limit >> 20), path)
        chunks, left = [], st.st_size
        while left > 0:
            chunk = os.read(fd, min(left, 1 << 20))
            if not chunk:
                break
            chunks.append(chunk)
            left -= len(chunk)
        return b"".join(chunks)
    finally:
        os.close(fd)


def _held():
    files = {}
    for name in os.listdir("/proc/self/fd"):
        try:
            st = os.stat(int(name))
        except OSError:
            continue
        files[int(name)] = (st.st_dev, st.st_ino)
    return files


def sqlite(root, *parts, mode="ro", timeout=5.0):
    """A connection to the database root/parts in SQLite's URI mode, rw or ro."""
    fd, st, path = _regular(root, parts)
    try:
        before = _held()
        # Quoted, or a ? or # in the path ends it and drops the mode.
        con = sqlite3.connect("file:%s?mode=%s" % (urllib.parse.quote(path), mode), uri=True, timeout=timeout)
        # SQLite opens the database as it connects, and its journal, its WAL
        # and the WAL's index only as it reads, each with O_NOFOLLOW (3.46.1).
        opened = {f for n, f in _held().items() if before.get(n) != f}
    finally:
        os.close(fd)
    if opened != {(st.st_dev, st.st_ino)}:
        con.close()
        raise OSError(errno.ELOOP, "SQLite opened another file by this name, through a link or a rename, so nothing"
                                   " was read from it", path)
    return con


def unix(root, *parts, timeout=10.0):
    """A stream socket connected to the socket root/parts."""
    fd, path = _open(root, parts, os.O_PATH)
    try:
        kind = stat.S_IFMT(os.fstat(fd).st_mode)
        if kind == stat.S_IFLNK:
            raise OSError(errno.ELOOP, "it is a link, and root follows no link a container could put there", path)
        if kind != stat.S_IFSOCK:
            raise OSError(errno.ENOTSOCK, "it is not a socket", path)
        sock = socket.socket(socket.AF_UNIX)
        sock.settimeout(timeout)
        try:
            # The descriptor's path in /proc reaches the socket it holds, where
            # its own path would follow a link swapped in since.
            sock.connect("/proc/self/fd/%d" % fd)
        except OSError:
            sock.close()
            raise
        return sock
    finally:
        os.close(fd)
