"""The values a VM's .env shares with the gateway's, carried from one to the
other through a pipe, so none is copied by hand and none touches a disk on
the way. From the admin machine, which reaches both over SSH:

  ssh <pi> 'cd /opt/selfhost/gateway && make vm-env VM=media' |
    ssh <vm> 'cd /opt/selfhost/media && make env-import'

  vm-env.py export VM    in gateway/: print VM's shared values from .env,
                         VM being media, apps, personal or renovate. It
                         refuses a terminal, as the values are secrets,
                         unless SHOW=1 is in its environment
  vm-env.py import       in a VM's directory: read them from stdin into its
                         .env, made from .env.example at mode 600 where there
                         is none, and name each key it changed

Shared means the same value on both sides: the household's zone, the Pi's
and the VM's addresses, the time zone, the alerts' URL and the household
notices', the SSH keys, the backups' recipient and the estate's registry. Renamed on the way are the
VM's seed and its clients' secrets, its profiles, its resolvers, the
Renovate VM's key for the Pi and, for the media VM's dashboard, which of the
apps and personal VMs the Pi routes to, with their profiles. A key goes only where the VM's .env.example
names it, and an empty value on the Pi is not sent. COMPOSE_PROFILES is the
VM's own once set, the Pi copying it back, so an import sets it only over
the example's value. Standard library only.
"""
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from envfile import load, save

VMS = ("media", "apps", "personal", "renovate")
SAME = ("TZ", "DOMAIN", "PI_LAN_IP", "ADMIN_SUBNET", "ALERT_URL", "HOUSEHOLD_ALERT_URL",
        "ADMIN_SSH_KEYS", "BACKUP_AGE_RECIPIENT", "IMAGE_REGISTRY", "GHCR_USER", "GHCR_TOKEN",
        "DOZZLE_AGENT_CERT", "DOZZLE_AGENT_KEY")
LINKS = ("LINK_APPS", "LINK_PERSONAL")
HEAD = "# vm-env %s"
TAIL = "# end"
CLIENT = re.compile(r"([A-Z0-9]+)_SSO_CLIENT_SECRET$")


def keys(path):
    return list(load(path)[1])


def wanted(vm, names):
    """Each key of the VM's .env.example that comes from the Pi, with the
    Pi's key it is read from, or None where it is worked out."""
    out = {}
    for name in names:
        client = CLIENT.match(name)
        if name in SAME or name == "VM_%s_HOST" % vm.upper():
            out[name] = name
        elif name == "SSO_SEED":
            out[name] = "%s_SSO_SEED" % vm.upper()
        elif name == "COMPOSE_PROFILES":
            out[name] = "%s_PROFILES" % vm.upper()
        elif client:
            out[name] = "%s_OIDC_CLIENT_SECRET" % client.group(1)
        elif name in ("DNS_SERVERS", "GATEWAY_STATUS_KEY") or name in LINKS:
            out[name] = None
    return out


def export(vm):
    if vm not in VMS:
        sys.exit("VM is one of %s, not '%s': make vm-env VM=media" % (", ".join(VMS), vm))
    if sys.stdout.isatty() and os.environ.get("SHOW") != "1":
        sys.exit("These are secrets, so they go to a pipe, not a terminal:\n"
                 "  ssh <pi> 'cd /opt/selfhost/gateway && make vm-env VM=%s' |\n"
                 "    ssh <the VM> 'cd /opt/selfhost/%s && make env-import'\n"
                 "SHOW=1 prints them here." % (vm, vm))
    example = os.path.join("..", vm, ".env.example")
    if not os.path.isfile(".env"):
        sys.exit("No .env here: run this in gateway/ on the Pi, once its setup has made one.")
    if not os.path.isfile(example):
        sys.exit("No %s: this checkout lacks %s/, which the Pi's holds." % (example, vm))
    env = load(".env")[1]
    lines, empty = [], []
    for name, source in wanted(vm, keys(example)).items():
        if name == "DNS_SERVERS":
            value = env.get("DNS_VIP") or env.get("PI_LAN_IP", "")
        elif name == "GATEWAY_STATUS_KEY":
            value = ""
            if env.get("RENOVATE_STATUS_KEY"):
                run = subprocess.run(["scripts/renovate-key.sh", "--show"], capture_output=True, text=True)
                if run.returncode:
                    sys.exit("scripts/renovate-key.sh --show failed: %s" % run.stderr.strip())
                value = run.stdout.strip()
        elif name in LINKS:
            other = name[len("LINK_"):]
            value = ""
            if env.get("VM_%s_HOST" % other):
                value = ",".join([other.lower()] + [p for p in env.get("%s_PROFILES" % other, "").split(",") if p])
        else:
            value = env.get(source, "")
        if value.startswith("generate-with"):
            value = ""
        if value or name in LINKS:
            lines.append("%s=%s" % (name, value))
        else:
            empty.append(source or name)
    print(HEAD % vm)
    print("\n".join(lines))
    print(TAIL)
    if empty:
        print("vm-env: empty here, so the VM keeps its own: %s" % ", ".join(empty), file=sys.stderr)
    if "VM_%s_HOST" % vm.upper() in empty:
        print("vm-env: set VM_%s_HOST here once the VM has its address, then make reload" % vm.upper(), file=sys.stderr)


def read(vm, allowed):
    if sys.stdin.isatty():
        sys.exit("Nothing to read: pipe the Pi's make vm-env VM=%s into this." % vm)
    lines = [line for line in sys.stdin.read().splitlines() if line.strip()]
    if not lines or lines[0] != HEAD % vm:
        found = lines[0] if lines else "nothing"
        sys.exit("Not the Pi's values for %s: the input begins %r. Nothing written." % (vm, found[:40]))
    if lines[-1] != TAIL:
        sys.exit("The input stops short of its end: the connection broke, or make vm-env failed. Nothing written.")
    values = {}
    for line in lines[1:-1]:
        key, sep, value = line.partition("=")
        if not sep or key not in allowed:
            sys.exit("The input holds %r, which %s's .env does not take from the Pi. Nothing written." % (key[:40], vm))
        values[key] = value
    return values


def import_():
    vm = os.path.basename(os.getcwd())
    if vm not in VMS or not os.path.isfile(".env.example"):
        sys.exit("Run this in a VM's directory, one of %s." % ", ".join(VMS))
    example_text, example = load(".env.example")
    values = read(vm, wanted(vm, list(example)))
    made = not os.path.exists(".env")
    if made:
        fd = os.open(".env", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(example_text)
    env = load(".env")[1]
    given = len(values)
    profiles = values.get("COMPOSE_PROFILES")
    if profiles is not None and env.get("COMPOSE_PROFILES", "") not in ("", example.get("COMPOSE_PROFILES", "")):
        del values["COMPOSE_PROFILES"]
        if env["COMPOSE_PROFILES"] != profiles:
            print("kept COMPOSE_PROFILES, this VM's own, which differs from the Pi's copy: "
                  "set the Pi's %s_PROFILES to it, then make reload there" % vm.upper())
    changes = [(k, v) for k, v in values.items() if env.get(k) != v]
    if changes:
        save(".env", load(".env")[0], changes)
    os.chmod(".env", 0o600)
    if made:
        print("made .env from .env.example, at mode 600")
    for key, _ in changes:
        print("set %s" % key)
    if changes:
        print("%d of the Pi's %d values changed here. make setup, or make reload once installed, applies them."
              % (len(changes), given))
    else:
        print("The Pi's %d values were here already, so nothing changed." % given)


def main():
    if sys.argv[1:2] == ["export"] and len(sys.argv) == 3:
        export(sys.argv[2])
    elif sys.argv[1:] == ["import"]:
        import_()
    else:
        sys.exit("usage: vm-env.py export VM | vm-env.py import")


if __name__ == "__main__":
    main()
