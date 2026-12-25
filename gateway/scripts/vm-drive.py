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
Nor is the prompt that carries the nonce, whole or in part. In its place the
terminal shows a line once sudo is answered, or an ordinary prompt, with
VM_NAME for the VM, where the operator is to type. Everything else the VM
prints reaches the terminal as it comes, and what the operator types reaches
the VM, so a prompt it leaves is answered by hand. What ssh says before the
command starts is shown when the command never does. The nonce reaches the
VM's shell on the session's own input, never in argv. Exits as ssh does, with
the command's own status or 255, but with 130 once the operator has typed
Ctrl-C or the key for quit: the terminal is raw meanwhile, so either reaches the
VM alone, and this is how the caller hears of it. No prompt is answered after
that. A command that goes on past it, as a script does whose own child took the
signal and ended by itself, has STOP_WAIT seconds to end. Its session is then
closed, which ends it. Standard library only.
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

KEEP = b"Type 'keep' within 120s to persist: "
AFRESH = b"Logged in afresh over SSH? [y/N] "
MULLVAD = b"Mullvad account number: "
# sudo's words for a wrong password, and sudo-rs's. Each begins with its name
# but the first, as what follows an answer may quote a database's refusal.
WRONG = re.compile(rb"Sorry, try again|sudo: .*(?:incorrect password|[Aa]uthentication failed)")
STOP = re.compile(rb"[\x03\x1c]")
QUIET = 0.15
TAIL = 4096
WINDOW = 400
ECHO_WAIT = 1.0
STOP_WAIT = 15.0


class Terminal:
    """The operator's terminal, which shows what the VM prints but for the
    marker, sudo's prompt with the nonce in it: as sudo prints it, or in what
    sudo-rs puts round it. While the end of the output may be the marker's
    start, that much is held back until what follows tells. A marker with
    more after it is no prompt, and shows as the ordinary one."""

    def __init__(self, marker, ordinary):
        self.markers = (marker, b"[sudo: " + marker + b"] Password: ")
        # A copy cut short after its nonce shows without it all the same.
        self.copies = re.compile(b"|".join(re.escape(m) for m in (*self.markers, marker[:marker.index(b"]") + 1])))
        self.ordinary = ordinary
        self.held = b""
        self.passed = 0
        self.at_start = True

    def put(self, data):
        if data:
            self.at_start = data.endswith(b"\n")
        while data:
            data = data[os.write(sys.stdout.fileno(), data):]

    def show(self, data):
        data = self.held + data
        cut = len(data) - max(n for m in self.markers for n in range(len(m) + 1) if data.endswith(m[:n]))
        self.held = data[cut:]
        if cut:
            shown = self.copies.sub(lambda m: self.ordinary if m.group() in self.markers else b"[sudo]", data[:cut])
            self.put(shown[self.passed:])
            self.passed = 0

    def asked(self):
        """Whether the VM's last output is sudo's prompt, whole."""
        return self.held in self.markers

    def bracket(self):
        """Whether the bracket a marker starts with is held back alone. Other
        output may stop there, so it is passed on before the next bytes come.
        Each line shown in a marker's place starts with one as well."""
        return self.held == b"[" and not self.passed

    def pass_bracket(self):
        self.put(self.held)
        self.passed = 1

    def prompt(self, line):
        """A line in the place of sudo's prompt."""
        self.put(line[self.passed:])
        self.held, self.passed = b"", 0

    def say(self, text):
        """A line of the driver's own, beside what the VM prints."""
        self.put(b"%s[vm-drive] %s\r\n" % (b"" if self.at_start else b"\r\n", text.encode()))

    def close(self):
        """What is held back as the output ends is no marker, unless it has
        come to the nonce."""
        if b"[estate-" not in self.held:
            self.put(self.held[self.passed:])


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
    user, _, address = dest.rpartition("@")
    ordinary = b"[sudo] password for %s on %s: " % (user.encode(), (os.environ.get("VM_NAME") or address).encode())
    marker = b"[estate-%s] password: " % secrets.token_hex(8).encode()
    terminal = Terminal(marker, ordinary)
    mark = "vm-drive-%s" % secrets.token_hex(8)
    remote = ("stty -echo; printf '%%s\\n' %s; IFS= read -r p; stty echo; SUDO_PROMPT=$p; export SUDO_PROMPT; "
              "cd -- %s && exec %s" % (mark, shlex.quote(directory), " ".join(shlex.quote(c) for c in command)))
    started_by = mark.encode() + b"\r\n"

    pid, fd = pty.fork()
    if pid == 0:
        os.execvp("ssh", ["ssh", "-tt", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=30", dest, remote])
    copy_size(fd)
    signal.signal(signal.SIGWINCH, lambda *_: copy_size(fd))
    interactive = os.isatty(sys.stdin.fileno())
    saved = termios.tcgetattr(sys.stdin.fileno()) if interactive else None
    if interactive:
        tty.setraw(sys.stdin.fileno())

    started, tail, pending, since = False, b"", None, 0.0
    # What a keep or afresh answer did, said once the VM has echoed the answer,
    # so the line follows the answer, or after ECHO_WAIT with no echo.
    note, note_by = None, 0.0
    sudo_on, mullvad_on, window = bool(password), bool(account), None
    status, stopped, stop_by = 255, False, None
    try:
        while True:
            watch = [fd] + ([sys.stdin.fileno()] if interactive else [])
            due = [t for t in (since + QUIET if pending or terminal.bracket() else None, note_by if note else None, stop_by)
                   if t is not None]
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
                if not started:
                    tail += data
                    at = tail.find(started_by)
                    if at < 0:
                        tail = tail[-TAIL:]
                        continue
                    started = True
                    data, tail = tail[at + len(started_by):], b""
                    os.write(fd, marker + b"\r")
                if note and b"\n" in data:
                    cut = data.index(b"\n") + 1
                    terminal.show(data[:cut])
                    terminal.say(note)
                    terminal.show(data[cut:])
                    note = None
                else:
                    terminal.show(data)
                tail = (tail + data)[-TAIL:]
                if window is not None:
                    window += data
                    if WRONG.search(window):
                        sudo_on, window = False, None
                        terminal.say("sudo refused the password given, so it is yours to type.")
                    elif len(window) > WINDOW or window.count(b"\n") > 2:
                        window = None
                pending, since = None, time.monotonic()
                if terminal.asked():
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
                    if terminal.asked():
                        terminal.prompt(ordinary)
                    os.write(fd, typed)
                    pending = None
                    if STOP.search(typed) and not stopped:
                        stopped, stop_by = True, time.monotonic() + STOP_WAIT
            if stopped:
                pending = None
                if time.monotonic() >= stop_by:
                    terminal.say("the command on the VM goes on past Ctrl-C, so its session is closed.")
                    os.close(fd)
                    break
            if note and time.monotonic() >= note_by:
                terminal.say(note)
                note = None
            if time.monotonic() - since < QUIET:
                continue
            if terminal.bracket():
                terminal.pass_bracket()
            if pending:
                action, pending, tail = pending, None, b""
                if action == "sudo" and not sudo_on:
                    terminal.prompt(ordinary)
                elif action == "sudo":
                    # sudo ends the line itself, once it has read the answer.
                    terminal.prompt(b"[vm-drive] sudo was given the password.")
                    os.write(fd, password.encode() + b"\r")
                    window = b""
                elif action == "mullvad":
                    os.write(fd, account.encode() + b"\r")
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
        terminal.close()
        if note:
            terminal.say(note)
        if saved is not None:
            termios.tcsetattr(sys.stdin.fileno(), termios.TCSADRAIN, saved)
        if not started:
            terminal.put(tail)
        try:
            _, wait = os.waitpid(pid, 0)
            status = os.waitstatus_to_exitcode(wait)
        except ChildProcessError:
            pass
    if status < 0:
        status = 128 - status
    sys.exit(130 if stopped else status)


if __name__ == "__main__":
    main()
