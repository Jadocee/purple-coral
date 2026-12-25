"""A host's .env, read into its keys and written back in one atomic step with
its owner and mode kept, for tools/healthchecks.py, tools/sso-secret.py,
tools/vm-env.py, media/scripts/gpu.sh and gateway/scripts/wg-record.py.
Standard library only.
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
    for key, value in changes:
        line = key + "=" + value
        text, found = re.subn(r"(?m)^" + re.escape(key) + r"=.*$", lambda _, line=line: line, text)
        if not found:
            text = text.rstrip("\n") + "\n" + line + "\n"
    st = os.stat(path)
    part = f"{path}.{os.getpid()}.tmp"
    fd = os.open(part, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
        if os.geteuid() == 0:
            os.chown(part, st.st_uid, st.st_gid)
        os.chmod(part, st.st_mode & 0o7777)
        os.replace(part, path)
    except BaseException:
        if os.path.exists(part):
            os.unlink(part)
        raise
