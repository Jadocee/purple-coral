"""A command in a LAN VM's checkout, run from the Pi over SSH with the
operator's terminal relayed to it, and the prompts an install stops at
answered (docs/08-proxmox.md §10). scripts/vm-install.sh runs it:

  vm-drive.py <user>@<address> <directory> <command>...

It answers:
- sudo's prompt, which carries a nonce of this run's, with VM_SUDO_PASSWORD,
  until the lines after an answer say the password was wrong,
- "Type 'keep' within 120s to persist: " and "Logged in afresh over SSH? [y/N] ",
  with keep or y once a fresh login of this account's own passes, and with
  Enter, which reverts the change, once it fails,
- "Mullvad account number: ", once, with VM_MULLVAD_ACCOUNT.

Both values leave the environment as it starts, and neither is ever printed.
Everything else the VM prints reaches the terminal, and what the operator
types reaches the VM, so a prompt it leaves is answered by hand. What ssh says
before the command starts is shown when the command never does. The nonce
reaches the VM's shell on the session's own input, never in argv. Exits as
ssh does: the command's own status, or 255. Standard library only.
"""
import fcntl
import os
import pty
import re
import secrets
import select
import shlex
import signal
import struct
import subprocess
import sys
import termios
import time
import tty

KEEP = "Type 'keep' within 120s to persist: "
AFRESH = "Logged in afresh over SSH? [y/N] "
MULLVAD = "Mullvad account number: "
WRONG = re.compile(r"Sorry, try again|incorrect password|[Aa]uthentication failed")
QUIET = 0.15
TAIL = 4096
WINDOW = 400
ECHO_WAIT = 1.0


def say(text):
    """A line of the driver's own, beside what the VM prints."""
    os.write(sys.stdout.fileno(), ("\r\n[vm-drive] %s\r\n" % text).encode())


def fresh_login(dest):
    """Whether a new session of this account's reaches the VM now, on its
    held host key and keys alone, as the operator's next login would."""
    try:
        run = subprocess.run(
            ["ssh", "-n", "-o", "BatchMode=yes", "-o", "ControlMaster=no", "-o", "ControlPath=none",
             "-o", "ConnectTimeout=10", "-o", "StrictHostKeyChecking=yes", "-o", "PasswordAuthentication=no",
             "-o", "KbdInteractiveAuthentication=no", dest, "true"],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=30, check=False)
    except subprocess.TimeoutExpired:
        return False, "ssh gave no answer in 30 seconds"
    return run.returncode == 0, run.stderr.decode(errors="replace").strip()


def copy_size(fd):
    if os.isatty(sys.stdin.fileno()):
        try:
            size = fcntl.ioctl(sys.stdin.fileno(), termios.TIOCGWINSZ, b"\0" * 8)
            fcntl.ioctl(fd, termios.TIOCSWINSZ, size)
        except OSError:
            pass


def main():
    if len(sys.argv) < 4:
        sys.exit("usage: vm-drive.py <user>@<address> <directory> <command>...")
    dest, directory, command = sys.argv[1], sys.argv[2], sys.argv[3:]
    password = os.environ.pop("VM_SUDO_PASSWORD", "")
    account = os.environ.pop("VM_MULLVAD_ACCOUNT", "")
    nonce = secrets.token_hex(8)
    prompt = "[estate-%s] password: " % nonce
    sudo = re.compile(re.escape(prompt) + r"(\] Password: )?$")
    mark = "vm-drive-%s" % secrets.token_hex(8)
    remote = ("stty -echo; printf '%%s\\n' %s; IFS= read -r p; stty echo; SUDO_PROMPT=$p; export SUDO_PROMPT; "
              "cd -- %s && exec %s" % (mark, shlex.quote(directory), " ".join(shlex.quote(c) for c in command)))

    pid, fd = pty.fork()
    if pid == 0:
        os.execvp("ssh", ["ssh", "-tt", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=30", dest, remote])
    copy_size(fd)
    signal.signal(signal.SIGWINCH, lambda *_: copy_size(fd))
    interactive = os.isatty(sys.stdin.fileno())
    saved = termios.tcgetattr(sys.stdin.fileno()) if interactive else None
    if interactive:
        tty.setraw(sys.stdin.fileno())

    started, tail, pending, since = False, "", None, 0.0
    # What a keep or afresh answer did, said once the VM has echoed the answer,
    # so the line follows the answer, or after ECHO_WAIT with no echo.
    note, note_by = None, 0.0
    sudo_on, mullvad_on, window = bool(password), bool(account), None
    status = 255
    try:
        while True:
            watch = [fd] + ([sys.stdin.fileno()] if interactive else [])
            due = [t for t in (since + QUIET if pending else None, note_by if note else None) if t is not None]
            timeout = max(0.0, min(due) - time.monotonic()) if due else None
            try:
                ready, _, _ = select.select(watch, [], [], timeout)
            except InterruptedError:
                continue
            if fd in ready:
                try:
                    data = os.read(fd, 65536)
                except OSError:
                    data = b""
                if not data:
                    break
                text = data.decode(errors="replace")
                if not started:
                    tail += text
                    at = tail.find(mark + "\r\n")
                    if at < 0:
                        tail = tail[-TAIL:]
                        continue
                    started = True
                    rest = tail[at + len(mark) + 2:]
                    tail = ""
                    os.write(fd, (prompt + "\r").encode())
                    if rest:
                        os.write(sys.stdout.fileno(), rest.encode())
                        tail = rest
                    continue
                if note and b"\n" in data:
                    cut = data.index(b"\n") + 1
                    data = data[:cut] + ("[vm-drive] %s\r\n" % note).encode() + data[cut:]
                    note = None
                os.write(sys.stdout.fileno(), data)
                tail = (tail + text)[-TAIL:]
                if window is not None:
                    window += text
                    if WRONG.search(window):
                        sudo_on, window = False, None
                        say("sudo refused the password from the build, so it is yours to type.")
                    elif len(window) > WINDOW or window.count("\n") > 2:
                        window = None
                pending, since = None, time.monotonic()
                if sudo_on and sudo.search(tail):
                    pending = "sudo"
                elif tail.endswith(KEEP):
                    pending = "keep"
                elif tail.endswith(AFRESH):
                    pending = "afresh"
                elif mullvad_on and tail.endswith(MULLVAD):
                    pending = "mullvad"
            if interactive and sys.stdin.fileno() in ready:
                typed = os.read(sys.stdin.fileno(), 4096)
                if not typed:
                    interactive = False
                else:
                    os.write(fd, typed)
                    pending = None
            if note and time.monotonic() >= note_by:
                say(note)
                note = None
            if pending and time.monotonic() - since >= QUIET:
                action, pending, tail = pending, None, ""
                if action == "sudo":
                    os.write(fd, (password + "\r").encode())
                    window = ""
                elif action == "mullvad":
                    os.write(fd, (account + "\r").encode())
                    mullvad_on = False
                else:
                    ok, why = fresh_login(dest)
                    if ok:
                        os.write(fd, b"keep\r" if action == "keep" else b"y\r")
                        note = "a fresh login passed, so the change stays."
                    else:
                        os.write(fd, b"\r")
                        note = "a fresh login failed, so the change reverts: %s" % (why or "no reason given")
                    note_by = time.monotonic() + ECHO_WAIT
    finally:
        if note:
            say(note)
        if saved is not None:
            termios.tcsetattr(sys.stdin.fileno(), termios.TCSADRAIN, saved)
        if not started and tail:
            os.write(sys.stdout.fileno(), tail.encode())
        try:
            _, wait = os.waitpid(pid, 0)
            status = os.waitstatus_to_exitcode(wait)
        except ChildProcessError:
            pass
    if status < 0:
        status = 128 - status
    sys.exit(status)


if __name__ == "__main__":
    main()
