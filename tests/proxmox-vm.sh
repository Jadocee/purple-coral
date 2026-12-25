#!/usr/bin/env bash
# shellcheck disable=SC2016  # expanded in the container's shells, not here
# gateway/scripts/proxmox-vm.sh run in a Debian 13 container against a
# stand-in for Proxmox VE 9: qm, pvesh and pvesm answered by a script that
# keeps each VM's settings as Proxmox does and runs the VM in QEMU, with OVMF
# and Secure Boot, the bridge Proxmox's q35 puts the NIC behind, a drive of
# cloud-init's files and a socket for the guest agent. The run makes the apps
# VM from the pinned cloud image, logs in as the operator with a post-quantum
# key and over the host key the script printed, reads the VM back, and plants
# the faults the script must refuse or name. It then makes the media VM with
# a card from a PCI bus made of files and a library disk, which the guest's
# own storage step partitions and mounts, and boots it once more with the
# disk gone. Each case states what it expects, and the run exits 1 if any
# does not hold. Run it when the script or its image changes (the estate's
# AGENTS.md).
#
#   tests/proxmox-vm.sh           needs Podman, or Docker, Debian's archive,
#                                 and the guest's mirror over HTTPS. About
#                                 half an hour, as QEMU emulates the CPU
#   tests/proxmox-vm.sh --quick   the refusals and cloud-init's files alone,
#                                 in about a minute
#
# The image is fetched once into ~/.cache/estate and checked against the
# script's own SHA-512. The container runs on the host's network so that a
# proxy the caller's environment names is reachable, and the guest reaches it
# through QEMU's user network.
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"

if [[ "${1:-}" != --inside ]]; then
  quick=0
  case "${1:-}" in
    "") ;;
    --quick) quick=1 ;;
    *) echo "usage: tests/proxmox-vm.sh [--quick]" >&2; exit 2 ;;
  esac
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  S="${ROOT}/gateway/scripts/proxmox-vm.sh"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  url="$(sed -n 's/^IMAGE_URL="\(.*\)"$/\1/p' "${S}")"
  sha="$(sed -n 's/^IMAGE_SHA512="\(.*\)"$/\1/p' "${S}")"
  cache="${XDG_CACHE_HOME:-${HOME}/.cache}/estate"
  mkdir -p "${cache}"
  image="${cache}/${url##*/}"
  pinned() { sha512sum -c --quiet <(printf '%s  %s\n' "${sha}" "$1") >/dev/null 2>&1; }
  if (( ! quick )) && ! pinned "${image}"; then
    echo "Fetching ${url##*/} into ${cache}."
    curl -fL -sS -o "${image}.part" "${url}" || { echo "The image could not be fetched from ${url}." >&2; exit 2; }
    pinned "${image}.part" || { rm -f "${image:?}.part"; echo "The image fetched is not the one the script pins." >&2; exit 2; }
    mv -f "${image}.part" "${image}"
  fi
  "${engine}" run --rm --init --network host --cap-add NET_RAW --cap-add MKNOD -e QUICK="${quick}" -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY \
    -e http_proxy -e https_proxy -e no_proxy -v "${ROOT}:/tree:ro" -v "${cache}:/image:ro" "${IMAGE}" \
    bash /tree/tests/proxmox-vm.sh --inside
  exit $?
fi

# --- inside the container, as root -------------------------------------------
# The script with vmbr0's bridge files under /fake/net, as the container's
# network is the machine's own, which has no vmbr0. The bridge is VLAN-aware,
# as make proxmox-host leaves it, but where a case says otherwise.
S=/tmp/proxmox-vm.sh
BR=/fake/net/vmbr0/bridge
sed "s#^BRIDGE_SYS=/sys/class/net/vmbr0/bridge\$#BRIDGE_SYS=${BR}#" /tree/gateway/scripts/proxmox-vm.sh >"${S}"
grep -qx "BRIDGE_SYS=${BR}" "${S}" || { echo "proxmox-vm.sh names vmbr0's bridge files on no line this test can move."; exit 2; }
mkdir -p "${BR}"
echo 1 >"${BR}/vlan_filtering"
FAKE=/var/lib/fakepve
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
    [[ -z "${out:-}" ]] || tail -n 15 <<<"${out}" | sed 's/^/      | /'
  fi
}
has() { grep -qF -- "$2" <<<"$1"; }
lacks() { ! grep -qF -- "$2" <<<"$1"; }
# The script as the admin machine sends it: bash -s, the script on stdin.
apply() { bash -s -- "$@" <"${S}" 2>&1; }
finish() { printf '\n%d passed, %d failed\n' "${passed}" "${failed}"; (( failed == 0 )); exit $?; }

export DEBIAN_FRONTEND=noninteractive
printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d
cat >/etc/apt/sources.list.d/backports.sources <<'EOF'
Types: deb
URIs: http://deb.debian.org/debian/
Suites: trixie-backports
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.pgp
EOF
apt-get update -qq >/dev/null 2>&1 || { echo "apt-get update failed: is Debian's archive reachable?"; exit 2; }
pkgs=(openssl iproute2 iputils-ping python3 python3-yaml python3-netplan cloud-init)
(( QUICK )) || pkgs+=(qemu-system-x86 qemu-utils ovmf genisoimage)
apt-get install -y -qq --no-install-recommends "${pkgs[@]}" >/dev/null 2>&1 || { echo "apt-get could not install the tools"; exit 2; }
apt-get install -y -qq --no-install-recommends -t trixie-backports openssh-client >/dev/null 2>&1 ||
  { echo "apt-get could not install OpenSSH's client from trixie-backports"; exit 2; }

mkdir -p /keys /root/.ssh
ssh-keygen -q -t mldsa44-ed25519 -N '' -C admin@pq -f /keys/admin
ssh-keygen -q -t ed25519 -N '' -C admin@laptop -f /keys/laptop
ssh-keygen -q -t rsa -b 2048 -N '' -C weak@old -f /keys/weak
ssh-keygen -q -t rsa -b 3072 -N '' -C root@pve -f /root/.ssh/id_rsa
{
  echo "# the admin machine's keys"
  cat /keys/admin.pub
  printf 'from="192.168.0.0/24" %s\n' "$(cat /keys/laptop.pub)"
  cat /keys/weak.pub /root/.ssh/id_rsa.pub
} >/root/.ssh/authorized_keys
admin_pq="$(cut -d' ' -f2 /keys/admin.pub)"
laptop="$(cut -d' ' -f2 /keys/laptop.pub)"
weak="$(cut -d' ' -f2 /keys/weak.pub)"
own="$(cut -d' ' -f2 /root/.ssh/id_rsa.pub)"
NET=(10.0.2.15/24 --gateway 10.0.2.2 --dns 10.0.2.3)

section "1. refused where Proxmox is not"
out="$(apply apps "${NET[@]}" alex)"; rc=$?
expect "exit 1" test "${rc}" -eq 1
expect "... saying why" has "${out}" "This is no Proxmox host"

section "2. refused before anything is touched"
out="$(apply web "${NET[@]}" alex)"; rc=$?
expect "an unknown VM: exit 1, naming the four" has "${out}" "media, apps, personal or renovate"
out="$(apply apps "${NET[@]}" root)"; rc=$?
expect "root as the operator: refused" test "${rc}" -eq 1
expect "... saying why" has "${out}" "no name for the operator"
out="$(apply media "${NET[@]}" alex --convert)"; rc=$?
expect "--convert for the media VM: refused" has "${out}" "--convert is the apps VM's alone"
out="$(apply personal "${NET[@]}" alex --omada)"; rc=$?
expect "--omada for the personal VM: refused" has "${out}" "--omada is the apps VM's alone"
out="$(apply apps 10.0.2.315/24 alex --gateway 10.0.2.2 --dns 10.0.2.3)"; rc=$?
expect "an address past 255: refused" has "${out}" "is no IPv4 address"
out="$(apply apps 10.0.2.15/31 alex --gateway 10.0.2.2 --dns 10.0.2.3)"; rc=$?
expect "a /31: refused" has "${out}" "is no prefix for a LAN address"
out="$(apply apps 10.0.2.15/24 alex --gateway 10.0.3.1 --dns 10.0.2.3)"; rc=$?
expect "a default route outside the prefix: refused" has "${out}" "is outside 10.0.2.15/24"

# vmbr0 as the host's ip shows it, from /fake/ip/addr and /fake/ip/route, and
# any other question to the real ip.
mkdir -p /fake/ip
cat >/usr/local/sbin/ip <<'STUB'
#!/bin/bash
if [[ " $* " == *" dev vmbr0 "* ]]; then
  case " $* " in
    *" addr "*) cat /fake/ip/addr 2>/dev/null ;;
    *" route "*) cat /fake/ip/route 2>/dev/null ;;
  esac
  exit 0
fi
for p in /usr/bin/ip /usr/sbin/ip; do [[ -x "${p}" ]] && exec "${p}" "$@"; done
exit 127
STUB
chmod 0755 /usr/local/sbin/ip
inet() { printf '5: vmbr0    inet %s scope global vmbr0\\       valid_lft forever preferred_lft forever\n' "$@"; }
inet 10.0.2.99/32 10.0.2.20/24 >/fake/ip/addr
out="$(apply apps 10.0.2.15 alex --gateway 10.0.2.2 --dns 10.0.2.3 --render /render-prefix --mac BC:24:11:AA:BB:C0)"; rc=$?
expect "no prefix given, vmbr0 holding a /32 ahead of its LAN's /24: exit 0, the LAN's taken" bash -c '[[ $1 -eq 0 &&
  "$(cat /render-prefix/network-config)" == *"10.0.2.15/24"* ]]' _ "${rc}"
inet 10.0.2.20/32 >/fake/ip/addr
printf '%s\n' "10.0.2.0/24 proto kernel scope link src 10.0.2.20" >/fake/ip/route
out="$(apply apps 10.0.2.15 alex --gateway 10.0.2.2 --dns 10.0.2.3 --render /render-route --mac BC:24:11:AA:BB:C1)"; rc=$?
expect "... vmbr0 holding a /32 alone, with the LAN's route: the route's prefix taken" bash -c '[[ $1 -eq 0 &&
  "$(cat /render-route/network-config)" == *"10.0.2.15/24"* ]]' _ "${rc}"
: >/fake/ip/route
out="$(apply apps 10.0.2.15 alex --gateway 10.0.2.2 --dns 10.0.2.3)"; rc=$?
expect "... a /32 alone, and no route: refused, naming what vmbr0 holds and the fix" bash -c '[[ $1 -eq 1 &&
  "$2" == *"vmbr0 holds 10.0.2.20/32, and none of it is a LAN that holds 10.0.2.15"* && "$2" == *"10.0.2.15/24 on most home networks"* ]]' \
  _ "${rc}" "${out}"
inet 10.9.0.5/24 >/fake/ip/addr
out="$(apply apps 10.0.2.15 alex --gateway 10.0.2.2 --dns 10.0.2.3)"; rc=$?
expect "... vmbr0 on another network alone: refused" has "${out}" "vmbr0 holds 10.9.0.5/24, and none of it is a LAN that holds 10.0.2.15"
: >/fake/ip/addr
out="$(apply apps 10.0.2.15 alex --gateway 10.0.2.2 --dns 10.0.2.3)"; rc=$?
expect "... vmbr0 with no address: refused" has "${out}" "vmbr0 has no IPv4 address here to take the prefix from"
rm -f /usr/local/sbin/ip
out="$(apply apps "${NET[@]}" alex --key "$(cat /keys/weak.pub)")"; rc=$?
expect "an RSA key of 2048 bits: refused" has "${out}" "The policy takes no such key"
cp /root/.ssh/authorized_keys /root/authorized_keys.kept
cat /keys/weak.pub /root/.ssh/id_rsa.pub >/root/.ssh/authorized_keys
out="$(apply apps "${NET[@]}" alex)"; rc=$?
expect "root's keys only weak or the host's own: refused" has "${out}" "holds none the policy takes"
mv -f /root/authorized_keys.kept /root/.ssh/authorized_keys
out="$(apply apps "${NET[@]}" alex --gpu 01:00)"; rc=$?
expect "--gpu for the apps VM: refused" has "${out}" "--gpu is the media VM's alone"
out="$(apply apps "${NET[@]}" alex --data-disk /dev/disk/by-id/ata-TEST_DISK)"; rc=$?
expect "--data-disk for the apps VM: refused" has "${out}" "--data-disk is the media VM's alone"
out="$(apply media "${NET[@]}" alex --hdd 64)"; rc=$?
expect "--hdd for the media VM: refused" has "${out}" "--hdd is the apps and personal VMs' alone"
out="$(apply apps "${NET[@]}" alex --hdd 5000)"; rc=$?
expect "a data disk past 4096 GiB: refused" has "${out}" "--hdd takes the data disk's size in GiB, 4096 at most, 0 for none, or keep."
out="$(apply personal "${NET[@]}" alex --hdd 064)"; rc=$?
expect "... and a size written with a leading zero" has "${out}" "--hdd takes the data disk's size in GiB"
out="$(apply media "${NET[@]}" alex --data-disk /dev/sdb)"; rc=$?
expect "a library disk by a name that can change at boot: refused" has "${out}" "is not a whole disk under /dev/disk/by-id"
out="$(apply media "${NET[@]}" alex --data-disk /dev/disk/by-id/ata-TEST_DISK-part1)"; rc=$?
expect "a partition as the library disk: refused" has "${out}" "is not a whole disk under /dev/disk/by-id"
out="$(apply media "${NET[@]}" alex --gpu 1:0)"; rc=$?
expect "a card's address lspci would not print: refused" has "${out}" "'1:0' is no PCI address"
out="$(apply media "${NET[@]}" alex --gpu auto)"; rc=$?
expect "--gpu auto with no card on vfio-pci: refused" has "${out}" "--gpu auto found no display card on vfio-pci"

# The script with the PCI bus it reads made of files: an NVIDIA card and its
# audio on vfio-pci, a NIC, a card by no maker the stacks serve, and Intel's
# card still on its driver.
FS=/tmp/proxmox-vm-fakesys.sh
sed 's|^SYS=/sys$|SYS=/fake/sys|' "${S}" >"${FS}"
grep -qx 'SYS=/fake/sys' "${FS}" || { echo "proxmox-vm.sh no longer sets SYS on a line of its own, which this test replaces."; exit 2; }
applyf() { bash -s -- "$@" <"${FS}" 2>&1; }
pci() {
  local d="/fake/sys/bus/pci/devices/$1"
  mkdir -p "${d}"
  echo "$2" >"${d}/class"
  echo "$3" >"${d}/vendor"
  [[ -z "${4:-}" ]] || ln -sfn "../../../bus/pci/drivers/$4" "${d}/driver"
}
pci 0000:01:00.0 0x030000 0x10de vfio-pci
pci 0000:01:00.1 0x040300 0x10de vfio-pci
pci 0000:02:00.0 0x020000 0x8086 igb
pci 0000:03:00.0 0x030000 0x1234
pci 0000:04:00.0 0x030000 0x8086 i915
out="$(applyf media "${NET[@]}" alex --gpu 07:00)"; rc=$?
expect "no device at the address: refused" has "${out}" "No device is at 0000:07:00 here"
out="$(applyf media "${NET[@]}" alex --gpu 02:00.0)"; rc=$?
expect "a device that is no display card: refused" has "${out}" "0000:02:00.0 is no display card"
out="$(applyf media "${NET[@]}" alex --gpu 03:00)"; rc=$?
expect "a card by a maker the stacks do not serve: refused" has "${out}" "is not NVIDIA's, Intel's or AMD's"

section "3. cloud-init's files"
out="$(apply apps "${NET[@]}" alex --render /render --mac BC:24:11:AA:BB:CC)"; rc=$?
expect "--render: exit 0" test "${rc}" -eq 0
expect "... three files, readable by root alone" test "$(stat -c %a /render/user-data /render/network-config /render/meta-data | sort -u)" = 600
op_pw="$(awk '/password, for sudo:/ {print $NF}' <<<"${out}")"
root_pw="$(awk '/password, for the console alone:/ {print $NF}' <<<"${out}")"
pw_re='^([a-hj-km-np-z2-9]{4}-){5}[a-hj-km-np-z2-9]{4}$'
expect "two passwords shown, 24 letters and digits in groups of four" bash -c '[[ "$1" =~ $3 && "$2" =~ $3 && "$1" != "$2" ]]' _ "${op_pw}" "${root_pw}" "${pw_re}"
out="$(cloud-init schema -c /render/user-data 2>&1)"
expect "cloud-init's schema takes user-data" has "${out}" "Valid schema"
out="$(cloud-init schema --schema-type network-config -c /render/network-config 2>&1)"
expect "... and network-config" has "${out}" "Valid schema"
read_yaml() { python3 -I -c 'import json, sys, yaml; print(json.dumps(yaml.safe_load(open(sys.argv[1]))))' "$1"; }
ud="$(read_yaml /render/user-data)"
nc="$(read_yaml /render/network-config)"
q() { python3 -I -c 'import json, sys; d = json.loads(sys.argv[1]); print(eval(sys.argv[2], {"d": d}))' "$1" "$2"; }
expect "one account, alex, in sudo alone, and no default user" test "$(q "${ud}" '[(u["name"], u["groups"]) for u in d["users"]]')" = "[('alex', ['sudo'])]"
expect "... with a password, not locked" test "$(q "${ud}" 'd["users"][0]["lock_passwd"]')" = False
expect "... and no rule of its own in sudoers" test "$(q "${ud}" '"sudo" in d["users"][0]')" = False
expect "... nor keys for cloud-init, which drops ML-DSA-44's" test "$(q "${ud}" '"ssh_authorized_keys" in d["users"][0]')" = False
AK='[f for f in d["write_files"] if f["path"] == "/home/alex/.ssh/authorized_keys"][0]'
expect "alex's authorized_keys written after the account is made, alex's alone" test "$(q "${ud}" "(${AK}['defer'], ${AK}['owner'], ${AK}['permissions'])")" = "(True, 'alex:alex', '0600')"
expect "... and its directory made alex's before the agent starts" test "$(q "${ud}" '[c for c in d["runcmd"] if isinstance(c, list)]')" = "[['chown', 'alex:alex', '/home/alex/.ssh'], ['chmod', '0700', '/home/alex/.ssh'], ['systemctl', 'start', 'qemu-guest-agent.service']]"
probe="$(q "${ud}" 'd["runcmd"][-2]')"
expect "... after a probe, for a guest agent that did not install, of ens18's address" has "${probe}" "dpkg-query -W -f='\${Status}' qemu-guest-agent"
expect "... of the gateway and resolver, by ARP" has "${probe}" "for h in 10.0.2.2 10.0.2.3; do"
expect "... and of the mirror, or apt's proxy" bash -c '[[ "$1" == *"show dev ens18"* && "$1" == *"getent ahostsv4 deb.debian.org"* && "$1" == *"Acquire::https\{0,1\}::Proxy"* ]]' _ "${probe}"
expect "... which sh takes" sh -n -c "${probe}"
keys="$(q "${ud}" "${AK}['content']")"
expect "the ML-DSA-44 key from root's authorized_keys" has "${keys}" "${admin_pq}"
expect "... and the Ed25519 one, without its from= option" has "${keys}" "ssh-ed25519 ${laptop} admin@laptop"
expect "... but not the RSA key of 2048 bits" lacks "${keys}" "${weak}"
expect "... nor the host's own key" lacks "${keys}" "${own}"
hash_of() { q "${ud}" "$1"; }
matches() { local salt; salt="$(cut -d'$' -f3 <<<"$2")"; [[ -n "${salt}" && "$(printf '%s\n' "$1" | openssl passwd -6 -salt "${salt}" -stdin)" == "$2" ]]; }
expect "alex's hash is of the password shown" matches "${op_pw}" "$(hash_of 'd["users"][0]["hashed_passwd"]')"
expect "root's hash is of the other" matches "${root_pw}" "$(hash_of 'd["chpasswd"]["users"][0]["password"]')"
expect "passwords off for SSH, root's keys off" test "$(q "${ud}" '(d["ssh_pwauth"], d["disable_root"])')" = "(False, True)"
expect "OpenSSH pinned to trixie-backports" has "$(q "${ud}" 'd["write_files"][0]["content"]')" "Package: src:openssh"
expect "the packages make setup needs first" test "$(q "${ud}" 'd["packages"]')" = "['qemu-guest-agent', 'sudo', 'git', 'make', 'ca-certificates']"
expect "a power-off while the agent is not running" test "$(q "${ud}" 'd["power_state"]["condition"]')" = "! systemctl is-active --quiet qemu-guest-agent.service"
lan() { q "${nc}" "$1"; }
L='d["network"]["ethernets"]["lan"]'
expect "the NIC matched by its MAC and named ens18" test "$(lan "(${L}['match'], ${L}['set-name'])")" = "({'macaddress': 'bc:24:11:aa:bb:cc'}, 'ens18')"
expect "... the fixed address, its route and resolver" test "$(lan "(${L}['addresses'], ${L}['routes'], ${L}['nameservers']['addresses'])")" = "(['10.0.2.15/24'], [{'to': 'default', 'via': '10.0.2.2'}], ['10.0.2.3'])"
expect "... no DHCP and no router advertisements" test "$(lan "(${L}['dhcp4'], ${L}['dhcp6'], ${L}['accept-ra'])")" = "(False, False, False)"
expect "no card: nouveau left alone" test "$(q "${ud}" '[f["path"] for f in d["write_files"] if "nouveau" in f["path"]]')" = "[]"
out="$(applyf media "${NET[@]}" alex --render /render-nvidia --mac BC:24:11:AA:BB:CD --gpu 0000:01:00 --data-disk /dev/disk/by-id/ata-TEST_DISK)"; rc=$?
expect "the media VM with NVIDIA's card and a library disk, --render: exit 0" test "${rc}" -eq 0
out="$(cloud-init schema -c /render-nvidia/user-data 2>&1)"
expect "... its user-data in cloud-init's schema" has "${out}" "Valid schema"
ud="$(read_yaml /render-nvidia/user-data)"
NV='[f for f in d["write_files"] if f["path"] == "/etc/modprobe.d/selfhost-nouveau.conf"]'
expect "... nouveau kept off the card from the first boot" test "$(q "${ud}" "${NV}[0]['content'].split(chr(10))[-3:]")" = "['blacklist nouveau', 'options nouveau modeset=0', '']"
expect "... and out of the initramfs before the agent starts" test "$(q "${ud}" '[c for c in d["runcmd"] if isinstance(c, list)][-2:]')" = "[['update-initramfs', '-u', '-k', 'all'], ['systemctl', 'start', 'qemu-guest-agent.service']]"
out="$(applyf media "${NET[@]}" alex --render /render-intel --mac BC:24:11:AA:BB:CE --gpu 04:00)"; rc=$?
expect "the media VM with Intel's card, --render: exit 0" test "${rc}" -eq 0
ud="$(read_yaml /render-intel/user-data)"
expect "... nouveau left alone" test "$(q "${ud}" "len(${NV})")" = 0
expect "... and the initramfs as it is" test "$(q "${ud}" '"update-initramfs" in str(d["runcmd"])')" = False

# --- the stand-in for Proxmox VE ----------------------------------------------
mkdir -p "${FAKE}" /usr/local/lib
cat >/usr/local/lib/fakepve.py <<'PY'
import base64, hashlib, json, os, random, re, shutil, socket, subprocess, sys, time

STATE = "/var/lib/fakepve"
VZ = "/var/lib/vz"
OVMF = "/usr/share/OVMF"
KNOWN = {"name", "ostype", "machine", "bios", "efidisk0", "cpu", "cores", "memory", "balloon", "scsihw",
         "scsi0", "net0", "agent", "ide2", "boot", "onboot", "description", "cicustom", "hostpci0", "scsi1",
         "tablet", "serial0"}


def die(msg, code=255):
    sys.stderr.write(msg + "\n")
    sys.exit(code)


def path(vmid, what):
    return "%s/%s.%s" % (STATE, vmid, what)


# A thin volume of storage hdd, by its name. It outlives the VM's own files,
# as the HDD's pool outlives a lost SSD.
def volume(name):
    return "%s/hdd-%s.raw" % (STATE, name)


def load(vmid):
    if not os.path.exists(path(vmid, "json")):
        die("Configuration file 'nodes/pve/qemu-server/%s.conf' does not exist" % vmid, 2)
    with open(path(vmid, "json")) as f:
        return json.load(f)


def save(vmid, conf):
    with open(path(vmid, "json"), "w") as f:
        json.dump(conf, f, indent=1)


def vmids():
    return sorted(int(n[:-5]) for n in os.listdir(STATE) if re.fullmatch(r"\d+\.json", n))


def pid(vmid):
    try:
        with open(path(vmid, "pid")) as f:
            p = int(f.read().strip())
        with open("/proc/%d/stat" % p) as f:
            return p if f.read().split(") ")[1][0] != "Z" else None
    except (OSError, ValueError, IndexError):
        return None


def storage():
    if os.path.exists(STATE + "/storage.json"):
        with open(STATE + "/storage.json") as f:
            return json.load(f)
    return {"content": "backup,iso,vztmpl", "digest": "0" * 40, "path": VZ, "storage": "local", "type": "dir"}


def options(args, allowed):
    opts, i = {}, 0
    while i < len(args):
        if not args[i].startswith("--") or i + 1 >= len(args):
            die("400 unable to parse option: %s" % args[i])
        key = args[i][2:]
        if key not in allowed:
            die("400 Parameter verification failed.\n%s: property is not defined in schema" % key)
        opts[key] = args[i + 1]
        i += 2
    return opts


def snippet(volid):
    m = re.fullmatch(r"local:snippets/([^/]+)", volid)
    if not m:
        die("400 Parameter verification failed.\ncicustom: unable to parse volume '%s'" % volid)
    if "snippets" not in storage()["content"].split(","):
        die("400 Parameter verification failed.\ncicustom: storage 'local' does not support content-type 'snippets'")
    return "%s/snippets/%s" % (VZ, m.group(1))


def cicustom(value):
    parts = dict(p.split("=", 1) for p in value.split(","))
    for k, v in parts.items():
        if k not in ("user", "network", "meta", "vendor"):
            die("400 Parameter verification failed.\ncicustom: invalid format")
        snippet(v)
    return parts


def size_of(disk):
    info = json.loads(subprocess.check_output(["qemu-img", "info", "--output=json", disk]))
    return info["virtual-size"] // (1 << 30)


def qga(vmid, command, arguments=None, timeout=10):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    s.connect(path(vmid, "qga"))
    f = s.makefile("rwb")
    sid = random.randint(1, 1 << 30)
    f.write(b"\xff" + json.dumps({"execute": "guest-sync-delimited", "arguments": {"id": sid}}).encode() + b"\n")
    f.flush()
    while True:
        line = f.readline()
        if not line:
            raise OSError("agent closed")
        try:
            if json.loads(line.lstrip(b"\xff").strip() or b"{}").get("return") == sid:
                break
        except ValueError:
            pass
    msg = {"execute": command}
    if arguments is not None:
        msg["arguments"] = arguments
    f.write(json.dumps(msg).encode() + b"\n")
    f.flush()
    if command == "guest-shutdown":
        return None
    while True:
        line = f.readline().strip()
        if line:
            reply = json.loads(line)
            if "error" in reply:
                raise OSError(reply["error"].get("desc", "agent error"))
            return reply.get("return")


def need_running(vmid):
    load(vmid)
    if not pid(vmid):
        die("VM %s is not running" % vmid)


def seed(vmid, conf):
    parts = cicustom(conf["cicustom"])
    work = path(vmid, "seed")
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    with open(snippet(parts["user"])) as f:
        user = f.read()
    if re.search(r"^apt:", user, re.M):
        die("fake: user-data already has apt:, which the mirror's lines would clash with")
    mirror = os.environ.get("FAKEPVE_MIRROR", "proxy")
    proxy = os.environ.get("HTTPS_PROXY") or os.environ.get("https_proxy") or ""
    if mirror == "dead":
        user += "apt:\n  http_proxy: http://10.0.2.2:9\n  https_proxy: http://10.0.2.2:9\n"
    elif proxy:
        proxy = re.sub(r"(@|//)(127\.0\.0\.1|localhost)([:/]|$)", r"\g<1>10.0.2.2\3", proxy)
        user += "apt:\n  https_proxy: '%s'\n" % proxy
    files = {"user-data": user}
    with open(snippet(parts["network"])) as f:
        files["network-config"] = f.read()
    files["meta-data"] = "instance-id: %s\n" % hashlib.sha1((user + files["network-config"]).encode()).hexdigest()
    for name, text in files.items():
        with open("%s/%s" % (work, name), "w") as f:
            f.write(text)
    iso = path(vmid, "cloudinit.iso")
    subprocess.check_call(["genisoimage", "-quiet", "-output", iso, "-volid", "cidata", "-joliet", "-rock",
                           "%s/user-data" % work, "%s/meta-data" % work, "%s/network-config" % work])
    return iso


def start(vmid):
    conf = load(vmid)
    if pid(vmid):
        die("VM %s already running" % vmid)
    if os.environ.get("FAKEPVE_START") == "nokvm":
        die("KVM virtualisation configured, but not available. Either disable in VM configuration or enable in BIOS.")
    # qemu-server's reset of the card before each start, which the GTX 1070 Ti
    # refuses, as pve-common's file_write and qemu-server's warning say it.
    if "hostpci0" in conf:
        fn = "%s.0" % conf["hostpci0"].split(",")[0]
        sys.stderr.write("error writing '1' to '/sys/bus/pci/devices/%s/reset': Inappropriate ioctl for device\n" % fn)
        sys.stderr.write("failed to reset PCI device '%s', but trying to continue as not all devices need a reset\n" % fn)
    # FAKEPVE_AGENT=first: the guest agent's port on the first boot alone,
    # while the cloud-init drive is there, so that no later boot answers.
    agent = os.environ.get("FAKEPVE_AGENT") != "first" or "ide2" in conf
    mac = re.match(r"virtio=([0-9A-F:]+),", conf["net0"]).group(1)
    port = 22400 + vmid % 100
    secure = "pre-enrolled-keys=1" in conf.get("efidisk0", "")
    cmd = ["qemu-system-x86_64", "-name", conf["name"], "-machine", "q35,smm=on" if secure else "q35",
           "-accel", "tcg", "-cpu", "max", "-smp", str(min(int(conf["cores"]), 4)),
           "-m", str(min(int(conf["memory"]), 3072))]
    if secure:
        cmd += ["-global", "driver=cfi.pflash01,property=secure,value=on"]
    cmd += ["-drive", "if=pflash,format=raw,unit=0,readonly=on,file=%s/%s" % (OVMF, "OVMF_CODE_4M.secboot.fd" if secure else "OVMF_CODE_4M.fd"),
            "-drive", "if=pflash,format=raw,unit=1,file=%s" % path(vmid, "efivars"),
            "-device", "i82801b11-bridge,id=pcidmi,bus=pcie.0,addr=1e.0",
            "-device", "pci-bridge,id=pci.0,bus=pcidmi,addr=1.0,chassis_nr=1",
            "-device", "pci-bridge,id=pci.3,bus=pcidmi,addr=4.0,chassis_nr=4",
            "-device", "virtio-scsi-pci,id=virtioscsi0,bus=pci.3,addr=0x1",
            "-drive", "file=%s,if=none,id=drive-scsi0,format=qcow2,discard=unmap" % path(vmid, "disk0.qcow2"),
            "-device", "scsi-hd,bus=virtioscsi0.0,drive=drive-scsi0,id=scsi0,bootindex=100",
            "-netdev", "hubport,id=net0,hubid=0" if os.environ.get("FAKEPVE_NET") == "isolated"
            else "user,id=net0,hostfwd=tcp:127.0.0.1:%d-:22" % port,
            "-device", "virtio-net-pci,mac=%s,netdev=net0,bus=pci.0,addr=0x12,id=net0" % mac,
            "-display", "none", "-daemonize", "-pidfile", path(vmid, "pid")]
    if agent:
        cmd += ["-chardev", "socket,path=%s,server=on,wait=off,id=qga0" % path(vmid, "qga"),
                "-device", "virtio-serial,id=qgaserial,bus=pci.0,addr=0x8",
                "-device", "virtserialport,chardev=qga0,name=org.qemu.guest_agent.0"]
    # serial0: socket as Proxmox makes it, logged as well for the test to read,
    # to a file of its own, which a later start's console does not overwrite.
    if conf.get("serial0") == "socket":
        os.makedirs("/var/run/qemu-server", exist_ok=True)
        cmd += ["-chardev", "socket,id=serial0,path=/var/run/qemu-server/%d.serial0,server=on,wait=off,logfile=%s"
                % (vmid, path(vmid, "serial0.log")), "-serial", "chardev:serial0"]
    elif "serial0" in conf:
        die("fake: serial0 is a socket alone in this test")
    else:
        cmd += ["-serial", "file:%s" % path(vmid, "console")]
    if "scsi1" in conf:
        # The host's disk, which a container cannot open, as a sparse file of
        # its size, or a thin volume of storage hdd, under the name Proxmox
        # gives the drive.
        vol = re.match(r"hdd:(vm-\d+-disk-\d+),", conf["scsi1"])
        lib = volume(vol.group(1)) if vol else path(vmid, "scsi1.raw")
        if not os.path.exists(lib):
            with open(lib, "wb") as f:
                f.truncate(int(re.search(r"size=(\d+)G", conf["scsi1"]).group(1)) << 30)
        cmd += ["-device", "virtio-scsi-pci,id=virtioscsi1,bus=pci.3,addr=0x2",
                "-drive", "file=%s,if=none,id=drive-scsi1,format=raw,cache=unsafe" % lib,
                "-device", "scsi-hd,bus=virtioscsi1.0,drive=drive-scsi1,id=scsi1"]
    if "ide2" in conf:
        if "cicustom" not in conf:
            die("fake: a cloud-init drive without cicustom is not in this test")
        cmd += ["-drive", "file=%s,if=none,id=drive-ide2,media=cdrom,readonly=on" % seed(vmid, conf),
                "-device", "ide-cd,bus=ide.2,unit=0,drive=drive-ide2,id=ide2"]
    with open(path(vmid, "port"), "w") as f:
        f.write(str(port))
    subprocess.check_call(cmd)


def qm(args):
    if not args:
        die("qm: no command")
    cmd, rest = args[0], args[1:]
    if cmd == "guest" and rest and rest[0] in ("cmd", "exec"):
        cmd, rest = "guest " + rest[0], rest[1:]
    if cmd == "disk" and rest and rest[0] == "resize":
        cmd, rest = "disk resize", rest[1:]
    if cmd == "list" and not rest:
        if os.path.exists(os.path.join(STATE, "list-fails")):
            die("ipcc_send_rec[1] failed: Connection refused\nUnable to load access control list: Connection refused")
        print("      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID       ")
        for v in vmids():
            conf, p = load(v), pid(v)
            print("%10d %-20s %-10s %-10s %12s %-10s" % (v, conf.get("name", "VM%d" % v), "running" if p else "stopped",
                                                        conf.get("memory", "2048"), "32.00", p or 0))
        return
    if not rest or not rest[0].isdigit():
        die("400 not enough arguments")
    vmid, rest = int(rest[0]), rest[1:]
    if cmd == "create":
        if os.path.exists(path(vmid, "json")):
            die("unable to create VM %d: config file already exists" % vmid)
        opts = options(rest, KNOWN)
        conf = {}
        for k, v in opts.items():
            if k == "scsi0":
                m = re.fullmatch(r"([\w-]+):0,import-from=([^,]+),(.*)", v)
                if not m or not os.path.isfile(m.group(2)):
                    die("400 Parameter verification failed.\nscsi0: unable to import from '%s'" % v)
                disk = path(vmid, "disk0.qcow2")
                subprocess.check_call(["qemu-img", "create", "-q", "-f", "qcow2", "-F", "qcow2", "-b", m.group(2), disk])
                v = "%s:vm-%d-disk-1,%s,size=%dG" % (m.group(1), vmid, m.group(3), size_of(disk))
            elif k == "efidisk0":
                m = re.fullmatch(r"([\w-]+):1,(.*)", v)
                shutil.copy("%s/%s" % (OVMF, "OVMF_VARS_4M.ms.fd" if "pre-enrolled-keys=1" in v else "OVMF_VARS_4M.fd"), path(vmid, "efivars"))
                v = "%s:vm-%d-disk-0,%s,size=4M" % (m.group(1), vmid, m.group(2))
            elif k == "net0":
                m = re.fullmatch(r"virtio,(.*)", v)
                mac = "BC:24:11:%02X:%02X:%02X" % tuple(random.randrange(256) for _ in range(3))
                v = "virtio=%s,%s" % (mac, ",".join(sorted(m.group(1).split(","))))
            elif k == "ide2":
                if not re.fullmatch(r"[\w-]+:cloudinit", v):
                    die("fake: ide2 is cloud-init's drive alone in this test")
                v = "%s:vm-%d-cloudinit,media=cdrom" % (v.split(":")[0], vmid)
            elif k == "cicustom":
                cicustom(v)
            conf[k] = v
        save(vmid, conf)
    elif cmd == "config":
        for k, v in sorted(load(vmid).items()):
            print("%s: %s" % (k, v))
    elif cmd == "set":
        conf = load(vmid)
        for k, v in options(rest, KNOWN | {"delete"}).items():
            if k == "delete":
                for d in v.split(","):
                    conf.pop(d, None)
                    if d == "ide2" and os.path.exists(path(vmid, "cloudinit.iso")):
                        os.remove(path(vmid, "cloudinit.iso"))
            else:
                if k == "cicustom":
                    cicustom(v)
                elif k == "scsi1":
                    m = re.fullmatch(r"(/dev/disk/by-id/[^,]+),(.*)", v)
                    h = re.fullmatch(r"hdd:(\d+),(.*)", v)
                    kept = re.fullmatch(r"hdd:(vm-\d+-disk-\d+),(.*)", v)
                    if h and os.path.exists(STATE + "/hdd"):
                        n = 0
                        while os.path.exists(volume("vm-%d-disk-%d" % (vmid, n))):
                            n += 1
                        with open(volume("vm-%d-disk-%d" % (vmid, n)), "wb") as f:
                            f.truncate(int(h.group(1)) << 30)
                        v = "hdd:vm-%d-disk-%d,%s,size=%sG" % (vmid, n, h.group(2), h.group(1))
                    elif kept and os.path.exists(volume(kept.group(1))):
                        v = "hdd:%s,%s,size=%dG" % (kept.group(1), kept.group(2), os.path.getsize(volume(kept.group(1))) >> 30)
                    elif not m or not os.path.exists(m.group(1)):
                        die("400 Parameter verification failed.\nscsi1: unable to parse drive options")
                    else:
                        v = "%s,%s,size=20G" % (m.group(1), m.group(2))
                elif k == "hostpci0" and not re.fullmatch(r"0000:[0-9a-f]{2}:[0-9a-f]{2},pcie=1", v):
                    die("400 Parameter verification failed.\nhostpci0: invalid format")
                conf[k] = v
        save(vmid, conf)
    elif cmd == "disk resize":
        conf = load(vmid)
        if len(rest) != 2 or rest[0] != "scsi0" or not re.fullmatch(r"\d+G", rest[1]):
            die("fake: disk resize scsi0 <n>G alone in this test")
        subprocess.check_call(["qemu-img", "resize", "-q", path(vmid, "disk0.qcow2"), rest[1]])
        conf["scsi0"] = re.sub(r"size=\d+G", "size=%dG" % size_of(path(vmid, "disk0.qcow2")), conf["scsi0"])
        save(vmid, conf)
    elif cmd == "status":
        load(vmid)
        print("status: %s" % ("running" if pid(vmid) else "stopped"))
    elif cmd == "destroy":
        # As destroy_vm in qemu-server: the volumes the settings name and the
        # VM owns, and the rest of its ID only with destroy-unreferenced-disks.
        conf = load(vmid)
        opts = options(rest, {"purge", "destroy-unreferenced-disks", "skiplock"})
        if pid(vmid):
            die("VM %d is running - destroy failed" % vmid)
        named = {m.group(1) for v in conf.values() for m in [re.match(r"hdd:(vm-%d-disk-\d+)," % vmid, str(v))] if m}
        for f in os.listdir(STATE):
            m = re.fullmatch(r"hdd-(vm-%d-disk-\d+)\.raw" % vmid, f)
            if m and (m.group(1) in named or opts.get("destroy-unreferenced-disks") == "1"):
                os.remove(STATE + "/" + f)
        for f in os.listdir(STATE):
            if f.startswith("%d." % vmid):
                shutil.rmtree(STATE + "/" + f) if os.path.isdir(STATE + "/" + f) else os.remove(STATE + "/" + f)
    elif cmd == "start":
        start(vmid)
    elif cmd in ("shutdown", "stop"):
        need_running(vmid)
        opts = options(rest, {"timeout"})
        p = pid(vmid)
        if cmd == "stop":
            os.kill(p, 15)
        else:
            try:
                qga(vmid, "guest-shutdown")
            except OSError as e:
                die("QEMU guest agent is not running: %s" % e)
        end = time.time() + int(opts.get("timeout", 600))
        while pid(vmid) and time.time() < end:
            time.sleep(1)
        if pid(vmid):
            die("VM quit/powerdown failed - got timeout")
    elif cmd == "guest cmd":
        need_running(vmid)
        if rest != ["ping"]:
            die("fake: guest cmd ping alone in this test")
        try:
            qga(vmid, "guest-ping", timeout=5)
        except OSError as e:
            die("QEMU guest agent is not running: %s" % e)
    elif cmd == "guest exec":
        need_running(vmid)
        if "--" not in rest:
            die("fake: guest exec <vmid> [--timeout <s>] -- <command>")
        cut = rest.index("--")
        timeout = int(options(rest[:cut], {"timeout"}).get("timeout", 30))
        argv = rest[cut + 1:]
        try:
            started = qga(vmid, "guest-exec", {"path": argv[0], "arg": argv[1:], "capture-output": True})
            end = time.time() + timeout
            while True:
                st = qga(vmid, "guest-exec-status", {"pid": started["pid"]})
                if st.get("exited") or time.time() >= end:
                    break
                time.sleep(0.5)
        except OSError as e:
            die("Agent error: %s" % e)
        res = {"exited": 1 if st.get("exited") else 0}
        if st.get("exited"):
            res["exitcode"] = st.get("exitcode", 0)
            for key in ("out-data", "err-data"):
                if st.get(key):
                    res[key] = base64.b64decode(st[key]).decode(errors="replace")
        else:
            res["pid"] = started["pid"]
        print(json.dumps(res, indent=3, separators=(",", " : "), sort_keys=True, ensure_ascii=False))
    else:
        die("fake: qm %s is not in this test" % cmd)


def pvesh(args):
    if args[:1] != ["get"] or len(args) < 2:
        die("fake: pvesh get alone in this test")
    where = args[1]
    if where == "/cluster/nextid":
        used = set(vmids())
        print(next(i for i in range(100, 1000000) if i not in used))
    elif where == "/cluster/resources":
        out = []
        for v in vmids():
            c = load(v)
            out.append({"id": "qemu/%d" % v, "name": c.get("name"), "node": "pve", "status": "running" if pid(v) else "stopped",
                        "type": "qemu", "vmid": v})
        print(json.dumps(out, separators=(",", ":")))
    elif where == "/storage/local":
        print(json.dumps(storage(), separators=(",", ":"), sort_keys=True))
    else:
        die("fake: pvesh get %s is not in this test" % where)


def pvesm(args):
    if args == ["status", "--storage", "hdd"]:
        if not os.path.exists(STATE + "/hdd"):
            die("storage 'hdd' does not exist")
        print("Name             Type     Status           Total            Used       Available        %")
        print("hdd           lvmthin     active      1855037440               0      1855037440    0.00%")
    elif args[:2] == ["list", "hdd"] and (len(args) == 2 or (len(args) == 4 and args[2] == "--vmid")):
        if not os.path.exists(STATE + "/hdd"):
            die("storage 'hdd' does not exist")
        print("Volid                Format  Type              Size VMID")
        for f in sorted(os.listdir(STATE)):
            m = re.fullmatch(r"hdd-(vm-(\d+)-disk-\d+)\.raw", f)
            if m and (len(args) == 2 or m.group(2) == args[3]):
                print("hdd:%-16s raw     images    %12d %s" % (m.group(1), os.path.getsize(STATE + "/" + f), m.group(2)))
    elif args[:2] == ["set", "local"] and len(args) == 4 and args[2] == "--content":
        s = storage()
        s["content"] = args[3]
        with open(STATE + "/storage.json", "w") as f:
            json.dump(s, f)
    elif args[:1] == ["path"] and len(args) == 2:
        m = re.fullmatch(r"local:snippets/([^/]+)", args[1])
        if not m:
            die("fake: pvesm path local:snippets/<name> alone in this test")
        print("%s/snippets/%s" % (VZ, m.group(1)))
    else:
        die("fake: pvesm %s is not in this test" % " ".join(args))


os.makedirs(STATE, exist_ok=True)
{"qm": qm, "pvesh": pvesh, "pvesm": pvesm}[sys.argv[1]](sys.argv[2:])
PY
for c in qm pvesh pvesm; do
  printf '#!/bin/sh\nexec python3 -I /usr/local/lib/fakepve.py %s "$@"\n' "${c}" >"/usr/local/sbin/${c}"
  chmod 0755 "/usr/local/sbin/${c}"
done
printf '#!/bin/sh\necho "pve-manager/9.1.2/0000000000000000 (running kernel: 6.17.2-1-pve)"\n' >/usr/local/sbin/pveversion
# The node the kernel makes once kvm_amd or kvm_intel loads, which the script
# looks for before it makes a VM. QEMU here emulates, and never opens it.
[[ -c /dev/kvm ]] || mknod /dev/kvm c 10 232 || { echo "mknod could not make /dev/kvm: is the container given MKNOD?"; exit 2; }
# Debian's mirror, as the image comes from /image here. FAKEPVE_CURL=corrupt
# hands over something else.
cat >/usr/local/sbin/curl <<'STUB'
#!/bin/bash
out="" url=""
while (( $# )); do
  case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac
done
[[ -n "${out}" && -s "/image/${url##*/}" ]] || { echo "curl: (22) The requested URL returned error: 404" >&2; exit 22; }
if [[ "${FAKEPVE_CURL:-}" == corrupt ]]; then head -c 1048576 /dev/urandom >"${out}"; else cp "/image/${url##*/}" "${out}"; fi
STUB
chmod 0755 /usr/local/sbin/curl
IMPORT=/var/lib/vz/import
pinned_name="$(sed -n 's/^IMAGE_URL=".*\/\(.*\)"$/\1/p' "${S}")"
mkdir -p "${IMPORT}"
vm_ssh() {
  local port
  port="$(cat "${FAKE}/$1.port")"
  shift
  timeout 120 ssh -p "${port}" -i /keys/admin -o IdentitiesOnly=yes -o BatchMode=yes -o UserKnownHostsFile=/tmp/known_hosts \
    -o StrictHostKeyChecking=yes -o HostKeyAlgorithms=ssh-mldsa44-ed25519 "$@" 2>&1
}

section "4. the media VM's card and disk, refused on the host"
# lsblk as the host would answer for a disk, from /fake/lsblk/<its name>/<column>
# or else /fake/lsblk/<column>: a line for the disk, then one for each
# partition. wipefs as it would read the disk's own signatures, from
# /fake/wipefs/<its name>, failing where /fake/wipefs/<its name>.fails is,
# and with -a wipes them, each call kept in /tmp/wipefs.calls.
mkdir -p /fake/lsblk /fake/wipefs /dev/disk/by-id
cat >/usr/local/sbin/lsblk <<'STUB'
#!/bin/bash
col="" first=0
for a; do
  case "${a}" in
    -*d*o) first=1 ;;
  esac
  [[ "${a}" =~ ^[A-Z]+$ ]] && col="${a}"
done
dev="${*: -1}"
f="/fake/lsblk/${dev##*/}/${col}"
[[ -f "${f}" ]] || f="/fake/lsblk/${col}"
[[ -n "${col}" && -f "${f}" ]] || exit 32
if (( first )); then head -n 1 "${f}"; else cat "${f}"; fi
STUB
cat >/usr/local/sbin/wipefs <<'STUB'
#!/bin/bash
dev="${*: -1}"
[[ -b "${dev}" && ! -e "/fake/wipefs/${dev##*/}.fails" ]] ||
  { echo "wipefs: error: ${dev}: probing initialization failed: Permission denied" >&2; exit 1; }
case "$1" in
  --noheadings) cat "/fake/wipefs/${dev##*/}" 2>/dev/null || true ;;
  -q) echo "wipefs $*" >>/tmp/wipefs.calls; : >"/fake/wipefs/${dev##*/}" ;;
  *) exit 1 ;;
esac
STUB
chmod 0755 /usr/local/sbin/lsblk /usr/local/sbin/wipefs
disk_is() {
  printf '%s\n' disk part >/fake/lsblk/TYPE
  printf '%s\n' "" "" >/fake/lsblk/MOUNTPOINT
  printf '%s\n' "" ext4 >/fake/lsblk/FSTYPE
  printf '%s\n' 1 1 >/fake/lsblk/ROTA
  printf '%s\n' /dev/sdx /dev/sdx1 >/fake/lsblk/NAME
  printf '%s\n' "" old >/fake/lsblk/LABEL
  printf '%s\n' PMBR gpt >/fake/wipefs/sdx
  echo ext4 >/fake/wipefs/sdx1
}
disk_is
DISK=/dev/disk/by-id/ata-TEST_DISK
out="$(applyf media "${NET[@]}" alex --gpu 04:00)"; rc=$?
expect "a card still on its own driver: refused" has "${out}" "0000:04:00.0 is bound to i915, not vfio-pci"
expect "... naming the host's step and its check" has "${out}" "run proxmox-host.sh --gpu 04:00 and reboot"
printf '{"name": "old-media", "hostpci0": "0000:01:00,pcie=1", "net0": "virtio=BC:24:11:00:00:02,bridge=vmbr0"}\n' >"${FAKE}/106.json"
out="$(applyf media "${NET[@]}" alex --gpu 01:00)"; rc=$?
expect "a card another VM has: refused" has "${out}" "VM 106 has the card at 0000:01:00 already"
out="$(applyf media "${NET[@]}" alex --gpu auto)"; rc=$?
expect "--gpu auto: the one display card vfio-pci holds" has "${out}" "--gpu auto: the card at 0000:01:00, which vfio-pci holds."
expect "... checked as its address is" has "${out}" "VM 106 has the card at 0000:01:00 already"
pci 0000:05:00.0 0x030000 0x1002 vfio-pci
out="$(applyf media "${NET[@]}" alex --gpu auto)"; rc=$?
expect "--gpu auto with two cards on vfio-pci: refused" has "${out}" "--gpu auto found 2 display cards on vfio-pci (0000:01:00.0 0000:05:00.0)"
rm -rf /fake/sys/bus/pci/devices/0000:05:00.0
rm -f "${FAKE}/106.json"
out="$(applyf media "${NET[@]}" alex --data-disk "${DISK}")"; rc=$?
expect "a library disk that is not here: refused" has "${out}" "${DISK} is no disk here"
mknod /dev/sdx b 8 240 && ln -sfn ../../sdx "${DISK}" || { echo "mknod could not make a disk's node: is the container given MKNOD?"; exit 2; }
out="$(applyf media "${NET[@]}" alex --data-disk /dev/disk/by-id/sdx)"; rc=$?
expect "a by-id name no disk has: refused, naming the host's whole disks by theirs" bash -c '[[ $1 -eq 1 &&
  "$2" == *"/dev/disk/by-id/sdx is no disk here. The host'"'"'s whole disks, by those names:"* && "$2" == *"  $3 (/dev/sdx)"* ]]' _ "${rc}" "${out}" "${DISK}"
out="$(applyf media "${NET[@]}" alex --data-disk /dev/sdx)"; rc=$?
expect "... the kernel's name for one: refused, naming its by-id name" has "${out}" "/dev/sdx is ${DISK} there: give that."
printf '%s\n' part >/fake/lsblk/TYPE
out="$(applyf media "${NET[@]}" alex --data-disk "${DISK}")"; rc=$?
expect "a partition behind the by-id name: refused" has "${out}" "${DISK} is /dev/sdx, which is no whole disk"
disk_is
printf '%s\n' "" /srv/old >/fake/lsblk/MOUNTPOINT
out="$(applyf media "${NET[@]}" alex --data-disk "${DISK}")"; rc=$?
expect "a disk the host has mounted: refused" has "${out}" "The host has /dev/sdx mounted at /srv/old"
disk_is
printf '%s\n' "" LVM2_member >/fake/lsblk/FSTYPE
out="$(applyf media "${NET[@]}" alex --data-disk "${DISK}")"; rc=$?
expect "a disk holding the host's LVM: refused" has "${out}" "/dev/sdx holds LVM2_member"
disk_is
printf '%s\n' disk crypt >/fake/lsblk/TYPE
out="$(applyf media "${NET[@]}" alex --data-disk "${DISK}")"; rc=$?
expect "a disk the host has open: refused" has "${out}" "The host has /dev/sdx open as crypt"
disk_is
printf '{"name": "old-media", "scsi1": "%s,backup=0,iothread=1,size=20G", "net0": "virtio=BC:24:11:00:00:02,bridge=vmbr0"}\n' "${DISK}" >"${FAKE}/107.json"
out="$(applyf media "${NET[@]}" alex --data-disk "${DISK}")"; rc=$?
expect "a disk another VM has: refused" has "${out}" "VM 107 has ${DISK} already"
rm -f "${FAKE}/107.json"
expect "no VM made by any of them" test "$(pvesh get /cluster/resources --type vm --output-format json)" = "[]"

# What scripts/vm-install.sh asks of the host before it asks the operator
# anything: a VM with the disk, both cards, the disk and storage hdd.
echo 1 >/fake/sys/bus/pci/devices/0000:04:00.0/boot_vga
mknod /dev/sdy b 8 224 && ln -sfn ../../sdy /dev/disk/by-id/ata-TEST_HOST && ln -sfn ../../sdy /dev/disk/by-id/wwn-0xTEST
mkdir -p /fake/lsblk/sdy
printf '%s\n' disk >/fake/lsblk/sdy/TYPE
printf '\n' >/fake/lsblk/sdy/MOUNTPOINT
printf '\n' >/fake/lsblk/sdy/FSTYPE
printf '%s\n' 1 >/fake/lsblk/sdy/ROTA
printf '%s\n' /dev/sdy >/fake/lsblk/sdy/NAME
printf '\n' >/fake/lsblk/sdy/LABEL
ln -sfn ../../sdx /dev/disk/by-id/wwn-0xDATA
mknod /dev/sdx1 b 8 241 && ln -sfn ../../sdx1 "${DISK}-part1"
printf '{"name": "media", "scsi1": "%s,backup=0,iothread=1,size=20G", "net0": "virtio=BC:24:11:00:00:02,bridge=vmbr0,firewall=1"}\n' "${DISK}" >"${FAKE}/107.json"
out="$(bash -s -- --survey <"${FS}" 2>&1)"; rc=$?
expect "--survey: exit 0" test "${rc}" -eq 0
expect "... the VM by its ID, name, state and MAC" has "${out}" "$(printf 'vm\t107\tmedia\tstopped\tBC:24:11:00:00:02')"
expect "... each display card's first function, its maker, driver and whether it boots the host" bash -c '[[ "$1" == *"$2"* && "$1" == *"$3"* && "$1" == *"$4"* && "$1" != *0000:01:00.1* ]]' _ "${out}" \
  "$(printf 'card\t0000:01:00.0\tNVIDIA\tvfio-pci\t0')" "$(printf 'card\t0000:03:00.0\tother\tnone\t0')" "$(printf 'card\t0000:04:00.0\tIntel\ti915\t1')"
expect "... each whole disk once, by its first by-id name" bash -c '[[ "$(grep -c "/dev/sdx" <<<"$1")" == 1 && "$(grep -c "/dev/sdy" <<<"$1")" == 1 &&
  "$1" == *"$2"* && "$1" == *"$3"* && "$1" != *wwn-0x* && "$1" != *-part1* ]]' _ "${out}" "$(printf 'disk\t%s\t/dev/sdx\t' "${DISK}")" "$(printf 'disk\t/dev/disk/by-id/ata-TEST_HOST\t/dev/sdy\t')"
expect "... with the VM that has it" bash -c 'grep -q "^disk	[^	]*	/dev/sdx	.*	vm 107	-	-\$" <<<"$1" && grep -q "^disk	[^	]*	/dev/sdy	.*	free	" <<<"$1"' _ "${out}"
expect "... and a free one blank" bash -c 'grep -q "^disk	[^	]*	/dev/sdy	.*	free	blank	-\$" <<<"$1"' _ "${out}"
expect "... and storage hdd not there" has "${out}" "$(printf 'hdd\tno')"
printf '{"name": "old", "scsi1": "/dev/gone/sdz,backup=0,size=20G", "net0": "virtio=BC:24:11:00:00:03,bridge=vmbr0,firewall=1"}\n' >"${FAKE}/108.json"
out="$(bash -s -- --survey <"${FS}" 2>&1)"; rc=$?
expect "--survey: a VM whose disk is gone from the host, its path resolving to nothing" bash -c '[[ $1 -eq 0 && "$2" == *"$3"* ]]' _ "${rc}" "${out}" \
  "$(printf 'vm\t108\told\t')"
rm -f "${FAKE}/107.json" "${FAKE}/108.json"
: >"${FAKE}/list-fails"
out="$(bash -s -- --survey <"${FS}" 2>/tmp/survey.err)"; rc=$?
expect "--survey: a host that cannot list its VMs yet, said so rather than surveyed as having none" bash -c '[[ $1 -eq 1 && -z "$2" &&
  "$3" == *"ipcc_send_rec[1] failed: Connection refused"*"qm list fails on this host, so which VMs it holds, and which disks are theirs, is not known."* ]]' _ "${rc}" "${out}" "$(cat /tmp/survey.err)"
rm -f "${FAKE}/list-fails"
printf '%s\n' "" /srv/old >/fake/lsblk/MOUNTPOINT
out="$(bash -s -- --survey <"${FS}" 2>&1)"; rc=$?
expect "--survey: a disk the host has mounted, the host's" bash -c 'grep -q "^disk	[^	]*	/dev/sdx	.*	host	-	-\$" <<<"$1"' _ "${out}"
disk_is
: >"${FAKE}/hdd"
out="$(bash -s -- --survey <"${FS}" 2>&1)"; rc=$?
expect "--survey: a free disk, and storage hdd" bash -c '[[ "$1" == *"$2"* ]] && grep -q "^disk.*	free	" <<<"$1"' _ "${out}" "$(printf 'hdd\tyes')"
rm -f "${FAKE}/hdd"
expect "--survey: a free disk's partition, with its filesystem and label" bash -c 'grep -q "^disk	[^	]*	/dev/sdx	.*	free	other	sdx1 (ext4, labelled old)\$" <<<"$1"' _ "${out}"
printf '%s\n' "" media >/fake/lsblk/LABEL
expect "... one labelled media, which the media VM keeps" bash -c 'grep -q "	free	media	sdx1 (ext4, labelled media)\$" <<<"$1"' _ "$(bash -s -- --survey <"${FS}" 2>&1)"
printf '%s\n' /dev/sdx >/fake/lsblk/NAME
printf '%s\n' old >/fake/lsblk/LABEL
echo ext4 >/fake/wipefs/sdx
expect "... a filesystem on the whole disk" bash -c 'grep -q "	free	other	ext4 labelled old\$" <<<"$1"' _ "$(bash -s -- --survey <"${FS}" 2>&1)"
printf '%s\n' PMBR gpt >/fake/wipefs/sdx
printf '\n' >/fake/lsblk/LABEL
expect "... a partition table with nothing in it, which storage hdd takes" bash -c 'grep -q "	free	table	an empty partition table\$" <<<"$1"' _ "$(bash -s -- --survey <"${FS}" 2>&1)"
touch /fake/wipefs/sdx.fails
expect "... and one wipefs cannot read, taken to hold something" bash -c 'grep -q "	free	other	signatures wipefs could not read\$" <<<"$1"' _ "$(bash -s -- --survey <"${FS}" 2>&1)"
rm -f /fake/wipefs/sdx.fails
disk_is

# --wipe, which scripts/vm-install.sh runs for a disk the operator chose to
# wipe, typing wipe.
wipe() { rm -f /tmp/wipefs.calls; out="$(bash -s -- --wipe "$@" <"${FS}" 2>&1)"; rc=$?; }
wipe
expect "--wipe with no disk: the usage" bash -c '[[ $1 -eq 2 && "$2" == *"proxmox-vm.sh --wipe /dev/disk/by-id/<disk>"* ]]' _ "${rc}" "${out}"
wipe /dev/sdx
expect "... the kernel's name: refused" bash -c '[[ $1 -eq 1 && "$2" == *"is not a whole disk by its name under /dev/disk/by-id"* ]]' _ "${rc}" "${out}"
wipe "${DISK}-part1"
expect "... a partition: refused" bash -c '[[ $1 -eq 1 && "$2" == *"is not a whole disk by its name under /dev/disk/by-id"* ]]' _ "${rc}" "${out}"
wipe /dev/disk/by-id/ata-NO_SUCH_DISK
expect "... a disk not here: refused" bash -c '[[ $1 -eq 1 && "$2" == *"/dev/disk/by-id/ata-NO_SUCH_DISK is no whole disk here."* ]]' _ "${rc}" "${out}"
printf '%s\n' "" /srv/old >/fake/lsblk/MOUNTPOINT
wipe "${DISK}"
expect "... one the host has mounted: refused" bash -c '[[ $1 -eq 1 && "$2" == *"is the host'"'"'s own, mounted or in use by it, so it is not wiped."* ]]' _ "${rc}" "${out}"
disk_is
printf '{"name": "media", "scsi1": "%s,backup=0,iothread=1,size=20G", "net0": "virtio=BC:24:11:00:00:02,bridge=vmbr0,firewall=1"}\n' "/dev/disk/by-id/wwn-0xDATA" >"${FAKE}/107.json"
wipe "${DISK}"
expect "... one a VM has, by another of its names: refused" bash -c '[[ $1 -eq 1 && "$2" == *"$3 is VM 107'"'"'s, so it is not wiped."* ]]' _ "${rc}" "${out}" "${DISK}"
: >"${FAKE}/list-fails"
wipe "${DISK}"
expect "... that one while the host cannot list its VMs: refused" bash -c '[[ $1 -eq 1 && "$2" == *"qm list fails on this host"* ]]' _ "${rc}" "${out}"
rm -f "${FAKE}/list-fails"
rm -f "${FAKE}/107.json"
mkdir -p /fake/sys/class/block/sdx1/holders/dm-0
wipe "${DISK}"
expect "... one held by the device mapper: refused, naming the holder" bash -c '[[ $1 -eq 1 && "$2" == *"is held by dm-0, so it is not wiped."* ]]' _ "${rc}" "${out}"
rm -rf /fake/sys/class/block/sdx1
expect "... none of them wiped" test ! -e /tmp/wipefs.calls
wipe "${DISK}"
expect "... a free one: its partition wiped, then the disk" bash -c '[[ $1 -eq 0 && "$2" == "Wiped $3, which held sdx1 (ext4, labelled old)." ]] &&
  [[ "$(paste -sd "|" /tmp/wipefs.calls)" == "wipefs -q -a /dev/sdx1|wipefs -q -a /dev/sdx" ]]' _ "${rc}" "${out}" "${DISK}"
printf '%s\n' /dev/sdx >/fake/lsblk/NAME
wipe "${DISK}"
expect "... then blank, and left so" bash -c '[[ $1 -eq 0 && "$2" == "$3 is blank already." && ! -e /tmp/wipefs.calls ]]' _ "${rc}" "${out}" "${DISK}"
disk_is
out="$(bash -s -- --survey media <"${FS}" 2>&1)"; rc=$?
expect "--survey with more: the usage" bash -c '[[ $1 -ne 0 && "$2" == *"proxmox-vm.sh --survey"* ]]' _ "${rc}" "${out}"
expect "--survey: the host can start a VM" has "$(bash -s -- --survey <"${FS}" 2>&1)" "$(printf 'kvm\tyes')"

section "4a. a host that can start no VM"
# The script with /dev/kvm and /proc/cpuinfo where this test makes them.
FK=/tmp/proxmox-vm-fakekvm.sh
sed -e 's|^PROC=/proc$|PROC=/fake/proc|' -e 's|^KVM=/dev/kvm$|KVM=/fake/dev/kvm|' "${FS}" >"${FK}"
grep -qx 'PROC=/fake/proc' "${FK}" && grep -qx 'KVM=/fake/dev/kvm' "${FK}" ||
  { echo "proxmox-vm.sh no longer sets PROC and KVM on lines of their own, which this test replaces."; exit 2; }
applyk() { bash -s -- "$@" <"${FK}" 2>&1; }
cpu() { mkdir -p /fake/proc; printf 'processor\t: 0\nvendor_id\t: %s\nflags\t\t: fpu vme %s\n' "$1" "$2" >/fake/proc/cpuinfo; }
cpu AuthenticAMD "sse2 svm_lock ht"
out="$(applyk apps "${NET[@]}" alex)"; rc=$?
expect "AMD's processor without the svm flag, and no /dev/kvm: refused" test "${rc}" -eq 1
expect "... naming the firmware's setting, svm_lock no stand-in for svm" has "${out}" \
  "This host can start no VM, so none is made: /fake/dev/kvm is missing, as SVM is off in the firmware. Turn on SVM Mode in its setup (docs/08-proxmox.md §2)."
expect "... and no VM made" test "$(pvesh get /cluster/resources --type vm --output-format json)" = "[]"
out="$(bash -s -- --survey <"${FK}" 2>&1)"; rc=$?
expect "--survey: the same, for scripts/vm-install.sh to stop on" bash -c '[[ $1 -eq 0 && "$2" == *"$3"* ]]' _ "${rc}" "${out}" \
  "$(printf 'kvm\tno\t/fake/dev/kvm is missing, as SVM is off in the firmware.')"
cpu AuthenticAMD "sse2 svm"
expect "... the svm flag there: kvm_amd named" has "$(bash -s -- --survey <"${FK}" 2>&1)" \
  "/fake/dev/kvm is missing, though the processor offers SVM. kvm_amd is not loaded, and modprobe kvm_amd says why"
cpu GenuineIntel "sse2 ht"
expect "... Intel's processor without vmx: its setting named" has "$(bash -s -- --survey <"${FK}" 2>&1)" \
  "as VT-x is off in the firmware. Turn on Intel Virtualization Technology in its setup"
cpu GenuineIntel "vmx sse2"
expect "... with vmx: kvm_intel named" has "$(bash -s -- --survey <"${FK}" 2>&1)" "kvm_intel is not loaded"
cpu CentaurHauls "sse2"
expect "... another maker: the firmware's virtualisation" has "$(bash -s -- --survey <"${FK}" 2>&1)" \
  "/fake/dev/kvm is missing. Turn the processor's virtualisation on in the firmware's setup"
mkdir -p /fake/dev && mknod /fake/dev/kvm c 10 232
expect "... and once it is there, the host can start one" has "$(bash -s -- --survey <"${FK}" 2>&1)" "$(printf 'kvm\tyes')"

section "4b. a bridge that would cut the VM off"
expect "--survey: vmbr0 VLAN-aware, so it carries a LAN VM" has "$(bash -s -- --survey <"${S}" 2>&1)" "$(printf 'bridge\tyes\n')"
echo 0 >"${BR}/vlan_filtering"
out="$(apply apps "${NET[@]}" alex)"; rc=$?
expect "vmbr0 not VLAN-aware: refused, naming the host's step" bash -c '[[ $1 -eq 1 && "$2" == *"$3"* ]]' _ "${rc}" "${out}" \
  "No VM is made: vmbr0 is not VLAN-aware, so a VM's VLAN tag 1 would send its traffic tagged and the VM would reach nothing. make proxmox-host makes it VLAN-aware (docs/08-proxmox.md §5)."
expect "... and no VM made" test "$(pvesh get /cluster/resources --type vm --output-format json)" = "[]"
expect "--survey: the same, for scripts/vm-install.sh to make it so first" has "$(bash -s -- --survey <"${S}" 2>&1)" \
  "$(printf 'bridge\tunaware\tvmbr0 is not VLAN-aware')"
mv "${BR}" /fake/net/vmbr0/bridge.kept
out="$(apply apps "${NET[@]}" alex)"; rc=$?
expect "no vmbr0 at all: refused" bash -c '[[ $1 -eq 1 && "$2" == *"No VM is made: there is no bridge vmbr0 here, which every VM is on"* ]]' _ "${rc}" "${out}"
expect "--survey: the same, for scripts/vm-install.sh to stop on" has "$(bash -s -- --survey <"${S}" 2>&1)" "$(printf 'bridge\tmissing\tthere is no bridge vmbr0 here')"
mv /fake/net/vmbr0/bridge.kept "${BR}"
echo 1 >"${BR}/vlan_filtering"

section "4c. a build that did not finish"
# Its first boot never passed, so cicustom still names the estate's snippets.
mkdir -p /var/lib/vz/snippets
touch /var/lib/vz/snippets/estate-media-user.yaml /var/lib/vz/snippets/estate-media-network.yaml /var/lib/vz/snippets/other.yaml
printf '{"name": "media", "cicustom": "user=local:snippets/estate-media-user.yaml,network=local:snippets/estate-media-network.yaml", "net0": "virtio=BC:24:11:00:00:04,bridge=vmbr0,firewall=1"}\n' >"${FAKE}/100.json"
printf '{"name": "apps", "net0": "virtio=BC:24:11:00:00:05,bridge=vmbr0,firewall=1"}\n' >"${FAKE}/101.json"
printf '{"name": "notes", "cicustom": "user=local:snippets/other.yaml", "net0": "virtio=BC:24:11:00:00:06,bridge=vmbr0"}\n' >"${FAKE}/103.json"
out="$(bash -s -- --survey <"${S}" 2>&1)"
expect "--survey: the build that did not finish, marked so" has "${out}" "$(printf 'vm\t100\tmedia\tstopped\tBC:24:11:00:00:04\tunfinished\n')"
expect "... a VM made whole, not" has "${out}" "$(printf 'vm\t101\tapps\tstopped\tBC:24:11:00:00:05\t-\n')"
expect "... nor one whose cicustom names snippets of its own" has "${out}" "$(printf 'vm\t103\tnotes\tstopped\tBC:24:11:00:00:06\t-\n')"
out="$(bash -s -- --remove 101 <"${S}" 2>&1)"; rc=$?
expect "--remove: a VM made whole, refused" bash -c '[[ $1 -eq 1 && "$2" == *"$3"* ]]' _ "${rc}" "${out}" \
  "VM 101, apps, is no build of this script's that did not finish, so it is left as it is."
out="$(bash -s -- --remove 103 <"${S}" 2>&1)"; rc=$?
expect "... and one made otherwise" test "${rc}" -eq 1
expect "... both left" bash -c '[[ -f $1/101.json && -f $1/103.json && -f /var/lib/vz/snippets/other.yaml ]]' _ "${FAKE}"
out="$(bash -s -- --remove 109 <"${S}" 2>&1)"; rc=$?
expect "--remove: no such VM, refused" bash -c '[[ $1 -eq 1 && "$2" == *"No VM 109 is on this host"* ]]' _ "${rc}" "${out}"
out="$(bash -s -- --remove 1o1 <"${S}" 2>&1)"; rc=$?
expect "--remove: no VM ID, the usage" bash -c '[[ $1 -eq 2 && "$2" == *"proxmox-vm.sh --remove <vmid>"* ]]' _ "${rc}" "${out}"
: >"${FAKE}/hdd"
: >"${FAKE}/hdd-vm-102-disk-0.raw"
printf '{"name": "personal", "cicustom": "user=local:snippets/estate-personal-user.yaml,network=local:snippets/estate-personal-network.yaml", "unused0": "hdd:vm-102-disk-0,size=64G", "net0": "virtio=BC:24:11:00:00:07,bridge=vmbr0"}\n' >"${FAKE}/102.json"
out="$(bash -s -- --remove 102 <"${S}" 2>&1)"; rc=$?
expect "--remove: one holding a volume on storage hdd, refused, naming it" bash -c '[[ $1 -eq 1 && "$2" == *"$3"* ]]' _ "${rc}" "${out}" \
  "VM 102 holds hdd:vm-102-disk-0 as unused0 on storage hdd, which qm destroy would free with it, so it is left as it is."
expect "... the volume kept" test -f "${FAKE}/hdd-vm-102-disk-0.raw"
rm -f "${FAKE}/102.json" "${FAKE}/hdd-vm-102-disk-0.raw" "${FAKE}/hdd"
# A process stands in for its QEMU, so it runs.
sleep 600 &
echo $! >"${FAKE}/100.pid"
expect "the build that did not finish, running" test "$(qm status 100)" = "status: running"
out="$(bash -s -- --remove 100 <"${S}" 2>&1)"; rc=$?
expect "--remove: stopped first, then removed" bash -c '[[ $1 -eq 0 && "$2" == *"$3"* ]]' _ "${rc}" "${out}" \
  "Removed VM 100, media, a build that did not finish, with its snippets."
expect "... its settings gone" test ! -e "${FAKE}/100.json"
expect "... its snippets gone, another left" bash -c '[[ ! -e /var/lib/vz/snippets/estate-media-user.yaml && ! -e /var/lib/vz/snippets/estate-media-network.yaml &&
  -f /var/lib/vz/snippets/other.yaml ]]'
rm -f "${FAKE}/101.json" "${FAKE}/103.json" /var/lib/vz/snippets/other.yaml
(( QUICK )) && finish

section "5. refused on the host"
printf '{"name": "apps", "net0": "virtio=BC:24:11:00:00:01,bridge=vmbr0"}\n' >"${FAKE}/105.json"
out="$(apply apps "${NET[@]}" alex)"; rc=$?
expect "a VM called apps already: exit 1" test "${rc}" -eq 1
expect "... saying to destroy it first" has "${out}" "A VM called apps exists already"
rm -f "${FAKE}/105.json"
out="$(apply apps 127.0.0.1/8 alex --gateway 127.0.0.2 --dns 10.0.2.3)"; rc=$?
expect "an address that answers ping: refused" has "${out}" "127.0.0.1 answers ping already"
printf '#!/bin/sh\nexit 2\n' >/usr/local/sbin/ping
chmod 0755 /usr/local/sbin/ping
out="$(apply apps "${NET[@]}" alex)"; rc=$?
rm -f /usr/local/sbin/ping
expect "a ping that cannot run: refused rather than taken for no answer" has "${out}" "ping could not check whether 10.0.2.15 is free"
expect "... and no VM made" test "$(pvesh get /cluster/resources --type vm --output-format json)" = "[]"
export FAKEPVE_CURL=corrupt
out="$(apply apps "${NET[@]}" alex)"; rc=$?
unset FAKEPVE_CURL
expect "an image that is not the one pinned: exit 1" test "${rc}" -eq 1
expect "... saying so" has "${out}" "is not the one pinned"
expect "... nothing left in the import directory" test -z "$(ls -A "${IMPORT}")"
expect "... and no VM made" test "$(pvesh get /cluster/resources --type vm --output-format json)" = "[]"
out="$(apply apps "${NET[@]}" alex --hdd 32)"; rc=$?
expect "--hdd on a host without storage hdd: refused" has "${out}" "--hdd 32 asks for a data disk, and this host has no active storage hdd"
expect "... and no VM made" test "$(pvesh get /cluster/resources --type vm --output-format json)" = "[]"

section "6. the apps VM, made"
# The host's second HDD a thin pool, as proxmox-host.sh --hdd makes it.
touch "${FAKE}/hdd"
: >"${IMPORT}/debian-13-generic-amd64-20260101-0001.qcow2"
start=${SECONDS}
out="$(apply apps "${NET[@]}" alex)"; rc=$?
echo "the script took $(( (SECONDS - start) / 60 )) minutes"
expect "exit 0" test "${rc}" -eq 0
expect "... an image pinned before taken away" has "${out}" "Took away ${IMPORT}/debian-13-generic-amd64-20260101-0001.qcow2"
expect "... the pinned image kept for the next VM" test -s "${IMPORT}/${pinned_name}"
expect "... snippets allowed on local" has "$(pvesh get /storage/local --output-format json)" "snippets"
expect "... VM 100, sized as apps/docs/01-proxmox.md says" has "${out}" "Creating VM 100, apps: 2 cores, 2048 MiB, a 32 GiB disk on local-lvm."
expect "... done, cloud-init off and its drive gone" has "${out}" "VM 100, apps, runs Debian 13 at 10.0.2.15, with cloud-init off and its drive gone."
expect "... no word of a card's reset, with no card" lacks "${out}" "The warning above is harmless"
conf="$(qm config 100)"
for want in "machine: q35" "bios: ovmf" "cpu: host" "cores: 2" "memory: 2048" "balloon: 1024" "scsihw: virtio-scsi-single" \
            "agent: enabled=1" "onboot: 1" "boot: order=scsi0" "ostype: l26" "tablet: 0"; do
  expect "config: ${want}" grep -qxF "${want}" <<<"${conf}"
done
expect "config: the disk 32G with discard, iothread and ssd" grep -qE '^scsi0: local-lvm:vm-100-disk-1,discard=on,iothread=1,ssd=1,size=32G$' <<<"${conf}"
expect "config: EFI with the keys pre-enrolled" grep -qE '^efidisk0: local-lvm:vm-100-disk-0,efitype=4m,pre-enrolled-keys=1' <<<"${conf}"
expect "config: vmbr0, VLAN 1, the firewall ticked" grep -qE '^net0: virtio=BC:24:11:[0-9A-F:]{8},bridge=vmbr0,firewall=1,tag=1$' <<<"${conf}"
expect "config: a data disk of 64 GiB on storage hdd, out of backups" grep -qx 'scsi1: hdd:vm-100-disk-0,backup=0,iothread=1,discard=on,size=64G' <<<"${conf}"
expect "... named in the summary" has "${out}" "Its data disk, 64 GiB thin on the host's HDD (storage hdd), is its scsi1, left out of the host's backups."
expect "config: no cloud-init drive and no cicustom left" lacks "${conf}" "cloudinit"
expect "config: ... nor cicustom" lacks "${conf}" "cicustom"
expect "config: ... nor the serial port of the first boot" lacks "${conf}" "serial0"
# The bracket keeps the pattern from matching the command line it is on.
expect "the first boot's console copied no longer, and its copy gone" bash -c '! grep -qs "IO::Socket::UNI[X]" /proc/[0-9]*/cmdline && [[ ! -e /var/log/estate-apps-first-boot.log ]]'
expect "... though the console had what cloud-init printed" grep -q "Cloud-init v. .* finished" "${FAKE}/100.serial0.log"
expect "the snippets taken away" test -z "$(ls -A /var/lib/vz/snippets)"
expect "the VM running again" test "$(qm status 100)" = "status: running"
op_pw="$(awk '/password, for sudo:/ {print $NF}' <<<"${out}")"
root_pw="$(awk '/password, for the console alone:/ {print $NF}' <<<"${out}")"
port="$(cat "${FAKE}/100.port")"
awk -v p="[127.0.0.1]:${port}" '/for known_hosts:/ {k = 1; next} k && $2 ~ /^ssh-/ {print p, $2, $3; next} {k = 0}' <<<"${out}" >/tmp/known_hosts
expect "the host keys printed, ML-DSA-44 and Ed25519" test "$(cut -d' ' -f2 /tmp/known_hosts | paste -sd ' ')" = "ssh-mldsa44-ed25519 ssh-ed25519"
# The script returns once the guest agent finds sshd listening again, so the
# banner comes at once. QEMU resets a connection the guest refuses.
banner() { timeout 5 bash -c 'exec 3<>"/dev/tcp/127.0.0.1/$1" && head -c 4 <&3' _ "$1" 2>/dev/null; }
start=${SECONDS}
until [[ "$(banner "${port}")" == SSH- ]] || (( SECONDS - start >= 600 )); do sleep 5; done
waited=$(( SECONDS - start ))
echo "sshd answered ${waited} seconds after the script returned"
out="$(tail -n 40 "${FAKE}/100.console" 2>/dev/null)"
expect "sshd answering as the script returns" test "${waited}" -lt 20

section "7. the VM, as the operator finds it"
out="$(vm_ssh 100 -v alex@127.0.0.1 echo in)"
expect "alex logs in with the ML-DSA-44 key" bash -c 'grep -qx in <<<"$1" && grep -q "Remote: /home/alex/.ssh/authorized_keys:1: key options" <<<"$1"' _ "${out}"
expect "... the host signing with ML-DSA-44" has "${out}" "Server host key: ssh-mldsa44-ed25519"
expect "... over ML-KEM" has "${out}" "kex: algorithm: mlkem768x25519-sha256"
out="$(timeout 60 ssh -p "${port}" -i /keys/laptop -o IdentitiesOnly=yes -o BatchMode=yes -o UserKnownHostsFile=/tmp/known_hosts \
       -o StrictHostKeyChecking=yes alex@127.0.0.1 echo in 2>&1)"
expect "... and with the Ed25519 key" test "${out}" = in
out="$(vm_ssh 100 alex@127.0.0.1 'hostname; ip -4 -o addr show dev ens18; ip -4 route show default; resolvectl dns ens18; cloud-init status; test -e /etc/cloud/cloud-init.disabled && echo marker; getent passwd debian || echo "no debian"; id -nG; dpkg-query -W -f="\${Version}\n" openssh-server; ls /sys/firmware/efi >/dev/null && echo efi')"
expect "the hostname apps" grep -qx apps <<<"${out}"
expect "ens18 holds 10.0.2.15/24, fixed rather than leased" bash -c 'grep " ens18 " <<<"$1" | grep -q "inet 10.0.2.15/24" && ! grep " ens18 " <<<"$1" | grep -q dynamic' _ "${out}"
expect "the default route via 10.0.2.2" has "${out}" "default via 10.0.2.2 dev ens18"
expect "the resolver 10.0.2.3" has "${out}" "10.0.2.3"
expect "cloud-init off after the first boot" has "${out}" "status: disabled"
expect "... by its marker" grep -qx marker <<<"${out}"
expect "no default debian account" grep -qx "no debian" <<<"${out}"
expect "alex in group sudo" grep -qxE 'alex sudo' <<<"${out}"
expect "booted by UEFI" grep -qx efi <<<"${out}"
v="$(grep -E '^1:' <<<"${out}")"
expect "OpenSSH from the backports, 10.6 or later" dpkg --compare-versions "${v}" ge "1:10.6p2-1~bpo13+1"
out="$(printf '%s\n' "${op_pw}" | vm_ssh 100 alex@127.0.0.1 'sudo -S -p "" sh -c "getent shadow root | cut -d: -f2; sshd -T | grep -iE \"^(passwordauthentication|permitrootlogin) \"; ls /etc/sudoers.d"')"
expect "sudo takes alex's password" grep -qE '^\$6\$' <<<"${out}"
expect "root's password is the one shown" matches "${root_pw}" "$(grep -E '^\$6\$' <<<"${out}")"
expect "sshd takes no password" grep -qix "passwordauthentication no" <<<"${out}"
expect "no rule of cloud-init's in sudoers.d" bash -c 'grep -qx README <<<"$1" && ! grep -qF cloud-init-users <<<"$1"' _ "${out}"
out="$(printf 'wrong\n' | vm_ssh 100 alex@127.0.0.1 'sudo -S -p "" true; echo "rc=$?"')"
expect "sudo refuses a wrong password" has "${out}" "rc=1"
out="$(timeout 30 ssh -p "${port}" -o BatchMode=yes -o PreferredAuthentications=password -o UserKnownHostsFile=/tmp/known_hosts \
       -o StrictHostKeyChecking=yes alex@127.0.0.1 true 2>&1)"
expect "a password not offered over SSH" has "${out}" "Permission denied (publickey)"

section "8. the apps VM's data disk"
D=/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1 AH=/var/lib/selfhost-apps/podman
out="$(vm_ssh 100 alex@127.0.0.1 "lsblk -ndbo SIZE ${D}")"
expect "the data disk in the VM, 64 GiB under the name the step looks for" test "${out}" = 68719476736
tar -C /tree -cf - apps/scripts/lib.sh tools/podman.sh tools/data-disk.sh | vm_ssh 100 alex@127.0.0.1 'mkdir -p t && tar -C t -xf -'
vm_ssh 100 alex@127.0.0.1 'cat >t/apps/.env' </tree/tests/fixtures/apps.env
# The stack's account with its manager kept running by lingering, as the
# host step leaves it, and what an image pull leaves in its home.
printf '%s\n' "${op_pw}" | vm_ssh 100 alex@127.0.0.1 "sudo -S -p '' sh -c 'groupadd -g 2000 apps && install -d /var/lib/selfhost-apps && useradd -u 2000 -g 2000 -M -d ${AH} -s /usr/sbin/nologin apps && install -d -o 2000 -g 2000 -m 0700 ${AH} && loginctl enable-linger apps && runuser -u apps -- sh -c \"mkdir -p ${AH}/.local/share/containers/storage && echo layer >${AH}/.local/share/containers/storage/layer\" && for i in \$(seq 60); do [ -S /run/user/2000/bus ] && break; sleep 1; done && systemctl is-active user@2000.service'" >/dev/null
out="$(printf '%s\n' "${op_pw}" | vm_ssh 100 alex@127.0.0.1 "sudo -S -p '' sh -c 't/tools/data-disk.sh t/apps && t/tools/data-disk.sh t/apps --check && findmnt -nro TARGET -M ${AH} && findmnt -nro TARGET -M /srv/backup && systemctl is-active user@2000.service && cat ${AH}/.local/share/containers/storage/layer && stat -c %U:%a ${AH}'")"
expect "the storage step partitions the blank data disk" has "${out}" "Partitioning ${D}, which is blank: 13107 MiB labelled backup, and the rest labelled podman."
expect "... moves the account's home onto it" has "${out}" "Moving what ${AH} holds onto"
expect "... mounts podman at the home and backup at BACKUP_DEST's parent" bash -c 'grep -qx "$2" <<<"$1" && grep -qx /srv/backup <<<"$1"' _ "${out}" "${AH}"
expect "... the account's manager running again, the home whole and still its own" bash -c 'grep -qx active <<<"$1" && grep -qx layer <<<"$1" && grep -qx apps:700 <<<"$1"' _ "${out}"
expect "... its check passing" bash -c 'grep -q "^OK    user@2000.service requires" <<<"$1" && ! grep -q "^FAIL" <<<"$1"' _ "${out}"
# The disk gone at the next boot, as a failed one would be: with its labels
# changed, neither line in fstab finds a device.
boot="$(vm_ssh 100 alex@127.0.0.1 cat /proc/sys/kernel/random/boot_id)"
printf '%s\n' "${op_pw}" | vm_ssh 100 alex@127.0.0.1 "sudo -S -p '' sh -c 'systemctl stop user@2000.service && umount ${AH} /srv/backup && e2label \$(findfs LABEL=podman) gone-podman && e2label \$(findfs LABEL=backup) gone-backup && reboot'" >/dev/null
start=${SECONDS}
until now="$(vm_ssh 100 -o ConnectTimeout=10 alex@127.0.0.1 cat /proc/sys/kernel/random/boot_id)" &&
      [[ "${now}" =~ ^[0-9a-f-]{36}$ && "${now}" != "${boot}" ]] || (( SECONDS - start >= 600 )); do sleep 5; done
expect "with the data disk gone, the apps VM still boots to a login" test "${now}" != "${boot}"
# The mounts wait for their devices for 90 seconds, then fail, and the
# account's manager with them.
out="$(printf '%s\n' "${op_pw}" | vm_ssh 100 alex@127.0.0.1 "sudo -S -p '' sh -c 'for i in \$(seq 60); do [ -z \"\$(systemctl list-jobs --no-legend)\" ] && break; sleep 5; done; systemctl show -p ActiveState --value user@2000.service; findmnt -nro TARGET -M ${AH} || echo unmounted; find ${AH} -mindepth 1 | head -n 1; systemctl is-system-running; journalctl -b -u user@2000.service --no-pager'")"
expect "... the account's manager kept down, nothing written beneath the home" \
  bash -c 'grep -qx inactive <<<"$1" && grep -qx unmounted <<<"$1" && ! grep -q "^/var/lib/selfhost-apps/podman/" <<<"$1"' _ "${out}"
expect "... for want of the home's mount" has "${out}" "Dependency failed for user@2000.service"
expect "... and not in emergency mode" bash -c '! grep -qxE "maintenance|stopping|offline" <<<"$1"' _ "${out}"
out="$(printf '%s\n' "${op_pw}" | vm_ssh 100 alex@127.0.0.1 "sudo -S -p '' sh -c 'e2label \$(findfs LABEL=gone-podman) podman && e2label \$(findfs LABEL=gone-backup) backup && t/tools/data-disk.sh t/apps && findmnt -nro TARGET -M ${AH} && systemctl is-active user@2000.service && install -d -m 0700 /srv/backup/apps && echo night >/srv/backup/apps/apps-20261214T020000.tar.gz'")"
expect "the disk back, the storage step mounts it and starts the manager" bash -c 'grep -qx "$2" <<<"$1" && grep -qx active <<<"$1"' _ "${out}" "${AH}"

section "9. again, for the same VM"
out="$(apply apps "${NET[@]}" alex)"; rc=$?
expect "refused: exit 1" test "${rc}" -eq 1
expect "... as apps exists" has "${out}" "A VM called apps exists already"
qm shutdown 100 --timeout 300
# The SSD lost and the host made again: VM 100 gone with it, its data disk
# left on the HDD's pool with the newest archive.
rm -rf "${FAKE:?}"/100.*
out="$(apply apps "${NET[@]}" alex)"; rc=$?
expect "a new data disk where VM 100's is kept: refused rather than leaving it" bash -c '[[ $1 -eq 1 && "$2" == *"Storage hdd holds hdd:vm-100-disk-0, the data disk of a VM 100 made before. --hdd keep attaches it"* ]]' _ "${rc}" "${out}"
out="$(apply apps "${NET[@]}" alex --hdd keep)"
expect "--hdd keep without --vmid: refused" has "${out}" "--hdd keep needs --vmid"
out="$(apply apps "${NET[@]}" alex --vmid 103 --hdd keep)"
expect "--hdd keep for an ID with no data disk: refused" has "${out}" "--hdd keep attaches the data disk a VM 103 left on storage hdd, and there is none"
expect "... and no VM made" test "$(pvesh get /cluster/resources --type vm --output-format json)" = "[]"
out="$(apply apps "${NET[@]}" alex --vmid 100 --hdd keep)"; rc=$?
expect "--vmid 100 --hdd keep: exit 0" test "${rc}" -eq 0
expect "... the kept disk attached as it was" grep -qx 'scsi1: hdd:vm-100-disk-0,backup=0,iothread=1,discard=on,size=64G' <<<"$(qm config 100)"
expect "... and named in the summary" has "${out}" "Its data disk is hdd:vm-100-disk-0, kept from the VM 100 before, as its scsi1"
op_pw="$(awk '/password, for sudo:/ {print $NF}' <<<"${out}")"
port="$(cat "${FAKE}/100.port")"
awk -v p="[127.0.0.1]:${port}" '/for known_hosts:/ {k = 1; next} k && $2 ~ /^ssh-/ {print p, $2, $3; next} {k = 0}' <<<"${out}" >/tmp/known_hosts
start=${SECONDS}
until [[ "$(banner "${port}")" == SSH- ]] || (( SECONDS - start >= 600 )); do sleep 5; done
tar -C /tree -cf - apps/scripts/lib.sh tools/podman.sh tools/data-disk.sh | vm_ssh 100 alex@127.0.0.1 'mkdir -p t && tar -C t -xf -'
vm_ssh 100 alex@127.0.0.1 'cat >t/apps/.env' </tree/tests/fixtures/apps.env
printf '%s\n' "${op_pw}" | vm_ssh 100 alex@127.0.0.1 "sudo -S -p '' sh -c 'groupadd -g 2000 apps && install -d /var/lib/selfhost-apps && useradd -u 2000 -g 2000 -M -d ${AH} -s /usr/sbin/nologin apps && install -d -o 2000 -g 2000 -m 0700 ${AH} && loginctl enable-linger apps && for i in \$(seq 60); do [ -S /run/user/2000/bus ] && break; sleep 1; done'" >/dev/null
out="$(printf '%s\n' "${op_pw}" | vm_ssh 100 alex@127.0.0.1 "sudo -S -p '' sh -c 't/tools/data-disk.sh t/apps && findmnt -nro TARGET -M ${AH} && findmnt -nro TARGET -M /srv/backup && systemctl is-active user@2000.service && cat ${AH}/.local/share/containers/storage/layer /srv/backup/apps/apps-20261214T020000.tar.gz'")"
expect "the storage step takes the kept disk as it is" bash -c '[[ "$1" != *Partitioning* ]] && grep -qx "$2" <<<"$1" && grep -qx /srv/backup <<<"$1" && grep -qx active <<<"$1"' _ "${out}" "${AH}"
expect "... the images and the newest archive still on it" bash -c 'grep -qx layer <<<"$1" && grep -qx night <<<"$1"' _ "${out}"
qm shutdown 100 --timeout 300

section "10. a first boot that never reaches Debian's mirror"
start=${SECONDS}
export FAKEPVE_MIRROR=dead
out="$(apply personal "${NET[@]}" bea)"; rc=$?
unset FAKEPVE_MIRROR
echo "the script took $(( (SECONDS - start) / 60 )) minutes"
expect "exit 3, a fault the next VM would meet as well" test "${rc}" -eq 3
expect "... VM 101, sized as personal/docs/01-proxmox.md says" has "${out}" "Creating VM 101, personal: 2 cores, 3072 MiB, a 32 GiB disk on local-lvm."
expect "... the VM powered itself off, and the script says so" has "${out}" "powered itself off on its first boot"
expect "... and why, from its console: apt's proxy out of reach" has "${out}" \
  "It reached 10.0.2.2 and 10.0.2.3, but no connection opened to 10.0.2.2:9, the proxy apt goes through."
expect "... naming its console's copy on the host" has "${out}" "Its whole console is in /var/log/estate-personal-first-boot.log on the host."
expect "... which holds the probe's lines" grep -q "selfhost-probe: connect 10.0.2.2:9 no" /var/log/estate-personal-first-boot.log
expect "... readable by root and its group alone" test "$(stat -c %a /var/log/estate-personal-first-boot.log)" = 640
expect "... its copier gone with the VM" bash -c '! grep -qs "IO::Socket::UNI[X]" /proc/[0-9]*/cmdline'
expect "... and how to start again" has "${out}" "This script's --remove 101 removes it with its snippets"
expect "... with no word of a Console login, for which no password is shown" lacks "${out}" "Console"
expect "the VM left stopped" test "$(qm status 101)" = "status: stopped"
expect "... with its cloud-init drive and snippets, to start again" test -s /var/lib/vz/snippets/estate-personal-user.yaml
expect "... and Start at boot still off" grep -qx "onboot: 0" <<<"$(qm config 101)"
expect "no password shown for a VM that is not made" lacks "${out}" "password, for sudo"

section "11. the media VM, with NVIDIA's card and a library disk"
disk_is
start=${SECONDS}
out="$(applyf media "${NET[@]}" alex --gpu auto --data-disk "${DISK}")"; rc=$?
echo "the script took $(( (SECONDS - start) / 60 )) minutes"
expect "exit 0" test "${rc}" -eq 0
expect "... VM 102, sized as media/docs/01-proxmox.md says" has "${out}" "Creating VM 102, media: 4 cores, 6144 MiB, a 64 GiB disk on local-lvm."
expect "... the disk named as its scsi1" has "${out}" "The library disk ${DISK} is its scsi1, left out of the host's backups."
expect "... the card found by --gpu auto" has "${out}" "--gpu auto: the card at 0000:01:00, which vfio-pci holds."
expect "... the card as its hostpci0, with Secure Boot off" has "${out}" "The NVIDIA card at 0000:01:00 is its hostpci0, and Secure Boot is off for its driver."
expect "... qemu-server's warning of the card's reset shown, then said to be harmless" bash -c '[[
  "$1" == *"failed to reset PCI device '"'"'0000:01:00.0'"'"', but trying to continue"*"The warning above is harmless."* ]]' _ "${out}"
media_pw="$(awk '/password, for sudo:/ {print $NF}' <<<"${out}")"
conf="$(qm config 102)"
expect "config: EFI with no keys enrolled" grep -qE '^efidisk0: local-lvm:vm-102-disk-0,efitype=4m,pre-enrolled-keys=0' <<<"${conf}"
expect "config: the card, PCI Express" grep -qx "hostpci0: 0000:01:00,pcie=1" <<<"${conf}"
expect "config: the disk out of backups, with its own I/O thread" grep -qx "scsi1: ${DISK},backup=0,iothread=1,size=20G" <<<"${conf}"
expect "config: Start at boot off until the card is proven" grep -qx "onboot: 0" <<<"${conf}"
port="$(cat "${FAKE}/102.port")"
awk -v p="[127.0.0.1]:${port}" '/for known_hosts:/ {k = 1; next} k && $2 ~ /^ssh-/ {print p, $2, $3; next} {k = 0}' <<<"${out}" >/tmp/known_hosts
start=${SECONDS}
until [[ "$(banner "${port}")" == SSH- ]] || (( SECONDS - start >= 600 )); do sleep 5; done
waited=$(( SECONDS - start ))
echo "sshd answered ${waited} seconds after the script returned"
expect "sshd answering as the script returns" test "${waited}" -lt 20
out="$(vm_ssh 102 alex@127.0.0.1 'cat /etc/modprobe.d/selfhost-nouveau.conf; lsinitramfs "/boot/initrd.img-$(uname -r)" | grep -c "modprobe.d/selfhost-nouveau.conf"; [ "$(od -An -t u1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c 2>/dev/null | awk "{print \$NF}")" = 1 ] || echo secure-boot-off; readlink -f /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1')"
expect "nouveau kept off the card" grep -qx "blacklist nouveau" <<<"${out}"
expect "... in the initramfs the VM boots" grep -qx 1 <<<"${out}"
expect "Secure Boot off" grep -qx secure-boot-off <<<"${out}"
expect "the library disk under the name setup's storage step looks for" grep -qxE '/dev/sd[a-z]' <<<"${out}"
# The guest's own storage step on that disk: udev, the guest's kernel and
# the cloud image's tools, from the fixture's .env.
tar -C /tree -cf - media/scripts/storage.sh media/scripts/lib.sh tools/podman.sh | vm_ssh 102 alex@127.0.0.1 'mkdir -p t && tar -C t -xf -'
vm_ssh 102 alex@127.0.0.1 'cat >t/media/.env' </tree/tests/fixtures/media.env
out="$(printf '%s\n' "${media_pw}" | vm_ssh 102 alex@127.0.0.1 'sudo -S -p "" sh -c "t/media/scripts/storage.sh && t/media/scripts/storage.sh --check && findmnt -nro SOURCE,TARGET,FSTYPE -M /srv/media/data && findmnt -nro SOURCE,TARGET,FSTYPE -M /srv/backup && grep ^LABEL= /etc/fstab"')"
expect "the storage step partitions and mounts the blank disk" has "${out}" "Partitioning /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1, which is blank: 4096 MiB labelled backup"
expect "... media at DATA_ROOT, ext4" grep -qxE '/dev/sd[a-z]2 /srv/media/data ext4' <<<"${out}"
expect "... backup at BACKUP_DEST's parent" grep -qxE '/dev/sd[a-z]1 /srv/backup ext4' <<<"${out}"
expect "... its check passing" bash -c 'grep -q "^OK    .*labelled media, is mounted at /srv/media/data" <<<"$1" && ! grep -q "^FAIL" <<<"$1"' _ "${out}"
expect "... both by label, with nofail" bash -c 'grep -qx "LABEL=media   /srv/media/data ext4 defaults,noatime,nofail 0 2" <<<"$1" && grep -qx "LABEL=backup  /srv/backup ext4 defaults,noatime,nofail 0 2" <<<"$1"' _ "${out}"
boot="$(vm_ssh 102 alex@127.0.0.1 cat /proc/sys/kernel/random/boot_id)"
printf '%s\n' "${media_pw}" | vm_ssh 102 alex@127.0.0.1 'sudo -S -p "" reboot' >/dev/null
# The old boot's sshd answers for as long as the guest takes to stop, so the
# wait is for a login to the next boot.
start=${SECONDS}
until now="$(vm_ssh 102 -o ConnectTimeout=10 alex@127.0.0.1 cat /proc/sys/kernel/random/boot_id)" &&
      [[ "${now}" =~ ^[0-9a-f-]{36}$ && "${now}" != "${boot}" ]] || (( SECONDS - start >= 600 )); do sleep 5; done
expect "the media VM booted again within ten minutes" test "${now}" != "${boot}"
out="$(vm_ssh 102 alex@127.0.0.1 'findmnt -nro TARGET -M /srv/media/data; findmnt -nro TARGET -M /srv/backup')"
expect "both mounted again by fstab after a reboot" test "$(paste -sd ' ' <<<"${out}")" = "/srv/media/data /srv/backup"
# The disk gone at the next boot, as a failed one would be: with its labels
# changed, neither line in fstab finds a device.
boot="${now}"
printf '%s\n' "${media_pw}" | vm_ssh 102 alex@127.0.0.1 'sudo -S -p "" sh -c "umount /srv/media/data /srv/backup && e2label \$(findfs LABEL=media) gone-media && e2label \$(findfs LABEL=backup) gone-backup && reboot"' >/dev/null
start=${SECONDS}
until now="$(vm_ssh 102 -o ConnectTimeout=10 alex@127.0.0.1 cat /proc/sys/kernel/random/boot_id)" &&
      [[ "${now}" =~ ^[0-9a-f-]{36}$ && "${now}" != "${boot}" ]] || (( SECONDS - start >= 600 )); do sleep 5; done
expect "with the library disk gone, the media VM still boots to a login" test "${now}" != "${boot}"
out="$(vm_ssh 102 alex@127.0.0.1 'findmnt -nro TARGET -M /srv/media/data; findmnt -nro TARGET -M /srv/backup; systemctl is-system-running')"
expect "... with neither mounted, and not in emergency mode" bash -c '! grep -q "^/srv" <<<"$1" && ! grep -qxE "maintenance|stopping|offline" <<<"$1"' _ "${out}"
printf '%s\n' "${media_pw}" | vm_ssh 102 alex@127.0.0.1 'sudo -S -p "" sh -c "e2label \$(findfs LABEL=gone-media) media && e2label \$(findfs LABEL=gone-backup) backup && t/media/scripts/storage.sh"' >/dev/null
out="$(vm_ssh 102 alex@127.0.0.1 'findmnt -nro TARGET -M /srv/media/data; findmnt -nro TARGET -M /srv/backup')"
expect "... and the storage step mounts both once it is back" test "$(paste -sd ' ' <<<"${out}")" = "/srv/media/data /srv/backup"
qm shutdown 102 --timeout 300

section "12. the builds that did not finish, removed"
out="$(bash -s -- --survey <"${S}" 2>&1)"
expect "--survey: the personal VM's build marked so" has "${out}" "$(printf 'vm\t101\tpersonal\tstopped\t')"
expect "... and the media VM, made, not" bash -c 'grep -qP "^vm\t102\tmedia\t[a-z]+\t[0-9A-F:]+\t-$" <<<"$1"' _ "${out}"
expect "... the personal VM's line the build that did not finish" bash -c 'grep -qP "^vm\t101\tpersonal\t.*\tunfinished$" <<<"$1"' _ "${out}"
out="$(bash -s -- --remove 102 <"${S}" 2>&1)"; rc=$?
expect "--remove: the media VM, made, refused" test "${rc}" -eq 1
out="$(bash -s -- --remove 101 <"${S}" 2>&1)"; rc=$?
expect "--remove: the personal VM's build, removed" bash -c '[[ $1 -eq 0 && "$2" == *"Removed VM 101, personal"* ]]' _ "${rc}" "${out}"
expect "... and its snippets with it" test ! -e /var/lib/vz/snippets/estate-personal-user.yaml
export FAKEPVE_START=nokvm
out="$(apply renovate "${NET[@]}" alex)"; rc=$?
unset FAKEPVE_START
expect "a first start qm refuses: exit 1" test "${rc}" -eq 1
expect "... VM 101, sized as renovate/docs/01-proxmox.md says, one core" has "${out}" "Creating VM 101, renovate: 1 core, 1536 MiB, a 16 GiB disk on local-lvm."
expect "... qm's reason shown" has "${out}" "KVM virtualisation configured, but not available"
expect "... then the VM removed, as nothing is on it yet" bash -c '[[ "$1" == *"$2"* && "$1" == *"$3"* ]]' _ "${out}" \
  "VM 101 did not start, for the reason qm gives above. Nothing is on it yet, so it goes:" "Removed VM 101, renovate, a build that did not finish, with its snippets."
expect "... with its snippets" test ! -e /var/lib/vz/snippets/estate-renovate-user.yaml
expect "... and no password shown" lacks "${out}" "password, for sudo"

section "13. a first boot whose frames reach nothing"
# The VM's NIC on a hub with nothing else on it, as a VM's is when its VLAN tag
# sends its traffic where nothing answers.
start=${SECONDS}
export FAKEPVE_NET=isolated
out="$(apply renovate "${NET[@]}" alex)"; rc=$?
unset FAKEPVE_NET
echo "the script took $(( (SECONDS - start) / 60 )) minutes"
expect "exit 3, a fault the next VM would meet as well" test "${rc}" -eq 3
expect "... the VM's address held, and neither the gateway nor the resolver answering its ARP" has "${out}" \
  "It held 10.0.2.15/24, but neither 10.0.2.2 nor 10.0.2.3 answered its ARP, so it reached nothing on the LAN."
expect "... the router's port named, as vmbr0 is VLAN-aware" has "${out}" \
  "vmbr0 is VLAN-aware, so the router's port the host is on must carry VLAN 1 untagged (docs/05-router.md §4)."
out="$(bash -s -- --remove 101 <"${S}" 2>&1)"; rc=$?
expect "... and removed as a build that did not finish" bash -c '[[ $1 -eq 0 && "$2" == *"Removed VM 101, renovate"* ]]' _ "${rc}" "${out}"

section "14. a first boot that does not finish in time"
# The build's wait cut to a minute, which no first boot here finishes in. Its
# output goes to a file, so that a reader left holding it would not hold the
# test as well.
sed 's/^FIRST_BOOT_MINUTES=20$/FIRST_BOOT_MINUTES=1/' "${S}" >/tmp/proxmox-vm-short.sh
grep -qx 'FIRST_BOOT_MINUTES=1' /tmp/proxmox-vm-short.sh ||
  { echo "proxmox-vm.sh sets FIRST_BOOT_MINUTES on no line this test can move."; exit 2; }
start=${SECONDS}
timeout 900 bash -s -- renovate "${NET[@]}" alex </tmp/proxmox-vm-short.sh >/tmp/short.out 2>&1; rc=$?
took=$(( SECONDS - start ))
out="$(cat /tmp/short.out)"
id="$(sed -n 's/^Creating VM \([0-9]*\), renovate:.*/\1/p' <<<"${out}")"
expect "exit 1, soon after the wait ends" bash -c '[[ $1 -eq 1 && $2 -lt 300 ]]' _ "${rc}" "${took}"
expect "... saying so, with the console's last lines" has "${out}" \
  "The first boot did not finish within 1 minutes: cloud-init still runs. Its console's last lines:"
expect "... naming its console's copy on the host, which holds the boot so far" bash -c '[[ "$1" == *"$2"* ]] && test -s /var/log/estate-renovate-first-boot.log' \
  _ "${out}" "Its whole console is in /var/log/estate-renovate-first-boot.log on the host."
expect "... its reader stopped with the script, the VM running on" bash -c '! grep -qs "IO::Socket::UNI[X]" /proc/[0-9]*/cmdline &&
  [[ "$(qm status "$1")" == "status: running" ]]' _ "${id}"
out="$(bash -s -- --remove "${id}" <"${S}" 2>&1)"; rc=$?
expect "... then stopped and removed as a build that did not finish" bash -c '[[ $1 -eq 0 && "$2" == *"Removed VM $3, renovate"* ]]' _ "${rc}" "${out}" "${id}"

section "15. a restart whose guest agent does not answer"
# The guest agent's port on the first boot alone, and the restart's wait cut
# to a minute.
sed 's/^SECOND_BOOT_MINUTES=5$/SECOND_BOOT_MINUTES=1/' "${S}" >/tmp/proxmox-vm-restart.sh
grep -qx 'SECOND_BOOT_MINUTES=1' /tmp/proxmox-vm-restart.sh ||
  { echo "proxmox-vm.sh sets SECOND_BOOT_MINUTES on no line this test can move."; exit 2; }
start=${SECONDS}
export FAKEPVE_AGENT=first
out="$(bash -s -- renovate "${NET[@]}" alex </tmp/proxmox-vm-restart.sh 2>&1)"; rc=$?
unset FAKEPVE_AGENT
echo "the script took $(( (SECONDS - start) / 60 )) minutes"
id="$(sed -n 's/^Creating VM \([0-9]*\), renovate:.*/\1/p' <<<"${out}")"
expect "exit 1, the VM made but not back" test "${rc}" -eq 1
expect "... saying so" has "${out}" "VM ${id} started again, but its guest agent did not answer within 1 minutes. Debian is made all the same."
expect "... not called running" lacks "${out}" "runs Debian 13"
expect "... its host keys and both passwords shown before it" bash -c '[[ "$1" == *"Its host keys, for known_hosts:"*" ssh-mldsa44-ed25519 "* &&
  "$1" =~ "password, for sudo:"\ +[^[:space:]]+ && "$1" =~ "password, for the console alone: "[^[:space:]]+.*"started again, but" ]]' _ "${out}"
expect "... the VM running, made, with Start at boot" bash -c '[[ "$(qm status "$1")" == "status: running" ]] &&
  ! qm config "$1" | grep -q "^cicustom:" && qm config "$1" | grep -qx "onboot: 1"' _ "${id}"
qm stop "${id}"
qm destroy "${id}"

section "16. a build whose session is lost on the first boot"
# Its reader leaves as the first boot begins, as sshd does with a connection
# closed. The note after five minutes, which would end the build there, waits.
sed 's/^note=\$(( started + 300 ))$/note=${deadline}/' "${S}" >/tmp/proxmox-vm-quiet.sh
grep -qx 'note=${deadline}' /tmp/proxmox-vm-quiet.sh ||
  { echo "proxmox-vm.sh sets its first note on no line this test can move."; exit 2; }
start=${SECONDS}
bash -s -- renovate "${NET[@]}" alex </tmp/proxmox-vm-quiet.sh 2>&1 | sed '/ is on its first boot: /q' >/tmp/lost.out
rc="${PIPESTATUS[0]}"
echo "the script took $(( (SECONDS - start) / 60 )) minutes"
out="$(cat /tmp/lost.out)"
id="$(sed -n 's/^Creating VM \([0-9]*\), renovate:.*/\1/p' <<<"${out}")"
expect "it ends without its reader, not 0" test "${rc}" -ne 0
expect "... once the first boot has passed" has "$(qm guest exec "${id}" -- cloud-init status)" "status: done"
expect "... the VM as that boot left it, neither turned off nor its cloud-init" bash -c '[[ "$(qm status "$1")" == "status: running" ]] &&
  qm guest exec "$1" -- test ! -e /etc/cloud/cloud-init.disabled | grep -qE "\"exitcode\" : 0"' _ "${id}"
expect "... its console's reader stopped with it" bash -c '! grep -qs "IO::Socket::UNI[X]" /proc/[0-9]*/cmdline'
mac="$(qm config "${id}" | sed -n 's/^net0: virtio=\([0-9A-F:]*\),.*/\1/p')"
expect "... and still a build that did not finish, as nobody saw its passwords" has "$(bash -s -- --survey <"${S}" 2>&1)" \
  "$(printf 'vm\t%s\trenovate\trunning\t%s\tunfinished' "${id}" "${mac}")"
out="$(bash -s -- --remove "${id}" <"${S}" 2>&1)"; rc=$?
expect "... so --remove takes it for the next build" bash -c '[[ $1 -eq 0 && "$2" == *"Removed VM $3, renovate"* ]]' _ "${rc}" "${out}" "${id}"

finish
