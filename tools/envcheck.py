"""What the VMs' scripts/validate.sh hold .env to alike. Imported from tools/:
lines by validate-lib.sh's env_checks, and Values by each directory's own
values check, which adds what its stacks need. Values reads the file and
collects what is wrong, and its finish prints that as the lines
validate-lib.sh's report takes. Standard library only.
"""
import importlib.util
import ipaddress
import os
import re
import shutil

import age_recipient

KEY = r"[A-Za-z_][A-Za-z0-9_]*"
URL = r"https?://[^\s\"\\]+"
LABEL = r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"


def lines(path):
    """The stacks read .env as Compose did (quadlet.py), more than KEY=value,
    and load_env reads nothing else. A quoted value, whitespace around it or
    around '=', a ' #' comment, a carriage return or an 'export' is one value
    in every container and another, or none, in every script. '$' is refused
    outright: the stacks interpolate it and load_env does not. A key given
    twice is one value to whichever reader takes the last."""
    out, seen = [], {}
    with open(path, newline="", encoding="utf-8") as fh:
        for n, raw in enumerate(fh, 1):
            line = raw.rstrip("\n")
            if line.endswith("\r"):
                out.append("line %d ends in a carriage return (CRLF): the stacks drop it, the scripts keep it" % n)
                line = line[:-1]
            if re.match(r"\s*(#|$)", line):
                continue
            m = re.match(r"(\s*)(export\s+)?(%s)(\s*)=(.*)$" % KEY, line)
            if not m:
                out.append("line %d is not KEY=value, so the scripts skip it" % n)
                continue
            lead, export, key, gap, value = m.groups()
            if key in seen:
                out.append("%s is set on line %d and again on line %d: one of them is ignored" % (key, seen[key], n))
            seen.setdefault(key, n)
            skipped = [why for wrong, why in ((lead, "is indented"), (export, "starts with 'export'"),
                                              (gap, "has a space before '='")) if wrong]
            where = "%s (line %d)" % (key, n)
            if skipped:
                out.append("%s %s: the stacks read it, the scripts skip the line" % (where, " and ".join(skipped)))
            elif value[:1] in ('"', "'"):
                out.append(where + " is quoted: the stacks strip the quotes, the scripts keep them")
            elif value != value.strip():
                out.append(where + " has whitespace around its value: the stacks trim it, the scripts keep it")
            elif " #" in value:
                out.append(where + " has ' #' in it: the stacks read the rest as a comment, the scripts as the value")
            elif "$" in value:
                out.append(where + " contains '$': the stacks interpolate it, the scripts do not")
    return out


def sso_secret():
    """sso-secret.py beside this file, whose name no import statement can give."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "sso-secret.py")
    spec = importlib.util.spec_from_file_location("sso_secret", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def within(path, root):
    path, root = os.path.normpath(path), os.path.normpath(root)
    return path == root or path.startswith(root + "/")


def parsed(make, value):
    try:
        return make(value)
    except ValueError:
        return None


class Values:
    """One .env's values, and what is wrong with them. The four or five the
    firewall is rendered from are judged by lib.sh's firewall_values, which
    firewall.sh and proxmox-firewall.sh run too and whose lines the caller
    passes in FIREWALL_VALUES. Here they are only related to the rest."""

    def __init__(self, path):
        self.env, self.out = {}, []
        with open(path, encoding="utf-8") as fh:
            for raw in fh:
                m = re.match(r"(%s)=(.*)$" % KEY, raw.rstrip("\n"))
                if m:
                    self.env[m.group(1)] = m.group(2)
        for line in os.environ["FIREWALL_VALUES"].splitlines():
            self.fail(line)
        self.pi = parsed(ipaddress.IPv4Address, self.get("PI_LAN_IP"))
        self.admin = parsed(lambda v: ipaddress.IPv4Network(v, strict=True), self.get("ADMIN_SUBNET"))
        self.resolvers = [r for r in (parsed(ipaddress.IPv4Address, s.strip())
                                      for s in self.get("DNS_SERVERS").split(",")) if r]

    def get(self, key):
        return self.env.get(key, "")

    def fail(self, msg):
        self.out.append("FAIL " + msg)

    def note(self, msg):
        self.out.append("NOTE " + msg)

    def required(self, names, generated=()):
        """NAMES are the operator's to give, GENERATED setup.sh's to make."""
        for keys, how in ((names, ""), (generated, " (./scripts/setup.sh --from env makes them)")):
            missing = [k for k in keys if not self.get(k)]
            if missing:
                self.fail("missing or empty in .env: " + ", ".join(missing) + how)

    def placeholders(self, *others):
        for k, v in self.env.items():
            if "example.com" in v or v in others:
                self.fail(f"{k} still holds the example's placeholder")

    def vm(self, name, containers=None):
        """The VM's own address, which only this script judges."""
        vm = parsed(ipaddress.IPv4Address, self.get(name))
        if vm is None:
            self.fail(f"{name}={self.get(name)!r} is not an IPv4 address")
            return None
        if vm == self.pi:
            self.fail(f"{name} and PI_LAN_IP are the same address")
        if containers and vm in ipaddress.ip_network(containers):
            self.fail(f"{name} {vm} is inside {containers}, the stack's container networks")
        if not vm.is_private:
            self.fail(f"{name} {vm} is not a private address")
        elif vm.is_unspecified or vm.is_loopback or vm.is_link_local or vm.is_reserved:
            self.fail(f"{name} {vm} is not a LAN host's address: it is unspecified, loopback, link-local or reserved")
        # The gateway refuses the same overlap from its side: the Pi
        # masquerades to PI_LAN_IP, and chain-admin must not admit the host it
        # protects.
        if self.admin and vm in self.admin:
            self.fail(f"ADMIN_SUBNET {self.admin} contains {name}: the gateway's validate.sh rejects that too")
        # Every container's resolvers are DNS_SERVERS. A VM runs none, and its
        # firewall answers no container.
        if vm in self.resolvers:
            self.fail(f"DNS_SERVERS names {name} {vm}, which runs no resolver and answers no container: every name the"
                      " containers look up would fail")
        return vm

    def domain(self):
        """The gateway routes each app's name in it, and the apps build their
        own addresses from it: a scheme, a path, a port or a capital in it
        breaks every one. An issuer is compared byte for byte."""
        if self.get("DOMAIN") and not re.fullmatch(rf"(?:{LABEL}\.)+{LABEL}", self.get("DOMAIN")):
            self.fail(f"DOMAIN={self.get('DOMAIN')!r} is not a bare domain name such as the gateway's, with no scheme,"
                      " path or port")
        elif self.get("DOMAIN") != self.get("DOMAIN").lower():
            self.fail(f"DOMAIN={self.get('DOMAIN')!r} is not in lower case, as the gateway's is")

    def account(self):
        for k in ("PUID", "PGID"):
            if not re.fullmatch(r"[1-9][0-9]{2,5}", self.get(k)):
                self.fail(f"{k} must be a numeric ID of 100 or more, not root's")
        if self.get("UMASK") not in ("002", "022", "027", "007"):
            self.fail(f"UMASK={self.get('UMASK')!r}: use 002, so the stack's group can write what any member writes")

    def roots(self, *names):
        """CONFIG_ROOT, BACKUP_DEST and each of NAMES, whole trees that no
        other may hold, nor the checkout."""
        repo = os.getcwd()
        for k in ("CONFIG_ROOT", "BACKUP_DEST", *names):
            v = self.get(k)
            if v and (not v.startswith("/") or v.rstrip("/") in ("", "/srv", "/mnt", "/home", "/var")):
                self.fail(f"{k}={v!r} must be an absolute directory of its own")
            elif v and (within(v, repo) or within(repo, v)):
                self.fail(f"{k}={v!r} and the repository are one tree or nested: what the containers and backup.sh"
                          " write would mix with the operator's checkout")
        config, dest = self.get("CONFIG_ROOT"), self.get("BACKUP_DEST")
        if dest and config and within(dest, config):
            self.fail(f"BACKUP_DEST={dest!r} is inside CONFIG_ROOT, which backup.sh archives whole, each archive would"
                      " hold every earlier one")
        elif dest and config and within(config, dest):
            self.fail(f"CONFIG_ROOT={config!r} is inside BACKUP_DEST, which backup.sh keeps root's alone and prunes,"
                      " drills and sweeps, so the stack's state would sit among its archives")
        # backup.sh's prune, the drill's choice and the sweep of a killed
        # run's files each list it with find, which does not follow a link it
        # starts from.
        if dest and os.path.islink(dest.rstrip("/")):
            self.fail(f"BACKUP_DEST={dest!r} is a link: the prune, the drill and the sweep would find nothing in it. "
                      "Name the directory it points to")
        if not re.fullmatch(r"[1-9][0-9]*", self.get("BACKUP_KEEP")):
            self.fail("BACKUP_KEEP must be a positive number of archives")

    def offbox(self, alone, required=""):
        """The recipient each archive's .env is encrypted to, checked to its
        checksum, as a mistyped one would fail only at night
        (age_recipient.py), and the copy off the VM. ALONE says where every
        archive stays while there is none, REQUIRED why the recipient is
        needed, where it is. The remote's value is never repeated: an inline
        connection string carries its key."""
        recipient, remote = self.get("BACKUP_AGE_RECIPIENT"), self.get("BACKUP_OFFBOX_REMOTE")
        if recipient and age_recipient.reason(recipient):
            self.fail("BACKUP_AGE_RECIPIENT " + age_recipient.reason(recipient))
        elif recipient and not shutil.which("age"):
            self.note("BACKUP_AGE_RECIPIENT is set, and age is not installed here: backup.sh leaves .env out of the"
                      " archive and fails: make packages")
        elif not recipient and required:
            self.fail("BACKUP_AGE_RECIPIENT is empty, and it is required: " + required)
        if not remote:
            self.note("BACKUP_OFFBOX_REMOTE is empty: " + alone)
            return
        name, colon, _ = remote.partition(":")
        if not recipient:
            self.fail("BACKUP_OFFBOX_REMOTE is set without BACKUP_AGE_RECIPIENT: schedule.sh installs no push, so"
                      " nothing leaves the VM, and backup-push.sh sends nothing off it in the clear")
        if not colon:
            self.fail("BACKUP_OFFBOX_REMOTE has no 'remote:' before its path. A bare path is a directory on this VM, the"
                      " one place an off-box copy must not be")
        elif not re.fullmatch(r"[A-Za-z0-9_.](?:[A-Za-z0-9_. -]*[A-Za-z0-9_.-])?", name):
            self.fail("BACKUP_OFFBOX_REMOTE is not a remote named in root's rclone.conf: an inline connection string or"
                      " a ',key=value' override puts the credential in rclone's command line and the journal: sudo"
                      " rclone config")
        elif recipient and not shutil.which("rclone"):
            self.note("BACKUP_OFFBOX_REMOTE is set, and rclone is not installed here: backup-push.sh cannot push: make"
                      " packages")

    def alert(self, name="ALERT_URL"):
        """alert.sh hands it to curl inside a double-quoted line of curl's own
        configuration, where a quote or a backslash would end or escape it.
        Never repeated: an ntfy topic is the credential."""
        if self.get(name) and not re.fullmatch(URL, self.get(name)):
            self.fail(f"{name} is not an http or https URL free of quotes, backslashes and whitespace, which alert.sh"
                      " needs")
        elif self.get(name).startswith("http://"):
            self.note(f"{name} is plain http: its topic, which is the credential, crosses the internet readable on the way")

    def profiles(self, known, run_only=()):
        """The profiles COMPOSE_PROFILES turns on, each of which must be one a
        service carries and none of RUN_ONLY's."""
        enabled = {p.strip() for p in self.get("COMPOSE_PROFILES").split(",")} - {""}
        for p in sorted(enabled):
            if p in run_only:
                self.fail(f"COMPOSE_PROFILES names {p!r}, whose services are run, never started: up would start a job"
                          " with no command, and up --wait fail as it exits")
            elif p not in known:
                self.fail(f"COMPOSE_PROFILES names {p!r}, which no service carries: a typo starts nothing and says"
                          " nothing")
        return enabled

    def compose_file(self):
        """The files COMPOSE_FILE names, each of which must be there."""
        files = self.get("COMPOSE_FILE").split(":")
        if files[0] != "compose.yaml":
            self.fail("COMPOSE_FILE must start with compose.yaml")
        for f in files:
            if f and not os.path.isfile(f):
                self.fail(f"COMPOSE_FILE names {f}, which does not exist")
        return files

    def strangers(self, example=".env.example"):
        """A key .env.example lacks is read by nothing. A typo in an optional
        one, BACKUP_OFFBOX_REMOTE say, turns its feature off without a word."""
        try:
            with open(example, encoding="utf-8") as fh:
                shipped = {m.group(1) for m in (re.match(r"(%s)=" % KEY, raw) for raw in fh) if m}
        except OSError as e:
            self.note(f"{example} could not be read ({e.strerror}), so .env's keys were NOT compared with it")
            return
        for k in sorted(set(self.env) - shipped):
            self.note(f"{k} is in .env and not in {example}, so nothing reads it: a typo, or a setting since retired")

    def finish(self, sound):
        """Prints everything found, after SOUND where nothing failed."""
        good = [] if any(line.startswith("FAIL ") for line in self.out) else ["OK " + sound]
        print("\n".join(good + self.out))
