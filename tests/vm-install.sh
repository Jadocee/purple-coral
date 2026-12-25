#!/usr/bin/env bash
# shellcheck disable=SC2016  # expanded in the container's shells, not here
# gateway/scripts/vm-install.sh, make proxmox-vm, run in a Debian 13 container
# as an account of the Pi's runs it on a terminal, against a stand-in for the
# Proxmox host and its four VMs. root's sshd stands for the host, with qm,
# pvesm and pve-firewall answering from files. Each VM is an sshd of its own
# in a mount namespace of its own, where /opt/selfhost is that VM's alone and
# the stand-in guest agent runs. proxmox-vm.sh, proxmox-ssh.sh, the Pi's
# setup, smoke and monitors and each VM's setup, smoke and transcode are
# stand-ins that log what reached them, and wait where a case has the operator
# press Ctrl-C or lose the session. The rest is the estate's own:
# ssh-hold.sh, vm-drive.py, vm-env.py, envfile.py, renovate-key.sh, sudo and
# sudo-rs, and each VM's make env-import and make proxmox-firewall. A program
# answers the run's questions as the operator would, wrong answers first:
#
#   0. a host that can start no VM, the run stopped before any question
#   1. the media VM offered and made, its card handed over first, then
#      installed with Mullvad's number, its firewall, its card proved before
#      Start at boot, and its smoke test
#   1b. the personal VM named while .env holds no recipient for the backups
#      and age-keygen is not there: the packages step run first, and the VM
#      left out, alone and beside the apps VM. Ctrl-C at the question ends the
#      run, and a recipient that is refused stops it for any VM
#   2. the apps, Renovate and personal VMs named, the recipient given first:
#      the apps VM installed, the Renovate VM's setup failing its fresh login,
#      the personal VM's sudo refusing the build's password and its firewall
#      refusing the login. The media VM reloaded for the apps VM's links, on
#      the password asked for with the rest
#   3. the Renovate and apps VMs named again, made before, their steps taken
#      again, a printer altered in the Renovate VM to widen its firewall
#   3b. the apps VM's build left unfinished: kept when named and declined,
#      then offered, removed and made afresh, storage hdd made for it first
#
#   4. vm-drive.py alone, sudo's prompt cut at every byte, quoted in other
#      text, refused and left to the operator, or taken where the command
#      then quotes a refusal of its own, and Ctrl-C typed
#   5. setup.sh's vms step, with what it makes of how the installer ends, its
#      monitors step, which names the VMs not installed yet, and what each
#      VM's own setup says once it stops
#   6. the apps VM made afresh on a host whose vmbr0 is not VLAN-aware, with
#      storage hdd's disk holding ext4: wiped once wipe is typed, then the
#      bridge and the pool made in one run of the host's script. The media VM,
#      its own install not finished and declined, is not reloaded for it
#   7. storage hdd not made, so the apps VM waits for it
#   8. the apps VM's first boot reaching nothing, first with the personal VM
#      left out for want of a recipient, its build that did not finish kept,
#      then with that VM's build after it not tried, then the personal VM's,
#      the apps VM made before it going on
#   9. vmbr0 still not VLAN-aware after the host's run, so no VM is made
#   10. the personal VM made, its restart not back, its passwords kept
#   11. the Renovate VM made before, its .env holding no token
#   11b. the Pi's reload failing before the Renovate VM's install, then
#      repeated by the next run, though .env no longer changes
#   12. the media VM made before, holding Mullvad's key, the account changed:
#      a new key by its mullvad.sh --replace, the new number answered
#   13. the media VM again, the account not changed: nothing asked of it. The
#      Pi's own smoke test fails, which leaves the VM installed
#   14. the host lost part-way, so the run ends before its VM is finished
#   15. the media VM's setup going on without two steps, make transcode
#      failing, and its smoke test and the apps VM's: both installed all the
#      same, Start at boot left off, and what is left named at the end
#   16. make transcode passing where the media VM's setup went on without it,
#      and the apps VM's setup stopped, though by a step whose status is 3
#   17. the media VM with no card, so nothing to prove before Start at boot
#   18. its card failing make transcode with Start at boot on already
#   19. the media VM's own reload, for the apps VM, going on without a step
#   20. no VM named: what the last runs left on the media VM offered again,
#      with each line of it, and nothing asked once all of it is in place
#   20b. the media VM off, as a restart of its host leaves it: offered for what
#      its last run left, and started before any question is asked of it. One
#      that does not start, or whose guest agent never answers, is left out,
#      and no password is asked for the links of one not taken
#   21. Ctrl-C in the first VM's setup, in the clone and the checkout after
#      it, in the Pi's reload, once a build has shown its passwords, while a
#      firewall is on trial, at the Pi's smoke test and at a hidden question,
#      and a session lost with a firewall on trial: the run ends there, says
#      how far each VM came and leaves nothing half done
#   21b. a second run while one is under way, which asks and does nothing
#   22. the media VM made afresh, its card kept back, so without the ollama
#      profile, there and on the Pi
#   23. and again, its card given but still on the host's driver after the
#      restart
#
# Each case states what it expects, and the run exits 1 if any does not
# hold. Run it when vm-install.sh, vm-drive.py, ssh-hold.sh or setup.sh's
# monitors or vms step changes.
#
#   tests/vm-install.sh    needs Podman, or Docker, and Debian's archive over
#                          HTTP
#
# The container runs on the host's network so that a proxy the caller's
# environment names is reachable, so each sshd listens on 127.0.0.1 alone,
# from 22431 to 22435. It may make mount namespaces, for the VMs' checkouts,
# and device nodes, for the host's /dev/kvm.
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"

if [[ "${1:-}" != --inside ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  "${engine}" run --rm --network host --cap-add SYS_ADMIN --cap-add MKNOD -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY \
    -e http_proxy -e https_proxy -e no_proxy -v "${ROOT}:/tree:ro" "${IMAGE}" \
    bash /tree/tests/vm-install.sh --inside
  exit $?
fi

# --- inside the container, as root -------------------------------------------
passed=0
failed=0
section() { printf '\n== %s\n' "$1"; }
expect() {
  local what="$1"
  shift
  if "$@"; then
    passed=$((passed + 1)); printf 'PASS  %s\n' "${what}"
  else
    failed=$((failed + 1)); printf 'FAIL  %s\n' "${what}"
    # The run's whole transcript at its first failure, a pointer after.
    if [[ -n "${out:-}" && "${out}" != "${shown:-}" ]]; then
      sed 's/^/      | /' <<<"${out}"
      shown="${out}"
    elif [[ -n "${out:-}" ]]; then
      echo "      | (the run's transcript is above)"
    fi
  fi
}
has() { grep -qF -- "$2" <<<"$1"; }
lacks() { ! grep -qF -- "$2" <<<"$1"; }
times() { [[ "$(grep -cF -- "$2" <<<"$1")" == "$3" ]]; }
# Each mark in the text, one after another.
in_order() {
  python3 -I -c 'import sys
text, at = sys.argv[1], 0
for mark in sys.argv[2:]:
    at = text.find(mark, at) + 1
    if not at:
        sys.exit(1)' "$@"
}
line_is() { [[ "$(sed -n "s/^$2=//p" "$1" | tail -n 1)" == "$3" ]]; }

export DEBIAN_FRONTEND=noninteractive
printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d
apt-get update -qq >/dev/null 2>&1 || { echo "apt-get update failed: is Debian's archive reachable?"; exit 2; }
/tree/tools/host-packages.sh /tree/media --sources >/dev/null ||
  { echo "tools/host-packages.sh --sources could not write Debian's backports and their pin"; exit 2; }
apt-get install -y -qq --no-install-recommends openssh-server openssh-client make python3 python3-yaml git sudo sudo-rs \
  >/dev/null 2>&1 || { echo "apt-get could not install OpenSSH, make, Python, git, sudo and sudo-rs"; exit 2; }
grep -qx ssh-mldsa44-ed25519 < <(ssh -Q HostKeyAlgorithms) ||
  { echo "This OpenSSH takes no post-quantum host key: are trixie's backports reachable?"; exit 2; }
RS=/usr/lib/cargo/bin/sudo
[[ -x "${RS}" ]] || { echo "sudo-rs is not at ${RS}, where tools/sudo-rs.sh finds it"; exit 2; }

declare -A PORT=([host]=22431 [media]=22432 [apps]=22433 [personal]=22434 [renovate]=22435)
declare -A ADDR=([host]=192.0.2.9 [media]=192.0.2.22 [apps]=192.0.2.21 [personal]=192.0.2.23 [renovate]=192.0.2.24)
VMS=(media apps personal renovate)
OH=/home/op
PC=/tmp/pc
L=/tmp/log

# hold STAGE: a stand-in says it is at a stage and waits there while
# /tmp/log/hold-STAGE exists, as the real one is at work for minutes. The
# wait's own length tells it from any other.
cat >/usr/local/lib/hold.sh <<'HOLD'
hold() { if [ -e "/tmp/log/hold-$1" ]; then echo "At $1."; sleep 20.5; fi; }
HOLD
# Whether none of them waits any more, within 10 seconds.
let_go() {
  local _
  for _ in $(seq 20); do
    grep -qsxzE '20[.]5' /proc/[0-9]*/cmdline || return 0
    sleep 0.5
  done
  return 1
}

# --- the host and its VMs ------------------------------------------------------
useradd -m -s /bin/bash -G sudo op
echo 'op:op-sudo-pw' | chpasswd
as_op() { runuser -u op -- env HOME="${OH}" "$@"; }
as_op ssh-keygen -q -t ed25519 -N '' -C op@pi -f "${OH}/.ssh/id_ed25519"
install -d -m 0700 /root/.ssh
cp "${OH}/.ssh/id_ed25519.pub" /root/.ssh/authorized_keys
install -m 0644 "${OH}/.ssh/id_ed25519.pub" /etc/ssh/op.keys
# The Pi's systemd, which runs the dashboard's summary of the pins on request.
printf '#!/bin/sh\necho "systemctl $* uid=$(id -u)" >>/tmp/log/pi\n' >/usr/local/sbin/systemctl
chmod 0755 /usr/local/sbin/systemctl
[[ -f /etc/ssh/ssh_host_ed25519_key ]] || ssh-keygen -q -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key
[[ -f /etc/ssh/ssh_host_mldsa44_ed25519_key ]] || ssh-keygen -q -t mldsa44-ed25519 -N '' -f /etc/ssh/ssh_host_mldsa44_ed25519_key
PQ="$(cut -d' ' -f1,2 /etc/ssh/ssh_host_mldsa44_ed25519_key.pub)"
install -d -m 0755 /run/sshd /etc/pve /etc/pve/firewall /etc/pve/qemu-server /var/lib/fakeqm /usr/local/libexec /opt/selfhost
# Where each VM's schedule step enables its smoke test, which the stand-in
# setups write as op.
install -d -m 0755 -o op /etc/systemd/system/timers.target.wants
install -d -m 0777 "${L}"
echo nouveau >/var/lib/fakeqm/nvidia
touch /var/lib/fakeqm/hdd
# The node the kernel makes once kvm_amd or kvm_intel loads, which the real
# survey looks for in section 5.
[[ -c /dev/kvm ]] || mknod /dev/kvm c 10 232 || { echo "mknod could not make /dev/kvm: is the container given MKNOD?"; exit 2; }

sshd_conf() {
  printf 'Port %s\nListenAddress 127.0.0.1\nHostKey /etc/ssh/ssh_host_mldsa44_ed25519_key\n' "$2"
  printf 'HostKey /etc/ssh/ssh_host_ed25519_key\nHostKeyAlgorithms ssh-mldsa44-ed25519,ssh-ed25519\n'
  printf 'PidFile /run/sshd-%s.pid\nUsePAM no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' "$1"
}
{ sshd_conf host "${PORT[host]}"; printf 'PermitRootLogin prohibit-password\nAllowUsers root\n'; } >/etc/ssh/test-host.conf
for vm in "${VMS[@]}"; do
  { sshd_conf "${vm}" "${PORT[${vm}]}"
    printf 'PermitRootLogin no\nAllowUsers op\nAuthorizedKeysFile none\n'
    printf 'AuthorizedKeysCommand /usr/local/libexec/vm-keys %s\nAuthorizedKeysCommandUser nobody\n' "${vm}"
  } >"/etc/ssh/test-${vm}.conf"
done
# op's key on each VM, but none on the personal VM while its firewall file is
# on the host, or on the Renovate VM while its setup holds a change unkept.
cat >/usr/local/libexec/vm-keys <<'KEYS'
#!/bin/sh
case "$1" in
  personal) [ -e /etc/pve/firewall/110.fw ] && exit 0 ;;
  renovate) [ -e /tmp/deny-renovate ] && exit 0 ;;
esac
exec cat /etc/ssh/op.keys
KEYS
chmod 0755 /usr/local/libexec/vm-keys

/usr/sbin/sshd -f /etc/ssh/test-host.conf || { echo "The host's sshd did not start"; exit 2; }
for vm in "${VMS[@]}"; do
  install -d -m 0755 "/vm/${vm}"
  unshare -m --propagation private sh -c 'mount --bind "/vm/$1" /opt/selfhost && exec /usr/sbin/sshd -D -f "/etc/ssh/test-$1.conf"' \
    sh "${vm}" &
  echo $! >"/run/vm-${vm}.ns"
done
for port in "${PORT[@]}"; do
  for _ in $(seq 50); do
    if (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then continue 2; fi
    sleep 0.2
  done
  echo "No sshd answers on ${port}"; exit 2
done

# qm as the host answers it, from the VMs' files: list, config, start, set
# --onboot and guest exec, which runs in the VM's mount namespace as its agent
# would. While agent-slow exists no command there ends in its time, for which qm
# prints the process alone. A VM is off while off-<vm> exists, does not start
# while no-start-<vm> does, and leaves as many commands unanswered as
# agent-late-<vm> says.
cat >/usr/local/sbin/qm <<'QM'
#!/usr/bin/python3 -I
import json, os, re, subprocess, sys

CONF = "/etc/pve/qemu-server"


def conf(vmid):
    with open(os.path.join(CONF, vmid + ".conf")) as f:
        return f.read()


def name(vmid):
    return re.search(r"^name: (\S+)$", conf(vmid), re.M).group(1)


def state(what, vmid):
    return "/var/lib/fakeqm/%s-%s" % (what, name(vmid))


args = sys.argv[1:]
with open("/tmp/log/qm", "a") as f:
    f.write(" ".join(args) + "\n")
if args[:1] == ["list"]:
    print("      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID")
    for c in sorted(c for c in os.listdir(CONF) if c.endswith(".conf")):
        vmid = c[:-5]
        off = os.path.exists(state("off", vmid))
        print("%10s %-20s %-10s %-10s %-12s %s" % (vmid, name(vmid), "stopped" if off else "running", 2048, "32.00",
                                                   0 if off else 1000 + int(vmid)))
elif args[:1] == ["config"]:
    sys.stdout.write(conf(args[1]))
elif args[:1] == ["start"]:
    if os.path.exists(state("no-start", args[1])):
        sys.exit("start failed: the test's stand-in keeps VM %s off" % args[1])
    if "hostpci0: " in conf(args[1]):
        print("failed to reset PCI device '0000:01:00.1', but trying to continue as not all devices need a reset", file=sys.stderr)
    os.remove(state("off", args[1]))
elif args[:1] == ["set"] and args[2:] == ["--onboot", "1"]:
    was = conf(args[1])
    with open(os.path.join(CONF, args[1] + ".conf"), "w") as f:
        f.write(re.sub(r"(?m)^onboot: .*$", "onboot: 1", was))
elif args[:2] == ["guest", "exec"]:
    vmid, rest = args[2], args[3:]
    if rest[:1] == ["--timeout"]:
        rest = rest[2:]
    if rest[:1] == ["--"]:
        rest = rest[1:]
    if os.path.exists("/var/lib/fakeqm/agent-slow"):
        print(json.dumps({"pid": 4242}, indent=4))
        sys.exit()
    if os.path.exists(state("off", vmid)):
        sys.exit("VM %s is not running" % vmid)
    if os.path.exists(state("agent-late", vmid)):
        with open(state("agent-late", vmid)) as f:
            more = int(f.read()) - 1
        if more:
            with open(state("agent-late", vmid), "w") as f:
                f.write(str(more))
        else:
            os.remove(state("agent-late", vmid))
        sys.exit("QEMU guest agent is not running")
    with open("/run/vm-%s.ns" % name(vmid)) as f:
        pid = f.read().strip()
    run = subprocess.run(["nsenter", "-t", pid, "-m", "--"] + rest, stdin=subprocess.DEVNULL,
                         capture_output=True, text=True, check=False)
    print(json.dumps({"exitcode": run.returncode, "exited": 1, "out-data": run.stdout}, indent=4))
else:
    sys.exit("qm: the test's stand-in takes no %s" % " ".join(args))
QM
# pvesm says whether storage hdd is there, and where a snippet is, by which
# the real survey tells a build that did not finish.
cat >/usr/local/sbin/pvesm <<'PVESM'
#!/bin/sh
case "$*" in
  "status --storage hdd") [ -e /var/lib/fakeqm/hdd ] ;;
  "path local:snippets/"*) echo "/var/lib/vz/snippets/${2#local:snippets/}" ;;
  *) exit 1 ;;
esac
PVESM
printf '#!/bin/sh\n[ "$1" = status ] && echo "Status: enabled/running"\n' >/usr/local/sbin/pve-firewall
chmod 0755 /usr/local/sbin/qm /usr/local/sbin/pvesm /usr/local/sbin/pve-firewall

# --- the repository, with the stand-ins committed in it ------------------------
install -d -m 0755 /tmp/src /tmp/real
git -c safe.directory='*' -C /tree ls-files -z --cached --others --exclude-standard >/tmp/files
tar -C /tree --null -T /tmp/files --ignore-failed-read -cf /tmp/tree.tar 2>/dev/null
tar -C /tmp/src -xf /tmp/tree.tar
tar -C /tmp/real -xf /tmp/tree.tar
# The real survey of section 5 with vmbr0's bridge files under /fake/net, as
# the container's network is the machine's own, which has no vmbr0.
sed -i 's#^BRIDGE_SYS=/sys/class/net/vmbr0/bridge$#BRIDGE_SYS=/fake/net/vmbr0/bridge#' /tmp/real/gateway/scripts/proxmox-vm.sh
grep -qx 'BRIDGE_SYS=/fake/net/vmbr0/bridge' /tmp/real/gateway/scripts/proxmox-vm.sh ||
  { echo "proxmox-vm.sh names vmbr0's bridge files on no line this test can move."; exit 2; }
install -d -m 0755 /fake/net/vmbr0/bridge
echo 1 >/fake/net/vmbr0/bridge/vlan_filtering

cat >/tmp/src/gateway/scripts/proxmox-vm.sh <<'FAKE'
#!/usr/bin/env bash
# The test's stand-in for proxmox-vm.sh on the host: --survey from the test's
# files, --remove, --wipe and a build that writes the VM's file and prints
# what the real one prints as it ends. A VM whose file names cicustom is a
# build that did not finish, stopped. /var/lib/fakeqm/bridge holds the
# bridge's state where it is not yes, holds-<disk> what a free disk holds
# where it is not blank, and fails-<vm> the code a build's first boot fails
# with.
set -u
holds() { if [[ -s "/var/lib/fakeqm/holds-$1" ]]; then cat "/var/lib/fakeqm/holds-$1"; else printf 'blank\t-'; fi; }
[[ ! -e /var/lib/fakeqm/host-gone ]] || { echo "The host shuts down." >&2; exit 1; }
if [[ "${1:-}" == --survey ]]; then
  if [[ -s /var/lib/fakeqm/kvm ]]; then printf 'kvm\tno\t%s\n' "$(cat /var/lib/fakeqm/kvm)"; else printf 'kvm\tyes\n'; fi
  if [[ -s /var/lib/fakeqm/bridge ]]; then printf 'bridge\t%s\n' "$(cat /var/lib/fakeqm/bridge)"; else printf 'bridge\tyes\n'; fi
  for c in /etc/pve/qemu-server/*.conf; do
    [[ -e "${c}" ]] || continue
    id="${c##*/}" state=running left=-
    [[ ! -e "/var/lib/fakeqm/off-$(sed -n 's/^name: //p' "${c}")" ]] || state=stopped
    if grep -q '^cicustom: ' "${c}"; then state=stopped left=unfinished; fi
    printf 'vm\t%s\t%s\t%s\t%s\t%s\n' "${id%.conf}" "$(sed -n 's/^name: //p' "${c}")" "${state}" \
      "$(sed -n 's/^net0: [a-z0-9]*=\([0-9A-F:]*\),.*/\1/p' "${c}")" "${left}"
  done
  printf 'card\t0000:00:02.0\tIntel\ti915\t1\n'
  printf 'card\t0000:01:00.0\tNVIDIA\t%s\t0\n' "$(cat /var/lib/fakeqm/nvidia)"
  printf 'card\t0000:05:00.0\tother\tnone\t0\n'
  printf 'disk\t/dev/disk/by-id/ata-HOST\t/dev/sda\t256G HOST\thost\t-\t-\n'
  use=free h="$(holds LIBRARY)"
  if grep -qs ata-LIBRARY /etc/pve/qemu-server/*.conf; then use="vm 108" h="$(printf -- '-\t-')"; fi
  printf 'disk\t/dev/disk/by-id/ata-LIBRARY\t/dev/sdb\t4T LIBRARY\t%s\t%s\n' "${use}" "${h}"
  printf 'disk\t/dev/disk/by-id/ata-SPARE\t/dev/sdc\t-\tfree\t%s\n' "$(holds SPARE)"
  if [[ -e /var/lib/fakeqm/hdd ]]; then printf 'hdd\tyes\n'; else printf 'hdd\tno\n'; fi
  exit 0
fi
if [[ "${1:-}" == --wipe ]]; then
  echo "--wipe $2" >>/tmp/log/wiped
  echo "Wiped $2, which held $(holds "${2##*/ata-}" | cut -f2)."
  rm -f "/var/lib/fakeqm/holds-${2##*/ata-}"
  exit 0
fi
if [[ "${1:-}" == --remove ]]; then
  echo "--remove $2" >>/tmp/log/removed
  rm -f "/etc/pve/qemu-server/$2.conf" "/etc/pve/firewall/$2.fw"
  echo "Removed VM $2, a build that did not finish, with its snippets."
  exit 0
fi
printf 'FROM_PI=%s %s\n' "${FROM_PI:-}" "$*" >>/tmp/log/builds
vm="$1" ip="${2%/*}" user="$3" gpu="" disk=""
declare -A ID=([media]=108 [apps]=109 [personal]=110 [renovate]=111)
id="${ID[${vm}]}"
while (( $# )); do
  case "$1" in
    --gpu) gpu="$2"; shift ;;
    --data-disk) disk="$2"; shift ;;
  esac
  shift
done
echo "Creating VM ${id}, ${vm}: 2 cores, 2048 MiB, a 32 GiB disk on local-lvm."
if [[ -s "/var/lib/fakeqm/fails-${vm}" ]]; then
  printf 'name: %s\ncicustom: user=local:snippets/estate-%s-user.yaml\nnet0: virtio=BC:24:11:00:01:%02X,bridge=vmbr0,firewall=1\n' \
    "${vm}" "${vm}" "${id}" >"/etc/pve/qemu-server/${id}.conf"
  echo "VM ${id} powered itself off on its first boot, as cloud-init could not install and start its guest agent." >&2
  echo "It held ${ip}/24, but neither 192.0.2.1 nor 192.0.2.53 answered its ARP, so it reached nothing on the LAN." >&2
  exit "$(cat "/var/lib/fakeqm/fails-${vm}")"
fi
{
  echo "name: ${vm}"
  if [[ "${vm}" == media ]]; then echo "onboot: 0"; else echo "onboot: 1"; fi
  printf 'net0: virtio=BC:24:11:00:01:%02X,bridge=vmbr0,firewall=1\n' "${id}"
  [[ -z "${disk}" ]] || echo "scsi1: ${disk},backup=0"
  [[ -z "${gpu}" ]] || echo "hostpci0: ${gpu},pcie=1"
} >"/etc/pve/qemu-server/${id}.conf"
pw=op-sudo-pw
[[ "${vm}" != personal ]] || pw=not-the-password
echo "VM ${id}'s first boot passed, and it starts afresh next. ${user} logs in over SSH with the key given. Its host keys, for known_hosts:"
for k in mldsa44_ed25519 ed25519; do printf '  %s %s\n' "${ip}" "$(cut -d' ' -f1,2 "/etc/ssh/ssh_host_${k}_key.pub")"; done
echo
echo "Keep these in the password manager. They are shown once more, as this run ends:"
echo "  ${user}'s password, for sudo:          ${pw}"
echo "  root's password, for the console alone: root-${vm}-pw"
. /usr/local/lib/hold.sh; hold "build-${vm}"
if [[ -e "/var/lib/fakeqm/restart-${vm}" ]]; then
  echo "VM ${id} started again, but its guest agent did not answer within 5 minutes. Debian is made all the same." >&2
  echo "Its Console in the web UI shows how far its boot got, and root's password above opens it." >&2
  exit 1
fi
echo
echo "VM ${id}, ${vm}, runs Debian 13 at ${ip}, with cloud-init off and its drive gone."
echo
[[ "${FROM_PI:-}" != 1 ]] || echo "make proxmox-vm installs it from the Pi next."
FAKE
cat >/tmp/src/gateway/scripts/proxmox-ssh.sh <<'FAKE'
#!/usr/bin/env bash
# The test's stand-in for proxmox-ssh.sh: the card handed over, as a restart
# leaves it, unless card-stays says it is not, or else vmbr0 made VLAN-aware,
# unless bridge-stays says it is not, and storage hdd made, unless hdd-fails
# says it is not. With host-goes the host answers no survey after it.
printf 'PROXMOX_RESTART=%s %s\n' "${PROXMOX_RESTART:-}" "$*" >>/tmp/log/proxmox-ssh
case " $* " in
  *" --gpu "*) ssh -n root@192.0.2.9 '[ -e /var/lib/fakeqm/card-stays ] || echo vfio-pci >/var/lib/fakeqm/nvidia' ;;
  *)
    ssh -n root@192.0.2.9 '[ -e /var/lib/fakeqm/bridge-stays ] || rm -f /var/lib/fakeqm/bridge
      [ ! -e /var/lib/fakeqm/host-goes ] || touch /var/lib/fakeqm/host-gone'
    case " $* " in
      *" --hdd "*)
        if ssh -n root@192.0.2.9 'test -e /var/lib/fakeqm/hdd-fails'; then
          echo "${2##*/} holds ext4, and the pool takes the disk whole. Nothing was changed." >&2
          exit 1
        fi
        ssh -n root@192.0.2.9 'touch /var/lib/fakeqm/hdd' ;;
    esac ;;
esac
FAKE
# The Pi's setup, whose packages step builds age-keygen, which a Pi set up
# before that step did lacks.
cat >/tmp/src/gateway/scripts/setup.sh <<'FAKE'
#!/usr/bin/env bash
echo "setup $* VM_INSTALL=${VM_INSTALL:-}" >>/tmp/log/pi
if [[ "$*" == "--only packages" ]]; then
  [[ ! -e /tmp/log/packages-fails ]] || exit 1
  printf '#!/bin/sh\nexit 1\n' >/tmp/log/age-keygen
  chmod 0755 /tmp/log/age-keygen
  exit 0
fi
[[ ! -e /tmp/log/pi-reload-fails ]] || exit 1
[[ ! -e /tmp/log/pi-reload-stopped ]] || exit 130
rm -f .reload-due
FAKE
ln -s /tmp/log/age-keygen /usr/local/bin/age-keygen
printf '#!/usr/bin/env bash\n. /usr/local/lib/hold.sh; hold smoke\necho "smoke uid=$(id -u)" >>/tmp/log/pi\n[[ ! -e /tmp/log/smoke-fails ]]\n' \
  >/tmp/src/gateway/scripts/smoke.sh
cat >/tmp/src/gateway/scripts/uptime-kuma.sh <<'FAKE'
#!/usr/bin/env bash
echo "monitors uid=$(id -u)$(printf ' [%s]' "$@")" >>/tmp/log/pi
echo "Media: 17 of 17 monitors up"
FAKE
# A VM's smoke test fails while smoke-fails-<vm> exists, and the media VM's
# card while transcode-fails does.
for vm in "${VMS[@]}"; do
  printf '#!/usr/bin/env bash\necho "smoke uid=$(id -u)" >>/tmp/log/vm-%s\n[[ ! -e /tmp/log/smoke-fails-%s ]]\n' "${vm}" "${vm}" \
    >"/tmp/src/${vm}/scripts/smoke.sh"
done
printf '#!/usr/bin/env bash\necho "transcode uid=$(id -u)" >>/tmp/log/vm-media\n[[ ! -e /tmp/log/transcode-fails ]]\n' \
  >/tmp/src/media/scripts/jellyfin-transcode.sh
# The media VM's mullvad.sh asks the number as the real one does.
printf '#!/usr/bin/env bash\nread -r -s -p "Mullvad account number: " account; echo\necho "mullvad.sh $* mullvad=${account}" >>/tmp/log/vm-media\n' \
  >/tmp/src/media/scripts/mullvad.sh
# Each VM's setup stops where the real one does: sudo, then the firewall's
# keep and the question after a fresh login, then its smoke test enabled as
# its schedule step does. The media VM's asks Mullvad's number while .env
# holds no key, and writes one, as its vpn step does. The personal
# VM's sudo is sudo-rs, and the Renovate VM's first run holds its change where
# no fresh login passes. While late-<vm> exists, a VM's setup and its reload
# go on without the steps it lists, as the media VM's does past one it serves
# without: exit 3, with those lines in .setup-left. While stops-3-<vm> does,
# a step whose own status is 3 stops the setup. The reload's steps need sudo
# as well.
setup_fake() {
  local vm="$1" sudo="$2" extra="$3"
  cat <<SETUP
#!/usr/bin/env bash
L=/tmp/log/vm-${vm}
rm -f .setup-left
. /usr/local/lib/hold.sh; hold setup-${vm}
ended() { [[ ! -e /tmp/log/late-${vm} ]] || { cp /tmp/log/late-${vm} .setup-left; exit 3; }; exit 0; }
if [[ "\${1:-}" == --reload ]]; then
  ${sudo} -k
  ${sudo} true || exit 1
  echo reload >>"\${L}"
  [[ ! -e /tmp/log/reload-fails ]] || exit 1
  ended
fi
[[ ! -e /tmp/log/stops-3-${vm} ]] || exit 3
echo "prompt=\${SUDO_PROMPT:-}" >>"\${L}"
echo "from_pi=\${FROM_PI:-}" >>"\${L}"
${sudo} -k
if ${sudo} true; then echo "sudo ok" >>"\${L}"; else echo "sudo refused" >>"\${L}"; exit 1; fi
${extra}
read -r -t 120 -p "Type 'keep' within 120s to persist: " answer || true
echo "keep=\${answer}" >>"\${L}"
if [[ "\${answer}" != keep ]]; then rm -f /tmp/deny-renovate; echo "Put back as it was."; exit 1; fi
read -r -t 120 -p "Logged in afresh over SSH? [y/N] " answer || echo
echo "afresh=\${answer}" >>"\${L}"
ln -sfn /etc/systemd/system/${vm}-smoke.timer /etc/systemd/system/timers.target.wants/${vm}-smoke.timer
ended
SETUP
}
setup_fake media sudo 'if ! grep -Eq "^WIREGUARD_PRIVATE_KEY=[A-Za-z0-9+/]{43}=$" .env; then
  read -r -s -p "Mullvad account number: " account; echo; echo "mullvad=${account}" >>"${L}"
  echo "WIREGUARD_PRIVATE_KEY=$(head -c 32 /dev/urandom | base64)" >>.env
fi' >/tmp/src/media/scripts/setup.sh
setup_fake apps sudo '' >/tmp/src/apps/scripts/setup.sh
setup_fake personal "${RS}" '' >/tmp/src/personal/scripts/setup.sh
setup_fake renovate sudo '[[ -e /tmp/log/renovate-once ]] || touch /tmp/log/renovate-once /tmp/deny-renovate' \
  >/tmp/src/renovate/scripts/setup.sh
chmod 0755 /tmp/src/gateway/scripts/*.sh /tmp/src/*/scripts/setup.sh /tmp/src/*/scripts/smoke.sh \
  /tmp/src/media/scripts/jellyfin-transcode.sh /tmp/src/media/scripts/mullvad.sh
chown -R op /tmp/src /tmp/real
G=(git -c user.name=test -c user.email=test@fixture.test)
as_op "${G[@]}" -C /tmp/src init -q -b main
as_op "${G[@]}" -C /tmp/src add -A
as_op "${G[@]}" -C /tmp/src commit -q -m tree
as_op git -C /tmp/src config uploadpack.allowFilter true
as_op git -C /tmp/src config uploadpack.allowAnySHA1InWant true
# git's own server side of the VMs' clones, which waits before it sends: the
# commits to a clone, or the files to the checkout after it.
cat >/usr/local/libexec/pack <<'PACK'
#!/bin/sh
. /usr/local/lib/hold.sh
hold clone >&2
if [ -e /tmp/log/hold-checkout ]; then
  if [ -e /tmp/log/sent ]; then hold checkout >&2; else touch /tmp/log/sent; fi
fi
exec "$@"
PACK
chmod 0755 /usr/local/libexec/pack
git config --system uploadpack.packObjectsHook /usr/local/libexec/pack
as_op git clone -q file:///tmp/src "${PC}" || { echo "The Pi's clone failed"; exit 2; }
sed -i 's/^FIREWALL_WAIT=20$/FIREWALL_WAIT=1/' "${PC}/gateway/scripts/vm-install.sh"

# The Pi's .env: the fixture's, on TEST-NET-1, with no VM yet.
python3 -I - /tree/tests/fixtures/gateway.env "${PC}/gateway/.env" <<'PY'
import re, sys
src, dst = sys.argv[1:3]
text = open(src, encoding="utf-8").read()
media = re.search(r"(?m)^MEDIA_PROFILES=(.*)$", text).group(1)
values = {"PROXMOX_HOST": "192.0.2.9", "PI_LAN_IP": "192.0.2.2", "LAN_SUBNET": "192.0.2.0/24",
          "ADMIN_SUBNET": "192.0.2.224/28", "DNS_VIP": "192.0.2.53", "STANDBY_LAN_IP": "192.0.2.3",
          "SECURITY_CONTACT": "mailto:security@example.com", "MEDIA_PROFILES": media + ",ollama,logs",
          "APPS_PROFILES": "convert,omada", "VM_MEDIA_HOST": "", "VM_APPS_HOST": "", "VM_PERSONAL_HOST": "",
          "VM_RENOVATE_HOST": "", "RENOVATE_HOST_KEY": "", "RENOVATE_STATUS_KEY": "", "DOZZLE_REMOTE_AGENTS": ""}
for k, v in values.items():
    text, n = re.subn(r"(?m)^%s=.*$" % k, lambda _, k=k, v=v: "%s=%s" % (k, v), text)
    if not n:
        text = text.rstrip("\n") + "\n%s=%s\n" % (k, v)
open(dst, "w", encoding="utf-8").write(text)
PY
chown op "${PC}/gateway/.env"
chmod 0600 "${PC}/gateway/.env"
AGE="$(sed -n 's/^BACKUP_AGE_RECIPIENT=//p' /tree/tests/fixtures/personal.env)"
[[ "${AGE}" == age1pq1* ]] || { echo "tests/fixtures/personal.env holds no post-quantum recipient"; exit 2; }

# op's ssh as make proxmox-host leaves it: the host held to its post-quantum
# key, and each address reaching its sshd on 127.0.0.1.
{
  echo "Include config.d/selfhost-proxmox.conf"
  for k in host "${VMS[@]}"; do
    printf 'Host %s\n    HostName 127.0.0.1\n    Port %s\n    HostKeyAlias %s\n' "${ADDR[${k}]}" "${PORT[${k}]}" "${ADDR[${k}]}"
  done
  printf 'Host 192.0.2.98\n    HostName 127.0.0.1\n    Port 22439\n    HostKeyAlias 192.0.2.98\n'
} >"${OH}/.ssh/config"
install -d -m 0700 "${OH}/.ssh/config.d"
printf 'Host 192.0.2.9\n    HostKeyAlgorithms ssh-mldsa44-ed25519\n' >"${OH}/.ssh/config.d/selfhost-proxmox.conf"
printf '192.0.2.9 %s\n' "${PQ}" >"${OH}/.ssh/known_hosts"
chown -R op "${OH}/.ssh"

# The operator at the terminal: the command on a terminal of its own as op,
# each step's answer typed once its pattern has shown and the output has
# paused. ^C is Ctrl-C, and ^HUP closes the terminal with the shell on it, as
# a session that drops does. Its status is the command's, or 124 when a pattern
# never shows, and it says so where the command left the terminal changed.
cat >/usr/local/lib/answer.py <<'ANSWER'
import os, pty, pwd, re, select, signal, sys, termios, time

steps_file, log_file, user, cmd = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
text = open(steps_file, encoding="utf-8").read()
lines = (text[:-1] if text.endswith("\n") else text).split("\n") if text else []
steps = [(re.compile(lines[i], re.S), lines[i + 1]) for i in range(0, len(lines) - 1, 2)]
pid, fd = pty.fork()
if pid == 0:
    pw = pwd.getpwnam(user)
    os.initgroups(user, pw.pw_gid)
    os.setgid(pw.pw_gid)
    os.setuid(pw.pw_uid)
    os.chdir(pw.pw_dir)
    env = {"HOME": pw.pw_dir, "USER": user, "LOGNAME": user, "PATH": "/usr/local/bin:/usr/bin:/bin",
           "TERM": "dumb", "LANG": "C.UTF-8"}
    os.execvpe(cmd[0], cmd, env)
log = open(log_file, "wb")
modes = termios.tcgetattr(fd)
seen, step, deadline, code = "", 0, time.monotonic() + 240, None
while True:
    ready, _, _ = select.select([fd], [], [], 0.3)
    if ready:
        try:
            data = os.read(fd, 65536)
        except OSError:
            data = b""
        if not data:
            if termios.tcgetattr(fd) != modes:
                log.write(b"\n[answer.py] the terminal is not as it was\n")
            break
        log.write(data)
        log.flush()
        seen += data.decode(errors="replace")
        continue
    if step < len(steps) and steps[step][0].search(seen):
        typed = steps[step][1]
        step, seen, deadline = step + 1, "", time.monotonic() + (240 if step + 1 < len(steps) else 900)
        if typed == "^HUP":
            os.close(fd)
            os.killpg(pid, signal.SIGHUP)
            break
        os.write(fd, b"\x03" if typed == "^C" else (typed + "\r").encode())
    elif time.monotonic() > deadline:
        what = steps[step][0].pattern if step < len(steps) else "the end"
        log.write(("\n[answer.py] waited in vain for: %s\n" % what).encode())
        os.killpg(pid, signal.SIGKILL)
        code = 124
        break
_, status = os.waitpid(pid, 0)
if code is None:
    code = os.waitstatus_to_exitcode(status) if step == len(steps) else 125
    if step < len(steps):
        log.write(("\n[answer.py] ended before: %s\n" % steps[step][0].pattern).encode())
sys.exit(code if code >= 0 else 128 - code)
ANSWER
# make proxmox-vm as op on a terminal, the steps on standard input, with this
# Pi's sudo password ahead of each go-ahead, where the run asks for it.
pi_run() {
  sed 's/^Go ahead/This Pi.s own sudo, .*password for op: $\nop-sudo-pw\n&/' >/tmp/steps
  python3 -I /usr/local/lib/answer.py /tmp/steps /tmp/transcript op \
    make -s --no-print-directory -C "${PC}/gateway" proxmox-vm "$@"
  rc=$?
  cat /tmp/transcript >>/tmp/transcripts
  out="$(tr -d '\r' </tmp/transcript)"
}
# The run's last part, from the heading over its line for each VM.
ending() { sed -n '/^== the VMs, and what is next for each$/,$p' <<<"${out}"; }
log() { cat "${L}/$1" 2>/dev/null; }
fw() { [[ -f "/etc/pve/firewall/$1.fw" ]]; }

# --- 0. no KVM --------------------------------------------------------------------
section "0. make proxmox-vm on a host that can start no VM"
echo "/dev/kvm is missing, as SVM is off in the firmware. Turn on SVM Mode in its setup (docs/08-proxmox.md §2)" >/var/lib/fakeqm/kvm
pi_run </dev/null
expect "the run stops" test "${rc}" = 2
expect "... before any question, saying why and how to tell it is put right" bash -c '[[ "$1" == *"$2"* && "$1" != *"Make and install"* &&
  "$1" != *"account on the VMs"* ]]' _ "${out}" "The host can start no VM, so nothing is asked or made: /dev/kvm is missing, as SVM is off in the firmware. Turn on SVM Mode in its setup (docs/08-proxmox.md §2). make proxmox-host CHECK=1 passes once it can."
expect "... and nothing made" test ! -e "${L}/builds"
rm -f /var/lib/fakeqm/kvm
printf 'missing\tthere is no bridge vmbr0 here, which every VM is on and which Proxmox'"'"'s installer makes (docs/08-proxmox.md §5)' \
  >/var/lib/fakeqm/bridge
pi_run </dev/null
expect "no vmbr0: the run stops before any question too, saying why" bash -c '[[ $1 == 2 && "$2" == *"$3"* && "$2" != *"Make and install"* ]] &&
  test ! -e "$4"' _ "${rc}" "${out}" \
  "Nothing is asked or made: there is no bridge vmbr0 here, which every VM is on and which Proxmox's installer makes (docs/08-proxmox.md §5)." \
  "${L}/builds"
rm -f /var/lib/fakeqm/bridge

# --- 1. the media VM, offered ----------------------------------------------------
section "1. make proxmox-vm, the media VM offered and made with its card and library disk"
printf 'media\tsdb1 (ext4, labelled media)' >/var/lib/fakeqm/holds-LIBRARY
profiles="$(sed -n 's/^MEDIA_PROFILES=//p' "${PC}/gateway/.env")"
pi_run <<'STEPS'
Make and install the media VM\? \[Y/n\] $
y
Make and install the apps VM\? \[Y/n\] $
n
Make and install the personal VM\? \[Y/n\] $
n
Make and install the Renovate VM\? \[Y/n\] $
n
account on the VMs \[op\]: $

The media VM's address \[192\.0\.2\.22\]: $
192.0.2.2
is \.env's PI_LAN_IP\..*address \[192\.0\.2\.22\]: $

Hand the NVIDIA card at 0000:01:00, on nouveau now, to the media VM\? The host restarts for it, with its guests\. \[Y/n\] $
y
Which\? \[0\] $
3
A number from 0 to 2\..*Which\? \[0\] $
1
Mullvad's account number, 16 digits, kept nowhere, or Enter to type it when the VM asks: $
123
That is not 16 digits\..*account number.*: $
1234 5678 9012 3456
Go ahead\? Each VM takes 20 minutes to an hour, and nothing more is asked\. \[Y/n\] $
y
STEPS
expect "the run passes" test "${rc}" = 0
expect "... the library disk offered among the free disks, with what each holds, the host's own left out" bash -c '[[
  "$1" == *"  1) /dev/disk/by-id/ata-LIBRARY (/dev/sdb, 4T LIBRARY): holds sdb1 (ext4, labelled media)"* &&
  "$1" == *"  2) /dev/disk/by-id/ata-SPARE (/dev/sdc): blank"* && "$1" != *ata-HOST* ]]' _ "${out}"
expect "... a library labelled media taken as it is, no wipe asked" bash -c '[[ "$1" != *"Type wipe"* && "$1" != *"wiped first"* ]] && test ! -e "$2"' \
  _ "${out}" "${L}/wiped"
expect "... the plan said back before anything changes" has "${out}" \
  "The media VM at 192.0.2.22, with the NVIDIA card at 0000:01:00 after the host's restart, /dev/disk/by-id/ata-LIBRARY."
expect "... the card handed over and the host restarted first" test "$(log proxmox-ssh)" = "PROXMOX_RESTART=yes --gpu 0000:01:00"
expect "... the VM made with its card, its disk and the Pi's resolver, from the Pi" test "$(log builds)" = \
  "FROM_PI=1 media 192.0.2.22/24 op --dns 192.0.2.53 --gpu 0000:01:00 --data-disk /dev/disk/by-id/ata-LIBRARY"
expect "... its address in the Pi's .env" line_is "${PC}/gateway/.env" VM_MEDIA_HOST 192.0.2.22
expect "... its Dozzle agent too, with logs among its profiles" line_is "${PC}/gateway/.env" DOZZLE_REMOTE_AGENTS "192.0.2.22:7007|media"
expect "... its profiles the Pi's, ollama among them for NVIDIA's card" bash -c '[[ "$1" == *,ollama,* ]] &&
  grep -qx "MEDIA_PROFILES=$1" "$2" && grep -qx "COMPOSE_PROFILES=$1" /vm/media/media/.env' _ "${profiles}" "${PC}/gateway/.env"
expect "... the Pi reloaded once, before the VM installs, told the VM install runs it" times "$(log pi)" "setup --reload VM_INSTALL=1" 1
expect "... this Pi's sudo asked once, before anything changes" python3 -I -c 'import sys
t = sys.argv[1]
sys.exit(0 if t.count("password for op") == 1 and -1 < t.find("[sudo] password for op: ") < t.find("Go ahead?") else 1)' "${out}"
g="$(as_op ssh -G 192.0.2.22)"
expect "op's ssh takes the VM's post-quantum host key alone" grep -qx 'hostkeyalgorithms ssh-mldsa44-ed25519' <<<"${g}"
expect "... from its own hold, included first" test "$(head -n 1 "${OH}/.ssh/config")" = "Include config.d/selfhost-media.conf"
expect "... its key in known_hosts, by the address" bash -c 'ssh-keygen -F 192.0.2.22 -f "$1" | grep -qF " $2"' _ "${OH}/.ssh/known_hosts" "${PQ}"
expect "the VM's checkout is op's, its directory and tools alone" bash -c '[[ "$(stat -c %U /vm/media)" == op &&
  -d /vm/media/.git && -f /vm/media/media/Makefile && -f /vm/media/tools/vm-env.py && ! -e /vm/media/gateway && ! -e /vm/media/apps ]]'
expect "... its .env op's alone, with the Pi's values" bash -c '[[ "$(stat -c "%a %U" /vm/media/media/.env)" == "600 op" ]] &&
  grep -qx PI_LAN_IP=192.0.2.2 /vm/media/media/.env && grep -qx VM_MEDIA_HOST=192.0.2.22 /vm/media/media/.env &&
  grep -qx DNS_SERVERS=192.0.2.53 /vm/media/media/.env'
v="$(log vm-media)"
expect "its setup's sudo answered on a prompt of the run's own" bash -c '[[ "$1" =~ prompt=\[estate-[0-9a-f]{16}\]\ password:\  &&
  "$1" == *"sudo ok"* && "$1" == *"from_pi=1"* ]]' _ "${v}"
expect "... a line shown in that prompt's place" grep -qx '\[vm-drive\] sudo was given the password\.' <<<"${out}"
expect "... the values the Pi leaves the VM named once" times "${out}" "so the VM keeps its own: " 1
expect "... Mullvad's number given, without its spaces" has "${v}" "mullvad=1234567890123456"
expect "... and shown nowhere" bash -c '[[ "$1" != *1234567890123456* && "$1" != *"1234 5678"* ]]' _ "${out}"
expect "... keep and the fresh login's question answered once a fresh login passed" bash -c '[[ "$1" == *keep=keep* &&
  "$1" == *afresh=y* && "$2" == *"a fresh login passed, so the change stays."* ]]' _ "${v}" "${out}"
expect "... each said on the line after the answer it gave" bash -c '[[ "$1" == *"to persist: keep"$'"'"'\n'"'"'"[vm-drive] a fresh login passed, so the change stays."* &&
  "$1" == *"[y/N] y"$'"'"'\n'"'"'"[vm-drive] a fresh login passed, so the change stays."* ]]' _ "${out}"
expect "its firewall on the host, printed on the Pi by the media VM's own printer" bash -c '[[ "$(head -n 1 /etc/pve/firewall/108.fw)" == "[OPTIONS]" ]] &&
  grep -A1 -x "\[IPSET ipfilter-net0\]" /etc/pve/firewall/108.fw | grep -qx 192.0.2.22 &&
  grep -q "^IN ACCEPT -source 192.0.2.2 " /etc/pve/firewall/108.fw'
expect "... kept once a fresh login passed through it" has "${out}" "A fresh login passed through it, so it stays."
expect "its firewall, then its card proved as root, then Start at boot, then its smoke test as root" bash -c '
  [[ "$(tail -n 2 <<<"$1")" == "transcode uid=0"$'"'"'\n'"'"'"smoke uid=0" ]] && grep -qx "onboot: 1" /etc/pve/qemu-server/108.conf' _ "${v}"
expect "... in that order" in_order "${out}" "== the media VM: make setup" "== the media VM: Proxmox's firewall around it" \
  "== the media VM: make transcode, then Start at boot" "VM 108 starts at boot from now on." "== the media VM: make smoke" "== the Pi: make smoke"
expect "then the Pi's make smoke, with no Renovate VM installed to read" bash -c '[[ "$(grep -c "smoke uid=0" <<<"$1")" == 1 &&
  "$1" != *gateway-updates-summary* ]]' _ "$(log pi)"
expect "... and what its monitors find, every VM they watch installed" bash -c '[[ "$(tail -n 1 <<<"$1")" == "monitors uid=0 [--look] [--not-installed] []" &&
  "$2" == *"== the Pi: what Uptime Kuma finds on the VMs now, within a minute"$'"'"'\n'"'"'"Media: 17 of 17 monitors up"* ]]' _ "$(log pi)" "${out}"
expect "the run ends with the reservation it leaves, with the VM's MAC, and the build's passwords" test "$(ending)" = \
"== the VMs, and what is next for each
The media VM, VM 108, is installed at 192.0.2.22. Reserve that address for BC:24:11:00:01:6C on the router (docs/05-router.md §1). Then its first run: ../media/docs/02-install.md, section 4.

Each VM's passwords, as its build showed them. Keep them in the password manager:
  the media VM, VM 108: op's, for sudo: op-sudo-pw
    root's, for its Console alone: root-media-pw"

# --- 1b. no recipient for the backups --------------------------------------------------
section "1b. the personal VM named while .env holds no BACKUP_AGE_RECIPIENT"
before="$(sha256sum <"${PC}/gateway/.env")"
builds="$(log builds)"
touch "${L}/packages-fails"
pi_run "VM=personal" <<'STEPS'
Which\? \[0\] $

STEPS
rm -f "${L}/packages-fails"
expect "asked before anything else, once the Pi's packages step was tried for age-keygen, and Enter leaves the personal VM out" bash -c '[[
  "$1" == *"== the Pi: its packages step, which builds age-keygen for the question after it, in a few minutes"*"Which? [0] "*"$2"*"No VM is left to make, so nothing was done."* &&
  "$1" != *"account on the VMs"* && "$3" == "setup --only packages VM_INSTALL=" ]]' _ "${out}" \
  "The personal VM is left out, as its validate step requires BACKUP_AGE_RECIPIENT: make packages, make age-key, then make proxmox-vm VM=personal." \
  "$(log pi | tail -n 1)"
expect "... the run exiting 3, as it names what is left" bash -c '[[ "$1" == 2 && "$2" == *"proxmox-vm] Error 3" ]]' _ "${rc}" "${out}"
pi_run "VM=personal apps" <<'STEPS'
Which\? \[0\] $
1
account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $
mailto:ops@home.fixture.test
The Omada devices' addresses, comma-separated: $
192.0.2.4,192.0.2.5
op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
n
STEPS
expect "a pair made here, once that step has built age-keygen, up to the terminal that cannot take one off its screen" bash -c '[[
  "$1" == *"== the Pi: its packages step"*"This terminal cannot take a key off its screen again"* && "$1" != *"There is no /usr/local/bin/age-keygen"* &&
  "$1" == *"requires BACKUP_AGE_RECIPIENT: make age-key, then make proxmox-vm VM=personal."* ]]' _ "${out}"
expect "... the VM named with it going on without it" bash -c '[[ "$1" == 0 && "$2" == *"The apps VM at 192.0.2.21"* &&
  "$2" != *"The personal VM at 192.0.2.23"* ]]' _ "${rc}" "${out}"
pi_run "VM=personal apps" <<'STEPS'
Which\? \[0\] $
^C
STEPS
expect "Ctrl-C at that question ends the run, not the personal VM's part in it" bash -c '[[ "$1" != 0 &&
  "$2" == *"No VM was changed, as the run ended before the go-ahead."*"proxmox-vm] Error 130" && "$2" != *"is left out"* && "$2" != *"account on the VMs"* ]]' \
  _ "${rc}" "${out}"
expect "... the packages step not taken again, as age-keygen is there" lacks "${out}" "its packages step"
expect "... .env as it was" test "$(sha256sum <"${PC}/gateway/.env")" = "${before}"
sed -i 's/^BACKUP_AGE_RECIPIENT=.*/BACKUP_AGE_RECIPIENT=age1ej70ugnd64m254rfzmexnlz52epe4smf2n65fn0h6j2ltg05f49qfk9g0d/' "${PC}/gateway/.env"
pi_run "VM=apps" <<'STEPS'
Which\? \[0\] $

STEPS
expect "an X25519 one, which every VM would take and refuse, stops the run for any VM once it is left" bash -c '[[ "$1" == 2 &&
  "$2" == *"is an X25519 recipient"* && "$2" == *"$3"* && "$2" != *"account on the VMs"* ]]' _ "${rc}" "${out}" \
  "make validate refuses that BACKUP_AGE_RECIPIENT here and on each VM, so nothing was done."
sed -i 's/^BACKUP_AGE_RECIPIENT=.*/BACKUP_AGE_RECIPIENT=/' "${PC}/gateway/.env"
expect "... and nothing made in any of the three" test "$(log builds)" = "${builds}"

# --- 2. three VMs named -------------------------------------------------------------
section "2. make proxmox-vm VM='apps renovate personal', the recipient given, two failing"
pi_run "VM=apps renovate personal" <<STEPS
Which\? \[0\] $
2
Paste it here, where it does not show, or press Enter to leave \.env as it is: $
${AGE}
account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

The Renovate VM's address \[192\.0\.2\.24\]: $
192.0.2.22
is the media VM's already\..*address \[192\.0\.2\.24\]: $
192.0.2.300
is no address in LAN_SUBNET, 192\.0\.2\.0/24\..*address \[192\.0\.2\.24\]: $
192.0.2.230
is in ADMIN_SUBNET, 192\.0\.2\.224/28,.*address \[192\.0\.2\.24\]: $

The personal VM's address \[192\.0\.2\.23\]: $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $
mailto:
as apps/\.env\.example says\..*SearXNG's contact.*: $
mailto:ops@localhost
as apps/\.env\.example says\..*SearXNG's contact.*: $
mailto:ops@home.fixture.test
The Omada devices' addresses, comma-separated: $
198.51.100.7
Addresses in LAN_SUBNET, 192\.0\.2\.0/24, comma-separated, and neither.*comma-separated: $
192.0.2.4,192.0.2.21
Addresses in LAN_SUBNET, 192\.0\.2\.0/24, comma-separated, and neither.*comma-separated: $
192.0.2.4,192.0.2.5
GitHub token, github_pat_ and the rest: $
nope
That is no GitHub token: github_pat_.*for a classic one\..*the rest: $
github_pat_TESTTOKEN123
op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\? Each VM takes 20 minutes to an hour, and nothing more is asked\. \[Y/n\] $
y
sudo refused the password given, so it is yours to type\.\s+\[sudo\] password for op on the personal VM: $
op-sudo-pw
STEPS
# make exits 2 when its recipe fails, whatever the recipe's own status.
expect "the run fails, two VMs stopped" test "${rc}" = 2
expect "... each VM made with its own options" bash -c '[[ "$1" == *"FROM_PI=1 apps 192.0.2.21/24 op --dns 192.0.2.53 --convert --omada"* &&
  "$1" == *"FROM_PI=1 renovate 192.0.2.24/24 op --dns 192.0.2.53"* && "$1" == *"FROM_PI=1 personal 192.0.2.23/24 op --dns 192.0.2.53"* ]]' _ "$(log builds)"
expect "... each address in the Pi's .env" bash -c 'grep -qx VM_APPS_HOST=192.0.2.21 "$1" && grep -qx VM_RENOVATE_HOST=192.0.2.24 "$1" &&
  grep -qx VM_PERSONAL_HOST=192.0.2.23 "$1"' _ "${PC}/gateway/.env"
expect "... the Renovate VM's host key, and the Pi's key for it made" bash -c 'grep -qxF "RENOVATE_HOST_KEY=$2" "$1" &&
  grep -q "^RENOVATE_STATUS_KEY=." "$1"' _ "${PC}/gateway/.env" "${PQ}"
expect "... the recipient given first, in the Pi's .env" line_is "${PC}/gateway/.env" BACKUP_AGE_RECIPIENT "${AGE}"
expect "... and in each VM's that backs up" bash -c 'grep -qx "BACKUP_AGE_RECIPIENT=$1" /vm/apps/apps/.env &&
  grep -qx "BACKUP_AGE_RECIPIENT=$1" /vm/personal/personal/.env' _ "${AGE}"
expect "... the Dozzle agents as they were" line_is "${PC}/gateway/.env" DOZZLE_REMOTE_AGENTS "192.0.2.22:7007|media"
expect "... the Pi reloaded once more" times "$(log pi)" "setup --reload" 2
expect "the apps VM's .env holds the operator's values" bash -c 'grep -qx "SEARXNG_CONTACT_URL=mailto:ops@home.fixture.test" "$1" &&
  grep -qx "OMADA_DEVICES=192.0.2.4, 192.0.2.5" "$1"' _ /vm/apps/apps/.env
expect "... named in a sentence after the Pi's" bash -c '[[ "$1" == *"$2"* ]]' _ "${out}" "make reload once installed, applies them.
The operator's SEARXNG_CONTACT_URL and OMADA_DEVICES changed here as well."
expect "... and it is installed, its firewall kept" bash -c '[[ "$1" == *"The apps VM, VM 109, is installed at 192.0.2.21. Reserve that address for BC:24:11:00:01:6D"* ]] &&
  test -f /etc/pve/firewall/109.fw' _ "${out}"
expect "... the Omada devices admitted to the controller's ports" grep -q '^IN ACCEPT -source 192.0.2.4,192.0.2.5 -p tcp -dport .* # the Omada devices$' \
  /etc/pve/firewall/109.fw
expect "the Renovate VM's .env holds the token, and the Pi's public key" bash -c 'grep -qx RENOVATE_TOKEN=github_pat_TESTTOKEN123 "$1" &&
  grep -qx "GATEWAY_STATUS_KEY=$(cd /tmp/pc/gateway && runuser -u op -- ./scripts/renovate-key.sh --show)" "$1"' _ /vm/renovate/renovate/.env
expect "... the token shown nowhere" lacks "${out}" github_pat_TESTTOKEN123
expect "... its setup's keep refused when a fresh login fails, so the change reverts" bash -c '[[ "$1" == *"a fresh login failed, so the change reverts"* ]] &&
  grep -qx "keep=" "$2"' _ "${out}" "${L}/vm-renovate"
expect "... and it stops there, no firewall written" bash -c '[[ "$1" == *"The Renovate VM stopped at make setup, which says above what failed."* ]] &&
  test ! -e /etc/pve/firewall/111.fw' _ "${out}"
v="$(log vm-personal)"
expect "the personal VM's sudo-rs prompt read, the build's wrong password noticed" bash -c '[[ "$1" == *"sudo refused the password given, so it is yours to type."* &&
  "$2" =~ prompt=\[estate-[0-9a-f]{16}\]\ password:\  && "$2" == *"sudo ok"* ]]' _ "${out}" "${v}"
expect "... its firewall put back when a fresh login fails through it" bash -c '[[ "$1" == *"A fresh login failed through /etc/pve/firewall/110.fw"* &&
  "$1" == *"The personal VM stopped at Proxmox'"'"'s firewall around it."* ]] && test ! -e /etc/pve/firewall/110.fw' _ "${out}"
expect "the media VM's dashboard given the apps VM to link" bash -c 'grep -qx LINK_APPS=apps,convert,omada /vm/media/media/.env &&
  [[ "$(grep -c "^reload$" /tmp/log/vm-media)" == 1 ]]'
expect "... which the plan said, and its sudo answered with the password given then" bash -c '[[
  "$1" == *"The media VM reloaded at the end, for its dashboard'"'"'s links."*"Go ahead?"* && "$1" != *"password for op on the media VM"* ]]' _ "${out}"
expect "... and no Pi smoke after a failure" times "$(log pi)" "smoke uid=0" 1
expect "... its monitors asked all the same, told the Renovate VM is not installed" test "$(log pi | tail -n 1)" = \
  "monitors uid=0 [--look] [--not-installed] [renovate]"
expect "the run ends with a line for each VM, saying what is next for it" bash -c '[[ "$1" == "$2"* ]]' _ "$(ending)" \
"== the VMs, and what is next for each
The apps VM, VM 109, is installed at 192.0.2.21. Reserve that address for BC:24:11:00:01:6D on the router (docs/05-router.md §1). Then its first run: ../apps/docs/02-install.md, section 4.
The Renovate VM stopped at make setup, which says above what failed. Once that is put right, make proxmox-vm VM=renovate on this Pi takes its steps again.
  To run a command it names there: ssh op@192.0.2.24, then cd /opt/selfhost/renovate.
The personal VM stopped at Proxmox's firewall around it. Once that is put right, make proxmox-vm VM=personal on this Pi takes its steps again.
This Pi's make smoke was left out. It runs once every VM taken is installed.
"

# --- 3. the Renovate and apps VMs again ------------------------------------------------
section "3. make proxmox-vm VM='renovate apps', both made before, their steps taken again"
printf 'echo "IN ACCEPT -source 0.0.0.0/0 # wider"\n' >>/vm/renovate/renovate/scripts/proxmox-firewall.sh
# The Pi's checkout a commit ahead of the VMs', as a git pull there leaves it.
printf 'moved\n' >/tmp/src/tools/moved.txt
as_op "${G[@]}" -C /tmp/src add tools/moved.txt
as_op "${G[@]}" -C /tmp/src commit -q -m moved
as_op git -C "${PC}" pull -q --ff-only
rev="$(as_op git -C "${PC}" rev-parse HEAD)"
pi_run "VM=renovate apps" <<'STEPS'
account on the VMs \[op\]: $

The Renovate VM's address \[192\.0\.2\.24\]: $

The apps VM's address \[192\.0\.2\.21\]: $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $

The Omada devices' addresses, comma-separated \[192\.0\.2\.4, 192\.0\.2\.5\]: $

The Renovate VM holds a GitHub token from an earlier run\. Has it changed\? \[y/N\] $

op's password on the Renovate VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
op's password on the apps VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $

Go ahead\? Each VM takes 20 minutes to an hour, and the VMs ask for what was left to type\. \[Y/n\] $
y
password for op on the media VM: $
op-sudo-pw
STEPS
expect "the run passes" test "${rc}" = 0
expect "... nothing made, the host's VMs taken again" bash -c '[[ "$1" == *"The Renovate VM at 192.0.2.24, VM 111 on the host already: its steps taken again."* &&
  "$1" == *"The apps VM at 192.0.2.21, VM 109 on the host already: its steps taken again."* ]] &&
  [[ "$(wc -l <"$2")" == 4 ]]' _ "${out}" "${L}/builds"
expect "... the firewall the Renovate VM's altered printer widens never reaches the host" bash -c 'test -f /etc/pve/firewall/111.fw &&
  ! grep -q wider /etc/pve/firewall/111.fw'
expect "... the apps VM's firewall as it was, its devices kept" bash -c '[[ "$1" == *"/etc/pve/firewall/109.fw holds it already."* ]] &&
  grep -qx "OMADA_DEVICES=192.0.2.4, 192.0.2.5" /vm/apps/apps/.env && [[ "$(grep -c "^smoke uid=0$" /tmp/log/vm-apps)" == 2 ]]' _ "${out}"
expect "... its host key read through the guest agent" grep -qx 'guest exec 111 --timeout 30 -- cat /etc/ssh/ssh_host_mldsa44_ed25519_key.pub' "${L}/qm"
expect "... each checkout made before moved to the Pi's revision" bash -c '[[ "$(grep -c "^Its checkout moved from [0-9a-f]\{12\} to the Pi'"'"'s ${2:0:12}\.$" <<<"$1")" == 2 &&
  "$3" == "$2" && "$4" == "$2" ]] && test -s /vm/apps/tools/moved.txt -a -s /vm/renovate/tools/moved.txt' \
  _ "${out}" "${rev}" "$(as_op git -C /vm/apps rev-parse HEAD)" "$(as_op git -C /vm/renovate rev-parse HEAD)"
expect "... the Renovate VM's own change to its checkout kept" grep -q wider /vm/renovate/renovate/scripts/proxmox-firewall.sh
expect "... its token kept" line_is /vm/renovate/renovate/.env RENOVATE_TOKEN github_pat_TESTTOKEN123
expect "... and not asked for, as it had not changed" lacks "${out}" "github_pat_ and the rest"
expect "... setup kept, firewall written, smoke run with the password typed" bash -c '[[ "$(grep -c "^keep=keep$" <<<"$1")" == 1 &&
  "$1" == *"smoke uid=0"* ]] && test -f /etc/pve/firewall/111.fw' _ "$(log vm-renovate)"
expect "... no passwords to show, none made" lacks "${out}" "Each VM's passwords"
expect "... no reload, nothing in .env changed, then the Pi's smoke" bash -c '[[ "$(grep -c "setup --reload" <<<"$1")" == 2 &&
  "$(grep -c "smoke uid=0" <<<"$1")" == 2 ]]' _ "$(log pi)"
expect "... the dashboard's summary run once as root just before it, the Renovate VM installed" bash -c '[[ "$(grep -c "gateway-updates-summary" <<<"$1")" == 1 &&
  "$(tail -n 3 <<<"$1")" == "systemctl restart gateway-updates-summary.service uid=0"$'"'"'\n'"'"'"smoke uid=0"$'"'"'\n'"'"'"monitors "* ]]' _ "$(log pi)"

# --- 3b. the apps VM's build left unfinished ---------------------------------------------
section "3b. the apps VM's build left unfinished, then made afresh with storage hdd"
printf 'cicustom: user=local:snippets/estate-apps-user.yaml,network=local:snippets/estate-apps-network.yaml\n' >>/etc/pve/qemu-server/109.conf
rm -f /var/lib/fakeqm/hdd
pi_run "VM=apps" <<'STEPS'
The apps VM is on the host as VM 109, a build that did not finish\. Remove it and make the apps VM afresh\? \[Y/n\] $
n
STEPS
expect "named and declined: the run passes, nothing done" bash -c '[[ "$1" == 0 && "$2" == *"VM 109 is left as it is, and the apps VM with it."* &&
  "$2" == *"No VM is left to make, so nothing was done."* && "$2" != *"account on the VMs"* ]] && test ! -e "$3"' _ "${rc}" "${out}" "${L}/removed"
pi_run <<'STEPS'
The apps VM is on the host as VM 109, a build that did not finish\. Remove it and make the apps VM afresh\? \[Y/n\] $
y
The personal VM is on the host, as VM 110, and its install did not finish\. Take its steps again\? \[Y/n\] $
n
account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

Which\? \[1\] $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $
mailto:ops@home.fixture.test
The Omada devices' addresses, comma-separated: $
192.0.2.4,192.0.2.5
op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
expect "offered with no VM named: the run passes" test "${rc}" = 0
expect "... the VMs installed left to their own runs, the personal VM, its firewall refused, offered again" bash -c '[[
  "$1" == *"The media VM is on the host, as VM 108, and installed: make proxmox-vm VM=media takes its steps again."* &&
  "$1" == *"The Renovate VM is on the host, as VM 111, and installed"* && "$1" != *"Make and install"* &&
  "$1" != *"The personal VM at 192.0.2.23"* ]]' _ "${out}"
expect "... a disk for storage hdd offered, the library and the host's own left out" bash -c '[[ "$1" == *"$2"* &&
  "$1" == *"  1) /dev/disk/by-id/ata-SPARE (/dev/sdc)"* && "$1" == *"  0) none, so no data disk"* && "$1" != *"ata-LIBRARY ("* && "$1" != *"ata-HOST ("* ]]' _ "${out}" \
  "The host has no storage hdd, the pool for the apps VM's data. make proxmox-host takes a blank disk whole for it and refuses any other:"
expect "... the plan said back" bash -c '[[ "$1" == *"Storage hdd made first, on /dev/disk/by-id/ata-SPARE, for the apps VM'"'"'s data."* &&
  "$1" == *"The apps VM at 192.0.2.21, in place of VM 109, with a 64 GiB data disk on storage hdd."* && "$1" != *"VLAN-aware"* ]]' _ "${out}"
expect "... the build removed, then storage hdd made, then the VM made, in that order" in_order "${out}" \
  "== the apps VM: VM 109, a build that did not finish, removed from the host" "Removed VM 109" \
  "== the host: storage hdd made on /dev/disk/by-id/ata-SPARE" "== the apps VM: made on the host by proxmox-vm.sh"
expect "... removed by proxmox-vm.sh --remove" test "$(log removed)" = "--remove 109"
expect "... storage hdd made by make proxmox-host, with no restart" test "$(tail -n 1 "${L}/proxmox-ssh")" = "PROXMOX_RESTART=no --hdd /dev/disk/by-id/ata-SPARE"
expect "... the VM made with its options" test "$(tail -n 1 "${L}/builds")" = "FROM_PI=1 apps 192.0.2.21/24 op --dns 192.0.2.53 --convert --omada"
expect "... installed, its firewall written afresh" bash -c '[[ "$1" == *"The apps VM, VM 109, is installed at 192.0.2.21."* ]] &&
  test -f /etc/pve/firewall/109.fw && ! grep -q "^cicustom" /etc/pve/qemu-server/109.conf' _ "${out}"

# --- 4. vm-drive.py alone ----------------------------------------------------------------
section "4. vm-drive.py alone, against a VM that prints what the test chooses"
# relay.py CASE drives it on a terminal as the operator would, its ssh one
# that runs the VM's side here, relay.py vm CASE. That side prints the case's
# strings, waits its numbers of seconds and reads a line, as sudo does, where
# the case holds None. The case passes when the terminal shows exactly what it
# is to show, every byte.
cat >/usr/local/lib/relay.py <<'RELAY'
import os, pty, select, signal, sys, termios, time, tty

GAP = 0.2  # Longer than the driver waits before it takes a prompt for one.
ORDINARY = b"[sudo] password for op on the media VM: "
ANSWERED = b"[vm-drive] sudo was given the password.\r\n"
PAST = b"[vm-drive] the command on the VM goes on past Ctrl-C, so its session is closed.\r\n"
EVERY = bytes(range(256))
ODD = [EVERY, EVERY[::-1], b"[" * 300, b"[sudo: [e", b"state] [[estate- x", b"\xc3", b"\xa9[", b"[sudo: [estate-"]


def case(name, marker):
    """What the VM prints and does, and what the terminal is to show for it."""
    kind, _, form = name.partition(":")
    asks = {"sudo": marker, "sudo-rs": b"[sudo: " + marker + b"] Password: "}.get(form)
    if kind == "cut":
        does, shows = [], b""
        for at in range(1, len(asks)):
            does += [b"%d " % at if at % 2 else b"%d\n" % at, asks[:at], GAP, asks[at:], None]
            shows += (b"%d " % at if at % 2 else b"%d\r\n" % at) + ANSWERED + b"got pw\r\n"
        return does, shows
    if kind == "bytes":
        return [x for b in asks for x in (bytes([b]), 0.004)] + [None], ANSWERED + b"got pw\r\n"
    if kind == "quoted":
        texts = [(b"[sudo] password for op: ",) * 2, (b"[estate-0123456789abcdef] password: ",) * 2,
                 (b"[sudo: [estate-0123456789abcdef] password: ] Password: ",) * 2,
                 (asks + b"x", ORDINARY + b"x"), (asks + b"\x1b[0m", ORDINARY + b"\x1b[0m"),
                 (b"env: " + asks + b"\n", b"env: " + ORDINARY + b"\r\n"),
                 (asks[:-3] + b"?", b"[sudo] passwor?" if form == "sudo" else b"[sudo: " + ORDINARY + b"] Passwor?")]
        return [x for text, _ in texts for x in (text, "still")], b"".join(shown + b" ok\r\n" for _, shown in texts)
    if kind == "typed":
        return [asks, None], ORDINARY + b"\r\ngot typed 1\r\n"
    if kind == "refused":
        wrong = b"Sorry, try again." if form == "sudo" else b"sudo: Authentication failed, try again."
        said = b"[vm-drive] sudo refused the password given, so it is yours to type.\r\n"
        return ([asks, None, wrong + b"\n", asks, None, asks, None],
                ANSWERED + b"got pw\r\n" + wrong + b"\r\n" + said + ORDINARY + b"\r\ngot typed 1\r\n" + ORDINARY + b"\r\ngot typed 2\r\n")
    if kind == "report":
        said = b"FATAL:  password authentication failed for user app\n"
        return [asks, None, said, asks, None], ANSWERED + b"got pw\r\n" + said.replace(b"\n", b"\r\n") + ANSWERED + b"got pw\r\n"
    if kind == "other":
        return ["raw"] + [x for text in ODD for x in (text, GAP)] + [b"end"], b"".join(ODD) + b"end"
    if kind == "ctrl-c":
        return ["interrupted", b"put right\n"], b"at work\r\n^Cput right\r\n"
    if kind == "goes-on":
        return ["interrupted", b"goes on\n", asks, None, b"never reached\n"], b"at work\r\n^Cgoes on\r\n" + PAST
    return [b"wait [", 2.0, b"==>]\n"], b"wait [==>]\r\n"


def put(data):
    while data:
        data = data[os.write(1, data):]


def vm(name):
    for step in case(name, os.environ["SUDO_PROMPT"].encode())[0]:
        if step == "raw":
            tty.setraw(0)
        elif step == "still":
            put(b" ANSWERED\n" if select.select([0], [], [], 0.5)[0] else b" ok\n")
        elif step == "interrupted":
            signal.signal(signal.SIGINT, lambda *_: None)
            put(b"at work\n")
            signal.pause()
        elif step is None:
            echo = termios.tcgetattr(0)
            quiet = echo[:3] + [echo[3] & ~termios.ECHO] + echo[4:]
            termios.tcsetattr(0, termios.TCSANOW, quiet)
            line = os.read(0, 1024)
            termios.tcsetattr(0, termios.TCSANOW, echo)
            put(b"\ngot " + line)
        elif isinstance(step, float):
            time.sleep(step)
        else:
            put(step)


def operator(name):
    pid, fd = pty.fork()
    if pid == 0:
        os.environ.update(PATH="/usr/local/lib/relay:" + os.environ["PATH"], VM_NAME="the media VM",
                          VM_SUDO_PASSWORD="" if name.startswith("typed") else "pw")
        os.execv(sys.executable, [sys.executable, "-I", "/tmp/pc/gateway/scripts/vm-drive.py", "op@192.0.2.22", "/",
                                  sys.executable, "-I", __file__, "vm", name])
    seen, came, typed, end = b"", {}, 0, time.monotonic() + 200
    while time.monotonic() < end:
        if select.select([fd], [], [], 0.3)[0]:
            try:
                data = os.read(fd, 65536)
            except OSError:
                break
            came.update((at, time.monotonic()) for at in range(len(seen), len(seen) + len(data)))
            seen += data
        elif name.startswith(("typed", "refused")) and seen.endswith(ORDINARY):
            typed += 1
            os.write(fd, b"typed %d\r" % typed)
        elif name.startswith(("ctrl-c", "goes-on")) and seen.endswith(b"at work\r\n"):
            os.write(fd, b"\x03")
    os.close(fd)
    status = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
    want = case(name, b"[estate-0123456789abcdef] password: ")[1]
    if status != (130 if name.startswith(("ctrl-c", "goes-on")) else 0) or seen != want:
        at = next((i for i, (a, b) in enumerate(zip(seen, want)) if a != b), min(len(seen), len(want)))
        sys.exit("%s: exit %d, then at byte %d %r, not %r" % (name, status, at, seen[max(0, at - 30):at + 60], want[max(0, at - 30):at + 60]))
    if name == "lone" and came[seen.index(b"[") + 1] - came[seen.index(b"[")] < 1:
        sys.exit("lone: the bracket came with the text after it")


if sys.argv[1] == "vm":
    vm(sys.argv[2])
else:
    operator(sys.argv[1])
RELAY
install -d -m 0755 /usr/local/lib/relay
printf '#!/bin/sh\nfor last; do :; done\nexec sh -c "$last"\n' >/usr/local/lib/relay/ssh
chmod 0755 /usr/local/lib/relay/ssh
declare -A relay=()
for case in cut:sudo cut:sudo-rs bytes:sudo bytes:sudo-rs quoted:sudo quoted:sudo-rs typed:sudo typed:sudo-rs refused:sudo refused:sudo-rs report:sudo report:sudo-rs other lone ctrl-c goes-on:sudo goes-on:sudo-rs; do
  as_op python3 -I /usr/local/lib/relay.py "${case}" >"/tmp/relay-${case}" 2>&1 &
  relay["${case}"]=$!
done
relayed() {
  local case bad=0
  out=""
  for case; do wait "${relay[${case}]}" || { bad=1; out+="$(cat "/tmp/relay-${case}")"$'\n'; }; done
  return "${bad}"
}
expect "sudo's prompt cut at any byte and held there: never shown, a line in its place, answered once whole" relayed cut:sudo cut:sudo-rs
expect "... and byte by byte" relayed bytes:sudo bytes:sudo-rs
expect "quoted in other text, or another prompt altogether: never answered, and the nonce never shown" relayed quoted:sudo quoted:sudo-rs
expect "no password given: an ordinary prompt with the account and the VM, and what the operator types passed on" relayed typed:sudo typed:sudo-rs
expect "the one given refused: said, then the same, each time sudo asks" relayed refused:sudo refused:sudo-rs
expect "... but not by a command that quotes a database's refusal just after it" relayed report:sudo report:sudo-rs
expect "every other byte passed on as it came" relayed other
expect "... a bracket at the end of the output too, within a second" relayed lone
expect "Ctrl-C passed on to the VM, and 130 its end, though the command there ends with 0" relayed ctrl-c
expect "... and a command that goes on past it given no password, its session closed after 15 seconds" relayed goes-on:sudo goes-on:sudo-rs
out="$(as_op python3 -I "${PC}/gateway/scripts/vm-drive.py" op@192.0.2.98 /opt/selfhost/media true 2>&1)"; rc=$?
expect "ssh's own error shown, and its 255" bash -c '[[ "$1" == 255 && "$2" == *"Connection refused"* ]]' _ "${rc}" "${out}"

# --- 5. setup.sh's vms and monitors steps --------------------------------------------------
section "5. the gateway setup's vms and monitors steps, and each VM's own setup stopped"
cp -p "${PC}/gateway/.env" /tmp/real/gateway/.env
real() { (cd /tmp/real/gateway && as_op ./scripts/setup.sh --only vms "$@" 2>&1); }
out="$(real --dry-run)"
expect "a dry run says what it would offer" has "${out}" \
  "would offer to make and install the LAN VMs on the Proxmox host at 192.0.2.9, as make proxmox-vm does"
out="$(real </dev/null)"
expect "off a terminal, it leaves the VMs to make proxmox-vm" has "${out}" "skipped: not on a terminal, which the VMs' questions need."
sed -i 's/^PROXMOX_HOST=.*/PROXMOX_HOST=/' /tmp/real/gateway/.env
out="$(real </dev/null)"
expect "with no host, the VMs wait for it" has "${out}" "skipped: PROXMOX_HOST is empty, so the VMs wait for the host."
sed -i 's/^PROXMOX_HOST=.*/PROXMOX_HOST=192.0.2.98/' /tmp/real/gateway/.env
: >/tmp/steps
python3 -I /usr/local/lib/answer.py /tmp/steps /tmp/transcript op bash -c 'cd /tmp/real/gateway && ./scripts/setup.sh --only vms'
rc=$?
out="$(tr -d '\r' </tmp/transcript)"
expect "on a terminal, a host that takes no key of the account's is left alone" bash -c '[[ "$1" == 0 &&
  "$2" == *"skipped: root@192.0.2.98 takes no key of this account'"'"'s yet."* ]]' _ "${rc}" "${out}"
sed -i -e 's/^PROXMOX_HOST=.*/PROXMOX_HOST=192.0.2.9/' -e 's/^BACKUP_AGE_RECIPIENT=.*/BACKUP_AGE_RECIPIENT=/' /tmp/real/gateway/.env
cat >/tmp/steps <<'STEPS'
The personal VM is on the host, as VM 110, and its install did not finish\. Take its steps again\? \[Y/n\] $
y
account on the VMs \[op\]: $

The personal VM's address \[192\.0\.2\.23\]: $

op's password on the personal VM, which its build showed, or Enter to type it at each sudo: $

op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $

This Pi's own sudo, .*password for op: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
n
STEPS
# The Renovate VM's guest agent silent, as a stopped VM's is.
mv /run/vm-renovate.ns /run/vm-renovate.ns.off
python3 -I /usr/local/lib/answer.py /tmp/steps /tmp/transcript op bash -c 'cd /tmp/real/gateway && ./scripts/setup.sh --only vms'
rc=$?
mv /run/vm-renovate.ns.off /run/vm-renovate.ns
out="$(tr -d '\r' </tmp/transcript)"
expect "... and one that does runs the installer, the real survey finding each VM made" bash -c '[[ "$1" == 0 &&
  "$2" == *"The media VM is on the host, as VM 108, and installed: make proxmox-vm VM=media takes its steps again."* &&
  "$2" == *"The apps VM is on the host, as VM 109, and installed"* ]]' _ "${rc}" "${out}"
expect "... an install that did not finish offered again, its steps taken again once taken up" bash -c '[[
  "$1" == *"The personal VM at 192.0.2.23, VM 110 on the host already: its steps taken again."* && "$1" == *"Nothing was done."* ]]' _ "${out}"
expect "... the personal VM's own BACKUP_AGE_RECIPIENT enough where the Pi has none" lacks "${out}" "Which? [0]"
expect "... a VM whose guest agent is silent named, and left alone" has "${out}" \
  "The Renovate VM is on the host, as VM 111, and its guest agent did not answer, so whether it was installed is not known: make proxmox-vm VM=renovate takes its steps again."
# What the step makes of how the installer ends, by a stand-in for it.
mv /tmp/real/gateway/scripts/vm-install.sh /tmp/vm-install.sh
ends() {
  printf '#!/usr/bin/env bash\necho "what the installer said"\nexit %s\n' "$1" >/tmp/real/gateway/scripts/vm-install.sh
  chmod 0755 /tmp/real/gateway/scripts/vm-install.sh
  : >/tmp/steps
  python3 -I /usr/local/lib/answer.py /tmp/steps /tmp/transcript op bash -c 'cd /tmp/real/gateway && ./scripts/setup.sh --from vms'
  rc=$?
  out="$(tr -d '\r' </tmp/transcript)"
}
ends 3
expect "every VM taken installed and something left passes the step, and the run ends pointing back at it" bash -c '[[ "$1" == 0 &&
  "$2" == *"what the installer said"*"done, but for what the lines above name"*"The lines above name what is left for the VMs or for this Pi"?"s smoke test"*"docs/01-install.md, Post-install." &&
  "$2" != *"Setup complete."* ]]' _ "${rc}" "${out}"
ends 0
expect "... nothing left ends it on this Pi's own list" bash -c '[[ "$1" == 0 && "$2" == *"what the installer said"*"  done"*"Setup complete."*"What is not automated"* ]]' \
  _ "${rc}" "${out}"
ends 130
expect "... as does Ctrl-C there, whose status the setup ends with" bash -c '[[ "$1" == 130 && "$2" == *"what the installer said"* &&
  "$2" != *"Setup complete."* ]]' _ "${rc}" "${out}"
ends 1
expect "... and a VM that stopped fails it, with the one command that goes on" bash -c '[[ "$1" == 1 &&
  "$2" == *"what the installer said"*"make proxmox-vm goes on with them."* && "$2" != *"--from vms"* && "$2" != *"Setup complete."* ]]' _ "${rc}" "${out}"
mv /tmp/vm-install.sh /tmp/real/gateway/scripts/vm-install.sh
# From the reload's last step, which does nothing with no aliases to keep.
as_op touch /tmp/real/gateway/.reload-due
out="$(cd /tmp/real/gateway && as_op ./scripts/setup.sh --reload --from email 2>&1)"; rc=$?
expect "a reload run by hand takes away the one the installer owes" bash -c '[[ "$1" == 0 && "$2" == *"Reload complete."* ]] &&
  test ! -e /tmp/real/gateway/.reload-due' _ "${rc}" "${out}"
# The monitors step, which asks the host which VMs are not installed yet: the
# media VM its build unfinished, the apps VM not on the host, the personal
# VM's own setup not finished and the Renovate VM's guest agent silent.
cp -p /tmp/src/gateway/scripts/uptime-kuma.sh /tmp/real/gateway/scripts/uptime-kuma.sh
monitors() {
  printf '%s\n' 'password for op: $' op-sudo-pw >/tmp/steps
  python3 -I /usr/local/lib/answer.py /tmp/steps /tmp/transcript op bash -c 'cd /tmp/real/gateway && ./scripts/setup.sh --only monitors'
  rc=$?
  asked="$(log pi | tail -n 1)"
  out="$(tr -d '\r' </tmp/transcript)"$'\n'"${asked}"
}
monitors
expect "the monitors step names no VM while each is installed" bash -c '[[ "$1" == 0 && "$2" == "monitors uid=0 []" ]]' _ "${rc}" "${asked}"
touch /var/lib/fakeqm/agent-slow
monitors
rm -f /var/lib/fakeqm/agent-slow
expect "... nor one whose guest agent's command does not end in time, for which qm prints its process alone" bash -c '[[
  "$1" == 0 && "$2" == "monitors uid=0 []" ]]' _ "${rc}" "${asked}"
cp -p /etc/pve/qemu-server/108.conf /tmp/108.conf
echo 'cicustom: user=local:snippets/estate-media-user.yaml' >>/etc/pve/qemu-server/108.conf
mv /etc/pve/qemu-server/109.conf /tmp/109.conf
mv /etc/systemd/system/timers.target.wants/personal-smoke.timer /tmp/personal-smoke.timer
mv /run/vm-renovate.ns /run/vm-renovate.ns.off
monitors
expect "... and each not installed yet, but not one whose guest agent is silent" bash -c '[[ "$1" == 0 && "$2" == "$3" ]]' _ "${rc}" \
  "${asked}" "monitors uid=0 [--not-installed] [media apps personal]"
cp -p /tmp/108.conf /etc/pve/qemu-server/108.conf
mv /tmp/109.conf /etc/pve/qemu-server/109.conf
mv /tmp/personal-smoke.timer /etc/systemd/system/timers.target.wants/personal-smoke.timer
mv /run/vm-renovate.ns.off /run/vm-renovate.ns
sed -i 's/^PROXMOX_HOST=.*/PROXMOX_HOST=192.0.2.98/' /tmp/real/gateway/.env
monitors
expect "... and none where the host does not answer, the step going on" bash -c '[[ "$1" == 0 && "$2" == "monitors uid=0 []" ]]' _ "${rc}" "${asked}"
sed -i 's/^PROXMOX_HOST=.*/PROXMOX_HOST=192.0.2.9/' /tmp/real/gateway/.env
# The installer takes a VM's own exit status from the script make setup and
# make reload call, and what is left from the file the VMs' driver writes.
for vm in "${VMS[@]}"; do
  expect "the ${vm} VM's make setup and make reload are the calls the installer makes" bash -c '
    [[ "$(make -s -n -C "$1" setup)" == ./scripts/setup.sh && "$(make -s -n -C "$1" reload)" == "./scripts/setup.sh --reload" ]]' _ "/tmp/real/${vm}"
done
expect "... and each writes what it went on without where the installer reads it" bash -c '
  grep -qx "SETUP_LEFT=.setup-left" "$1/tools/setup-vm.sh" && grep -qF "/.setup-left\"" "$1/gateway/scripts/vm-install.sh" &&
    (( $(grep -lxF "setup_run \"\$@\"" "$1"/{media,apps,personal,renovate}/scripts/setup.sh | wc -l) == 4 ))' _ /tmp/real
# No Podman here, so each VM's own setup stops at its preflight step.
for vm in "${VMS[@]}"; do
  out="$(cd "/tmp/real/${vm}" && as_op ./scripts/setup.sh --only preflight 2>&1)"
  expect "the ${vm} VM's own setup, stopped, gives its resume command" bash -c '[[ "$1" =~ "$2"(from|only)" preflight" ]]' _ "${out}" \
    "Step 'preflight' failed. Fix it, then: ./scripts/setup.sh --"
  out="$(cd "/tmp/real/${vm}" && as_op env FROM_PI=1 ./scripts/setup.sh --only preflight 2>&1)"
  expect "... and the Pi's when the Pi runs it" has "${out}" "Step 'preflight' failed. Fix it, then: make proxmox-vm VM=${vm}, on the Pi"
done

# --- 6. vmbr0 and storage hdd's disk put right first ------------------------------------
section "6. the apps VM afresh, vmbr0 made VLAN-aware and storage hdd's disk wiped first"
printf 'cicustom: user=local:snippets/estate-apps-user.yaml\n' >>/etc/pve/qemu-server/109.conf
rm -f /var/lib/fakeqm/hdd
printf 'other\text4 labelled old' >/var/lib/fakeqm/holds-SPARE
printf 'unaware\tvmbr0 is not VLAN-aware, so a VM'"'"'s VLAN tag 1 would send its traffic tagged and the VM would reach nothing. make proxmox-host makes it VLAN-aware (docs/08-proxmox.md §5)' \
  >/var/lib/fakeqm/bridge
# As a media VM whose own setup stopped before its schedule step.
mv /etc/systemd/system/timers.target.wants/media-smoke.timer /tmp/media-smoke.timer
reloads="$(grep -c '^reload$' "${L}/vm-media")"
pi_run <<'STEPS'
The media VM is on the host, as VM 108, and its install did not finish\. Take its steps again\? \[Y/n\] $
n
The apps VM is on the host as VM 109, a build that did not finish\. Remove it and make the apps VM afresh\? \[Y/n\] $
y
The personal VM is on the host, as VM 110, and its install did not finish\. Take its steps again\? \[Y/n\] $
n
account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

Which\? \[1\] $

holds ext4 labelled old\. Type wipe to erase it, every byte beyond saving, or Enter to choose again: $

Which\? \[1\] $
1
Type wipe to erase it, every byte beyond saving, or Enter to choose again: $
wipe
SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $
mailto:ops@home.fixture.test
The Omada devices' addresses, comma-separated: $
192.0.2.4,192.0.2.5
Go ahead\?.*\[Y/n\] $
y
STEPS
expect "the run passes" test "${rc}" = 0
expect "... storage hdd's disk offered with what it holds" has "${out}" "  1) /dev/disk/by-id/ata-SPARE (/dev/sdc): holds ext4 labelled old"
expect "... Enter at the wipe, asked again which" test "$(grep -c "or Enter to choose again: " <<<"${out}")" = 2
expect "... the plan said back: the wipe, the bridge and the pool first" bash -c '[[
  "$1" == *"/dev/disk/by-id/ata-SPARE wiped first, erasing ext4 labelled old, for storage hdd."* &&
  "$1" == *"vmbr0 made VLAN-aware first, as make proxmox-host does, so that each VM'"'"'s VLAN tag 1 keeps it on the LAN."* &&
  "$1" == *"Storage hdd made first, on /dev/disk/by-id/ata-SPARE, for the apps VM'"'"'s data."* ]]' _ "${out}"
expect "... the build removed, the disk wiped, the bridge and pool made in one run, then the VM made" in_order "${out}" \
  "Removed VM 109" "== the host: /dev/disk/by-id/ata-SPARE wiped, for storage hdd" \
  "Wiped /dev/disk/by-id/ata-SPARE, which held ext4 labelled old." \
  "== the host: vmbr0 made VLAN-aware and storage hdd made on /dev/disk/by-id/ata-SPARE, for the apps VM's data" \
  "== the apps VM: made on the host by proxmox-vm.sh"
expect "... wiped by proxmox-vm.sh --wipe" test "$(log wiped)" = "--wipe /dev/disk/by-id/ata-SPARE"
expect "... the host's script run once, with no restart" test "$(tail -n 1 "${L}/proxmox-ssh")" = "PROXMOX_RESTART=no --hdd /dev/disk/by-id/ata-SPARE"
expect "... the bridge and the pool there after it" bash -c 'test ! -e /var/lib/fakeqm/bridge && test -e /var/lib/fakeqm/hdd'
expect "... the VM installed" has "${out}" "The apps VM, VM 109, is installed at 192.0.2.21."
mv /tmp/media-smoke.timer /etc/systemd/system/timers.target.wants/media-smoke.timer
expect "... and the media VM, its own install not finished, neither reloaded for it nor asked about" bash -c '[[
  "$1" != *"password on the media VM"* && "$1" != *"The media VM reloaded at the end"* && "$1" != *"its dashboard given the VMs it links"* && "$2" == "$3" ]]' \
  _ "${out}" "$(grep -c '^reload$' "${L}/vm-media")" "${reloads}"

# --- 7. storage hdd not made ----------------------------------------------------------
section "7. storage hdd not made, so the apps VM waits for it"
printf 'cicustom: user=local:snippets/estate-apps-user.yaml\n' >>/etc/pve/qemu-server/109.conf
rm -f /var/lib/fakeqm/hdd
printf 'table\tan empty partition table' >/var/lib/fakeqm/holds-SPARE
touch /var/lib/fakeqm/hdd-fails
builds="$(log builds)"
pi_run "VM=apps" <<'STEPS'
The apps VM is on the host as VM 109, a build that did not finish\. Remove it and make the apps VM afresh\? \[Y/n\] $
y
account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

Which\? \[1\] $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $
mailto:ops@home.fixture.test
The Omada devices' addresses, comma-separated: $
192.0.2.4,192.0.2.5
op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
expect "the run fails" test "${rc}" = 2
expect "... a disk with an empty partition table taken for the pool as it is" bash -c '[[
  "$1" == *"  1) /dev/disk/by-id/ata-SPARE (/dev/sdc): blank but for an empty partition table"* && "$1" != *"Type wipe"* ]]' _ "${out}"
expect "... make proxmox-host's refusal shown" has "${out}" "ata-SPARE holds ext4, and the pool takes the disk whole. Nothing was changed."
expect "... the apps VM not made without its data disk, saying how to go on" bash -c '[[
  "$1" == *"The host has no storage hdd, so no VM that keeps its data there is made without its data disk."* &&
  "$1" == *"make proxmox-host ARGS='"'"'--hdd <disk>'"'"' makes it on a blank disk, and make proxmox-vm then makes the apps VM."* &&
  "$1" == *"The apps VM stopped at storage hdd, which was not made for its data disk. Once that is put right, make proxmox-vm VM=apps on this Pi"* ]]' _ "${out}"
expect "... no build tried" test "$(log builds)" = "${builds}"
rm -f /var/lib/fakeqm/hdd-fails
touch /var/lib/fakeqm/hdd

# --- 8. a first boot that reaches nothing -------------------------------------------------
section "8. the apps VM's first boot reaching nothing, the personal VM's build not tried"
printf 'cicustom: user=local:snippets/estate-personal-user.yaml\n' >>/etc/pve/qemu-server/110.conf
echo 3 >/var/lib/fakeqm/fails-apps
sed -i 's/^BACKUP_AGE_RECIPIENT=.*/BACKUP_AGE_RECIPIENT=/' "${PC}/gateway/.env"
pi_run "VM=apps personal" <<'STEPS'
The personal VM is on the host as VM 110, a build that did not finish\. Remove it and make the personal VM afresh\? \[Y/n\] $
y
Which\? \[0\] $

account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $
mailto:ops@home.fixture.test
The Omada devices' addresses, comma-separated: $
192.0.2.4,192.0.2.5
op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
expect "left out for want of a recipient, and said again at the end, the personal VM keeps its build that did not finish" bash -c '[[
  "$1" == *"The personal VM is left out"*"The apps VM stopped at its build"*"The personal VM is left out"* && "$1" != *"The personal VM stopped"* ]] &&
  test -f /etc/pve/qemu-server/110.conf && ! grep -qx -- "--remove 110" "$2"' _ "${out}" "${L}/removed"
sed -i "s/^BACKUP_AGE_RECIPIENT=.*/BACKUP_AGE_RECIPIENT=${AGE}/" "${PC}/gateway/.env"
pi_run "VM=apps personal" <<'STEPS'
The apps VM is on the host as VM 109, a build that did not finish\. Remove it and make the apps VM afresh\? \[Y/n\] $
y
The personal VM is on the host as VM 110, a build that did not finish\. Remove it and make the personal VM afresh\? \[Y/n\] $
y
account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

The personal VM's address \[192\.0\.2\.23\]: $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $
mailto:ops@home.fixture.test
The Omada devices' addresses, comma-separated: $
192.0.2.4,192.0.2.5
op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
expect "the run fails" test "${rc}" = 2
expect "... the apps VM's build saying why" has "${out}" "It held 192.0.2.21/24, but neither 192.0.2.1 nor 192.0.2.53 answered its ARP"
expect "... the personal VM's build not tried, saying why" bash -c '[[
  "$1" == *"The apps VM stopped at its build, which proxmox-vm.sh explains above."* &&
  "$1" == *"The personal VM stopped at the LAN, which the apps VM could not reach on its first boot, so its build was not tried."* ]] &&
  [[ "$(tail -n 1 "$2")" == "FROM_PI=1 apps 192.0.2.21/24 op --dns 192.0.2.53 --convert --omada" ]]' _ "${out}" "${L}/builds"
rm -f /var/lib/fakeqm/fails-apps
echo 3 >/var/lib/fakeqm/fails-personal
touch "${L}/reload-fails"
pi_run "VM=apps personal" <<'STEPS'
The apps VM is on the host as VM 109, a build that did not finish\. Remove it and make the apps VM afresh\? \[Y/n\] $
y
account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

The personal VM's address \[192\.0\.2\.23\]: $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $
mailto:ops@home.fixture.test
The Omada devices' addresses, comma-separated: $
192.0.2.4,192.0.2.5
op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
expect "the personal VM's first boot reaching nothing after the apps VM's build: the run fails" test "${rc}" = 2
expect "... the apps VM, made before it, installed all the same" bash -c '[[ "$1" == *"The apps VM, VM 109, is installed at 192.0.2.21."* &&
  "$1" != *"The apps VM stopped"* && "$1" == *"The personal VM stopped at its build, which proxmox-vm.sh explains above."* ]]' _ "${out}"
expect "... and the media VM's reload, which failed, among what is left" bash -c '[[ "$1" == *"$2"* ]]' _ "$(ending)" \
  "The media VM's dashboard does not link the new VMs yet, for the reason given above. Once that is put right, make proxmox-vm VM=media on this Pi"
rm -f /var/lib/fakeqm/fails-personal "${L}/reload-fails"

# --- 9. vmbr0 that stays as it was ---------------------------------------------------------
section "9. vmbr0 still not VLAN-aware after the host's run, so no VM is made"
printf 'unaware\tvmbr0 is not VLAN-aware, so a VM'"'"'s VLAN tag 1 would send its traffic tagged and the VM would reach nothing. make proxmox-host makes it VLAN-aware (docs/08-proxmox.md §5)' \
  >/var/lib/fakeqm/bridge
touch /var/lib/fakeqm/bridge-stays
builds="$(log builds)"
pi_run "VM=personal" <<'STEPS'
The personal VM is on the host as VM 110, a build that did not finish\. Remove it and make the personal VM afresh\? \[Y/n\] $
y
account on the VMs \[op\]: $

The personal VM's address \[192\.0\.2\.23\]: $

op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
expect "the run fails" test "${rc}" = 2
expect "... the host's script run for the bridge alone" test "$(tail -n 1 "${L}/proxmox-ssh")" = "PROXMOX_RESTART=no "
expect "... no VM made, saying why" bash -c '[[
  "$1" == *"vmbr0 is still not VLAN-aware, as make proxmox-host says above, so no VM is made: each would reach nothing."* &&
  "$1" == *"The personal VM stopped at vmbr0, which make proxmox-host did not make VLAN-aware."* ]] && [[ "$(cat "$2")" == "$3" ]]' \
  _ "${out}" "${L}/builds" "${builds}"
rm -f /var/lib/fakeqm/bridge /var/lib/fakeqm/bridge-stays

# --- 10. a VM made whose restart does not come back ----------------------------------------
section "10. the personal VM made, its restart not back, its passwords kept"
# Section 9 removed the build that did not finish, so none is offered here.
touch /var/lib/fakeqm/restart-personal
pi_run "VM=personal" <<'STEPS'
account on the VMs \[op\]: $

The personal VM's address \[192\.0\.2\.23\]: $

op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
rm -f /var/lib/fakeqm/restart-personal
expect "the run fails" test "${rc}" = 2
expect "... the personal VM stopped at its build, saying why" bash -c '[[ "$1" == *"its guest agent did not answer within 5 minutes"* &&
  "$1" == *"The personal VM stopped at its build, which proxmox-vm.sh explains above."* ]]' _ "${out}"
expect "... its passwords shown again at the end, under its ID" has "${out}" "the personal VM, VM 110: op's, for sudo: not-the-password"
expect "... and nothing after its build taken" bash -c '[[ "$1" != *"== the personal VM: this account'"'"'s ssh held"* ]]' _ "${out}"

# --- 11. a token the VM does not hold ---------------------------------------------------------
section "11. the Renovate VM made before, its .env holding no token"
# As an install that stopped before its .env step leaves it.
as_op sed -i 's/^RENOVATE_TOKEN=.*$/RENOVATE_TOKEN=/' /vm/renovate/renovate/.env
# Its checkout pulled past the Pi's.
printf 'ahead\n' >/tmp/src/tools/moved.txt
as_op "${G[@]}" -C /tmp/src commit -q -a -m ahead
as_op git -C /vm/renovate pull -q --ff-only
ahead="$(as_op git -C /vm/renovate rev-parse HEAD)"
pi_run "VM=renovate" <<'STEPS'
account on the VMs \[op\]: $

The Renovate VM's address \[192\.0\.2\.24\]: $

the rest: $

the rest: $
github_pat_NEWTOKEN456
op's password on the Renovate VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
expect "the run passes" test "${rc}" = 0
expect "... Enter not offered to keep a token, and refused" bash -c '[[ "$1" != *"or Enter to keep the VM"* && "$1" == *"That is no GitHub token"* ]]' _ "${out}"
expect "... its checkout, ahead of the Pi's, left there and said" bash -c '[[ "$1" == *"$2"* ]]' _ "${out}" \
  "Its checkout is at ${ahead:0:12}, ahead of the Pi's ${rev:0:12}: git pull on the Pi, then make reload, brings the Pi to it."
expect "... the token typed written to its .env" line_is /vm/renovate/renovate/.env RENOVATE_TOKEN github_pat_NEWTOKEN456
expect "... the VM's .env read through the guest agent" grep -qxF 'guest exec 111 --timeout 60 -- grep -Eq ^RENOVATE_TOKEN=(github_pat_|ghp_)[A-Za-z0-9_-]{8,}$ /opt/selfhost/renovate/.env' "${L}/qm"

# --- 11b. a reload that failed ------------------------------------------------------
section "11b. the Pi's reload failing, then repeated by the next run"
as_op sed -i 's/^RENOVATE_HOST_KEY=.*$/RENOVATE_HOST_KEY=/' "${PC}/gateway/.env"
# With more steps after the go-ahead as arguments.
renovate_again() {
  pi_run "VM=renovate" < <(cat <<'STEPS'
account on the VMs \[op\]: $

The Renovate VM's address \[192\.0\.2\.24\]: $

Has it changed\? \[y/N\] $

op's password on the Renovate VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
    (( ! $# )) || printf '%s\n' "$@")
}
reloads() { log pi | grep -c '^setup --reload'; }
before="$(reloads)" setups="$(grep -c '^prompt=' "${L}/vm-renovate")"
touch "${L}/pi-reload-fails"
renovate_again
expect "the run fails" test "${rc}" = 2
expect "... the Renovate VM stopped at the reload, nothing run on it" bash -c '[[
  "$1" == *"The Renovate VM stopped at the Pi'"'"'s make reload, which says above what failed and how to finish it."* &&
  "$1" != *"To run a command it names there"* && "$2" == "$3" ]]' _ "$(ending)" "$(grep -c '^prompt=' "${L}/vm-renovate")" "${setups}"
rm -f "${L}/pi-reload-fails"
renovate_again
expect "the next run passes, the Pi reloaded though .env no longer changed" bash -c '[[ "$1" == 0 && "$2" != *"set RENOVATE_HOST_KEY in .env"* && "$3" == "$4" ]]' \
  _ "${rc}" "${out}" "$(reloads)" "$(( before + 2 ))"
renovate_again
expect "... and the one after it owes none" test "$(reloads)" = "$(( before + 2 ))"

# --- 12. Mullvad's account changed --------------------------------------------------
section "12. the media VM made before, holding Mullvad's key, the account changed"
# Its checkout holds a commit of its own, which the Pi's lacks.
as_op "${G[@]}" -C /vm/media commit -q --allow-empty -m own
own="$(as_op git -C /vm/media rev-parse HEAD)"
pi_run "VM=media" <<'STEPS'
account on the VMs \[op\]: $

The media VM's address \[192\.0\.2\.22\]: $

Has the Mullvad account changed\? \[y/N\] $
y
The new account's number, 16 digits, kept nowhere, or Enter to keep the key it has: $
123
That is not 16 digits\..*number.*: $
9876 5432 1098 7654
op's password on the media VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
v="$(log vm-media)"
expect "the run passes" test "${rc}" = 0
expect "... its checkout, with a commit of its own, left there and said, after git's reason without its hint" bash -c '[[
  "$1" == *"Not possible to fast-forward"*"$2"* && "$1" != *"hint:"* ]] &&
  [[ "$(runuser -u op -- git -C /vm/media rev-parse HEAD)" == "$3" ]]' _ "${out}" \
  "Its checkout stays at ${own:0:12}, as git says above why it cannot move to the Pi's ${rev:0:12}." "${own}"
expect "... the number not asked for before the question" lacks "${out}" "Enter to type it when the VM asks"
expect "... the plan names the new key" has "${out}" \
  "The media VM at 192.0.2.22, VM 108 on the host already: its steps taken again, with a new key on the Mullvad account given."
expect "... mullvad.sh --replace given the new number, without its spaces" has "${v}" "mullvad.sh --replace mullvad=9876543210987654"
expect "... before its setup, which asked no number, the key held" bash -c 'r="$(grep -n "^mullvad.sh --replace" <<<"$1" | tail -n 1 | cut -d: -f1)"
  p="$(grep -n "^prompt=" <<<"$1" | tail -n 1 | cut -d: -f1)"
  [[ -n "${r}" && -n "${p}" && "${r}" -lt "${p}" && "$(grep -c "^mullvad=" <<<"$1")" == 1 ]]' _ "${v}"
expect "... and the number shown nowhere" bash -c '[[ "$1" != *9876543210987654* && "$1" != *"9876 5432"* ]]' _ "${out}"

# --- 13. Mullvad's account as it was ------------------------------------------------
section "13. the media VM again, the account not changed, and the Pi's own smoke failing"
media_again() {
  pi_run "VM=media" <<'STEPS'
account on the VMs \[op\]: $

The media VM's address \[192\.0\.2\.22\]: $

Has the Mullvad account changed\? \[y/N\] $

op's password on the media VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\? Each VM takes 20 minutes to an hour, and nothing more is asked\. \[Y/n\] $
y
STEPS
}
touch /tmp/log/smoke-fails
media_again
rm /tmp/log/smoke-fails
v="$(log vm-media)"
expect "the run exits 3, its VM installed and the Pi's smoke said to fail until what is left is done" bash -c '[[ "$1" == 2 &&
  "$2" == *"The media VM, VM 108, is installed at 192.0.2.22."*"This Pi'"'"'s make smoke failed, as it says above. What only you can settle"*"proxmox-vm] Error 3" ]]' _ "${rc}" "${out}"
expect "... no number asked, no new key" bash -c '[[ "$1" != *"account number"* && "$1" != *"account'"'"'s number"* && "$1" != *"with a new key"* &&
  "$(grep -c "^mullvad.sh" <<<"$2")" == 1 && "$(grep -c "^mullvad=" <<<"$2")" == 1 ]]' _ "${out}" "${v}"

# --- 14. the host lost part-way -------------------------------------------------------
section "14. the host lost part-way, so the run ends before its VM is finished"
rm -f /etc/pve/qemu-server/110.conf
printf 'unaware\tvmbr0 is not VLAN-aware' >/var/lib/fakeqm/bridge
touch /var/lib/fakeqm/host-goes
pi_run "VM=personal" <<'STEPS'
account on the VMs \[op\]: $

The personal VM's address \[192\.0\.2\.23\]: $

op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
rm -f /var/lib/fakeqm/host-goes /var/lib/fakeqm/host-gone /var/lib/fakeqm/bridge
expect "the run fails" test "${rc}" = 2
expect "... and ends with a line for its VM all the same" test "$(ending)" = \
"== the VMs, and what is next for each
The personal VM was not finished, as the run ended before it. make proxmox-vm VM=personal on this Pi takes its steps again.
make: *** [Makefile:$(grep -n 'vm-install.sh' "${PC}/gateway/Makefile" | cut -d: -f1): proxmox-vm] Error 1"

# --- 15. what a VM serves without -----------------------------------------------------
section "15. the media VM's setup going on without two steps, make transcode and both VMs' smoke tests failing"
media_apps_again() {
  pi_run "VM=media apps" < <(cat <<'STEPS'
account on the VMs \[op\]: $

The media VM's address \[192\.0\.2\.22\]: $

The apps VM's address \[192\.0\.2\.21\]: $

Has the Mullvad account changed\? \[y/N\] $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $

The Omada devices' addresses, comma-separated \[192\.0\.2\.4, 192\.0\.2\.5\]: $

op's password on the media VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
op's password on the apps VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
    (( ! $# )) || printf '%s\n' "$@")
}
# How the run's make ends, its recipe's own status the last word.
errs() { printf 'make: *** [Makefile:%s: proxmox-vm] Error %s' "$(grep -n 'vm-install.sh' "${PC}/gateway/Makefile" | cut -d: -f1)" "$1"; }
conf=/etc/pve/qemu-server/108.conf
at_boot() { grep '^onboot: ' "${conf}"; }
pi_smokes() { log pi | grep -c '^smoke uid=0$'; }
# What the media VM's stand-ins logged since its last setup began.
since_setup() { log vm-media | tac | sed '/^prompt=/q' | tac; }
installed_media="The media VM, VM 108, is installed at 192.0.2.22. Reserve that address for BC:24:11:00:01:6C on the router (docs/05-router.md §1). Then its first run: ../media/docs/02-install.md, section 4."
installed_apps="The apps VM, VM 109, is installed at 192.0.2.21. Reserve that address for BC:24:11:00:01:6D on the router (docs/05-router.md §1). Then its first run: ../apps/docs/02-install.md, section 4."
not_all="  Not all of it is in place. Each of these says above why it failed, and what is beside it tries it again:"
on_media="  On the VM: ssh op@192.0.2.22, then cd /opt/selfhost/media. Or make proxmox-vm VM=media on this Pi, which takes every step again."
on_apps="  On the VM: ssh op@192.0.2.21, then cd /opt/selfhost/apps. Or make proxmox-vm VM=apps on this Pi, which takes every step again."

rm -f /etc/pve/firewall/108.fw
sed -i 's/^onboot: .*/onboot: 0/' "${conf}"
# With a byte a terminal would act on, which no line of the VM's may carry.
printf '  sso         make sso\033[2J\n  transcode   make transcode\n' >"${L}/late-media"
touch "${L}/transcode-fails" "${L}/smoke-fails-media" "${L}/smoke-fails-apps"
smokes="$(pi_smokes)"
media_apps_again
expect "both VMs installed, the media VM's firewall written, then the Pi's smoke test run, and the run exits 3" bash -c '[[ "$1" == 2 && "$2" == "$3" && "$4" == "$5" ]] &&
  test -f /etc/pve/firewall/108.fw' _ "${rc}" "$(tail -n 1 <<<"${out}")" "$(errs 3)" "$(pi_smokes)" "$(( smokes + 1 ))"
expect "... the media VM's firewall, then make transcode, then its smoke test, then the apps VM's own steps" in_order "${out}" \
  "== the media VM: make setup" "== the media VM: Proxmox's firewall around it" "== the media VM: make transcode, then Start at boot" \
  "== the media VM: make smoke" "== the apps VM: make setup" "== the apps VM: Proxmox's firewall around it" "== the apps VM: make smoke" "== the Pi: make smoke"
expect "... make transcode run though its setup went on without it" test "$(since_setup | tail -n 2)" = "transcode uid=0"$'\n'"smoke uid=0"
expect "... Start at boot left off" bash -c '[[ "$1" == "onboot: 0" && "$2" != *"starts at boot from now on"* ]]' _ "$(at_boot)" "${out}"
expect "... and the end names what is left for each VM and what does it, in plain text" test "$(ending)" = \
"== the VMs, and what is next for each
${installed_media}
${not_all}
  sso         make sso[2J
  transcode   make transcode
  at boot     ssh root@192.0.2.9 qm set 108 --onboot 1, on this Pi, once make transcode passes. It is off until then
  smoke       make smoke, once what it names is put right
${on_media}
${installed_apps}
${not_all}
  smoke       make smoke, once what it names is put right
${on_apps}
$(errs 3)"
rm -f "${L}/transcode-fails" "${L}/smoke-fails-media" "${L}/smoke-fails-apps"

# --- 16. transcode passing on the second try ----------------------------------------------
section "16. make transcode passing where the media VM's setup went on without it, and a step whose status is 3 stopping the apps VM's"
printf '  transcode   make transcode\n  dashboard   make dashboard\n' >"${L}/late-media"
touch "${L}/stops-3-apps"
smokes="$(pi_smokes)"
media_apps_again
expect "the run exits 1, the apps VM not installed, and leaves this Pi's smoke test out" bash -c '[[ "$1" == 2 && "$2" == "$3" && "$4" == "$5" ]]' \
  _ "${rc}" "$(tail -n 1 <<<"${out}")" "$(errs 1)" "$(pi_smokes)" "${smokes}"
expect "... Start at boot on, the media VM's card proved" bash -c '[[ "$1" == "onboot: 1" && "$2" == *"VM 108 starts at boot from now on."* ]]' _ "$(at_boot)" "${out}"
expect "... and the end names the dashboard alone for it, and where the apps VM stopped" test "$(ending)" = \
"== the VMs, and what is next for each
${installed_media}
${not_all}
  dashboard   make dashboard
${on_media}
The apps VM stopped at make setup, which says above what failed. Once that is put right, make proxmox-vm VM=apps on this Pi takes its steps again.
  To run a command it names there: ssh op@192.0.2.21, then cd /opt/selfhost/apps.
This Pi's make smoke was left out. It runs once every VM taken is installed.
$(errs 1)"
rm -f "${L}/late-media" "${L}/stops-3-apps"

# --- 17. no card ------------------------------------------------------------------------
section "17. the media VM with no card, so nothing to prove before Start at boot"
card="$(grep '^hostpci0: ' "${conf}")"
sed -i -e '/^hostpci0: /d' -e 's/^onboot: .*/onboot: 0/' "${conf}"
media_again
expect "the run passes, Start at boot on and make transcode not run" bash -c '[[ "$1" == 0 && "$2" == "onboot: 1" && "$3" != *transcode* && "$3" == *"smoke uid=0" ]]' \
  _ "${rc}" "$(at_boot)" "$(since_setup)"
expect "... and nothing is named as left" test "$(ending)" = "== the VMs, and what is next for each"$'\n'"${installed_media}"

# --- 18. a card that fails with Start at boot on --------------------------------------------
section "18. the media VM's card failing make transcode, with Start at boot on already"
echo "${card}" >>"${conf}"
touch "${L}/transcode-fails"
media_again
rm -f "${L}/transcode-fails"
expect "the run exits 3 with Start at boot as it was, and names make transcode alone" bash -c '[[ "$1" == 2 && "$2" == "onboot: 1" && "$3" == "$4" ]]' \
  _ "${rc}" "$(at_boot)" "$(ending)" "== the VMs, and what is next for each
${installed_media}
${not_all}
  transcode   make transcode
${on_media}
$(errs 3)"

# --- 19. the media VM's own reload ------------------------------------------------------------
section "19. the apps VM again, the media VM's reload for it going on without a step"
printf '  plugins     make plugins\n' >"${L}/late-media"
smokes="$(pi_smokes)"
pi_run "VM=apps" <<'STEPS'
account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $

The Omada devices' addresses, comma-separated \[192\.0\.2\.4, 192\.0\.2\.5\]: $

op's password on the apps VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
rm -f "${L}/late-media"
expect "the run exits 3 with this Pi's smoke test run" bash -c '[[ "$1" == 2 && "$2" == "$3" ]]' _ "${rc}" "$(pi_smokes)" "$(( smokes + 1 ))"
expect "... and the end names the step for the media VM, its dashboard linked" test "$(ending)" = \
"== the VMs, and what is next for each
${installed_apps}
The media VM's dashboard links the new VMs now.
${not_all}
  plugins     make plugins
${on_media}
$(errs 3)"

# --- 20. what the last runs left --------------------------------------------------------------
section "20. no VM named: the media VM offered again for what its last runs left, then no more"
pi_run <<'STEPS'
The media VM is on the host, as VM 108, and installed, but its last run from here left this:.*Take its steps again\? \[Y/n\] $
y
Make and install the personal VM\? \[Y/n\] $
n
account on the VMs \[op\]: $

The media VM's address \[192\.0\.2\.22\]: $

Has the Mullvad account changed\? \[y/N\] $

op's password on the media VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
expect "the run passes" test "${rc}" = 0
expect "... what its own run left and what its reload did shown with the offer" bash -c '[[ "$1" == *"$2"* ]]' _ "${out}" \
"but its last run from here left this:
  transcode   make transcode
  plugins     make plugins
Take its steps again?"
expect "... the apps VM, all of it in place, not offered" has "${out}" \
  "The apps VM is on the host, as VM 109, and installed: make proxmox-vm VM=apps takes its steps again."
pi_run <<'STEPS'
Make and install the personal VM\? \[Y/n\] $
n
STEPS
expect "... nor is the media VM by the next run, as nothing is left" bash -c '[[ "$1" == 0 && "$2" == *"$3"*"No VM chosen, so nothing was done."* ]]' \
  _ "${rc}" "${out}" "The media VM is on the host, as VM 108, and installed: make proxmox-vm VM=media takes its steps again."

# --- 20b. a VM that is off ----------------------------------------------------------------------
section "20b. the media VM off, as a restart of its host leaves it before its card is proved"
starts() { grep -c '^start 108$' "${L}/qm"; }
touch /var/lib/fakeqm/off-media
none_named() {
  pi_run <<'STEPS'
Make and install the personal VM\? \[Y/n\] $
n
STEPS
}
none_named
expect "with no VM named and nothing left by its last run, it is named and left alone" bash -c '[[ "$1" == 0 && "$2" == *"$3"* && "$4" == 0 ]]' \
  _ "${rc}" "${out}" "The media VM is on the host, as VM 108, and off, so whether it was installed is not known: make proxmox-vm VM=media takes its steps again." "$(starts)"
as_op touch "${PC}/gateway/.vm-left-media"
echo 1 >/var/lib/fakeqm/agent-late-media
pi_run <<'STEPS'
The media VM is on the host, as VM 108, and off, and its last run from here did not get to its end\..*Take its steps again\? \[Y/n\] $
y
Make and install the personal VM\? \[Y/n\] $
n
The media VM, VM 108, is off, so it is started first\..*account on the VMs \[op\]: $

The media VM's address \[192\.0\.2\.22\]: $

The media VM holds the WireGuard key Mullvad registered for it\. Has the Mullvad account changed\? \[y/N\] $

op's password on the media VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
expect "with its last run cut short, it is offered, started once taken and asked about once its guest agent answers" bash -c '[[
  "$1" == 0 && "$2" == 1 && "$3" == "$4" ]]' _ "${rc}" "$(starts)" "$(ending)" "== the VMs, and what is next for each"$'\n'"${installed_media}"
expect "... the wait said once, after what qm said of the card" bash -c '[[ "$(grep -c "^Waiting for" <<<"$1")" == 1 && "$1" == *"$2"* ]]' _ "${out}" \
"The media VM, VM 108, is off, so it is started first.
  failed to reset PCI device '0000:01:00.1', but trying to continue as not all devices need a reset
  That warning is harmless: the kernel has no reset for that function of the card alone.
Waiting for the guest agent of the media VM, for up to 5 minutes."
touch /var/lib/fakeqm/off-media /var/lib/fakeqm/no-start-media
pi_run "VM=media" </dev/null
rm -f /var/lib/fakeqm/no-start-media
expect "one that does not start is left out before any question, with the reason and what goes on" bash -c '[[ "$1" == 2 && "$2" == "$3" ]]' _ "${rc}" "${out}" \
"The media VM, VM 108, is off, so it is started first.
  start failed: the test's stand-in keeps VM 108 off
The media VM is left out, as VM 108 did not start: ssh root@192.0.2.9 qm start 108 says why. Once it runs, make proxmox-vm VM=media takes its steps again.
No VM is left to make, so nothing was done.
$(errs 3)"
before="$(starts)"
pi_run "VM=apps" <<'STEPS'
account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $

The Omada devices' addresses, comma-separated \[192\.0\.2\.4, 192\.0\.2\.5\]: $

op's password on the apps VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
media_off="The media VM is off, so its dashboard does not link the new VMs yet: make proxmox-vm VM=media starts it and takes its steps again."
expect "one off and not taken is neither started nor asked about for its dashboard's links, and the end says so" bash -c '[[
  "$1" == 2 && "$2" == "$3" && "$4" == "$5" ]]' _ "${rc}" "$(ending)" "== the VMs, and what is next for each
${installed_apps}
${media_off}
$(errs 3)" "$(starts)" "${before}"
echo 99 >/var/lib/fakeqm/agent-late-media
as_op sed -i 's/^AGENT_WAIT=300$/AGENT_WAIT=1/' "${PC}/gateway/scripts/vm-install.sh"
pi_run "VM=media apps" <<'STEPS'
account on the VMs \[op\]: $

The apps VM's address \[192\.0\.2\.21\]: $

SearXNG's contact for Wikimedia, mailto:<address> or an https:// address: $

The Omada devices' addresses, comma-separated \[192\.0\.2\.4, 192\.0\.2\.5\]: $

op's password on the apps VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
rm -f /var/lib/fakeqm/agent-late-media
as_op sed -i 's/^AGENT_WAIT=1$/AGENT_WAIT=300/' "${PC}/gateway/scripts/vm-install.sh"
expect "one started whose guest agent never answers is left out as well, the others going on" bash -c '[[ "$1" == 2 && "$2" == "$3" ]]' _ "${rc}" "$(ending)" \
"== the VMs, and what is next for each
${installed_apps}
The media VM is left out, as the guest agent of VM 108 does not answer. Its Console in the web UI shows how far it came. Once it is up, make proxmox-vm VM=media takes its steps again.
$(errs 3)"

# --- 21. Ctrl-C and a lost session --------------------------------------------------------------
section "21. Ctrl-C and a session that drops: the run ends there, and says how far each VM came"
setups="$(grep -c '^prompt=' "${L}/vm-apps")" smokes="$(pi_smokes)"
touch "${L}/hold-setup-media"
media_apps_again 'At setup-media\.\s*$' ^C
rm -f "${L}/hold-setup-media"
expect "in the first VM's make setup, the last words say where each VM stands" test "$(ending)" = \
"== the VMs, and what is next for each
The media VM was not finished, as the run ended in this step of it: make setup, its questions answered from here. make proxmox-vm VM=media on this Pi takes its steps again.
The apps VM was not finished, as the run ended before it. make proxmox-vm VM=apps on this Pi takes its steps again.
$(errs 130)"
expect "... the setup on that VM ended with it" let_go
expect "... the next VM's setup and the Pi's smoke test not run" test "$(grep -c '^prompt=' "${L}/vm-apps") $(pi_smokes)" = "${setups} ${smokes}"
pi_run <<'STEPS'
The media VM is on the host, as VM 108, and installed, but its last run from here did not get to its end\..*Take its steps again\? \[Y/n\] $
n
The apps VM is on the host, as VM 109, and installed, but its last run from here did not get to its end\..*Take its steps again\? \[Y/n\] $
n
Make and install the personal VM\? \[Y/n\] $
n
STEPS
expect "... and both offered by the next run, though installed before" test "${rc}" = 0

renovate_afresh() {
  pi_run "VM=renovate" < <(cat <<'STEPS'
account on the VMs \[op\]: $

The Renovate VM's address \[192\.0\.2\.24\]: $

the rest: $
github_pat_TESTTOKEN123
op's password on the Renovate VM, which its build showed, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
STEPS
    (( ! $# )) || printf '%s\n' "$@")
}
find /vm/renovate -mindepth 1 -delete
chown root: /vm/renovate
touch "${L}/hold-clone"
renovate_afresh 'At clone\.\s*$' ^C
rm -f "${L}/hold-clone"
expect "in a VM's clone, none is left half made" bash -c '[[ "$1" == *"in this step of it: its checkout of the repository, /opt/selfhost."*"Error 130" ]] &&
  test ! -e /vm/renovate/.git' _ "${out}"
rm -f "${L}/sent"
touch "${L}/hold-checkout"
renovate_afresh 'At checkout\.\s*$' ^C
rm -f "${L}/hold-checkout" "${L}/sent"
expect "... nor in the checkout after it, which fetches the files" bash -c '[[ "$1" == *"in this step of it: its checkout of the repository, /opt/selfhost."*"Error 130" ]] &&
  test ! -e /vm/renovate/.git/index.lock' _ "${out}"
expect "... and no git is left at work there" let_go
renovate_afresh
expect "... so a run at once after it makes the whole and installs the VM" bash -c '[[ "$1" == 0 && "$2" == *"The Renovate VM, VM 111, is installed at 192.0.2.24."* ]] &&
  test -f /vm/renovate/renovate/Makefile' _ "${rc}" "${out}"

# As sudo's own terminal leaves it: the command stopped, and its status alone
# to tell.
as_op touch "${PC}/gateway/.reload-due"
touch "${L}/pi-reload-stopped"
renovate_again
rm -f "${L}/pi-reload-stopped"
expect "in this Pi's reload, no VM is said to have stopped at it" test "$(ending)" = \
"== the VMs, and what is next for each
The Renovate VM was not finished, as the run ended before it. make proxmox-vm VM=renovate on this Pi takes its steps again.
The run ended in this step for the Pi: make reload, so it routes and answers the VMs before they install. The next make proxmox-vm takes it again, as make reload does here.
$(errs 130)"
expect "... and the reload is still owed" test -e "${PC}/gateway/.reload-due"

touch "${L}/hold-build-personal"
pi_run "VM=personal" <<'STEPS'
account on the VMs \[op\]: $

The personal VM's address \[192\.0\.2\.23\]: $

op's password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: $
op-sudo-pw
Go ahead\?.*\[Y/n\] $
y
At build-personal\.\s*$
^C
STEPS
rm -f "${L}/hold-build-personal"
expect "once a build has shown its VM's passwords, the last words show them too" test "$(ending)" = \
"== the VMs, and what is next for each
The personal VM was not finished, as the run ended in this step of it: made on the host by proxmox-vm.sh. make proxmox-vm VM=personal on this Pi takes its steps again.

Each VM's passwords, as its build showed them. Keep them in the password manager:
  the personal VM, VM 110: op's, for sudo: not-the-password
    root's, for its Console alone: root-personal-pw
$(errs 130)"

# A trial long enough to end the run in it.
as_op sed -i 's/^FIREWALL_WAIT=1$/FIREWALL_WAIT=20/' "${PC}/gateway/scripts/vm-install.sh"
rm -f /etc/pve/firewall/111.fw
renovate_again 'A fresh login checks it in 20 seconds\.\s*$' ^C
expect "with a firewall on trial where there was none, it is taken away, and the run says so" bash -c '[[
  "$1" == *"/etc/pve/firewall/111.fw is as it was, as the run ended before a fresh login had passed through the new one."*"Error 130" ]] &&
  test ! -e /etc/pve/firewall/111.fw' _ "${out}"
printf '[OPTIONS]\nenable: 1\n' >/etc/pve/firewall/111.fw
renovate_again 'A fresh login checks it in 20 seconds\.\s*$' ^HUP
expect "... and where a session drops then, the one before is put back" test "$(cat /etc/pve/firewall/111.fw)" = $'[OPTIONS]\nenable: 1'
as_op sed -i 's/^FIREWALL_WAIT=20$/FIREWALL_WAIT=1/' "${PC}/gateway/scripts/vm-install.sh"
expect "... its VM marked for the next run to offer" test -e "${PC}/gateway/.vm-left-renovate"

touch "${L}/hold-smoke"
renovate_again 'At smoke\.\s*$' ^C
rm -f "${L}/hold-smoke"
expect "in the Pi's smoke test, the end names what takes it again, and calls it no failure" bash -c '[[
  "$1" == *"The Renovate VM, VM 111, is installed at 192.0.2.24."*"$2"*"Error 130" && "$1" != *"make smoke failed"* ]]' _ "$(ending)" \
  "The run ended in this step for the Pi: make smoke, which now checks the VMs as well. sudo make smoke here takes it again."

pi_run "VM=renovate" <<'STEPS'
account on the VMs \[op\]: $

The Renovate VM's address \[192\.0\.2\.24\]: $

Has it changed\? \[y/N\] $

op's password on the Renovate VM, which its build showed, or Enter to type it at each sudo: $
^C
STEPS
expect "at a hidden question, no VM is changed" bash -c '[[ "$1" == *"No VM was changed, as the run ended before the go-ahead."*"Error 130" ]]' _ "${out}"

# --- 21b. two runs ---------------------------------------------------------------------------
section "21b. a second run while one is under way on this Pi"
run="${PC}/gateway/.vm-install.run"
as_op bash -c 'echo $$ >"$1"; exec -a ./scripts/vm-install.sh sleep 300' _ "${run}" &
first=$!
for _ in $(seq 50); do [[ ! -s "${run}" ]] || break; sleep 0.1; done
other="$(cat "${run}")"
pi_run "VM=media" </dev/null
expect "it names the first and does nothing" bash -c '[[ "$1" == 2 && "$2" == "$3" && "$(cat "$4")" == "$5" ]]' _ "${rc}" "${out}" \
"Another make proxmox-vm, or another setup at its vms step, is under way on this Pi as process ${other}, so nothing was asked or done. One whose SSH session was lost ends by itself within a few minutes.
$(errs 1)" "${run}" "${other}"
kill "${other}"
wait "${first}"
pi_run "VM=media" <<'STEPS'
account on the VMs \[op\]: $
^C
STEPS
expect "... and one that ended without a word is no hindrance, nor spoken of" bash -c '[[ "$1" == "The operator"* && "$1" == *"No VM was changed"* ]] && test ! -e "$2"' _ "${out}" "${run}"

# --- 22. a media VM without its card --------------------------------------------------------
section "22. the media VM made afresh, its card kept back"
# The VM deleted from the host, its card back on the host's own driver.
media_anew() {
  rm -f "${conf}" /etc/pve/firewall/108.fw
  find /vm/media -mindepth 1 -delete
  echo nouveau >/var/lib/fakeqm/nvidia
  sed -i "s/^MEDIA_PROFILES=.*/MEDIA_PROFILES=${profiles}/" "${PC}/gateway/.env"
  pi_run "VM=media" <<STEPS
account on the VMs \\[op\\]: \$

The media VM's address \\[192\\.0\\.2\\.22\\]: \$

Hand the NVIDIA card at 0000:01:00, on nouveau now, to the media VM\\?.*\\[Y/n\\] \$
$1
Which\\? \\[0\\] \$

Mullvad's account number, 16 digits, .*: \$
1234567890123456
Go ahead\\?.*\\[Y/n\\] \$
y
STEPS
}
no_ollama() {
  bash -c 'for f in "MEDIA_PROFILES $2" "COMPOSE_PROFILES /vm/media/media/.env"; do grep -qx "${f%% *}=$1" "${f#* }" || exit 1; done' \
    _ "${profiles/,ollama,/,}" "${PC}/gateway/.env"
}
built_media="
Each VM's passwords, as its build showed them. Keep them in the password manager:
  the media VM, VM 108: op's, for sudo: op-sudo-pw
    root's, for its Console alone: root-media-pw"
media_anew n
expect "the run passes, the VM made with no card" bash -c '[[ "$1" == 0 && "$2" == "FROM_PI=1 media 192.0.2.22/24 op --dns 192.0.2.53" ]]' \
  _ "${rc}" "$(tail -n 1 "${L}/builds")"
expect "... what goes with that said before the go-ahead, and done before the Pi's reload and the VM's setup" in_order "${out}" \
  "The media VM has no card, so Jellyfin transcodes on the CPU (media/docs/01-proxmox.md §3)." \
  "Ollama needs an NVIDIA card, so ollama is taken out of MEDIA_PROFILES, for this Pi and the VM." "Go ahead?" \
  "set MEDIA_PROFILES in .env" "== the Pi: make reload" "== the media VM: make setup"
expect "... ollama out of the Pi's profiles and the VM's, the rest as they were" no_ollama
expect "... and nothing is named as left" test "$(ending)" = "== the VMs, and what is next for each"$'\n'"${installed_media}"$'\n'"${built_media}"

# --- 23. a card that does not come over -----------------------------------------------------
section "23. the media VM made afresh, its card still on the host's driver after the restart"
touch /var/lib/fakeqm/card-stays
media_anew y
rm -f /var/lib/fakeqm/card-stays
expect "the VM made without the card, and without ollama" bash -c '[[ "$1" == "FROM_PI=1 media 192.0.2.22/24 op --dns 192.0.2.53" ]]' \
  _ "$(tail -n 1 "${L}/builds")"
expect "... ollama out of the Pi's profiles and the VM's, the rest as they were" no_ollama
expect "... and the run exits 3, naming the card and ollama as left" test "$(ending)" = "== the VMs, and what is next for each
${installed_media}
The card at 0000:01:00 is not the media VM's yet. make proxmox-host CHECK=1 says why, and once it passes media/docs/01-proxmox.md §3 attaches it.
ollama is out of MEDIA_PROFILES until then. The same section puts it back.
${built_media}
$(errs 3)"

out=""
expect "none of these runs left its terminal changed" bash -c '! grep -q "the terminal is not as it was" /tmp/transcripts'
expect "... nor its mark that one is under way" test ! -e "${PC}/gateway/.vm-install.run"
expect "... nor its work folder" bash -c '[[ -z "$(find /tmp -maxdepth 1 -name "tmp.*" -user op)" ]]'
expect "... nor a command at work on the host, a VM or this Pi" let_go

expect "in none of these runs did the terminal show the marker of sudo's prompt" bash -c '[[ -s "$1" ]] && ! grep -q "\[estate-" "$1"' _ /tmp/transcripts

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
(( failed == 0 ))
