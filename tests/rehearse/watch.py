"""A command on a terminal of its own, as a person would watch it:

  watch.py LOG SECONDS [--answer REGEX TEXT]... -- COMMAND...

LOG takes what it prints, as it prints it. LOG.timed takes each line with the
seconds since the start, and names each silence of 20 seconds or more, which a
person sees as a run that hangs. A line --answer's REGEX matches, unfinished
and with nothing after it for half a second, is a question, and TEXT is typed
there, once for each time it is asked. Ends as the command does, with 124 once
SECONDS have passed, or with 125 once the disk LOG is on has less than
REHEARSAL_FREE megabytes free, which others may be writing to. LOG.timed ends
with the least it had. Standard library only.
"""
import fcntl
import os
import pty
import re
import select
import signal
import struct
import sys
import termios
import time

SILENCE = 20
log_path, limit = sys.argv[1], float(sys.argv[2])
rest, answers = sys.argv[3:], []
while rest[0] == "--answer":
    answers.append((re.compile(rest[1].encode()), rest[2].encode()))
    rest = rest[3:]
command = rest[1:] if rest[0] == "--" else rest

pid, fd = pty.fork()
if pid == 0:
    os.execvp(command[0], command)
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 160, 0, 0))
start = last = time.monotonic()
line = b""
ended = 0
ended_at = 0.0
floor = int(os.environ.get("REHEARSAL_FREE") or 0)


def free():
    at = os.statvfs(os.path.dirname(os.path.abspath(log_path)))
    return at.f_bavail * at.f_frsize // 2 ** 20


least = free()
CONTROL = re.compile(rb"\x1b\[[0-9;?]*[A-Za-z]|\x1b[()][A-Z0-9]|\r")
with open(log_path, "wb", buffering=0) as raw, open(log_path + ".timed", "w", buffering=1) as timed:
    def write(text):
        now = time.monotonic()
        timed.write("%7.1f  %s\n" % (now - start, CONTROL.sub(b"", text).decode(errors="replace")))

    asked = False
    while True:
        now = time.monotonic()
        least = min(least, free())
        if not ended and (now - start > limit or least < floor):
            ended, ended_at = (124, now) if now - start > limit else (125, now)
            timed.write("%7.1f  [watch] stopped: %s\n" % (now - start, "over %d seconds" % limit if ended == 124 else "%d MB of disk left" % least))
            os.kill(pid, signal.SIGHUP)
        if ended and now - ended_at > 30:
            os.kill(pid, signal.SIGKILL)
            break
        ready, _, _ = select.select([fd], [], [], 0.5)
        if not ready:
            if line and not asked:
                plain = CONTROL.sub(b"", line)
                for pattern, text in answers:
                    if pattern.search(plain):
                        timed.write("%7.1f  [watch] answered: %s\n" % (time.monotonic() - start, plain.decode(errors="replace")))
                        os.write(fd, text + b"\r")
                        asked = True
                        break
            continue
        try:
            data = os.read(fd, 65536)
        except OSError:
            break
        if not data:
            break
        now = time.monotonic()
        if now - last >= SILENCE:
            timed.write("%7.1f  [watch] silent for %d seconds, after: %s\n" % (now - start, now - last, CONTROL.sub(b"", line).decode(errors="replace")[-120:] or "a whole line"))
        last = now
        raw.write(data)
        asked = False
        *whole, line = (line + data).split(b"\n")
        for text in whole:
            write(text)
    if line:
        write(line)
    _, status = os.waitpid(pid, 0)
    code = ended or os.waitstatus_to_exitcode(status)
    if code < 0:
        code = 128 - code
    timed.write("%7.1f  [watch] exit %d, never less than %d MB of disk free\n" % (time.monotonic() - start, code, least))
print("exit %d in %d seconds" % (code, time.monotonic() - start))
sys.exit(code)
