"""A value from .env written out as a file a container mounts, for the
host-prep.sh and secret-files.sh that keep one: replaced by a rename, and
only when what it holds differs, so its date says when what reads it has to
be recreated. Standard library only, and root.

  put(path, data, mode, gid=0)   writes it, root's and the group gid's, or
                                 puts an owner or mode back, which is no new
                                 value, so the date stays
  drop(path, why)                removes it, if there is one
  pair(folder, cert, key, why)   the Dozzle pair's two halves, each the
                                 base64 of its DER, as cert.pem and key.pem.
                                 Without both, neither file

Each says what it did, on standard output, and nothing when it did nothing.
"""
import base64
import os
import stat


def put(path, data, mode, gid=0):
    try:
        st = os.lstat(path)
        with open(path, "rb") as fh:
            same = stat.S_ISREG(st.st_mode) and fh.read() == data
    except OSError:
        same = False
    if same:
        if (st.st_uid, st.st_gid) != (0, gid) or st.st_mode & 0o7777 != mode:
            os.chown(path, 0, gid)
            os.chmod(path, mode)
            print(f"Put {path} back to root:{gid}, {mode:04o}.")
        return
    staged = path + ".writing"
    if os.path.lexists(staged):
        os.unlink(staged)
    with os.fdopen(os.open(staged, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o400), "wb") as fh:
        fh.write(data)
    os.chown(staged, 0, gid)
    os.chmod(staged, mode)
    os.replace(staged, path)
    print(f"Wrote {path}.")


def drop(path, why):
    if os.path.lexists(path):
        os.unlink(path)
        print(f"Removed {path}: {why}.")


def pem(value, kind):
    body = base64.b64encode(base64.b64decode(value, validate=True)).decode()
    lines = "\n".join(body[i:i + 64] for i in range(0, len(body), 64))
    return f"-----BEGIN {kind}-----\n{lines}\n-----END {kind}-----\n".encode()


def pair(folder, cert, key, why):
    halves = (("cert.pem", cert, "CERTIFICATE", 0o644), ("key.pem", key, "PRIVATE KEY", 0o600))
    for name, value, kind, mode in halves:
        path = os.path.join(folder, name)
        if cert and key:
            put(path, pem(value, kind), mode)
        else:
            drop(path, why)
