"""A host's .env, read into its keys and written back in one atomic step with
its owner and mode kept, for env_put in tools/host-lib.sh and the tools that
import it. Standard library only.
"""
import os
import re

KEY = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)$")


def load(path):
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    env = {}
    for line in text.splitlines():
        match = KEY.match(line)
        if match:
            env[match.group(1)] = match.group(2)
    return text, env


def save(path, text, changes):
    """TEXT, the file's own, with each (key, value) of CHANGES in place of
    every line of its key, as load_env takes the last, or after the last line.
    A link stays one, and what it names is replaced: whole, on the disk before
    it takes the file's place, and never readable by more than the file is."""
    for key, value in changes:
        if "\n" in value or "\r" in value:
            raise ValueError("%s's value holds a line break, which .env cannot hold" % key)
        line = key + "=" + value
        text, found = re.subn(r"(?m)^" + re.escape(key) + r"=.*$", lambda _, line=line: line, text)
        if not found:
            text = (text.rstrip("\n") + "\n" + line).lstrip("\n") + "\n"
    path = os.path.realpath(path)
    st = os.stat(path)
    part = f"{path}.{os.getpid()}.tmp"
    fd = os.open(part, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        if os.geteuid() == 0:
            os.chown(part, st.st_uid, st.st_gid)
        os.chmod(part, st.st_mode & 0o7777)
        os.replace(part, path)
    except BaseException:
        if os.path.exists(part):
            os.unlink(part)
        raise


def put(path, values):
    """VALUES, each key's, saved in the .env at PATH as it stands now."""
    save(path, load(path)[0], list(values.items()))
