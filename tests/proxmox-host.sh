#!/usr/bin/env bash
# shellcheck disable=SC2016  # expanded in the container's shells, not here
# gateway/scripts/proxmox-host.sh run in a Debian 13 container dressed as a
# fresh Proxmox VE 9 host: its enterprise repositories on, trixie's OpenSSH
# running, root's authorized_keys a link into /etc/pve and pveversion
# answering. The run takes the script as the host would over SSH, without a
# key and then with one, reads back what it wrote, logs in against the
# policy, plants the faults --check must name and one sshd -t refuses. It
# runs make proxmox-host as an account of the Pi's would, then logs in as
# that account against a host that offers Ed25519 alone. Each case states
# what it expects, and the run exits 1 if any does not hold. Run it when the
# script or scripts/proxmox-ssh.sh changes, or OpenSSH's floor moves (the
# estate's AGENTS.md, section 6).
#
#   tests/proxmox-host.sh    needs Podman, or Docker, Debian's archive and
#                            Proxmox's no-subscription repository over HTTP,
#                            and Proxmox's archive key over HTTPS
#
# The key is fetched here and checked against the checksum Proxmox's
# Package_Repositories page gives, then handed to the container read only.
# The container runs on the host's network so that a proxy the caller's
# environment names is reachable, and its sshd listens on 127.0.0.1:22423, with
# a web UI's stand-in on 127.0.0.1:8006. It may make device nodes, which stand
# for the host's disks, but not open them.
set -uo pipefail

KEY_URL="https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg"
KEY_SHA256="136673be77aba35dcce385b28737689ad64fd785a797e57897589aed08db6e45"

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
if [[ "${1:-}" != --inside ]]; then
  needs_engine
  keydir="$(mktemp -d)"
  trap 'rm -rf "${keydir:?}"' EXIT
  curl -fsS -o "${keydir}/proxmox-archive-keyring.gpg" "${KEY_URL}" ||
    { echo "Proxmox's archive key could not be fetched from ${KEY_URL}." >&2; exit 2; }
  [[ "$(sha256sum "${keydir}/proxmox-archive-keyring.gpg" | cut -d' ' -f1)" == "${KEY_SHA256}" ]] ||
    { echo "Proxmox's archive key is not the one its page names (sha256 ${KEY_SHA256})." >&2; exit 2; }
  in_debian --network host --cap-add MKNOD -v "${keydir}:/pvekey:ro"
fi

# --- inside the container, as root -------------------------------------------
# The script with vmbr0's bridge files under /fake/net, as the container's
# network is the machine's own, which has no vmbr0.
S=/tmp/proxmox-host.sh
NET=/fake/net/vmbr0/bridge
sed "s#^BRIDGE_SYS=/sys/class/net/vmbr0/bridge\$#BRIDGE_SYS=${NET}#" /tree/gateway/scripts/proxmox-host.sh >"${S}"
grep -qx "BRIDGE_SYS=${NET}" "${S}" || { echo "The script names vmbr0's bridge files on no line this test can move."; exit 2; }
D=/etc/apt/sources.list.d
DROPIN=/etc/ssh/sshd_config.d/00-selfhost.conf
# The script as the admin machine sends it: bash -s, the script on stdin.
apply() { bash -s "$@" <"${S}" 2>&1; }
up() { local p; p="$(cat /run/sshd.pid 2>/dev/null)"; [[ -n "${p}" ]] && kill -0 "${p}" 2>/dev/null; }
login() {
  timeout 60 ssh -p 22423 -i /keys/admin -o IdentitiesOnly=yes -o BatchMode=yes -o UserKnownHostsFile=/tmp/known_hosts \
    -o StrictHostKeyChecking=yes "$@" root@127.0.0.1 true 2>&1
}
sums() { sha256sum "${D}"/* /etc/apt/preferences.d/selfhost-backports /etc/apt/apt.conf.d/52selfhost-unattended-upgrades "${DROPIN}" 2>/dev/null; }

apt_ready
apt_get "trixie's OpenSSH, make, OpenSSL, Python and Perl" openssh-server openssh-client make openssl python3 perl
# ssh.service as systemd would run it, for the script's reload, and a restart
# as the Pi sees one: sshd gone, then back on a new boot ID, which
# /run/fake-boot-id stands for. With /run/no-return, it stays gone.
cat >/usr/local/sbin/systemctl <<'STUB'
#!/bin/bash
p="$(cat /run/sshd.pid 2>/dev/null)"
case "$1" in
  reload) [[ -n "${p}" ]] && kill -HUP "${p}" && sleep 2 ;;
  reboot)
    [[ ! -e /run/refuse-reboot ]] || { echo 'Call to Reboot failed: Operation inhibited by "selfhost-quiet"'; exit 1; }
    setsid bash -c 'sleep 1; [[ -n "$1" ]] && kill "$1"; [[ -e /run/no-return ]] && exit 0
      sleep 3; cat /proc/sys/kernel/random/uuid >/run/fake-boot-id; /usr/sbin/sshd' _ "${p}" </dev/null >/dev/null 2>&1 & ;;
  *) echo "systemctl $*: not in this test" >&2; exit 1 ;;
esac
STUB
chmod 0755 /usr/local/sbin/systemctl
printf 'Port 22423\nListenAddress 127.0.0.1\nPidFile /run/sshd.pid\n' >/etc/ssh/sshd_config.d/zz-test.conf
mkdir -p /run/sshd && /usr/sbin/sshd
# The node the kernel makes once kvm_amd or kvm_intel loads, which --check
# looks for.
[[ -c /dev/kvm ]] || mknod /dev/kvm c 10 232 || { echo "mknod could not make /dev/kvm: is the container given MKNOD?"; exit 2; }

section "1. refused where Proxmox is not"
out="$(apply)"; rc=$?
expect "exit 1" test "${rc}" -eq 1
expect "... saying why" has "${out}" "This is no Proxmox host"

# A fresh Proxmox VE 9 host, as far as the script can tell.
printf '#!/bin/sh\necho "pve-manager/9.1.2/0000000000000000 (running kernel: 6.17.2-1-pve)"\n' >/usr/local/bin/pveversion
chmod 0755 /usr/local/bin/pveversion
# /etc/hosts as the installer writes it, the node's name its address alone.
printf '127.0.0.1 localhost.localdomain localhost\n192.168.0.10 pve.home.arpa %s\n' "$(hostname)" >/etc/hosts
# vmbr0 as the installer writes it and the web UI's VLAN aware tick leaves it,
# and ifupdown2's ifreload as far as the script needs it: the bridge's VLAN
# filtering follows the file, or the reload fails while /run/ifreload-fails is
# there. Section 5 takes the tick away.
mkdir -p /etc/network "${NET}"
cat >/etc/network/interfaces <<'EOF'
auto lo
iface lo inet loopback

iface nic0 inet manual

auto vmbr0
iface vmbr0 inet static
	address 192.168.0.10/24
	gateway 192.168.0.1
	bridge-ports nic0
	bridge-stp off
	bridge-fd 0
	bridge-vlan-aware yes
	bridge-vids 2-4094

source /etc/network/interfaces.d/*
EOF
echo 1 >"${NET}/vlan_filtering"
cat >/usr/local/sbin/ifreload <<'EOF'
#!/bin/bash
echo "ifreload $*" >>/tmp/ifreload.calls
if [[ -e /run/ifreload-fails ]]; then
  echo "error: vmbr0: cmd '/sbin/bridge vlan add vid 2-4094 dev nic0' failed: returned 255" >&2
  exit 1
fi
awk '$1 == "iface" { s = ($2 == "vmbr0"); next } /^[^ \t#]/ { s = 0 } s && $1 == "bridge-vlan-aware" && $2 == "yes" { f = 1 }
  END { exit !f }' /etc/network/interfaces
echo $(( ! $? )) >/fake/net/vmbr0/bridge/vlan_filtering
EOF
chmod 0755 /usr/local/sbin/ifreload
install -m 0644 /pvekey/proxmox-archive-keyring.gpg /usr/share/keyrings/proxmox-archive-keyring.gpg
cat >"${D}/pve-enterprise.sources" <<'EOF'
Types: deb
URIs: https://enterprise.proxmox.com/debian/pve
Suites: trixie
Components: pve-enterprise
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF
cat >"${D}/ceph.sources" <<'EOF'
Types: deb
URIs: https://enterprise.proxmox.com/debian/ceph-squid
Suites: trixie
Components: enterprise
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF
printf 'deb https://enterprise.proxmox.com/debian/pve trixie pve-enterprise\n' >"${D}/pve-old.list"
mkdir -p /etc/pve/priv /root/.ssh /keys
# root's own key, which Proxmox makes at install and adds to the cluster's
# authorized_keys, so that the file is never empty.
ssh-keygen -q -t rsa -b 4096 -N '' -C "root@$(hostname)" -f /root/.ssh/id_rsa
cat /root/.ssh/id_rsa.pub >/etc/pve/priv/authorized_keys
ln -sf /etc/pve/priv/authorized_keys /root/.ssh/authorized_keys
ssh-keygen -q -t ed25519 -N '' -C admin@test -f /keys/admin

section "2. no key for root yet"
expect "trixie's OpenSSH 10.0 running before" test "$(dpkg-query -W -f='${Version}' openssh-server)" = "1:10.0p1-7+deb13u4"
out="$(apply)"; rc=$?
expect "exit 1" test "${rc}" -eq 1
expect "... saying why, and what to run" has "${out}" "ssh-copy-id root@<host>"
expect "... the host's own key not counted" has "${out}" "beside the host's own"
expect "... no policy written" test ! -e "${DROPIN}"
expect "the enterprise repository off" grep -qx 'Enabled: no' "${D}/pve-enterprise.sources"
expect "... and Ceph's" grep -qx 'Enabled: no' "${D}/ceph.sources"
expect "... and a .list's line commented out" grep -qx '# deb https://enterprise.proxmox.com/debian/pve trixie pve-enterprise' "${D}/pve-old.list"
expect "the no-subscription repository on" grep -qx 'Components: pve-no-subscription' "${D}/proxmox.sources"
expect "the backports and their pin" grep -qx 'Package: src:openssh' /etc/apt/preferences.d/selfhost-backports
have="$(dpkg-query -W -f='${Version}' openssh-server)"
echo "openssh-server ${have}"
expect "OpenSSH from the backports, 10.6 or later" dpkg --compare-versions "${have}" ge "1:10.6p2-1~bpo13+1"
expect "... and the client and sftp server with it" test "$(dpkg-query -W -f='${Version}\n' openssh-client openssh-sftp-server | sort -u | wc -l)" -eq 1
out="$(apt list --installed 2>/dev/null | grep 'trixie-backports')"
expect "nothing else from the backports" test -z "$(grep -v '^openssh-' <<<"${out}")"
expect "unattended-upgrades installed" dpkg-query -W unattended-upgrades
out="$(unattended-upgrade --dry-run --debug 2>&1 | grep 'Allowed origins')"
expect "... allowing the backports' OpenSSH" has "${out}" "origin=Debian Backports,codename=trixie-backports,label=Debian Backports"
expect "... and Debian's security suite" has "${out}" "label=Debian-Security"
expect "the post-quantum host key made" ssh-keygen -l -f /etc/ssh/ssh_host_mldsa44_ed25519_key.pub

section "3. with root's key"
cat /keys/admin.pub >>/etc/pve/priv/authorized_keys
out="$(apply)"; rc=$?
expect "exit 0" test "${rc}" -eq 0
expect "... the policy written" has "${out}" "SSH holds the estate's policy"
expect "... the post-quantum host key first" grep -qx 'HostKeyAlgorithms ssh-mldsa44-ed25519,ssh-ed25519,rsa-sha2-512,rsa-sha2-256' "${DROPIN}"
expect "... no compression" grep -qx 'Compression no' "${DROPIN}"
expect "... root by key alone" grep -qx 'PermitRootLogin prohibit-password' "${DROPIN}"
expect "sshd -t takes it" sshd -t
expect "sshd still up" up
awk '/known_hosts file takes them/{p=1; next} p && /^  ssh-/{print "[127.0.0.1]:22423", $1, $2}' <<<"${out}" >/tmp/known_hosts
expect "the host keys printed, post-quantum and Ed25519" test "$(wc -l </tmp/known_hosts)" -eq 2
out="$(login -o HostKeyAlgorithms=ssh-mldsa44-ed25519 -v)"
expect "root logs in, the host signing with ML-DSA-44 and Ed25519" has "${out}" "Server host key: ssh-mldsa44-ed25519"
expect "... over ML-KEM with X25519" has "${out}" "kex: algorithm: mlkem768x25519-sha256"
out="$(login -o HostKeyAlgorithms=ssh-ed25519 -o Compression=yes -v)"
expect "a client that asks for compression gets none" has "${out}" "compression: none"
out="$(login -o HostKeyAlgorithms=ecdsa-sha2-nistp256 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)"
expect "an ECDSA host key not offered" has "${out}" "no matching host key type found"
out="$(timeout 30 ssh -p 22423 -o BatchMode=yes -o PreferredAuthentications=password -o StrictHostKeyChecking=no \
       -o UserKnownHostsFile=/dev/null root@127.0.0.1 true 2>&1)"
expect "a password not offered" has "${out}" "Permission denied (publickey)"

section "4. again, and --check"
before="$(sums)"
out="$(apply)"; rc=$?
expect "exit 0" test "${rc}" -eq 0
expect "... nothing to change" has "${out}" "Nothing to change"
expect "... every file as it was" test "${before}" = "$(sums)"
out="$(apply -- --check)"; rc=$?
expect "--check: exit 0" test "${rc}" -eq 0
expect "... no FAIL" lacks "${out}" "FAIL"
expect "... the host able to start a VM" has "${out}" "OK    /dev/kvm is there, so the host can start a VM"
expect "... OpenSSH at its floor" has "${out}" "at or above 1:10.6p2-1~bpo13+1"
expect "... the kernel left to the machine, as this is a container" has "${out}" "NOTE  this host is a container, whose kernel is its machine's"
expect "... and no kernel settings written" test ! -e /etc/sysctl.d/zz-selfhost-hardening.conf
expect "... Wi-Fi and Bluetooth without a driver from each boot" has "${out}" "OK    Wi-Fi and Bluetooth get no driver from each boot"
expect "... the radios left to the machine" has "${out}" "NOTE  this host is a container, whose radios are its machine's"
expect "... as cfg80211 and bluetooth do not load" test "$(grep -v '^#' /etc/modprobe.d/selfhost-radios.conf | paste -sd '|')" = \
  "install cfg80211 /bin/false|install bluetooth /bin/false"
floor="$(awk '$1 == "backports" && $2 == "openssh-server" {sub(/^>=/, "", $3); print $3}' /tree/tools/host-packages.txt)"
expect "the script's floor is tools/host-packages.txt's" grep -qxF "SSH_FLOOR=\"${floor}\"" "${S}"

section "5. what --check names"
sed -i 's/^Enabled: no$/Enabled: yes/' "${D}/pve-enterprise.sources"
out="$(apply -- --check)"; rc=$?
expect "the enterprise repository back on: exit 1" test "${rc}" -eq 1
expect "... naming its file" has "${out}" "on in ${D}/pve-enterprise.sources"
out="$(apply)"
expect "... and the script turns it off again" grep -qx 'Enabled: no' "${D}/pve-enterprise.sources"
printf 'PasswordAuthentication yes\n' >/etc/ssh/sshd_config.d/0-early.conf
out="$(apply -- --check)"; rc=$?
expect "a file read first allowing passwords: exit 1" test "${rc}" -eq 1
expect "... naming the setting" has "${out}" "sshd -T does not say passwordauthentication no"
rm -f /etc/ssh/sshd_config.d/0-early.conf
cat /root/.ssh/id_rsa.pub >/etc/pve/priv/authorized_keys
out="$(apply -- --check)"; rc=$?
expect "root's key gone, the host's own left: exit 1" test "${rc}" -eq 1
expect "... saying nobody can log in" has "${out}" "nobody can log in over SSH"
cat /root/.ssh/id_rsa.pub /keys/admin.pub >/etc/pve/priv/authorized_keys
# The script with /dev/kvm and /proc/cpuinfo where this test makes them: AMD's
# processor, its SVM off in the firmware, so the kernel lists no svm flag.
kvm_apply() { sed -e 's#^KVM=/dev/kvm$#KVM=/fake/kvm/dev/kvm#' -e 's#^PROC=/proc$#PROC=/fake/kvm/proc#' "${S}" | bash -s -- "$@" 2>&1; }
mkdir -p /fake/kvm/proc /fake/kvm/dev
printf 'processor\t: 0\nvendor_id\t: AuthenticAMD\nflags\t\t: fpu sse2 svm_lock\n' >/fake/kvm/proc/cpuinfo
out="$(kvm_apply --check)"; rc=$?
expect "no /dev/kvm: exit 1" test "${rc}" -eq 1
expect "... naming the firmware's setting" has "${out}" \
  "FAIL  the host can start no VM: /fake/kvm/dev/kvm is missing, as SVM is off in the firmware. Turn on SVM Mode in its setup (docs/08-proxmox.md §2)"
out="$(kvm_apply)"; rc=$?
expect "... and a run says so as it ends, still exit 0" bash -c '[[ $1 -eq 0 && "$(tail -n 1 <<<"$2")" == "$3" ]]' _ "${rc}" "${out}" \
  "The host can start no VM yet: /fake/kvm/dev/kvm is missing, as SVM is off in the firmware. Turn on SVM Mode in its setup (docs/08-proxmox.md §2)."
mknod /fake/kvm/dev/kvm c 10 232
out="$(kvm_apply --check)"; rc=$?
expect "... once it is there, the check passes" bash -c '[[ $1 -eq 0 && "$2" == *"OK    /fake/kvm/dev/kvm is there"* ]]' _ "${rc}" "${out}"
rm -rf /fake/kvm

# vmbr0 as Proxmox's installer leaves it, not VLAN-aware, so a LAN VM's VLAN
# tag 1 puts it on vmbr0v1, tagged on the wire.
cp -p /etc/network/interfaces /tmp/interfaces.aware
sed -i '/bridge-vlan-aware\|bridge-vids/d' /etc/network/interfaces
cp -p /etc/network/interfaces /tmp/interfaces.fresh
echo 0 >"${NET}/vlan_filtering"
rm -f /tmp/ifreload.calls
out="$(apply -- --check)"; rc=$?
expect "vmbr0 not VLAN-aware: exit 1, naming it" bash -c '[[ $1 -eq 1 && "$2" == *"FAIL  vmbr0 is not VLAN-aware, so a LAN VM, given VLAN tag 1, sends its traffic tagged and reaches nothing"* ]]' \
  _ "${rc}" "${out}"
: >/etc/network/interfaces.new
out="$(apply)"; rc=$?
expect "... a run refused while the web UI holds changes not yet applied, nothing changed" bash -c '[[ $1 -eq 1 &&
  "$2" == *"The web UI holds network changes not yet applied, in /etc/network/interfaces.new"* && "$2" == *"Nothing was changed."* ]] &&
  cmp -s /etc/network/interfaces /tmp/interfaces.fresh && [[ ! -e /tmp/ifreload.calls ]]' _ "${rc}" "${out}"
rm -f /etc/network/interfaces.new
sed -i 's/vmbr0/vmbr9/g' /etc/network/interfaces
out="$(apply)"; rc=$?
expect "... refused where no stanza names vmbr0" bash -c '[[ $1 -eq 1 && "$2" == *"/etc/network/interfaces has no stanza for vmbr0"* &&
  ! -e /tmp/ifreload.calls ]]' _ "${rc}" "${out}"
cp -p /tmp/interfaces.fresh /etc/network/interfaces
touch /run/ifreload-fails
out="$(apply)"; rc=$?
expect "... an ifreload that fails: exit 1, the file put back as it was" bash -c '[[ $1 -eq 1 &&
  "$2" == *"ifreload -a did not make vmbr0 VLAN-aware, so /etc/network/interfaces is as it was. What it said:"* &&
  "$2" == *"returned 255"* ]] && cmp -s /etc/network/interfaces /tmp/interfaces.fresh && [[ "$(cat "$3/vlan_filtering")" == 0 ]]' \
  _ "${rc}" "${out}" "${NET}"
rm -f /run/ifreload-fails /tmp/ifreload.calls
out="$(apply)"; rc=$?
expect "... made VLAN-aware, as the web UI's tick writes it, and reloaded once" bash -c '[[ $1 -eq 0 &&
  "$2" == *"vmbr0 is VLAN-aware now, so each LAN VM'"'"'s VLAN tag 1 keeps it on the LAN, untagged on the wire."* ]] &&
  cmp -s /etc/network/interfaces /tmp/interfaces.aware && [[ "$(cat "$3/vlan_filtering")" == 1 && "$(cat /tmp/ifreload.calls)" == "ifreload -a" ]]' \
  _ "${rc}" "${out}" "${NET}"
rm -f /tmp/ifreload.calls
out="$(apply)"; rc=$?
expect "... a second run leaves it, with no reload" bash -c '[[ $1 -eq 0 && ! -e /tmp/ifreload.calls ]]' _ "${rc}" "${out}"
out="$(apply -- --check)"; rc=$?
expect "... and the check passes" bash -c '[[ $1 -eq 0 && "$2" == *"OK    vmbr0 is VLAN-aware, so each LAN VM'"'"'s VLAN tag 1 keeps it on the LAN"* ]]' _ "${rc}" "${out}"
mkdir -p /etc/pve/qemu-server /etc/pve/lxc
printf 'net0: virtio=BC:24:11:00:00:01,bridge=vmbr0,tag=1\n' >/etc/pve/qemu-server/100.conf
printf 'net0: virtio=BC:24:11:00:00:02,bridge=vmbr0,tag=1\nnet1: virtio=BC:24:11:00:00:03,bridge=vmbr0\n[old]\nnet0: virtio=BC:24:11:00:00:02,bridge=vmbr0\n' >/etc/pve/qemu-server/101.conf
printf 'net0: name=eth0,bridge=vmbr0,ip=dhcp\n' >/etc/pve/lxc/102.conf
out="$(apply -- --check)"; rc=$?
expect "a VM's second port and a container without a VLAN tag: exit 1, each named with its command" bash -c '[[ $1 -eq 1 &&
  "$2" == *"FAIL  guest 101'"'"'s net1 on vmbr0 has no VLAN tag"*"qm set 101 --net1"* && "$2" == *"FAIL  guest 102'"'"'s net0"*"pct set 102 --net0"* ]]' _ "${rc}" "${out}"
expect "... and no tagged port, nor a snapshot's" bash -c '[[ "$1" != *"guest 100"* && "$1" != *"101'"'"'s net0"* ]]' _ "${out}"
rm -f /etc/pve/qemu-server/100.conf /etc/pve/qemu-server/101.conf /etc/pve/lxc/102.conf
sed -i 's/bridge-vlan-aware yes/bridge-vlan-aware no/' /etc/network/interfaces
out="$(apply -- --check)"; rc=$?
expect "VLAN-aware until the next boot alone: exit 1, naming the file" bash -c '[[ $1 -eq 1 &&
  "$2" == *"FAIL  vmbr0 is VLAN-aware until the next boot alone, as /etc/network/interfaces does not say so"* ]]' _ "${rc}" "${out}"
out="$(apply)"; rc=$?
expect "... a run sets its no to yes in place, bridge-vids kept" bash -c '[[ $1 -eq 0 ]] && cmp -s /etc/network/interfaces /tmp/interfaces.aware' \
  _ "${rc}" "${out}"
rm -f /tmp/ifreload.calls

section "6. a policy sshd -t refuses"
cp -p "${DROPIN}" /tmp/policy.before
printf 'MaxAuthTries 6\n' >>"${DROPIN}"
printf 'NoSuchOption yes\n' >/etc/ssh/sshd_config.d/zz-bad.conf
out="$(apply)"; rc=$?
expect "exit 1" test "${rc}" -eq 1
expect "... saying sshd -t refused it" has "${out}" "sshd -t refused the policy"
expect "... and the earlier policy back" grep -qx 'MaxAuthTries 6' "${DROPIN}"
rm -f /etc/ssh/sshd_config.d/zz-bad.conf
out="$(apply)"; rc=$?
expect "with the bad file gone: exit 0" test "${rc}" -eq 0
expect "... the policy as before the fault" cmp -s "${DROPIN}" /tmp/policy.before
out="$(login -o HostKeyAlgorithms=ssh-mldsa44-ed25519)"
expect "... and root logs in" test -z "${out}"

section "7. update notices and ALERT_URL"
# What the earlier runs left: the notice on, and no target to ALERT_URL.
expect "the daily update job's notice on" grep -qx 'notify: package-updates=always' /etc/pve/datacenter.cfg
out="$(apply -- --check)"
expect "--check notes the missing target" has "${out}" "NOTE  no target sends Proxmox's notifications to ALERT_URL"
printf 'keyboard: en-us\nnotify: package-updates=never,fencing=always\n' >/etc/pve/datacenter.cfg
out="$(apply -- --check)"; rc=$?
expect "the notice off again: exit 1" test "${rc}" -eq 1
expect "... naming the line" has "${out}" "does not say package-updates=always"
# The operator's own target and matcher, which the script must keep.
cat >/etc/pve/notifications.cfg <<'EOF'
gotify: phone
	server https://gotify.example

matcher: default-matcher
	comment Route all notifications to mail-to-root
	mode all
	target mail-to-root
EOF
printf 'gotify: phone\n\ttoken dG9rZW4=\n' >/etc/pve/priv/notifications.cfg
url='https://ntfy.example/topic-'"$(head -c 12 /dev/urandom | base64 | tr -d '/+=')"'?auth=x'
# As the admin machine sends it: the URL ahead of the script, on stdin.
with_url() { { printf 'ALERT_URL=%q\n' "$1"; cat "${S}"; } | bash -s "${@:2}" 2>&1; }
out="$(with_url 'http://ntfy.example/topic')"; rc=$?
expect "an ALERT_URL over http: exit 1" test "${rc}" -eq 1
expect "... saying why" has "${out}" "the form Proxmox's webhook takes"
expect "... nothing changed" grep -qx 'notify: package-updates=never,fencing=always' /etc/pve/datacenter.cfg
out="$(with_url "${url}")"; rc=$?
expect "with ALERT_URL: exit 0" test "${rc}" -eq 0
expect "... the notice on, the line's other key kept" grep -qx 'notify: fencing=always,package-updates=always' /etc/pve/datacenter.cfg
expect "... and the file's other lines" grep -qx 'keyboard: en-us' /etc/pve/datacenter.cfg
expect "... the webhook to the URL's host, the path a secret" grep -qxF $'\turl https://ntfy.example/{{ secrets.path }}' /etc/pve/notifications.cfg
expect "... the URL's path nowhere in the public file" lacks "$(cat /etc/pve/notifications.cfg)" "topic-"
secret="$(awk '/^webhook: selfhost-alert$/{p=1; next} p && /secret name=path,value=/{sub(/.*value=/, ""); print; exit}' /etc/pve/priv/notifications.cfg)"
expect "... the secret the path and query, in base64" test "$(base64 -d <<<"${secret}")" = "${url#https://ntfy.example/}"
expect "... the title and message as the body and header" test "$(grep -c 'e3sgbWVzc2FnZSB9fQ==\|name=Title,value=e3sgdGl0bGUgfX0=' /etc/pve/notifications.cfg)" -eq 2
expect "... a matcher with no rules, to the target" test "$(awk '/^matcher: selfhost-alert-every$/{p=1; next} /^$/{p=0} p' /etc/pve/notifications.cfg | tr -d '\t' | paste -sd '|')" = "comment Written by gateway/scripts/proxmox-host.sh: every notification to ALERT_URL|mode all|target selfhost-alert"
expect "... the operator's target and matcher kept" test "$(grep -c $'^gotify: phone$\\|^matcher: default-matcher$\\|^\ttarget mail-to-root$' /etc/pve/notifications.cfg)" -eq 3
expect "... and the operator's secret" grep -qxF $'\ttoken dG9rZW4=' /etc/pve/priv/notifications.cfg
before="$(sha256sum /etc/pve/datacenter.cfg /etc/pve/notifications.cfg /etc/pve/priv/notifications.cfg)"
out="$(with_url "${url}")"; rc=$?
expect "again: nothing to change" has "${out}" "Nothing to change"
expect "... each file as it was" test "${before}" = "$(sha256sum /etc/pve/datacenter.cfg /etc/pve/notifications.cfg /etc/pve/priv/notifications.cfg)"
out="$(apply)"; rc=$?
expect "without ALERT_URL: exit 0" test "${rc}" -eq 0
expect "... the target kept" grep -qx 'webhook: selfhost-alert' /etc/pve/notifications.cfg
out="$(apply -- --check)"; rc=$?
expect "--check: exit 0" test "${rc}" -eq 0
expect "... the target found" has "${out}" "OK    every notification goes to the webhook target selfhost-alert"
out="$(with_url "${url}" -- --check)"; rc=$?
expect "--check with the URL: exit 0, compared to it" has "${out}" "OK    every notification goes to ALERT_URL"
out="$(with_url 'https://ntfy.example/another' -- --check)"; rc=$?
expect "--check with another URL: exit 1" test "${rc}" -eq 1
out="$(with_url 'https://ntfy.example/another')"
expect "a new URL replaces the secret" test "$(base64 -d <<<"$(sed -n 's/.*secret name=path,value=//p' /etc/pve/priv/notifications.cfg)")" = another
expect "... one target and one matcher still" test "$(grep -c '^webhook: selfhost-alert$\|^matcher: selfhost-alert-every$' /etc/pve/notifications.cfg)" -eq 2
expect "... and no Authorization header, with no user part" lacks "$(cat /etc/pve/notifications.cfg)" "name=Authorization"
# The Pi's own ntfy, as make ntfy writes ALERT_URL: the user part goes into a
# Basic header made from a secret, and nowhere in the public file.
pw="$(head -c 18 /dev/urandom | base64 | tr -d '/+=')"
out="$(with_url "https://estate:${pw}@ntfy.home.fixture.test/alerts")"; rc=$?
expect "a URL with a user part: exit 0" test "${rc}" -eq 0
expect "... the webhook to its host alone" grep -qxF $'\turl https://ntfy.home.fixture.test/{{ secrets.path }}' /etc/pve/notifications.cfg
expect "... a Basic header from the secret auth" grep -qxF $'\theader name=Authorization,value='"$(printf '%s' 'Basic {{ secrets.auth }}' | base64 -w0)" /etc/pve/notifications.cfg
expect "... the password nowhere in the public file" lacks "$(cat /etc/pve/notifications.cfg)" "${pw}"
auth="$(sed -n 's/.*secret name=auth,value=//p' /etc/pve/priv/notifications.cfg)"
expect "... the secret auth estate and the password, as Basic sends them" test "$(base64 -d <<<"$(base64 -d <<<"${auth}")")" = "estate:${pw}"
expect "... the path the topic" test "$(base64 -d <<<"$(sed -n 's/.*secret name=path,value=//p' /etc/pve/priv/notifications.cfg)")" = alerts
out="$(with_url "https://estate:${pw}@ntfy.home.fixture.test/alerts" -- --check)"; rc=$?
expect "--check with it: exit 0, compared to it" has "${out}" "OK    every notification goes to ALERT_URL"
out="$(with_url 'https://ntfy.example/another')"
expect "back to no user part: the header and the secret gone" test "$(grep -c 'name=Authorization' /etc/pve/notifications.cfg; grep -c 'name=auth,' /etc/pve/priv/notifications.cfg)" = $'0\n0'

section "8. over SSH, as the guide sends it"
remote() {
  timeout 120 ssh -p 22423 -i /keys/admin -o IdentitiesOnly=yes -o BatchMode=yes -o UserKnownHostsFile=/tmp/known_hosts \
    -o StrictHostKeyChecking=yes root@127.0.0.1 bash -s "$@" 2>&1
}
out="$(remote <"${S}")"; rc=$?
expect "ssh root@ bash -s: exit 0, with the steps by hand that hold ssh to the post-quantum key" bash -c '[[ $1 -eq 0 &&
  "$2" == *"  HostKeyAlgorithms ssh-mldsa44-ed25519"* && "$2" == *"From the Pi'"'"'s gateway/, make proxmox-host does both"* ]]' _ "${rc}" "${out}"
out="$(remote -- --check <"${S}")"; rc=$?
expect "ssh root@ bash -s -- --check: exit 0" test "${rc}" -eq 0
expect "... every check run" has "${out}" "OK    SSH holds the estate's policy (sshd -T)"
expect "... the node's address read" has "${out}" "is 192.168.0.10, the address Proxmox serves on"
out="$({ printf 'ALERT_URL=%q\n' 'https://ntfy.example/another'; cat "${S}"; } | remote -- --check)"; rc=$?
expect "ALERT_URL ahead of the script on the same stdin: exit 0" test "${rc}" -eq 0
expect "... compared to it" has "${out}" "OK    every notification goes to ALERT_URL"

section "9. make proxmox-host and setup's steps, from the Pi's checkout"
# The Pi's operator, op, with a key root takes and the host's Ed25519 key
# alone in known_hosts, hashed, as a first login over trixie's OpenSSH leaves
# it. op's ~/.ssh/config reaches this sshd on its port and holds a line for
# every host. The checkout is the gateway's directory with tools/ beside it,
# and a .env of the test's, its ALERT_URL the one section 7 left on the host.
OH=/home/op
G=/tmp/gw
HOLD="${OH}/.ssh/config.d/selfhost-proxmox.conf"
url_now='https://ntfy.example/another'
useradd -m -s /bin/bash op
runuser -u op -- ssh-keygen -q -t ed25519 -N '' -C op@pi -f "${OH}/.ssh/id_ed25519"
cp -p /etc/pve/priv/authorized_keys /tmp/authorized_keys.before
cat "${OH}/.ssh/id_ed25519.pub" >>/etc/pve/priv/authorized_keys
cp -a /tree/gateway "${G}"
cp "${S}" "${G}/scripts/proxmox-host.sh"
cp -a /tree/tools /tmp/tools
printf 'PROXMOX_HOST=127.0.0.1\nALERT_URL=%s\n' "${url_now}" >"${G}/.env"
chown -R op "${G}" /tmp/tools
printf 'ServerAliveInterval 42\nHost 127.0.0.1\n    Port 22423\n' >"${OH}/.ssh/config"
chmod 0644 "${OH}/.ssh/config"
ed_only() {
  printf '[127.0.0.1]:22423 %s\n' "$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)" >"${OH}/.ssh/known_hosts"
  ssh-keygen -q -H -f "${OH}/.ssh/known_hosts" >/dev/null 2>&1
  rm -f "${OH}/.ssh/known_hosts.old"
  chown op "${OH}/.ssh/known_hosts"
}
ed_only
chown op "${OH}/.ssh/config"
as_op() { runuser -u op -- env HOME="${OH}" "$@" 2>&1; }
# make proxmox-host as op, with the assignments before -- in its environment.
# make exits 2 whenever its recipe fails, so this returns the recipe's own
# status, as make names it.
pi_env() {
  local e=() o r
  while [[ "$1" != -- ]]; do e+=("$1"); shift; done
  shift
  o="$(as_op env "${e[@]}" timeout 600 make -s --no-print-directory -C "${G}" proxmox-host "$@")"; r=$?
  printf '%s\n' "${o}"
  if (( r == 2 )) && [[ "${o}" =~ proxmox-host\]\ Error\ ([0-9]+)$ ]]; then return "${BASH_REMATCH[1]}"; fi
  return "${r}"
}
pi() { pi_env -- "$@"; }
pq_line() { ssh-keygen -F '[127.0.0.1]:22423' -f "${OH}/.ssh/known_hosts" | grep -c " ssh-mldsa44-ed25519 $(cut -d' ' -f2 /etc/ssh/ssh_host_mldsa44_ed25519_key.pub)"; }
own_config="$(cat "${OH}/.ssh/config")"
out="$(pi)"; rc=$?
expect "make proxmox-host: exit 0" test "${rc}" -eq 0
expect "... the script run on the host, with nothing to change" has "${out}" "Nothing to change"
expect "... the host's keys shown, and none of the steps by hand the run takes itself" bash -c '[[ "$1" == *"  ssh-mldsa44-ed25519 "* &&
  "$1" != *"For ssh to take the post-quantum one alone"* && "$1" != *"make proxmox-host does both"* ]]' _ "${out}"
expect "... the account held, saying so" has "${out}" "This account's ssh now takes 127.0.0.1's post-quantum host key alone"
expect "... the key the run printed in known_hosts once" test "$(pq_line)" -eq 1
expect "... hashed, as Debian's ssh hashes" bash -c 'ssh-keygen -F "[127.0.0.1]:22423" -f "$1" | grep -q "^|1|.* ssh-mldsa44-ed25519 "' _ "${OH}/.ssh/known_hosts"
expect "... ~/.ssh/config's first line the include" test "$(head -n 1 "${OH}/.ssh/config")" = "Include config.d/selfhost-proxmox.conf"
expect "... and the rest as the account had it, at its mode" bash -c '[[ "$(tail -n +2 "$1")" == "$2" && "$(stat -c %a "$1")" == 644 ]]' _ "${OH}/.ssh/config" "${own_config}"
expect "... the hold the account's alone" test "$(stat -c '%a %U' "${HOLD}")" = "600 op"
g="$(as_op ssh -G 127.0.0.1)"
expect "ssh takes the post-quantum host key alone from the host" grep -qx 'hostkeyalgorithms ssh-mldsa44-ed25519' <<<"${g}"
expect "... at the port the account's own line gives" grep -qx 'port 22423' <<<"${g}"
g="$(as_op ssh -G other.test)"
expect "... and any other host as before, the line for all of them still theirs" bash -c 'grep -qx "serveraliveinterval 42" <<<"$1" &&
  ! grep -qx "hostkeyalgorithms ssh-mldsa44-ed25519" <<<"$1"' _ "${g}"
out="$(as_op ssh -v -n -o BatchMode=yes root@127.0.0.1 true)"
expect "a login as op: the host signs with ML-DSA-44 and Ed25519" has "${out}" "Server host key: ssh-mldsa44-ed25519"
op_sums() { sha256sum "${OH}/.ssh/config" "${HOLD}"; pq_line; }
before="$(op_sums)"
out="$(pi)"; rc=$?
expect "again: exit 0, a fresh login passing" bash -c '[[ $1 -eq 0 && "$2" == *"and a fresh login on it passed."* ]]' _ "${rc}" "${out}"
expect "... nothing of op's changed" test "${before}" = "$(op_sums)"

# The host's own CA, made as Proxmox makes one, and its web UI, which shows a
# certificate of the CA and for the address given.
authority() {
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=Proxmox Virtual Environment/OU=$1/O=PVE Cluster Manager CA" \
    -addext keyUsage=critical,keyCertSign,cRLSign -keyout "/tmp/$1.key" -out "/tmp/$1.pem" 2>/dev/null
}
web=""
web_ui() {
  [[ -z "${web}" ]] || { kill "${web}"; wait "${web}" 2>/dev/null; }
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=pve.home.arpa -addext basicConstraints=critical,CA:FALSE \
    -addext "subjectAltName=IP:$2" -CA "/tmp/$1.pem" -CAkey "/tmp/$1.key" -keyout /tmp/web.key -out /tmp/web.pem 2>/dev/null
  openssl s_server -accept 127.0.0.1:8006 -cert /tmp/web.pem -key /tmp/web.key -www >/dev/null 2>&1 &
  web=$!
  timeout 20 bash -c 'until (exec 3<>/dev/tcp/127.0.0.1/8006) 2>/dev/null; do sleep 0.2; done'
}
kept="so PROXMOX_CA in .env stays as it was"
expect "with nothing on 8006, no CA kept, saying so" bash -c '[[ "$1" == *"(nothing answered, or the host keeps no CA)"*"$2"* ]] &&
  ! grep -q "^PROXMOX_CA=" "$3"' _ "${out}" "${kept}" "${G}/.env"
authority host
authority other
cp /tmp/host.pem /etc/pve/pve-root-ca.pem
web_ui host 192.0.2.10
out="$(pi)"; rc=$?
expect "a web UI whose certificate names another address: exit 0, no CA kept" bash -c '[[ $1 -eq 0 && "$2" == *"(IP address mismatch)"*"$3"* ]]' _ "${rc}" "${out}" "${kept}"
web_ui other 127.0.0.1
out="$(pi)"
expect "one of another CA: none kept" bash -c '[[ "$1" == *"(unable to get local issuer certificate)"*"$2"* ]]' _ "${out}" "${kept}"
web_ui host 127.0.0.1
chmod 0600 "${G}/.env"
out="$(pi)"; rc=$?
expect "the host's own, for its address: exit 0, its CA in .env, to be read by make reload" bash -c '[[ $1 -eq 0 &&
  "$2" == *"The host'"'"'s own CA is in .env as PROXMOX_CA: from the next make reload"* && "$(stat -c "%a %U" "$3")" == "600 op" ]] &&
  cmp -s <(sed -n "s/^PROXMOX_CA=//p" "$3" | base64 -d) <(openssl x509 -in /tmp/host.pem -outform DER)' _ "${rc}" "${out}" "${G}/.env"
out="$(pi)"
expect "again: no word of it" lacks "${out}" "PROXMOX_CA"
kill "${web}"

out="$(pi CHECK=1)"; rc=$?
expect "CHECK=1: exit 0" test "${rc}" -eq 0
expect "... the host compared to .env's ALERT_URL" has "${out}" "OK    every notification goes to ALERT_URL"
expect "... and op noted as held" has "${out}" "OK    this account's ssh takes 127.0.0.1's post-quantum host key alone"
sed -i 's#^ALERT_URL=.*#ALERT_URL=https://ntfy.example/elsewhere#' "${G}/.env"
out="$(pi ARGS=--check)"; rc=$?
expect "ARGS=--check with another ALERT_URL in .env: exit 1, the host comparing to it" bash -c '[[ $1 -eq 1 &&
  "$2" == *"FAIL  the target selfhost-alert or the matcher selfhost-alert-every is not as this script writes it for this ALERT_URL"* ]]' _ "${rc}" "${out}"
sed -i "s#^ALERT_URL=.*#ALERT_URL=${url_now}#" "${G}/.env"
out="$(pi ARGS='--check --bogus')"; rc=$?
expect "ARGS the script does not take: exit 2, its usage shown" bash -c '[[ $1 -eq 2 && "$2" == *"usage: proxmox-host.sh"* ]]' _ "${rc}" "${out}"
expect "... and no word of the account" lacks "${out}" "this account's ssh"
out="$(pi_env ARGS=--bogus -- CHECK=1)"; rc=$?
expect "an ARGS from the environment, not the command line: not taken" test "${rc}" -eq 0
sed -i 's#^ALERT_URL=.*#ALERT_URL=#' "${G}/.env"
out="$(pi CHECK=1)"; rc=$?
expect "ALERT_URL empty in .env: exit 0, saying none goes, and make ntfy" bash -c '[[ $1 -eq 0 &&
  "$2" == *"ALERT_URL is empty in .env, so the run sends the host none. make ntfy points it at the Pi'"'"'s ntfy"* ]]' _ "${rc}" "${out}"
expect "... the host's target kept and found" has "${out}" "OK    every notification goes to the webhook target selfhost-alert"
sed -i "s#^ALERT_URL=.*#ALERT_URL=${url_now}#" "${G}/.env"

# A host that offers Ed25519 alone, as one posing as it would: refused once
# held, and taken by the caret's order, which only puts the other first.
cp -p "${DROPIN}" /tmp/dropin.before
sed -i 's/^HostKeyAlgorithms .*/HostKeyAlgorithms ssh-ed25519/' "${DROPIN}"
systemctl reload ssh
out="$(as_op ssh -n -o BatchMode=yes root@127.0.0.1 true)"
expect "a host offering Ed25519 alone: op refuses it" has "${out}" "no matching host key type found. Their offer: ssh-ed25519"
out="$(pi)"; rc=$?
expect "... and make proxmox-host stops at ssh, naming the hold" bash -c '[[ $1 -eq 255 &&
  "$2" == *"root@127.0.0.1 offers a host key this account does not take"* &&
  "$2" == *"this account refuses it unless it offers its post-quantum host key, which a reinstalled host lacks"* ]]' _ "${rc}" "${out}"
{ printf '[127.0.0.1]:22423 %s\n' "$(cut -d' ' -f1,2 /etc/ssh/ssh_host_mldsa44_ed25519_key.pub)"
  printf '[127.0.0.1]:22423 %s\n' "$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)"; } >/tmp/both_known
out="$(as_op ssh -v -n -o BatchMode=yes -o UserKnownHostsFile=/tmp/both_known -o HostKeyAlgorithms=^ssh-mldsa44-ed25519 root@127.0.0.1 true)"
expect "... where ^ssh-mldsa44-ed25519 would take it, on Ed25519" has "${out}" "Server host key: ssh-ed25519"
cp -p /tmp/dropin.before "${DROPIN}"
systemctl reload ssh

# A fresh login that fails, by a stand-in for ssh: the hold put back as it
# was, here a hold by hand with the caret, which a run then replaces.
mkdir -p /tmp/sshfail /tmp/oldssh
cat >/tmp/sshfail/ssh <<'STUB'
#!/bin/bash
if [[ "${*: -1}" == true ]]; then echo "root@127.0.0.1: Permission denied (publickey)." >&2; exit 255; fi
exec /usr/bin/ssh "$@"
STUB
cat >/tmp/oldssh/ssh <<'STUB'
#!/bin/bash
case "$1" in
  -Q) /usr/bin/ssh "$@" | grep -vx 'ssh-mldsa44-ed25519' ;;
  -V) echo "OpenSSH_10.0p2 Debian-7, OpenSSL 3.5.1 1 Jul 2025" >&2 ;;
  *) exec /usr/bin/ssh "$@" ;;
esac
STUB
chmod 0755 /tmp/sshfail/ssh /tmp/oldssh/ssh
printf 'Host 127.0.0.1\n    HostKeyAlgorithms ^ssh-mldsa44-ed25519\n' >"${HOLD}"
caret="$(sha256sum <"${HOLD}")"
out="$(pi_env PATH="/tmp/sshfail:${PATH}" --)"; rc=$?
expect "a fresh login that fails: exit 1" test "${rc}" -eq 1
expect "... saying so, with what ssh said" bash -c 'grep -qxF "A fresh login to root@127.0.0.1 on its post-quantum host key alone failed. ssh said:" <<<"$1" &&
  grep -qxF "  root@127.0.0.1: Permission denied (publickey)." <<<"$1"' _ "${out}"
expect "... the hold put back as it was" bash -c '[[ "$(sha256sum <"$1")" == "$2" && "$3" == *"$1 is as it was."* ]]' _ "${HOLD}" "${caret}" "${out}"
out="$(pi)"; rc=$?
expect "then a run: exit 0, the caret's hold replaced" bash -c '[[ $1 -eq 0 && "$(tail -n 1 "$2")" == "    HostKeyAlgorithms ssh-mldsa44-ed25519" ]]' _ "${rc}" "${HOLD}"
rm -f "${HOLD}"
out="$(pi_env PATH="/tmp/oldssh:${PATH}" --)"; rc=$?
expect "a client before OpenSSH 10.6: exit 1, naming its version and make packages" bash -c '[[ $1 -eq 1 &&
  "$2" == *"This machine'"'"'s OpenSSH_10.0p2 cannot check a post-quantum host key"* && "$2" == *"make packages brings OpenSSH here to 10.6"* ]]' _ "${rc}" "${out}"
expect "... and no hold written" test ! -e "${HOLD}"

# A post-quantum key the host no longer offers, kept as ssh keeps it without
# UpdateHostKeys: refused, with nothing of op's changed.
ssh-keygen -q -t mldsa44-ed25519 -N '' -f /tmp/stale
ed_only
printf '[127.0.0.1]:22423 %s\n' "$(cut -d' ' -f1,2 /tmp/stale.pub)" >>"${OH}/.ssh/known_hosts"
printf '    UpdateHostKeys no\n' >>"${OH}/.ssh/config"
before="$(sha256sum "${OH}/.ssh/known_hosts")"
out="$(pi)"; rc=$?
expect "another post-quantum key known for the host: exit 1, saying what to do" bash -c '[[ $1 -eq 1 &&
  "$2" == *"holds another post-quantum host key for [127.0.0.1]:22423, which the host no longer offers"* &&
  "$2" == *"ssh-keygen -R '"'"'[127.0.0.1]:22423'"'"' and run this again."* ]]' _ "${rc}" "${out}"
expect "... known_hosts as it was, and no hold" bash -c '[[ "$(sha256sum "$1")" == "$2" && ! -e "$3" ]]' _ "${OH}/.ssh/known_hosts" "${before}" "${HOLD}"
sed -i '/UpdateHostKeys no/d' "${OH}/.ssh/config"
ed_only
out="$(pi)"; rc=$?
expect "from Ed25519 alone again: exit 0, held" bash -c '[[ $1 -eq 0 && "$2" == *"now takes 127.0.0.1'"'"'s post-quantum host key alone"* ]]' _ "${rc}" "${out}"
mv "${G}/.env" "${G}/.env.off"
out="$(pi)"; rc=$?
expect "no .env: exit 1, saying so" bash -c '[[ $1 -eq 1 && "$2" == *"Missing /tmp/gw/.env: copy .env.example"* ]]' _ "${rc}" "${out}"
printf 'PROXMOX_HOST=\n' >"${G}/.env"
chown op "${G}/.env"
out="$(pi)"; rc=$?
expect "PROXMOX_HOST empty: exit 1, saying so" bash -c '[[ $1 -eq 1 && "$2" == *"PROXMOX_HOST is empty in .env"* ]]' _ "${rc}" "${out}"
mv "${G}/.env.off" "${G}/.env"

# script gives a run a terminal, fed the answers given, and timeout ends a
# run left waiting for another.
on_tty() {
  local answers="$1" o r
  shift
  o="$(printf '%b' "${answers}" | as_op timeout 120 script -qec "cd ${G} && $*" /dev/null)"; r=$?
  printf '%s\n' "${o//$'\r'/}"
  return "${r}"
}

# A run that says a restart is due, as one handing the card over does: the
# host restarted where the operator says so, waited for until it answers on
# a new boot, then checked. The boot ID is /run/fake-boot-id's here, which
# the stand-in systemctl renews.
cat /proc/sys/kernel/random/uuid >/run/fake-boot-id
sed -i 's#^BOOT_ID=.*#BOOT_ID=/run/fake-boot-id#' "${G}/scripts/proxmox-ssh.sh"
sed -i 's#^(( changed )) || echo "Nothing to change: the host is as this script leaves it."$#&\n[[ "${FROM_PI:-}" != 1 ]] || echo "Restart due: the test'"'"'s card goes to vfio-pci from the host'"'"'s next boot."#' \
  "${G}/scripts/proxmox-host.sh"
boot() { cat /run/fake-boot-id; }
b="$(boot)"
out="$(pi)"; rc=$?
expect "a run that says a restart is due, off a terminal: exit 0, the host left running, naming REBOOT=1" bash -c '[[ $1 -eq 0 &&
  "$2" == *"Restart due: the test'"'"'s card"* && "$2" == *"make proxmox-host REBOOT=1 restarts the host, waits for it and checks it."* &&
  "$3" == "$4" ]]' _ "${rc}" "${out}" "${b}" "$(boot)"
out="$(on_tty 'n\n' make -s --no-print-directory proxmox-host)"; rc=$?
expect "... on a terminal, answered n: asked, exit 0, the host left running" bash -c '[[ $1 -eq 0 &&
  "$2" == *"The host restarts for this: the test'"'"'s card goes to vfio-pci"* && "$2" == *"Restart it now, and check it once it is back? [Y/n]"* &&
  "$3" == "$4" ]]' _ "${rc}" "${out}" "${b}" "$(boot)"
out="$(on_tty '\n' make -s --no-print-directory proxmox-host)"; rc=$?
expect "... answered with Enter: exit 0, restarted, waited for on a new boot, then checked" bash -c '[[ $1 -eq 0 &&
  "$2" == *"Restarting 127.0.0.1."* && "$2" == *"127.0.0.1 answers again, on a new boot"* &&
  "$2" == *"OK    SSH holds the estate'"'"'s policy (sshd -T)"* && "$3" != "$4" ]]' _ "${rc}" "${out}" "${b}" "$(boot)"
b="$(boot)"
out="$(pi_env PROXMOX_RESTART=yes --)"; rc=$?
expect "... PROXMOX_RESTART=yes off a terminal: restarted without a question, then checked" bash -c '[[ $1 -eq 0 &&
  "$2" != *"[Y/n]"* && "$2" == *"answers again, on a new boot"* && "$2" == *"OK    SSH holds"* && "$3" != "$4" ]]' _ "${rc}" "${out}" "${b}" "$(boot)"
cp -p "${S}" "${G}/scripts/proxmox-host.sh"
b="$(boot)"
out="$(pi REBOOT=1)"; rc=$?
expect "REBOOT=1: exit 0, restarted with no run, then checked" bash -c '[[ $1 -eq 0 && "$2" != *"Nothing to change"* &&
  "$2" == *"answers again, on a new boot"* && "$2" == *"OK    SSH holds"* && "$3" != "$4" ]]' _ "${rc}" "${out}" "${b}" "$(boot)"
b="$(boot)"
out="$(pi_env REBOOT=1 -- CHECK=1)"; rc=$?
expect "... REBOOT=1 from the environment, not the command line: no restart" bash -c '[[ $1 -eq 0 && "$2" != *"Restarting"* && "$3" == "$4" ]]' _ "${rc}" "${out}" "${b}" "$(boot)"
out="$(pi REBOOT=1 ARGS=--check)"; rc=$?
expect "... REBOOT=1 with ARGS: exit 2, saying it takes no other option" bash -c '[[ $1 -eq 2 && "$2" == *"--reboot, REBOOT=1, takes no other option"* ]]' _ "${rc}" "${out}"
touch /run/refuse-reboot
b="$(boot)"
out="$(pi REBOOT=1)"; rc=$?
expect "... a restart the host refuses: exit 1 at once, with systemctl's words" bash -c '[[ $1 -eq 1 &&
  "$2" == *"root@127.0.0.1 refused the restart, so it runs as it was. systemctl said:"* && "$2" == *"Operation inhibited"* &&
  "$3" == "$4" ]]' _ "${rc}" "${out}" "${b}" "$(boot)"
rm -f /run/refuse-reboot
sed -i 's#^RESTART_WAIT=.*#RESTART_WAIT=12#' "${G}/scripts/proxmox-ssh.sh"
touch /run/no-return
out="$(pi REBOOT=1)"; rc=$?
expect "... a host that does not come back: exit 1, saying where to look" bash -c '[[ $1 -eq 1 &&
  "$2" == *"127.0.0.1 has not answered on a new boot since the restart. Check its power light"* ]]' _ "${rc}" "${out}"
down() { ! up; }
expect "... and sshd stayed down" down
out="$(pi CHECK=1)"; rc=$?
expect "a host that does not answer at all: exit 255, saying it is off, starting or asleep, and no word of the hold" bash -c '[[ $1 -eq 255 &&
  "$2" == *"root@127.0.0.1 does not answer SSH: it is off, starting, restarting or asleep in its quiet hours"* && "$2" != *"which a reinstalled host lacks"* ]]' \
  _ "${rc}" "${out}"
rm -f /run/no-return
/usr/sbin/sshd
sed -i 's#^RESTART_WAIT=.*#RESTART_WAIT=900#' "${G}/scripts/proxmox-ssh.sh"
sed -i 's#^failed=0$#&\n[[ ! -e /run/drop-mid-run ]] || { echo "Partway."; sleep 1; kill -9 "${PPID}"; }#' "${G}/scripts/proxmox-host.sh"
touch /run/drop-mid-run
out="$(pi CHECK=1)"; rc=$?
expect "a connection closed while the script ran, as a restart closes it: exit 255, saying so, and no word of the hold" bash -c '[[ $1 -eq 255 &&
  "$2" == *"Partway."* && "$2" == *"The connection to root@127.0.0.1 closed while the script ran"* && "$2" != *"which a reinstalled host lacks"* ]]' \
  _ "${rc}" "${out}"
rm -f /run/drop-mid-run
cp -p "${S}" "${G}/scripts/proxmox-host.sh"

# The gateway's setup: the env step asks for PROXMOX_HOST beside the
# operator's values, and the last step offers the host its own setup, each
# on a terminal alone.
out="$(as_op bash -c "cd ${G} && ./scripts/setup.sh --only proxmox --dry-run")"; rc=$?
expect "setup's proxmox step, a dry run: exit 0, saying what it would offer" bash -c '[[ $1 -eq 0 &&
  "$2" == *"would offer to set up the Proxmox host at 127.0.0.1 over SSH, as make proxmox-host does"* ]]' _ "${rc}" "${out}"
out="$(as_op bash -c "cd ${G} && ./scripts/setup.sh --only proxmox" </dev/null)"; rc=$?
expect "... off a terminal: skipped, naming make proxmox-host" bash -c '[[ $1 -eq 0 &&
  "$2" == *"skipped: not on a terminal, which the host'"'"'s first login needs. make proxmox-host sets it up"* ]]' _ "${rc}" "${out}"
ed_only
rm -f "${HOLD}"
before="$(sha256sum "${OH}/.ssh/known_hosts")"
out="$(on_tty 'n\n' ./scripts/setup.sh --only proxmox)"; rc=$?
expect "... on a terminal, answered n: skipped, with nothing of op's changed" bash -c '[[ $1 -eq 0 &&
  "$2" == *"skipped: make proxmox-host sets it up when you choose"* && "$(sha256sum "$3")" == "$4" && ! -e "$5" ]]' \
  _ "${rc}" "${out}" "${OH}/.ssh/known_hosts" "${before}" "${HOLD}"
out="$(on_tty '\n' ./scripts/setup.sh --only proxmox)"; rc=$?
expect "... answered with Enter: exit 0, the step done" bash -c '[[ $1 -eq 0 && "$2" == *"Step '"'"'proxmox'"'"' done."* ]]' _ "${rc}" "${out}"
expect "... op's key taken by the host already, so neither ssh-copy-id nor the trust note" bash -c '[[ "$1" != *"All keys were skipped"* &&
  "$1" != *"If ssh asks whether to trust"* ]]' _ "${out}"
expect "... the script run there, and op held" has "${out}" "This account's ssh now takes 127.0.0.1's post-quantum host key alone"
cp -p /tmp/authorized_keys.before /etc/pve/priv/authorized_keys
out="$(on_tty '\n' ./scripts/setup.sh --only proxmox)"; rc=$?
expect "... op's key not on a host that refuses passwords: exit 1, saying where to add it" bash -c '[[ $1 -eq 1 &&
  "$2" == *"This account'"'"'s key is not on root@127.0.0.1. Once the host refuses passwords,"* ]]' _ "${rc}" "${out}"
cat "${OH}/.ssh/id_ed25519.pub" >>/etc/pve/priv/authorized_keys
# The logins refused above count against 127.0.0.1 in sshd's
# PerSourcePenalties, as they would against the Pi, so the next one waits for
# them to lapse.
for _ in {1..40}; do login >/dev/null && break; sleep 2; done
cp -p "${G}/.env" /tmp/env.before
sed -i 's/^PROXMOX_HOST=.*/PROXMOX_HOST=/' "${G}/.env"
out="$(as_op bash -c "cd ${G} && ./scripts/setup.sh --only proxmox" </dev/null)"; rc=$?
expect "... PROXMOX_HOST empty: skipped, saying how to add the host" bash -c '[[ $1 -eq 0 && "$2" == *"skipped: PROXMOX_HOST is empty."* ]]' _ "${rc}" "${out}"
cat >"${G}/.env" <<'ENV'
DOMAIN=home.test
ACME_EMAIL=ops@home.test
CF_DNS_API_TOKEN=abcdefghijklmnopqrstuvwxyz012345
WG_HOST=vpn.public.test
SECURITY_CONTACT=
LAN_SUBNET=192.0.2.0/24
PI_LAN_IP=192.0.2.2
ROUTER_IP=192.0.2.1
ADMIN_SUBNET=192.0.2.224/28
DNS_VIP=
STANDBY_LAN_IP=
PROXMOX_HOST=
VM_APPS_HOST=
VM_MEDIA_HOST=192.0.2.22
VM_PERSONAL_HOST=
ENV
chmod 0600 "${G}/.env"
chown op "${G}/.env"
out="$(on_tty 'mailto:ops@home.test\n192.0.2.2\n198.51.100.3\n192.0.2.22\n192.0.2.230\n192.0.2.010\n192.0.2.10\n' ./scripts/setup.sh --only env)"; rc=$?
expect "setup's env step on a terminal: exit 0, PROXMOX_HOST asked after the operator's values" bash -c '[[ $1 -eq 0 &&
  "$2" == *"PROXMOX_HOST, the Proxmox host'"'"'s address once it is installed, or Enter for none yet"* ]]' _ "${rc}" "${out}"
expect "... the Pi's own address refused" has "${out}" "192.0.2.2 is PI_LAN_IP's address: the host needs one of its own"
expect "... one off the LAN refused" has "${out}" "not a host on LAN_SUBNET 192.0.2.0/24"
expect "... a VM's refused" has "${out}" "192.0.2.22 is VM_MEDIA_HOST's address"
expect "... one in ADMIN_SUBNET refused" has "${out}" "inside ADMIN_SUBNET 192.0.2.224/28, the range chain-admin admits"
expect "... a leading zero refused" has "${out}" "not an IPv4 address, written as four numbers with no leading zero"
expect "... the next written, with .env still op's at 600" bash -c '[[ "$(grep -c "^PROXMOX_HOST=192.0.2.10$" "$1")" == 1 &&
  "$(stat -c "%a %U" "$1")" == "600 op" ]]' _ "${G}/.env"
sed -i 's/^SECURITY_CONTACT=.*/SECURITY_CONTACT=/' "${G}/.env"
out="$(on_tty 'mailto:ops@home.test\n' ./scripts/setup.sh --only env)"; rc=$?
expect "... with it set: exit 0, not asked again" bash -c '[[ $1 -eq 0 && "$2" != *"PROXMOX_HOST, the Proxmox host"* ]]' _ "${rc}" "${out}"
sed -i 's/^PROXMOX_HOST=.*/PROXMOX_HOST=/; s/^SECURITY_CONTACT=.*/SECURITY_CONTACT=/' "${G}/.env"
out="$(on_tty 'mailto:ops@home.test\n\n' ./scripts/setup.sh --only env)"; rc=$?
expect "... Enter leaves it empty, and the install carries on" bash -c '[[ $1 -eq 0 && "$(grep -c "^PROXMOX_HOST=$" "$2")" == 1 &&
  "$3" == *"Every value only you know is set, so the install carries on."* ]]' _ "${rc}" "${G}/.env" "${out}"
cp -p /tmp/env.before "${G}/.env"
cp -p /tmp/authorized_keys.before /etc/pve/priv/authorized_keys

section "10. the firewall, and the resolvers"
FW=/etc/pve/firewall/cluster.fw
printf '#!/bin/sh\necho "Status: ${FW_STATUS:-enabled/running}"\n' >/usr/local/sbin/pve-firewall
chmod 0755 /usr/local/sbin/pve-firewall
from_admin() { SSH_CONNECTION='192.168.0.230 50022 192.168.0.10 22' bash -s "$@" <"${S}" 2>&1; }
body() { awk -v h="$1" 'index($0, "[") == 1 {p = (index($0, h) == 1); next} p && NF' "${FW}" | paste -sd'|'; }
out="$(apply -- --check)"; rc=$?
expect "--check, the firewall off: exit 0" test "${rc}" -eq 0
expect "... noting it" has "${out}" "NOTE  the firewall is off, so the web UI and SSH answer the whole LAN"
out="$(from_admin -- --firewall 192.168.0.0/24)"; rc=$?
expect "the whole LAN as the set: exit 1" test "${rc}" -eq 1
expect "... saying it is the LAN" has "${out}" "192.168.0.0/24 holds the host's own address, 192.168.0.10"
out="$(from_admin -- --firewall 192.168.0.224/28,192.168.0.256)"; rc=$?
expect "an entry no IPv4 address is: exit 1" has "${out}" "'192.168.0.256' is no IPv4 address or CIDR"
out="$(remote -- --firewall 192.168.0.224/28,192.168.0.2 <"${S}")"; rc=$?
expect "over SSH from 127.0.0.1, which the set does not hold: exit 1" test "${rc}" -eq 1
expect "... saying the next login would be refused" has "${out}" "This session comes from 127.0.0.1"
expect "... and nothing written" test ! -e "${FW}"
mkdir -p /etc/pve/firewall
# The operator's own options, alias, rule and group, which the script keeps.
cat >"${FW}" <<'EOF'
[OPTIONS]

policy_in: DROP
enable: 0

[ALIASES]

nas 192.168.0.30 # the NAS
local_network 192.168.0.0/24

[IPSET management]

192.168.0.0/24

[RULES]

IN ACCEPT -source nas -p tcp -dport 22 # the NAS backs up over SSH

[group web]

IN HTTPS(ACCEPT)
EOF
out="$(from_admin -- --firewall 192.168.0.224/28,192.168.0.2)"; rc=$?
expect "from ADMIN_SUBNET: exit 0" test "${rc}" -eq 0
expect "... saying so" has "${out}" "The firewall is on"
expect "... on, the other option kept" test "$(body '[OPTIONS]')" = "enable: 1|policy_in: DROP"
expect "... local_network the host alone, the other alias kept" test "$(body '[ALIASES]' | sed 's/ #[^|]*//g')" = "nas 192.168.0.30|local_network 192.168.0.10/32"
expect "... the management set the two entries" test "$(body '[IPSET management]')" = "192.168.0.224/28|192.168.0.2"
expect "... the rule and the group kept" test "$(body '[RULES]')|$(body '[group web]')" = "IN ACCEPT -source nas -p tcp -dport 22 # the NAS backs up over SSH|IN HTTPS(ACCEPT)"
before="$(sha256sum "${FW}")"
out="$(from_admin -- --firewall 192.168.0.224/28,192.168.0.2)"
expect "again: nothing to change" has "${out}" "Nothing to change"
expect "... the file as it was" test "${before}" = "$(sha256sum "${FW}")"
out="$(apply -- --firewall 192.168.0.224/28,192.168.0.2)"; rc=$?
expect "at the console, with no SSH session: exit 0, nothing to change" has "${out}" "Nothing to change"
out="$(apply -- --check --firewall 192.168.0.224/28,192.168.0.2)"; rc=$?
expect "--check --firewall: exit 0" test "${rc}" -eq 0
expect "... compared to the entries" has "${out}" "OK    the firewall is on, the web UI and SSH answering 192.168.0.224/28,192.168.0.2 alone"
out="$(apply -- --check)"; rc=$?
expect "--check alone: exit 0" has "${out}" "OK    the firewall is on, local_network this host alone and the management set 192.168.0.2,192.168.0.224/28"
# The same, as Proxmox writes it back after an edit in the web UI: sorted.
cat >"${FW}" <<'EOF'
[OPTIONS]

enable: 1
policy_in: DROP

[ALIASES]

local_network 192.168.0.10/32 # the host alone, not the LAN (gateway/docs/08-proxmox.md)
nas 192.168.0.30 # the NAS

[IPSET management] # written by gateway/scripts/proxmox-host.sh --firewall

192.168.0.2
192.168.0.224/28

[RULES]

IN ACCEPT -source nas -p tcp -dport 22 # the NAS backs up over SSH

[group web]

IN HTTPS(ACCEPT)

EOF
before="$(sha256sum "${FW}")"
out="$(from_admin -- --firewall 192.168.0.224/28,192.168.0.2)"
expect "Proxmox's own order: nothing to change" test "${before}" = "$(sha256sum "${FW}")"
sed -i '/^local_network /d' "${FW}"
out="$(apply -- --check)"; rc=$?
expect "local_network gone: exit 1" test "${rc}" -eq 1
expect "... saying the whole LAN is let in" has "${out}" "without the local_network alias, so Proxmox makes the whole LAN a management network"
printf '[ALIASES]\nlocal_network 192.168.0.0/24\n' >>"${FW}"
out="$(apply -- --check)"; rc=$?
expect "local_network the LAN: exit 1" has "${out}" "local_network is 192.168.0.0/24, not this host alone"
out="$(from_admin -- --firewall 192.168.0.224/28,192.168.0.2)"; rc=$?
expect "the script puts it back" test "$(body '[ALIASES]' | sed 's/ #[^|]*//g')" = "nas 192.168.0.30|local_network 192.168.0.10/32"
sed -i 's/^policy_in: DROP$/policy_in: ACCEPT/' "${FW}"
out="$(apply -- --check)"; rc=$?
expect "an input policy of ACCEPT: exit 1, saying who gets in" bash -c '[[ $1 -eq 1 && "$2" == *"lets in what no rule takes (policy_in: ACCEPT)"* && "$2" != *"OK    the firewall is on"* ]]' _ "${rc}" "${out}"
out="$(from_admin -- --firewall 192.168.0.224/28,192.168.0.2)"
expect "... the script makes it DROP, and says so" bash -c '[[ "$1" == *"Its input policy was ACCEPT"* ]] && grep -qx "policy_in: DROP" "$2"' _ "${out}" "${FW}"
mkdir -p /etc/pve/local
printf '[OPTIONS]\n\nenable: 0\n' >/etc/pve/local/host.fw
out="$(apply -- --check)"; rc=$?
rm -f /etc/pve/local/host.fw
expect "the firewall off on the node alone: exit 1" bash -c '[[ $1 -eq 1 && "$2" == *"the firewall is off on this node alone (/etc/pve/local/host.fw)"* ]]' _ "${rc}" "${out}"
out="$(FW_STATUS=disabled/running bash -s -- --check <"${S}" 2>&1)"; rc=$?
expect "pve-firewall not enforcing it: exit 1" has "${out}" "pve-firewall status does not say enabled/running"

# pvesh set /nodes/<node>/dns as Proxmox VE 9's API answers it, writing
# resolv.conf as PVE/INotify.pm's update_etc_resolv_conf does: the search
# domain, each resolver given once and in order, then every other line of the
# file kept. pvesh get /access/tfa/root@pam answers /tmp/pvesh-tfa.json, as
# GET /access/tfa/{userid} lists a user's second factors, or no factor at all.
# With /tmp/pvesh-refuses it refuses either, as the API does a bad value.
# resolv.conf is a file of the test's, in this script's copies and the Pi's.
R=/tmp/resolv10.conf
cat >/usr/local/bin/pvesh <<'STUB'
#!/bin/bash
echo "pvesh $*" >>/tmp/pvesh-calls
[[ ! -e /tmp/pvesh-refuses ]] || { echo "400 Parameter verification failed." >&2; exit 255; }
if [[ "$*" == "get /access/tfa/root@pam --output-format json" ]]; then
  cat /tmp/pvesh-tfa.json 2>/dev/null || echo '[]'
  exit 0
fi
[[ "$1" == set && "$2" == /nodes/*/dns ]] || { echo "this stand-in answers pvesh set /nodes/<node>/dns and get /access/tfa/root@pam alone" >&2; exit 1; }
shift 2
declare -A v
while (( $# >= 2 )); do v["${1#--}"]="$2"; shift 2; done
[[ -n "${v[search]:-}" ]] || { echo "400 Parameter verification failed. search: property is missing" >&2; exit 255; }
f=/tmp/resolv10.conf
{
  echo "search ${v[search]}"
  seen=" "
  for k in dns1 dns2 dns3; do
    ns="${v[$k]:-}"
    [[ -n "${ns}" && "${ns}" != 0.0.0.0 && "${seen}" != *" ${ns} "* ]] || continue
    seen+="${ns} "
    echo "nameserver ${ns}"
  done
  grep -vE '^(search|domain|nameserver)[[:space:]]' "${f}" 2>/dev/null
} >"${f}.new"
mv -f "${f}.new" "${f}"
STUB
chmod 0755 /usr/local/bin/pvesh
S10=/tmp/proxmox-host-resolv.sh
sed "s#^RESOLV=/etc/resolv.conf\$#RESOLV=${R}#" "${S}" >"${S10}"
grep -qx "RESOLV=${R}" "${S10}" || { echo "The script names resolv.conf on no line this test can move."; exit 2; }
dns_run() { bash -s "$@" <"${S10}" 2>&1; }
lines() { paste -sd'|' "${R}"; }
printf 'search lan\nnameserver 192.0.2.53\nnameserver 192.0.2.54\nnameserver 192.0.2.55\noptions edns0 trust-ad\n' >"${R}"
out="$(dns_run -- --check --dns 192.0.2.2)"; rc=$?
expect "--check --dns, the router's resolvers: exit 1" test "${rc}" -eq 1
expect "... naming what to run" has "${out}" "FAIL  ${R} does not ask 192.0.2.2, then 1.1.1.1 alone, searching home.arpa: run this script with --dns 192.0.2.2"
: >/tmp/pvesh-calls
out="$(dns_run -- --dns 192.168.0.10)"; rc=$?
expect "--dns the host's own address: exit 1, refused" bash -c '[[ $1 -eq 1 && "$2" == *"192.168.0.10 is this host'"'"'s own address, which answers no lookup"* &&
  "$2" == *"Nothing was changed."* ]]' _ "${rc}" "${out}"
out="$(dns_run -- --dns 192.0.2.0/24)"; rc=$?
expect "--dns a network: exit 1, refused" bash -c '[[ $1 -eq 1 && "$2" == *"'"'"'192.0.2.0/24'"'"' is no IPv4 address. --dns takes the gateway'"'"'s."* ]]' _ "${rc}" "${out}"
expect "... and neither asked Proxmox" test ! -s /tmp/pvesh-calls
touch /tmp/pvesh-refuses
before="$(sha256sum "${R}")"
out="$(dns_run -- --dns 192.0.2.2)"; rc=$?
rm -f /tmp/pvesh-refuses
expect "Proxmox refusing the resolvers: exit 1, saying what it said" bash -c '[[ $1 -eq 1 &&
  "$2" == *"Proxmox did not take the resolvers, and nothing was changed. pvesh said:"* && "$2" == *"  400 Parameter verification failed."* ]]' _ "${rc}" "${out}"
expect "... resolv.conf as it was" test "${before}" = "$(sha256sum "${R}")"
: >/tmp/pvesh-calls
out="$(dns_run -- --dns 192.0.2.2)"; rc=$?
expect "--dns 192.0.2.2: exit 0, saying so" bash -c '[[ $1 -eq 0 &&
  "$2" == *"The host asks 192.0.2.2 for names, then 1.1.1.1 while it does not answer, searching home.arpa."* ]]' _ "${rc}" "${out}"
expect "... through Proxmox's API, for this node" test "$(cat /tmp/pvesh-calls)" = "pvesh set /nodes/$(hostname)/dns --search home.arpa --dns1 192.0.2.2 --dns2 1.1.1.1"
expect "... the gateway, then 1.1.1.1 alone, the other line kept" test "$(lines)" = "search home.arpa|nameserver 192.0.2.2|nameserver 1.1.1.1|options edns0 trust-ad"
: >/tmp/pvesh-calls
out="$(dns_run -- --dns 192.0.2.2)"; rc=$?
expect "again: nothing to change, Proxmox not asked" bash -c '[[ $1 -eq 0 && "$2" == *"Nothing to change"* && ! -s /tmp/pvesh-calls ]]' _ "${rc}" "${out}"
out="$(dns_run -- --check --dns 192.0.2.2)"; rc=$?
expect "--check --dns: the resolvers compared" has "${out}" "OK    the host asks 192.0.2.2 for names, then 1.1.1.1, searching home.arpa"
out="$(dns_run -- --check)"; rc=$?
expect "--check alone: no word of them" lacks "${out}" "for names"

# root@pam's second factors, as the API lists them: recovery keys one entry,
# enable left out while true.
tfa() { printf '%s\n' "$1" >/tmp/pvesh-tfa.json; dns_run -- --check; }
out="$(tfa '[]')"; rc0=$?
expect "--check, root@pam with no second factor: noted" has "${out}" \
  "NOTE  root@pam's password alone signs it in to the web UI: give it TOTP and recovery keys (docs/08-proxmox.md §7)"
out="$(tfa '[{"created":1767225600,"description":"phone","enable":false,"id":"totp-1","type":"totp"}]')"
expect "... its one TOTP disabled: the same" has "${out}" "NOTE  root@pam's password alone signs it in to the web UI"
out="$(tfa '[{"created":1767225600,"id":"recovery","type":"recovery"}]')"
expect "... recovery keys alone: each login spends one" has "${out}" \
  "NOTE  root@pam has recovery keys alone, so each login to the web UI spends one: give it TOTP (docs/08-proxmox.md §7)"
out="$(tfa '[{"created":1767225600,"description":"key","id":"webauthn-1","type":"webauthn"}]')"
expect "... a second factor without recovery keys: noted" has "${out}" \
  "NOTE  root@pam has no recovery keys for a lost phone: add them (docs/08-proxmox.md §7)"
out="$(tfa '[{"created":1767225600,"id":"recovery","type":"recovery"},{"created":1767225600,"description":"phone","id":"totp-1","type":"totp"}]')"; rc=$?
expect "... TOTP and recovery keys: OK, and no note of root@pam" bash -c '[[ "$1" == *"OK    root@pam signs in to the web UI with a second factor, and has recovery keys"* &&
  "$1" != *"NOTE  root@pam"* ]]' _ "${out}"
expect "... a note leaves the exit code as the rest makes it" test "${rc0}" -eq "${rc}"
touch /tmp/pvesh-refuses
out="$(dns_run -- --check)"
rm -f /tmp/pvesh-refuses /tmp/pvesh-tfa.json
expect "... Proxmox refusing: noted, neither passed nor failed" has "${out}" \
  "NOTE  Proxmox's API did not say which second factors root@pam has (pvesh get /access/tfa/root@pam)"

# make proxmox-host takes both from the Pi's .env. The host sees the Pi's
# session come from 127.0.0.1, which ADMIN_SUBNET holds here.
cp -p "${FW}" /tmp/cluster.fw.before
cat "${OH}/.ssh/id_ed25519.pub" >>/etc/pve/priv/authorized_keys
cp "${S10}" "${G}/scripts/proxmox-host.sh"
cp -p "${G}/.env" /tmp/gw.env.before
pi_dotenv() { { cat /tmp/gw.env.before; printf '%s\n' "$@"; } >"${G}/.env"; chown op "${G}/.env"; }
pi_dotenv LAN_SUBNET=127.0.0.0/24 PI_LAN_IP=192.0.2.2 ADMIN_SUBNET=127.0.0.0/28
printf 'search home.arpa\nnameserver 192.0.2.53\n' >"${R}"
out="$(pi)"; rc=$?
expect "make proxmox-host with .env's addresses: exit 0" test "${rc}" -eq 0
expect "... the resolvers the gateway's, then 1.1.1.1" test "$(lines)" = "search home.arpa|nameserver 192.0.2.2|nameserver 1.1.1.1"
expect "... the firewall on for ADMIN_SUBNET and the Pi, saying so" bash -c '[[ "$1" == *"The firewall is on, and within 10 seconds the web UI, SSH and the consoles answer 127.0.0.0/28,192.0.2.2 alone."* &&
  "$2" == "127.0.0.0/28|192.0.2.2" ]]' _ "${out}" "$(body '[IPSET management]')"
out="$(pi CHECK=1)"; rc=$?
expect "... CHECK=1 compares both with .env" bash -c '[[ "$1" == *"OK    the host asks 192.0.2.2 for names, then 1.1.1.1, searching home.arpa"* &&
  "$1" == *"OK    the firewall is on, the web UI and SSH answering 127.0.0.0/28,192.0.2.2 alone"* ]]' _ "${out}"
pi_dotenv LAN_SUBNET=127.0.0.0/24 PI_LAN_IP=192.0.2.2 ADMIN_SUBNET=127.0.0.0/28 DNS_VIP=192.0.2.4 STANDBY_LAN_IP=192.0.2.3
out="$(pi)"; rc=$?
expect "failover on: DNS_VIP first" test "$(lines)" = "search home.arpa|nameserver 192.0.2.4|nameserver 1.1.1.1"
pi_dotenv LAN_SUBNET=127.0.0.0/24 PI_LAN_IP=192.0.2.2 ADMIN_SUBNET=127.0.0.0/29
out="$(pi_env SSH_CONNECTION='127.0.0.50 51000 127.0.0.1 22' --)"; rc=$?
expect "the operator on the LAN outside ADMIN_SUBNET, no terminal: exit 0" test "${rc}" -eq 0
expect "... told which machine would be refused" has "${out}" "You reach this Pi from 127.0.0.50, outside ADMIN_SUBNET, 127.0.0.0/29."
expect "... the firewall left as it is" bash -c '[[ "$1" == *"The host'"'"'s firewall is left as it is."* && "$2" == "127.0.0.0/28|192.0.2.2" ]]' _ "${out}" "$(body '[IPSET management]')"
expect "... the resolvers .env's all the same" test "$(lines)" = "search home.arpa|nameserver 192.0.2.2|nameserver 1.1.1.1"
out="$(pi_env SSH_CONNECTION='127.0.0.5 51000 127.0.0.1 22' --)"; rc=$?
expect "the operator inside ADMIN_SUBNET: the firewall follows .env, asking nothing" bash -c '[[ $1 -eq 0 && "$2" != *"You reach this Pi from"* &&
  "$3" == "127.0.0.0/29|192.0.2.2" ]]' _ "${rc}" "${out}" "$(body '[IPSET management]')"
out="$(pi_env SSH_CONNECTION='10.8.0.2 51000 127.0.0.1 22' -- ARGS='--firewall 127.0.0.0/28,192.0.2.9 --dns 192.0.2.8')"; rc=$?
expect "ARGS naming both: theirs taken" bash -c '[[ $1 -eq 0 && "$2" == "127.0.0.0/28|192.0.2.9" &&
  "$3" == "search home.arpa|nameserver 192.0.2.8|nameserver 1.1.1.1" ]]' _ "${rc}" "$(body '[IPSET management]')" "$(lines)"
pi_dotenv LAN_SUBNET=127.0.0.0/24 PI_LAN_IP=192.0.2.2 ADMIN_SUBNET=
out="$(pi)"; rc=$?
expect "ADMIN_SUBNET empty: exit 0, the firewall left as it is, saying why" bash -c '[[ $1 -eq 0 &&
  "$2" == *"ADMIN_SUBNET or PI_LAN_IP is empty in .env, so the host'"'"'s firewall is left as it is."* && "$3" == "127.0.0.0/28|192.0.2.9" ]]' \
  _ "${rc}" "${out}" "$(body '[IPSET management]')"
cp -p /tmp/gw.env.before "${G}/.env"
cp "${S}" "${G}/scripts/proxmox-host.sh"
cp -p /tmp/cluster.fw.before "${FW}"
cp -p /tmp/authorized_keys.before /etc/pve/priv/authorized_keys
rm -f /usr/local/bin/pvesh

section "11. the card for the media VM"
# The host the media VM's docs are written for, as sysfs shows it: a GTX
# 1070 Ti and its HDMI audio behind a root port, in one IOMMU group, the
# card the firmware booted on, nouveau holding both.
F=/fake/sys P=/fake/proc
fake_dev() {
  local addr="$1" vendor="$2" device="$3" class="$4" group="$5" drv="$6" d
  d="${F}/bus/pci/devices/${addr}"
  mkdir -p "${d}" "${F}/kernel/iommu_groups/${group}/devices" "${F}/bus/pci/drivers/${drv}"
  printf '0x%s\n' "${vendor}" >"${d}/vendor"
  printf '0x%s\n' "${device}" >"${d}/device"
  printf '0x%s\n' "${class}" >"${d}/class"
  ln -sfn "${F}/kernel/iommu_groups/${group}" "${d}/iommu_group"
  ln -sfn "${d}" "${F}/kernel/iommu_groups/${group}/devices/${addr}"
  ln -sfn "${F}/bus/pci/drivers/${drv}" "${d}/driver"
}
bind_to() { local a; for a in 0000:01:00.0 0000:01:00.1; do ln -sfn "${F}/bus/pci/drivers/$1" "${F}/bus/pci/devices/${a}/driver"; done; }
fake_dev 0000:00:03.1 1022 1453 060400 14 pcieport
fake_dev 0000:01:00.0 10de 1b82 030000 14 nouveau
fake_dev 0000:01:00.1 10de 10f0 040300 14 snd_hda_intel
fake_dev 0000:02:00.0 1022 43b7 010601 15 ahci
echo 1 >"${F}/bus/pci/devices/0000:01:00.0/boot_vga"
mkdir -p "${P}" "${F}/bus/pci/drivers/vfio-pci"
echo 'BOOT_IMAGE=/boot/vmlinuz-6.17.2-1-pve root=/dev/mapper/pve-root ro quiet' >"${P}/cmdline"
printf 'cpu  1 2 3 4\nbtime %s\n' "$(( $(date +%s) - 3600 ))" >"${P}/stat"
for c in update-initramfs update-grub proxmox-boot-tool; do
  printf '#!/bin/sh\necho "%s $*" >>/tmp/boot-calls\n' "${c}" >"/usr/local/sbin/${c}"
  chmod 0755 "/usr/local/sbin/${c}"
done
gpu_apply() { sed -e "s#^SYS=/sys\$#SYS=${F}#" -e "s#^PROC=/proc\$#PROC=${P}#" "${S}" | bash -s -- "$@" 2>&1; }
VFIO=/etc/modprobe.d/selfhost-vfio.conf MODS=/etc/modules-load.d/selfhost-vfio.conf GRUBD=/etc/default/grub.d/selfhost-passthrough.cfg
calls() { cat /tmp/boot-calls 2>/dev/null; }
: >/tmp/boot-calls

out="$(gpu_apply --gpu 1:0)"; rc=$?
expect "an address lspci never prints: exit 1" test "${rc}" -eq 1
expect "... saying so" has "${out}" "'1:0' is no PCI address"
out="$(gpu_apply --gpu 02:00)"; rc=$?
expect "the SATA controller's address: refused" has "${out}" "0000:02:00.0 is no display controller"
mv "${F}/kernel/iommu_groups" "${F}/kernel/groups.off"
mkdir "${F}/kernel/iommu_groups"
out="$(gpu_apply --gpu 01:00)"; rc=$?
rmdir "${F}/kernel/iommu_groups"
mv "${F}/kernel/groups.off" "${F}/kernel/iommu_groups"
expect "the IOMMU off in the firmware: exit 1" test "${rc}" -eq 1
expect "... naming the firmware's settings" has "${out}" "turn on SVM and IOMMU (AMD)"
expect "... and nothing changed" bash -c '[[ ! -e "$1" && ! -e "$2" && ! -s /tmp/boot-calls ]]' _ "${VFIO}" "${GRUBD}"
fake_dev 0000:00:14.0 1022 149c 0c0330 14 xhci_hcd
out="$(gpu_apply --gpu 01:00)"; rc=$?
expect "a USB controller in the card's group: exit 1" test "${rc}" -eq 1
expect "... naming it and the way out" has "${out}" "0000:00:14.0 shares the IOMMU group of 0000:01:00.0"
expect "... and nothing changed" test ! -e "${VFIO}"
rm -f "${F}/kernel/iommu_groups/14/devices/0000:00:14.0"

out="$(gpu_apply --gpu 01:00.0)"; rc=$?
expect "the card at 01:00.0: exit 0" test "${rc}" -eq 0
expect "... both functions' IDs to vfio-pci, ahead of nouveau, nvidia and the sound driver" test "$(grep -v '^#' "${VFIO}" | paste -sd '|')" = \
  "options vfio-pci ids=10de:1b82,10de:10f0|softdep nouveau pre: vfio-pci|softdep nvidia pre: vfio-pci|softdep nvidiafb pre: vfio-pci|softdep snd_hda_intel pre: vfio-pci|blacklist nouveau"
expect "... vfio's modules at boot" test "$(grep -v '^#' "${MODS}" | paste -sd ' ')" = "vfio vfio_iommu_type1 vfio_pci"
expect "... the IOMMU in passthrough mode, and the framebuffer left alone" grep -qxF 'GRUB_CMDLINE_LINUX_DEFAULT="${GRUB_CMDLINE_LINUX_DEFAULT} iommu=pt initcall_blacklist=sysfb_init"' "${GRUBD}"
expect "... the initramfs and GRUB written again" test "$(calls | paste -sd '|')" = "update-initramfs -u -k all|update-grub "
expect "... saying to reboot" has "${out}" "goes to vfio-pci from the host's next boot: reboot the host"
expect "... and that the screen goes dark" has "${out}" "its screen goes dark as its kernel starts"
: >/tmp/boot-calls
rm -f "${GRUBD}"
printf '#!/bin/sh\necho "no space left on /boot"\nexit 1\n' >/usr/local/sbin/update-grub
out="$(gpu_apply --gpu 0000:01:00)"; rc=$?
expect "update-grub failing: exit 1, with what it said" bash -c '[[ $1 -eq 1 && "$2" == *"update-grub failed"*"no space left on /boot"* && "$2" != *"Restart due"* ]]' _ "${rc}" "${out}"
printf '#!/bin/sh\necho "update-grub $*" >>/tmp/boot-calls\n' >/usr/local/sbin/update-grub
: >/tmp/boot-calls
out="$(gpu_apply --gpu 0000:01:00)"; rc=$?
expect "... the next run finishes it, its files already right" test "${rc}|$(calls | paste -sd '|')" = "0|update-initramfs -u -k all|update-grub "
: >/tmp/boot-calls
out="$(gpu_apply --gpu 0000:01:00)"; rc=$?
expect "again: nothing to change" has "${out}" "Nothing to change"
expect "... nothing run again" test -z "$(calls)"
expect "... the reboot still due, the card nouveau's since the files" has "${out}" "goes to vfio-pci from the host's next boot: reboot the host"
out="$({ echo FROM_PI=1; sed -e "s#^SYS=/sys\$#SYS=${F}#" -e "s#^PROC=/proc\$#PROC=${P}#" "${S}"; } | bash -s -- --gpu 01:00 2>&1)"; rc=$?
expect "... and from the Pi, the restart it offers" has "${out}" "Restart due: the NVIDIA card at 0000:01:00 goes to vfio-pci from the host's next boot."
out="$(gpu_apply --gpu auto)"; rc=$?
expect "--gpu auto: the one display controller, the card" has "${out}" "--gpu auto: the card at 0000:01:00, 10de:1b82."
expect "... the same files, so nothing to change" has "${out}" "Nothing to change"
fake_dev 0000:0a:00.0 1002 15d8 030000 16 amdgpu
echo 1 >"${F}/bus/pci/devices/0000:0a:00.0/boot_vga"
echo 0 >"${F}/bus/pci/devices/0000:01:00.0/boot_vga"
out="$(gpu_apply --gpu auto)"; rc=$?
expect "--gpu auto beside an iGPU the host boots on: the card" has "${out}" "--gpu auto: the card at 0000:01:00, 10de:1b82."
echo 0 >"${F}/bus/pci/devices/0000:0a:00.0/boot_vga"
out="$(gpu_apply --gpu auto)"; rc=$?
expect "--gpu auto with two cards, neither booted on: exit 1" test "${rc}" -eq 1
expect "... naming both" has "${out}" "--gpu auto found 2 cards (0000:01:00.0 0000:0a:00.0) and cannot tell which the media VM takes"
rm -rf "${F}/bus/pci/devices/0000:0a:00.0" "${F}/kernel/iommu_groups/16"
echo 1 >"${F}/bus/pci/devices/0000:01:00.0/boot_vga"
gpu_apply --gpu 01:00 >/dev/null
: >/tmp/boot-calls

out="$(gpu_apply --check)"; rc=$?
expect "--check before the reboot: exit 1" test "${rc}" -eq 1
expect "... the functions not vfio-pci's yet, as the file is newer than the boot" has "${out}" "the card is not yet vfio-pci's (0000:01:00.0 on nouveau, 0000:01:00.1 on snd_hda_intel): reboot the host"
expect "... and the kernel without iommu=pt" has "${out}" "was not started with iommu=pt"
bind_to vfio-pci
echo 'BOOT_IMAGE=/boot/vmlinuz-6.17.2-1-pve root=/dev/mapper/pve-root ro quiet iommu=pt initcall_blacklist=sysfb_init' >"${P}/cmdline"
printf 'cpu  1 2 3 4\nbtime %s\n' "$(( $(date +%s) + 60 ))" >"${P}/stat"
out="$(gpu_apply --check)"; rc=$?
expect "--check after it: exit 0" test "${rc}" -eq 0
expect "... both functions vfio-pci's" has "${out}" "OK    the card's functions are vfio-pci's, for the media VM: 0000:01:00.0, 0000:01:00.1"
out="$(gpu_apply --check --gpu 01:00)"; rc=$?
expect "--check --gpu: the files as it writes them" test "${rc}" -eq 0
bind_to nouveau
out="$(gpu_apply --check)"; rc=$?
expect "nouveau first after a later boot: exit 1" has "${out}" "a host driver claimed the card before vfio-pci"
bind_to vfio-pci
echo 'BOOT_IMAGE=/boot/vmlinuz-6.17.2-1-pve root=/dev/mapper/pve-root ro quiet iommu=pt' >"${P}/cmdline"
out="$(gpu_apply --check)"; rc=$?
expect "the framebuffer's option lost: exit 1" has "${out}" "was not started with initcall_blacklist=sysfb_init"

rm -f "${GRUBD}"
echo 'root=ZFS=rpool/ROOT/pve-1 boot=zfs' >/etc/kernel/cmdline
echo 'ABCD-1234' >/etc/kernel/proxmox-boot-uuids
: >/tmp/boot-calls
out="$(gpu_apply --gpu 01:00)"; rc=$?
expect "a host booted by proxmox-boot-tool: exit 0" test "${rc}" -eq 0
expect "... the options added to /etc/kernel/cmdline" test "$(cat /etc/kernel/cmdline)" = "root=ZFS=rpool/ROOT/pve-1 boot=zfs iommu=pt initcall_blacklist=sysfb_init"
expect "... refreshed by proxmox-boot-tool, not update-grub" test "$(calls)" = "proxmox-boot-tool refresh"
expect "... and no GRUB file" test ! -e "${GRUBD}"
rm -f /etc/kernel/cmdline /etc/kernel/proxmox-boot-uuids

section "12. the cores' governor and the quiet hours"
# The Ryzen 5 2600's cores on Proxmox's default, the bridge's one port, a VM
# with the card at 101, and every tool the quiet hours call, each logging.
for c in 0 1; do
  mkdir -p "${F}/devices/system/cpu/cpu${c}/cpufreq"
  echo performance >"${F}/devices/system/cpu/cpu${c}/cpufreq/scaling_governor"
  echo 'conservative ondemand userspace powersave performance schedutil' >"${F}/devices/system/cpu/cpu${c}/cpufreq/scaling_available_governors"
done
mkdir -p "${F}/class/net/vmbr0/brif/enp5s0" "${F}/class/net/enp5s0/device" "${F}/class/net/tap101i0/statistics" "${F}/class/rtc/rtc0"
echo bc:24:11:00:00:10 >"${F}/class/net/enp5s0/address"
echo 0 >"${F}/class/rtc/rtc0/wakealarm"
tap_bytes() { echo "$1" >"${F}/class/net/tap101i0/statistics/rx_bytes"; echo 0 >"${F}/class/net/tap101i0/statistics/tx_bytes"; }
tap_bytes 1000
mkdir -p /etc/pve/qemu-server /etc/pve/lxc
printf 'boot: order=scsi0\nhostpci0: 0000:01:00,pcie=1\nonboot: 1\n' >/etc/pve/qemu-server/101.conf
printf 'boot: order=scsi0\nonboot: 1\n[before-upgrade]\nhostpci0: 0000:01:00\n' >/etc/pve/qemu-server/102.conf
cat >/usr/local/sbin/systemctl <<'STUB'
#!/bin/bash
echo "systemctl $*" >>/tmp/calls
p="$(cat /run/sshd.pid 2>/dev/null)"
case "$1" in
  reload) [[ -n "${p}" ]] && kill -HUP "${p}" && sleep 2 ;;
  is-enabled) grep -q "^systemctl enable .*${*: -1}" /tmp/calls ;;
  daemon-reload|enable|disable|start) ;;
  suspend|poweroff)
    # An inhibitor at every call, or one taken after the dry run.
    if [[ -e /tmp/inhibit || ( -e /tmp/inhibit-late && " $* " != *" --dry-run "* ) ]]; then
      echo 'Operation inhibited by "backup-tool" (PID 4242 "sleep", user root), reason is "a test".' >&2
      echo 'Please retry operation after closing inhibitors and logging out other users.' >&2
      echo "Alternatively, ignore inhibitors and users with 'systemctl $1 -i'." >&2
      exit 1
    fi ;;
  *) echo "systemctl $*: not in this test" >&2; exit 1 ;;
esac
STUB
# pgrep over /tmp/procs, a process a line as PID, COMM and CMDLINE apart by
# tabs, as a Proxmox worker's COMM holds a space.
cat >/usr/local/bin/pgrep <<'STUB'
#!/bin/bash
rc=1
while IFS=$'\t' read -r pid comm cmd; do
  case "$1" in
    -x) [[ "${comm}" =~ ^($2)$ ]] ;;
    -f) [[ "${cmd}" =~ $2 ]] ;;
    -af) [[ "${cmd}" =~ $2 ]] && echo "${pid} ${cmd}" ;;
    *) false ;;
  esac && rc=0
done < <(cat /tmp/procs 2>/dev/null)
exit "${rc}"
STUB
# ss's established connections, as ss -Htn state established prints them.
printf '#!/bin/bash\ncat /tmp/ss 2>/dev/null\nexit 0\n' >/usr/local/bin/ss
cat >/usr/local/sbin/ethtool <<'STUB'
#!/bin/bash
echo "ethtool $*" >>/tmp/calls
if [[ "$1" == -s ]]; then echo "$4" >/tmp/wol; exit 0; fi
printf 'Settings for %s:\n\tSupports Wake-on: pumbg\n\tWake-on: %s\n' "$1" "$(cat /tmp/wol 2>/dev/null || echo d)"
STUB
cat >/usr/local/sbin/qm <<'STUB'
#!/bin/bash
echo "qm $*" >>/tmp/calls
case "$1" in
  status) echo "status: $(cat "/tmp/vm-$2" 2>/dev/null || echo running)" ;;
  shutdown|stop) echo stopped >"/tmp/vm-$2" ;;
  start) echo running >"/tmp/vm-$2" ;;
  list) printf '      VMID NAME   STATUS     MEM(MB)\n       101 media  running    15360\n       102 apps   running    4096\n' ;;
esac
STUB
cat >/usr/local/sbin/pct <<'STUB'
#!/bin/bash
echo "pct $*" >>/tmp/calls
[[ "$1" == list ]] && printf 'VMID       Status     Lock         Name\n'
exit 0
STUB
# The Pi's answer, and its address where curl is asked to write it.
cat >/usr/local/bin/curl <<'STUB'
#!/bin/bash
[[ -s /tmp/quiet-answer ]] || { echo "curl: (7) Failed to connect" >&2; exit 7; }
cat /tmp/quiet-answer
if [[ "$*" == *'%{remote_ip}'* ]]; then printf '\npi=192.168.0.2\n'; fi
exit 0
STUB
chmod 0755 /usr/local/sbin/systemctl /usr/local/sbin/ethtool /usr/local/sbin/qm /usr/local/sbin/pct /usr/local/bin/curl \
  /usr/local/bin/pgrep /usr/local/bin/ss
: >/tmp/calls
QCONF=/etc/default/selfhost-quiet QBIN=/usr/local/sbin/selfhost-quiet QSTATE=/var/lib/selfhost-quiet
RTCF="${F}/class/rtc/rtc0/wakealarm"
answer() {
  local last="${3--180}"
  printf 'window=%s-%s\ntz=UTC\nlast=%s\n' "$(date -u -d "$1 min" +%H:%M)" "$(date -u -d "$2 min" +%H:%M)" \
    "${last:+$(date -u -d "${last} min" +%FT%TZ)}" >/tmp/quiet-answer
}

out="$(gpu_apply --sleep suspend)"; rc=$?
expect "--sleep alone: exit 1" test "${rc}" -eq 1
expect "... saying it goes with --quiet-hours" has "${out}" "--sleep goes with --quiet-hours <domain>"
out="$(gpu_apply --quiet-hours 'home example')"; rc=$?
expect "--quiet-hours with no domain: refused" has "${out}" "'home example' is no domain"
expect "... and nothing written" test ! -e "${QCONF}"
out="$(gpu_apply --quiet-hours home.example.net)"; rc=$?
expect "--quiet-hours without --sleep, the first time: exit 0, powering off" bash -c '[[ $1 -eq 0 ]] && grep -qx SLEEP=poweroff "$2"' _ "${rc}" "${QCONF}"

out="$(gpu_apply --quiet-hours home.example.net --sleep suspend)"; rc=$?
expect "--quiet-hours home.example.net --sleep suspend: exit 0" test "${rc}" -eq 0
expect "... the governor left to the container's machine" has "${out}" "so their governor is left to the machine"
expect "... asking wake.home.example.net, suspending, the magic packet to enp5s0" test "$(grep -v '^#' "${QCONF}" | paste -sd '|')" = \
  "URL=https://wake.home.example.net/cgi-bin/quiet|SLEEP=suspend|NIC=enp5s0"
expect "... naming the port's address as the Pi's PROXMOX_MAC" has "${out}" "The Pi's PROXMOX_MAC is bc:24:11:00:00:10, enp5s0's address."
expect "... the script and the resume hook executable" test -x "${QBIN}" -a -x /usr/lib/systemd/system-sleep/selfhost-quiet
expect "... the timer on, and the wake unit at boot" grep -qx 'systemctl enable --now selfhost-quiet.timer' /tmp/calls
expect "... Wake-on-LAN armed on the bridge's port" grep -qx 'ethtool -s enp5s0 wol g' /tmp/calls
out="$(gpu_apply --quiet-hours home.example.net)"; rc=$?
expect "again, without --sleep: suspend kept, nothing to change" bash -c 'grep -qx SLEEP=suspend "$1" && [[ "$2" == *"Nothing to change"* ]]' _ "${QCONF}" "${out}"

rm -f /tmp/quiet-answer
out="$("${QBIN}" --dry-run)"; rc=$?
expect "the Pi not answering: the host stays up, exit 0, with curl's error" bash -c '[[ $1 -eq 0 && "$2" == *"The Pi did not answer"*"stays up: curl: (7) Failed to connect" ]]' _ "${rc}" "${out}"
printf 'window=\ntz=UTC\nlast=\n' >/tmp/quiet-answer
out="$("${QBIN}" --dry-run)"
expect "no PROXMOX_QUIET_HOURS on the Pi: stays up" has "${out}" "names no quiet hours"
answer 60 120
out="$("${QBIN}" --dry-run)"
expect "outside the hours: says so" has "${out}" "Outside the quiet hours"
answer -60 60
out="$("${QBIN}" --dry-run)"
expect "within them, no measure of the traffic yet: stays up" has "${out}" "the guests' traffic has no measure"
mkdir -p "${QSTATE}"
echo "$(( $(date +%s) - 300 )) 0" >"${QSTATE}/sample"
answer -60 60 -5
out="$("${QBIN}" --dry-run)"
expect "a guest asked five minutes ago: stays up" has "${out}" "a guest was asked 5 minutes ago, within 30"
answer -60 60 ""
out="$("${QBIN}" --dry-run)"
expect "no count of the requests from the Pi: stays up" has "${out}" "the Pi could not read Traefik's request counts"
answer -60 60 -120
tap_bytes $(( 300 * 1024 * 100 ))
out="$("${QBIN}" --dry-run)"
expect "a stream of about 100 KiB/s: stays up" has "${out}" "KiB/s, more than 64"
tap_bytes 1000
touch /run/selfhost-quiet.hold
out="$("${QBIN}" --dry-run)"
rm -f /run/selfhost-quiet.hold
expect "the hold file: stays up" has "${out}" "/run/selfhost-quiet.hold holds it up"
printf '0 0 [::ffff:192.168.0.10]:8006 [::ffff:192.168.0.50]:51234\n0 0 192.168.0.10:22 192.168.0.50:40022\n' >/tmp/ss
out="$("${QBIN}" --dry-run)"
expect "the web UI and SSH from the LAN, straight to the host: stays up, naming the client once" \
  has "${out}" "192.168.0.50 connected to its SSH, web UI or SPICE proxy"
printf '0 0 [::ffff:192.168.0.10]:8006 [::ffff:192.168.0.2]:51234\n0 0 127.0.0.1:8006 127.0.0.1:40000\n0 0 [::1]:3128 [::1]:40001\n' >/tmp/ss
out="$("${QBIN}" --dry-run)"
expect "... the Pi's connections and the host's own: no hold" lacks "${out}" "connected to its"
printf '0 0 192.168.0.10:22 192.168.0.2:40022\n' >/tmp/ss
out="$("${QBIN}" --dry-run)"
expect "... but the Pi's SSH session, a build or an install at work" has "${out}" "192.168.0.2 connected to its SSH"
rm -f /tmp/ss
printf '4100\ttask UPID:pve:0\ttask UPID:pve:00001004:0000A1B2:6759A0B0:vzdump:100:root@pam:\n4101\ttask UPID:pve:0\ttask UPID:pve:00001005:0000A1B3:6759A0B1:aptupdate::root@pam:\n' >/tmp/procs
out="$("${QBIN}" --dry-run)"
expect "a backup by its schedule and an apt update, as Proxmox's tasks: stays up, naming each" \
  has "${out}" "a Proxmox task runs (vzdump 100, aptupdate)"
printf '900\tunattended-upgr\t/usr/bin/python3 /usr/share/unattended-upgrades/unattended-upgrade-shutdown --wait-for-signal\n' >/tmp/procs
out="$("${QBIN}" --dry-run)"
expect "unattended-upgrades waiting for a shutdown alone: no hold" lacks "${out}" "unattended-upgrades runs"
printf '901\tunattended-upgr\t/usr/bin/python3 /usr/bin/unattended-upgrade\n' >>/tmp/procs
out="$("${QBIN}" --dry-run)"
expect "unattended-upgrades upgrading: stays up" has "${out}" "apt, dpkg or unattended-upgrades runs"
printf '902\tdpkg\t/usr/bin/dpkg --configure -a\n' >/tmp/procs
out="$("${QBIN}" --dry-run)"
expect "dpkg: stays up" has "${out}" "apt, dpkg or unattended-upgrades runs"
rm -f /tmp/procs
touch /tmp/inhibit
out="$("${QBIN}" --dry-run)"
rm -f /tmp/inhibit
expect "an inhibitor on suspend: stays up, naming it" \
  has "${out}" 'systemd would refuse to suspend: Operation inhibited by "backup-tool" (PID 4242 "sleep", user root), reason is "a test".'
out="$("${QBIN}" --dry-run)"
expect "idle, within the hours: would suspend until their end" has "${out}" "Would suspend now, until $(date -u -d '60 min' '+%F %H:%M') UTC"

: >/tmp/calls
"${QBIN}" >/tmp/quiet-out 2>&1
end_hhmm="$(date -u -d '60 min' +%H:%M)"
end_at="$(date -u -d "${end_hhmm}" +%s)"
(( end_at > $(date +%s) )) || end_at="$(date -u -d "tomorrow ${end_hhmm}" +%s)"
expect "the run: the clock's alarm at the hours' end" test "$(cat "${RTCF}")" = "${end_at}"
expect "... the VM with the card shut down, the one whose card is in a snapshot alone left running" test "$(grep '^qm shutdown' /tmp/calls)" = "qm shutdown 101 --timeout 300"
expect "... and suspended, inhibitors respected" grep -qx 'systemctl suspend --check-inhibitors=yes' /tmp/calls
expect "... with VM 101 to start again" test "$(cat "${QSTATE}/restart")" = "qm 101"
echo running >/tmp/vm-101
echo "$(( $(date +%s) - 300 )) 0" >"${QSTATE}/sample"
touch /tmp/inhibit-late
: >/tmp/calls
out="$("${QBIN}" 2>&1)"; rc=$?
rm -f /tmp/inhibit-late
expect "an inhibitor taken after the dry run: exit 1, saying so" \
  bash -c '[[ $1 -eq 1 && "$2" == *"systemctl refused to suspend, so the host stays up: Operation inhibited by"* ]]' _ "${rc}" "${out}"
expect "... VM 101 started again, the alarm cleared and the list gone" \
  bash -c 'grep -qx "qm start 101" /tmp/calls && [[ "$(cat "$1")" == 0 && ! -e "$2/restart" ]]' _ "${RTCF}" "${QSTATE}"
echo "$(( $(date +%s) - 300 )) 0" >"${QSTATE}/sample"
: >/tmp/calls
"${QBIN}" >/tmp/quiet-out 2>&1
: >/tmp/calls
"${QBIN}" --woke
expect "--woke: VM 101 started" grep -qx 'qm start 101' /tmp/calls
expect "... the alarm cleared, the list gone and the wake noted" bash -c '[[ "$(cat "$1")" == 0 && ! -e "$2/restart" && -s "$2/woke" ]]' _ "${RTCF}" "${QSTATE}"
out="$("${QBIN}" --dry-run)"
expect "just woken: stays up for 30 minutes" has "${out}" "it woke 0 minutes ago, and stays up 30 at least"

sed -i 's/^SLEEP=suspend$/SLEEP=poweroff/' "${QCONF}"
rm -f "${QSTATE}/woke"
echo "$(( $(date +%s) - 300 )) 0" >"${QSTATE}/sample"
: >/tmp/calls
"${QBIN}" >/tmp/quiet-out 2>&1
expect "poweroff: every running VM listed, and no VM shut down by the script" bash -c '[[ "$(paste -sd "|" "$1/restart")" == "qm 101|qm 102" ]] && ! grep -q "^qm shutdown" /tmp/calls' _ "${QSTATE}"
expect "... and powered off, inhibitors respected" grep -qx 'systemctl poweroff --check-inhibitors=yes' /tmp/calls
sed -i 's/^SLEEP=poweroff$/SLEEP=suspend/' "${QCONF}"

rm -f /tmp/quiet-answer
out="$(gpu_apply --check)"
expect "--check: the quiet hours as written" has "${out}" "OK    the quiet hours' script and units are as this script writes them (suspend, asking https://wake.home.example.net/cgi-bin/quiet)"
expect "... Wake-on-LAN armed, with the port's address" has "${out}" "OK    Wake-on-LAN is armed on enp5s0, whose address, the Pi's PROXMOX_MAC, is bc:24:11:00:00:10"
echo d >/tmp/wol
out="$(gpu_apply --check)"
expect "--check with Wake-on-LAN off: names it" has "${out}" "FAIL  Wake-on-LAN is not armed on enp5s0 (Wake-on: d)"
last="$(tail -n 1 <<<"${out}")"
cp -p /usr/local/sbin/ethtool /tmp/ethtool.ok
printf '#!/bin/sh\nexit 75\n' >/usr/local/sbin/ethtool
out="$(gpu_apply --check)"
expect "--check with the port gone: names it, and goes on to its last line" bash -c '[[ "$1" == *"FAIL  Wake-on-LAN is not armed on enp5s0 (Wake-on: unknown)"* && "$(tail -n 1 <<<"$1")" == "$2" ]]' _ "${out}" "${last}"
cp -p /tmp/ethtool.ok /usr/local/sbin/ethtool
: >/tmp/calls
out="$(gpu_apply --quiet-hours home.example.net)"; rc=$?
expect "a timer an earlier run could not enable: enabled, its files already right" bash -c '[[ $1 -eq 0 ]] && grep -qx "systemctl enable --now selfhost-quiet.timer" /tmp/calls' _ "${rc}"

out="$(gpu_apply --quiet-hours off)"; rc=$?
expect "--quiet-hours off: exit 0, saying so" bash -c '[[ $1 -eq 0 && "$2" == *"The quiet hours are off"* ]]' _ "${rc}" "${out}"
expect "... every file gone" bash -c '[[ ! -e "$1" && ! -e "$2" && ! -e /etc/systemd/system/selfhost-quiet.timer && ! -e /usr/lib/systemd/system-sleep/selfhost-quiet ]]' _ "${QCONF}" "${QBIN}"
out="$(gpu_apply --check)"
expect "--check: the quiet hours off, noted" has "${out}" "NOTE  the quiet hours are off, so the host never sleeps"

section "13. Wi-Fi and Bluetooth"
# A Wi-Fi card and a Bluetooth adapter as rfkill shows them, with a modem
# beside them, and the script run as on the host itself, not a container.
RADIOS=/etc/modprobe.d/selfhost-radios.conf SAVED=/var/lib/systemd/rfkill
radio() {
  mkdir -p "${F}/class/rfkill/$1"
  printf '%s\n' "$2" >"${F}/class/rfkill/$1/type"
  printf '%s\n' "$3" >"${F}/class/rfkill/$1/name"
  echo "$4" >"${F}/class/rfkill/$1/soft"
  echo 0 >"${F}/class/rfkill/$1/hard"
}
soft() { cat "${F}/class/rfkill/$1/soft"; }
radio rfkill0 wlan phy0 0
radio rfkill1 bluetooth hci0 0
radio rfkill2 wwan wwan0 0
mkdir -p "${F}/class/ieee80211/phy0" "${F}/class/net/wlp6s0" "${SAVED}" /tmp/host
ln -sfn "${F}/class/ieee80211/phy0" "${F}/class/net/wlp6s0/phy80211"
printf '#!/bin/sh\nexit 1\n' >/tmp/host/systemd-detect-virt
chmod 0755 /tmp/host/systemd-detect-virt
host_apply() { PATH="/tmp/host:${PATH}" gpu_apply "$@"; }
rm -f "${RADIOS}"

out="$(gpu_apply --radios maybe)"; rc=$?
expect "--radios maybe: refused" bash -c '[[ $1 -eq 1 && "$2" == *"--radios takes on or off."* ]]' _ "${rc}" "${out}"
echo up >"${F}/class/net/wlp6s0/operstate"
out="$(host_apply)"; rc=$?
expect "Wi-Fi up: exit 1" test "${rc}" -eq 1
expect "... naming the interface, and --radios on" bash -c '[[ "$1" == *"Wi-Fi is up here (wlp6s0)"* && "$1" == *"--radios on"* ]]' _ "${out}"
expect "... nothing written, nothing blocked" bash -c '[[ ! -e "$1" && "$2$3" == 00 ]]' _ "${RADIOS}" "$(soft rfkill0)" "$(soft rfkill1)"
echo down >"${F}/class/net/wlp6s0/operstate"
out="$(host_apply --check)"
expect "--check before: both radios on, named" has "${out}" "FAIL  Wi-Fi or Bluetooth is on (phy0, hci0)"
out="$(host_apply)"; rc=$?
expect "Wi-Fi down: exit 0" test "${rc}" -eq 0
expect "... cfg80211 and bluetooth refused from the next boot" test "$(grep -v '^#' "${RADIOS}" | paste -sd '|')" = \
  "install cfg80211 /bin/false|install bluetooth /bin/false"
expect "... both radios blocked now, the modem left alone" test "$(soft rfkill0)$(soft rfkill1)$(soft rfkill2)" = 110
expect "... saying so" bash -c '[[ "$1" == *"Blocked phy0 now."* && "$1" == *"Blocked hci0 now."* ]]' _ "${out}"
out="$(host_apply --check)"
expect "--check: the file and both radios blocked" bash -c '[[ "$1" == *"OK    Wi-Fi and Bluetooth get no driver from each boot"* && "$1" == *"OK    Wi-Fi and Bluetooth are blocked (phy0, hci0)"* ]]' _ "${out}"
expect "... and no FAIL for them" lacks "${out}" "FAIL  Wi-Fi"
out="$(host_apply)"
expect "again: nothing to change" has "${out}" "Nothing to change"
echo 1 >"${F}/class/rfkill/rfkill1/hard"
echo 0 >"${F}/class/rfkill/rfkill1/soft"
out="$(host_apply --check)"
expect "Bluetooth off by its switch alone: blocked" has "${out}" "OK    Wi-Fi and Bluetooth are blocked (phy0, hci0)"
rm -rf "${F}/class/rfkill/rfkill0" "${F}/class/rfkill/rfkill1"
out="$(host_apply --check)"
expect "after the boot, neither driver: says so" has "${out}" "OK    no Wi-Fi or Bluetooth radio has a driver on the host"

radio rfkill0 wlan phy0 1
echo 1 >"${SAVED}/pci-0000:06:00.0:wlan"
echo 1 >"${SAVED}/pci-0000:06:00.0-usb-0:1:1.0:bluetooth"
echo 1 >"${SAVED}/pci-0000:07:00.0:wwan"
out="$(host_apply --radios on)"; rc=$?
expect "--radios on: exit 0" test "${rc}" -eq 0
expect "... no driver refused" test -z "$(grep -v '^#' "${RADIOS}")"
expect "... Wi-Fi unblocked, saying so" bash -c '[[ "$1" == 0 && "$2" == *"Unblocked phy0."* ]]' _ "$(soft rfkill0)" "${out}"
expect "... and the blocks systemd-rfkill kept for Wi-Fi and Bluetooth gone, the modem's kept" test "$(ls "${SAVED}")" = "pci-0000:07:00.0:wwan"
out="$(host_apply)"
expect "again, without --radios: left on, nothing to change" bash -c '[[ -z "$(grep -v "^#" "$1")" && "$2" == *"Nothing to change"* ]]' _ "${RADIOS}" "${out}"
out="$(host_apply --check)"
expect "--check: left on, noted" has "${out}" "NOTE  Wi-Fi and Bluetooth are left on, by --radios on"
out="$(host_apply --radios off)"
expect "--radios off: refused again from the next boot, and blocked now" bash -c '[[ -n "$(grep -v "^#" "$1")" && "$2" == 1 ]]' _ "${RADIOS}" "$(soft rfkill0)"

section "14. the HDD's thin pool"
# The host's disks as /dev/disk/by-id names them: the SSD, the HDD for the
# pool with the empty GPT Proxmox's Initialize Disk leaves, the media VM's
# partitioned library, a USB disk and another blank HDD. LVM, wipefs, lsblk
# and pvesm answer from files and log what would change.
FD=/fake/dev FB=/fake/by-id FL=/fake/lvm FS=/fake/sigs
mkdir -p "${FD}" "${FB}" "${FL}" "${FS}" /tmp/lvm
n=0
for d in sda sdb sdc sdd sde sr0; do mknod "${FD}/${d}" b 8 $(( 16 * n++ )); done
cat >/fake/disks <<'DISKS'
sda disk 0 sata 238.5G sda1,sda2,sda3
sdb disk 0 sata 1.8T -
sdc disk 0 sata 3.6T sdc1,sdc2
sdd disk 0 usb 1.8T -
sde disk 0 sata 3.6T -
sr0 rom 1 sata 1024M -
DISKS
link() { ln -sfn "${FD}/$2" "${FB}/$1"; }
link ata-Samsung_SSD_860_EVO_250GB_S3Y9NB0K123456A sda
link ata-Samsung_SSD_860_EVO_250GB_S3Y9NB0K123456A-part3 sda
link wwn-0x5000c500a1b2c3d4 sdb
link ata-ST2000DM008-2UB102_ZFL5ABCD sdb
link ata-WDC_WD40EFPX-68C6CN0_WD-WX12A3456789 sdc
link usb-WD_Elements_25A1_575836314445-0:0 sdd
link ata-WDC_WD40EFPX-68C6CN0_WD-WX98B7654321 sde
link ata-HL-DT-ST_DVDRAM_GH24NSD1_K1234 sr0
HDD="${FB}/ata-ST2000DM008-2UB102_ZFL5ABCD" SPARE="${FB}/ata-WDC_WD40EFPX-68C6CN0_WD-WX98B7654321"
printf 'PMBR\ngpt\n' >"${FS}/sdb"
printf 'PMBR\ngpt\n' >"${FS}/sdc"
cat >/tmp/lvm/lsblk <<'STUB'
#!/bin/bash
line="$(awk -v n="${3##*/}" '$1 == n' /fake/disks)"
[[ -n "${line}" ]] || exit 32
read -r name type rm tran size kids <<<"${line}"
case "$1 $2" in
  "-ndro TYPE") echo "${type}" ;;
  "-ndro RM") echo "${rm}" ;;
  "-ndro TRAN") echo "${tran}" ;;
  "-ndro SIZE") echo "${size}" ;;
  "-nro NAME") echo "${name}"; [[ "${kids}" == - ]] || tr ',' '\n' <<<"${kids}" ;;
  *) echo "lsblk $*: not in this test" >&2; exit 1 ;;
esac
STUB
cat >/tmp/lvm/wipefs <<'STUB'
#!/bin/bash
dev="${*: -1}"
case "$1" in
  --noheadings) cat "/fake/sigs/${dev##*/}" 2>/dev/null ;;
  -q) echo "wipefs $*" >>/tmp/calls; : >"/fake/sigs/${dev##*/}" ;;
  *) echo "wipefs $*: not in this test" >&2; exit 1 ;;
esac
STUB
cat >/tmp/lvm/lvm <<'STUB'
#!/bin/bash
L=/fake/lvm cmd="${0##*/}" last="${*: -1}"
lv="${L}/lv-${last/\//-}"
case "${cmd}" in
  pvcreate) echo "${cmd} $*" >>/tmp/calls; echo LVM2_member >"/fake/sigs/${last##*/}" ;;
  vgcreate) echo "${cmd} $*" >>/tmp/calls; echo "$2" >"${L}/vg-$1" ;;
  lvcreate) echo "${cmd} $*" >>/tmp/calls; echo '1814.88 0.00 1.05' >"${L}/lv-hdd-hdd"; echo '  1814.88 ' >"${L}/thin-hdd" ;;
  vgs) [[ -e "${L}/vg-$1" ]] || exit 5 ;;
  pvs)
    case "$*" in
      *"-o pv_size "*) echo "  1953514584.00" ;;
      *"-o pv_name,vg_name"*) for v in "${L}"/vg-*; do [[ -e "${v}" ]] && echo "  $(cat "${v}") ${v##*/vg-}"; done ;;
    esac ;;
  lvs)
    case "$*" in
      *"-o lv_attr "*) [[ -e "${lv}" ]] || exit 5; echo "  twi-a-tz--" ;;
      *"-o lv_size,data_percent,metadata_percent "*) [[ -e "${lv}" ]] || exit 5; echo "  $(cat "${lv}")" ;;
      *"-o lv_size,pool_lv "*) [[ -e "${L}/vg-${last}" ]] || exit 5; cat "${L}/thin-${last}" 2>/dev/null ;;
      *"-o lv_size "*) [[ -e "${lv}" ]] || exit 5; echo "  $(cut -d' ' -f1 "${lv}")" ;;
      *) echo "lvs $*: not in this test" >&2; exit 1 ;;
    esac ;;
  pvesm)
    [[ "$1" != list ]] || { cat "${L}/list-$2" 2>/dev/null; exit 0; }
    echo "${cmd} $*" >>/tmp/calls
    printf '\n%s: %s\n\tthinpool %s\n\tvgname %s\n\tcontent %s\n' "$2" "$3" "$7" "$5" "$9" >>/etc/pve/storage.cfg ;;
esac
STUB
chmod 0755 /tmp/lvm/lsblk /tmp/lvm/wipefs /tmp/lvm/lvm
for c in pvcreate vgcreate lvcreate vgs pvs lvs pvesm; do ln -sfn lvm "/tmp/lvm/${c}"; done
# The SSD's pool as the installer leaves it on 250 GB, the four LAN VMs'
# 144 GiB of disks on its 137.
echo /fake/dev/sda3 >"${FL}/vg-pve"
echo '137.00 61.20 2.40' >"${FL}/lv-pve-data"
printf '  64.00 data\n  32.00 data\n  32.00 data\n  16.00 data\n  8.00 \n  69.37 \n' >"${FL}/thin-pve"
cat >/etc/pve/storage.cfg <<'CFG'
dir: local
	path /var/lib/vz
	content iso,vztmpl,backup

lvmthin: local-lvm
	thinpool data
	vgname pve
	content rootdir,images
CFG
printf 'scsi1: %s,backup=0,iothread=1\n' "${FB}/ata-WDC_WD40EFPX-68C6CN0_WD-WX12A3456789" >>/etc/pve/qemu-server/101.conf
pool_apply() {
  sed -e "s#^SYS=/sys\$#SYS=${F}#" -e "s#^PROC=/proc\$#PROC=${P}#" -e "s#^BYID=/dev/disk/by-id\$#BYID=${FB}#" "${S}" |
    PATH="/tmp/lvm:${PATH}" bash -s -- "$@" 2>&1
}
: >/tmp/calls

out="$(pool_apply --check)"
expect "--check: the SSD's pool and its use" has "${out}" "OK    storage local-lvm's thin pool, pve/data, has 61.20% of its 137 GiB and 2.40% of its metadata in use"
expect "... its guests' disks past it noted" has "${out}" "NOTE  the guest disks on pve/data add up to 144 GiB of its 137, which holds while what they write fits it"
expect "... and no storage hdd noted" has "${out}" "NOTE  there is no storage hdd, so the apps and personal VMs keep their images and archives on the SSD"
out="$(pool_apply --hdd /dev/sdb)"; rc=$?
expect "--hdd /dev/sdb: refused for a name that can change" bash -c '[[ $1 -eq 1 && "$2" == *"is not a whole disk under /dev/disk/by-id"* ]]' _ "${rc}" "${out}"
out="$(pool_apply --hdd "${FB}/ata-WDC_WD40EFPX-68C6CN0_WD-WX12A3456789")"; rc=$?
expect "the media VM's library disk: refused, its partitions named" bash -c '[[ $1 -eq 1 && "$2" == *"holds sdc1, sdc2, and the pool takes the disk whole"* ]]' _ "${rc}" "${out}"
out="$(pool_apply --hdd auto)"; rc=$?
expect "auto with two blank HDDs: refused, naming both by maker" bash -c '[[ $1 -eq 1 && "$2" == *"found 2 blank disks (${3}, ${4})"* ]]' _ "${rc}" "${out}" "${HDD}" "${SPARE}"
expect "... and neither the USB disk nor the DVD drive" bash -c '[[ "$1" != *usb-* && "$1" != *DVDRAM* ]]' _ "${out}"
expect "... nothing changed" bash -c '[[ ! -s /tmp/calls && ! -e /fake/lvm/vg-hdd ]]'
printf 'scsi2: %s,backup=0\n' "${SPARE}" >>/etc/pve/qemu-server/101.conf
out="$(pool_apply --hdd "${SPARE}")"; rc=$?
expect "a disk VM 101 has: refused" has "${out}" "is VM 101's, so the pool cannot take it"
out="$(pool_apply --check --hdd auto)"; rc=$?
expect "--check --hdd auto: the one blank disk left, by its maker's name" has "${out}" "--hdd auto: ${HDD}, 1.8T."
expect "... and no storage hdd yet fails" bash -c '[[ $1 -eq 1 && "$2" == *"FAIL  there is no storage hdd: this script without --check makes it, on ${3}"* ]]' _ "${rc}" "${out}" "${HDD}"
out="$(pool_apply --hdd auto)"; rc=$?
expect "--hdd auto: exit 0" test "${rc}" -eq 0
expect "... the empty GPT wiped, then the pool made as Proxmox sizes 1.82 TiB" test "$(paste -sd '|' /tmp/calls)" = \
  "wipefs -q -a /fake/dev/sdb|pvcreate --metadatasize 250k /fake/dev/sdb|vgcreate hdd /fake/dev/sdb|lvcreate --type thin-pool -L 1903051864K --poolmetadatasize 16777216K -n hdd hdd|pvesm add lvmthin hdd --vgname hdd --thinpool hdd --content rootdir,images"
expect "... saying so" bash -c '[[ "$1" == *"Made the thin pool hdd/hdd across ${2}, of 1815 GiB."* && "$1" == *"Storage hdd holds the apps and personal VMs'"'"' data disks"* ]]' _ "${out}" "${HDD}"
: >/tmp/calls
out="$(pool_apply --hdd auto)"
expect "again: nothing to change, nothing called" bash -c '[[ "$1" == *"Nothing to change"* && ! -s /tmp/calls ]]' _ "${out}"
out="$(pool_apply --hdd "${HDD}")"
expect "... and by the disk's name" has "${out}" "Nothing to change"
out="$(pool_apply --check)"
expect "--check: the new pool and its use" has "${out}" "OK    storage hdd's thin pool, hdd/hdd, has 0.00% of its 1815 GiB and 1.05% of its metadata in use"
expect "... and no storage hdd note" lacks "${out}" "there is no storage hdd"
printf '%s\n' 'Volid             Format  Type          Size VMID' 'hdd:vm-101-disk-0 raw     images 68719476736 101' \
  'hdd:vm-103-disk-0 raw     images 68719476736 103' >"${FL}/list-hdd"
out="$(pool_apply --check)"
expect "a data disk whose VM is gone: noted, with the way to keep it" has "${out}" "NOTE  storage hdd holds hdd:vm-103-disk-0, which no guest claims: the data disk of a VM 103 now gone. proxmox-vm.sh --vmid 103 --hdd keep attaches it"
expect "... and not one VM 101 has" lacks "${out}" "hdd:vm-101-disk-0, which"
rm -f "${FL}/list-hdd"
out="$(pool_apply --hdd "${FB}/ata-WDC_WD40EFPX-68C6CN0_WD-WX12A3456789")"; rc=$?
expect "--hdd another disk, once the pool is made: refused" has "${out}" "Volume group hdd is on /fake/dev/sdb already, not ${FB}/ata-WDC_WD40EFPX-68C6CN0_WD-WX12A3456789."
echo '1814.88 93.10 20.00' >"${FL}/lv-hdd-hdd"
out="$(pool_apply --check)"; rc=$?
expect "the pool 93% full: --check fails it" bash -c '[[ $1 -eq 1 && "$2" == *"FAIL  storage hdd'"'"'s thin pool, hdd/hdd, has 93.10% of its 1815 GiB and 20.00% of its metadata in use. Full, it fails every write"* ]]' _ "${rc}" "${out}"
mv "${FL}/vg-hdd" "${FL}/vg-hdd.gone"
mv "${FL}/lv-hdd-hdd" "${FL}/lv-hdd-hdd.gone"
out="$(pool_apply --check)"
expect "the HDD gone: --check fails its pool" has "${out}" "FAIL  storage hdd's thin pool, hdd/hdd, is missing or inactive: its disk is gone or failed"
mv "${FL}/vg-hdd.gone" "${FL}/vg-hdd"
echo '1814.88 0.00 1.05' >"${FL}/lv-hdd-hdd"
rm -f "${FL}/lv-hdd-hdd.gone"
sed -i '/^lvmthin: hdd$/,$d' /etc/pve/storage.cfg
: >/tmp/calls
out="$(pool_apply --hdd auto)"; rc=$?
expect "a pool made in Proxmox's Disks > LVM-Thin, without the storage: adopted" bash -c '[[ $1 -eq 0 && "$(cat /tmp/calls)" == "pvesm add lvmthin hdd --vgname hdd --thinpool hdd --content rootdir,images" ]]' _ "${rc}"
sed -i '/^lvmthin: hdd$/,$d' /etc/pve/storage.cfg
printf 'dir: hdd\n\tpath /mnt/hdd\n\tcontent backup\n' >>/etc/pve/storage.cfg
out="$(pool_apply --hdd auto)"; rc=$?
expect "a storage hdd of another kind: refused" bash -c '[[ $1 -eq 1 && "$2" == *"Storage hdd in /etc/pve/storage.cfg is not the thin pool hdd/hdd that --hdd makes"* ]]' _ "${rc}" "${out}"

section "15. the disks' health"
# smartctl answers from /fake/smart: --scan lists three disks, and each one's
# -H and -c answers, exit status and sleep are files. apt-get's install of
# bsd-mailx makes a mail that logs what it would send, df answers from files,
# and systemctl keeps what is enabled and whether smartd runs.
SM=/fake/smart SCONF=/etc/smartmontools/selfhost.conf SDROP=/etc/systemd/system/smartmontools.service.d/selfhost.conf
DBIN=/usr/local/sbin/selfhost-disks DFOUND=/var/lib/selfhost-disks/found
mkdir -p "${SM}" /tmp/disks
printf '/dev/%s -d sat # /dev/%s [SAT], ATA device\n' sda sda sdb sdb sdc sdc >"${SM}/scan"
for d in sda sdb sdc; do
  echo 'SMART overall-health self-assessment test result: PASSED' >"${SM}/${d}.H"
  printf 'Self-test execution status:      (   0)\tThe previous self-test routine completed\n' >"${SM}/${d}.c"
done
cat >/usr/local/sbin/smartctl <<'STUB'
#!/bin/bash
[[ "$1" == --scan ]] && { cat /fake/smart/scan; exit 0; }
d="${*: -1}" && d="${d##*/}"
if [[ " $* " == *" -n standby "* && -e "/fake/smart/${d}.asleep" ]]; then echo "Device is in STANDBY mode, exit(2)"; exit 2; fi
case " $* " in
  *" -H "*) cat "/fake/smart/${d}.H"; exit "$(cat "/fake/smart/${d}.rc" 2>/dev/null || echo 0)" ;;
  *" -c "*) cat "/fake/smart/${d}.c"; exit 0 ;;
esac
echo "smartctl $*: not in this test" >&2
exit 1
STUB
cat >/usr/local/sbin/systemctl <<'STUB'
#!/bin/bash
echo "systemctl $*" >>/tmp/calls
case "$1" in
  is-active) [[ -e /tmp/smartd-runs ]] ;;
  is-enabled) grep -qx -- "${*: -1}" /tmp/enabled 2>/dev/null ;;
  enable) [[ "$2" == --now ]] && shift; echo "$2" >>/tmp/enabled ;;
  restart) [[ "$2" == smartmontools.service && ! -e /tmp/smartd-fails ]] && touch /tmp/smartd-runs ;;
  daemon-reload|disable|start|reload|suspend|poweroff) ;;
  *) echo "systemctl $*: not in this test" >&2; exit 1 ;;
esac
STUB
cat >/tmp/disks/apt-get <<'STUB'
#!/bin/bash
if [[ " $* " == *" install "*" bsd-mailx "* || " $* " == *" install "*" bsd-mailx" ]]; then
  echo "apt-get $*" >>/tmp/calls
  printf '#!/bin/bash\n[[ -e /tmp/mail-fails ]] && exit 1\n{ echo "To: ${*: -1}"; echo "Subject: $2"; cat; echo "--"; } >>/tmp/mails\n' >/usr/bin/mail
  chmod 0755 /usr/bin/mail
  exit 0
fi
exec /usr/bin/apt-get "$@"
STUB
cat >/tmp/disks/df <<'STUB'
#!/bin/bash
if [[ " $* " == *" -Pi "* ]]; then f=/fake/dfi; else f=/fake/df; fi
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
cat "${f}"
STUB
chmod 0755 /usr/local/sbin/smartctl /usr/local/sbin/systemctl /tmp/disks/apt-get /tmp/disks/df
printf '/dev/mapper/pve-root 71724152 21517245 46520172 32%% /\n/dev/sda2 1046512 12000 1034512 2%% /boot/efi\n' >/fake/df
printf '/dev/mapper/pve-root 4587520 91750 4495770 2%% /\n/dev/sda2 0 0 0 - /boot/efi\n' >/fake/dfi
cat >/etc/pve/storage.cfg <<'CFG'
dir: local
	path /var/lib/vz
	content iso,vztmpl,backup

lvmthin: local-lvm
	thinpool data
	vgname pve
	content rootdir,images

lvmthin: hdd
	thinpool hdd
	vgname hdd
	content rootdir,images
CFG
echo '1814.88 0.00 1.05' >"${FL}/lv-hdd-hdd"
rm -f /usr/bin/mail /tmp/mails /tmp/enabled /tmp/smartd-runs /root/.forward
disk_apply() {
  sed -e "s#^SYS=/sys\$#SYS=${F}#" -e "s#^PROC=/proc\$#PROC=${P}#" -e "s#^BYID=/dev/disk/by-id\$#BYID=${FB}#" "${S}" |
    PATH="/tmp/disks:/tmp/lvm:${PATH}" bash -s -- "$@" 2>&1
}
disks() { PATH="/tmp/disks:/tmp/lvm:${PATH}" "${DBIN}" "$@" 2>&1; }
H="$(hostname)"
: >/tmp/calls

echo 'SMART overall-health self-assessment test result: FAILED!' >"${SM}/sdc.H"
echo 8 >"${SM}/sdc.rc"
touch "${SM}/sdb.asleep"
out="$(disk_apply --check)"
expect "--check before: smartd's file, smartd, mail, root's mail and selfhost-disks each fail" bash -c '
  for want in "FAIL  /etc/smartmontools/selfhost.conf or /etc/systemd/system/smartmontools.service.d/selfhost.conf is not as this script writes it" \
    "FAIL  smartd is not running" "FAIL  /usr/bin/mail is missing, so smartd'"'"'s warnings never leave the host" \
    "FAIL  /root/.forward does not hand root'"'"'s mail to Proxmox'"'"'s notifications" \
    "FAIL  selfhost-disks or its units are not as this script writes them" "FAIL  selfhost-disks.timer is not enabled"; do
    [[ "$1" == *"${want}"* ]] || { echo "missing: ${want}"; exit 1; }
  done' _ "${out}"
expect "... a disk that passes, one asleep and not woken, one failing" bash -c '[[ "$1" == *"OK    /dev/sda passes its own health check"* &&
  "$1" == *"NOTE  /dev/sdb is asleep, so it was not asked"* && "$1" == *"FAIL  /dev/sdc says it is failing (smartctl -H)"* ]]' _ "${out}"

out="$(disk_apply)"; rc=$?
expect "the apply: exit 0" test "${rc}" -eq 0
expect "... bsd-mailx installed, as /usr/bin/mail was missing" grep -q '^apt-get install -y -qq --no-install-recommends bsd-mailx$' /tmp/calls
expect "... smartd's own file, every disk with the self-tests and daily warnings" grep -qx \
  'DEVICESCAN -d removable -a -n standby,48,q -s (S/../.././13|L/../0\[1-7\]/7/13) -m root -M daily -M exec /usr/share/smartmontools/smartd-runner' "${SCONF}"
expect "... smartd started on it, Proxmox's options kept" bash -c 'grep -qx "ExecStart=/usr/sbin/smartd -n \$smartd_opts --configfile=$1" "$2" &&
  grep -qx "systemctl restart smartmontools.service" /tmp/calls' _ "${SCONF}" "${SDROP}"
expect "... selfhost-disks executable and its timer on" bash -c '[[ -x "$1" ]] && grep -qx "systemctl enable --now selfhost-disks.timer" /tmp/calls' _ "${DBIN}"
expect "... and root mailed one test of the way" bash -c '[[ "$(grep -c "^Subject: " /tmp/mails)" == 1 ]] && grep -qx "Subject: $1: its disks'"'"' warnings come here" /tmp/mails && grep -qx "To: root" /tmp/mails' _ "${H}"
expect "... saying so" bash -c '[[ "$1" == *"smartd watches every disk"* && "$1" == *"Mailed root a test"* && "$1" == *"selfhost-disks checks hourly"* ]]' _ "${out}"
out="$(disk_apply)"
expect "again: nothing to change, and no second mail" bash -c '[[ "$1" == *"Nothing to change"* && "$(grep -c "^Subject: " /tmp/mails)" == 1 ]]' _ "${out}"

echo '|/usr/libexec/proxmox-mail-forward' >/root/.forward
rm -f "${SM}/sdc.rc"
echo 'SMART overall-health self-assessment test result: PASSED' >"${SM}/sdc.H"
out="$(disk_apply --check)"
expect "--check after: each part OK" bash -c '
  for want in "OK    smartd reads /etc/smartmontools/selfhost.conf" "OK    smartd runs" "OK    /usr/bin/mail is there" \
    "OK    root'"'"'s mail goes to Proxmox'"'"'s notifications (/root/.forward)" "OK    selfhost-disks and its timer are as this script writes them" \
    "OK    selfhost-disks --dry-run: Each thin pool is under 90% and each filesystem under 85%." "OK    /dev/sdc passes its own health check"; do
    [[ "$1" == *"${want}"* ]] || { echo "missing: ${want}"; exit 1; }
  done' _ "${out}"
rm -f /tmp/smartd-runs
echo 'root@example.org' >/root/.forward
out="$(disk_apply --check)"
expect "smartd stopped and root's mail sent elsewhere: --check fails both" bash -c '[[ "$1" == *"FAIL  smartd is not running"* &&
  "$1" == *"FAIL  /root/.forward does not hand"* ]]' _ "${out}"
echo '|/usr/libexec/proxmox-mail-forward' >/root/.forward
out="$(disk_apply)"
expect "the apply starts smartd again, writing nothing" bash -c '[[ -e /tmp/smartd-runs && "$1" == *"smartd watches every disk"* && "$1" != *"Wrote "* ]]' _ "${out}"
expect "... and mails no test for it" test "$(grep -c '^Subject: ' /tmp/mails)" -eq 1

: >/tmp/mails
out="$(disks --dry-run)"; rc=$?
expect "selfhost-disks --dry-run with all well: exit 0" bash -c '[[ $1 -eq 0 && "$2" == "Each thin pool is under 90% and each filesystem under 85%." ]]' _ "${rc}" "${out}"
disks >/dev/null
expect "... and a run mails nothing" bash -c '[[ ! -s /tmp/mails && ! -e "$1" ]]' _ "${DFOUND}"
echo '1814.88 93.10 1.05' >"${FL}/lv-hdd-hdd"
out="$(disks --dry-run)"; rc=$?
expect "the HDD's pool 93% full: --dry-run exits 1, saying so, and mails nothing" bash -c '[[ $1 -eq 1 && "$2" == "Storage hdd'"'"'s thin pool, hdd/hdd, has 93.10% of its 1815 GiB and 1.05% of its metadata in use, past 90% of either. Full, it fails every write of every guest disk on it." && ! -s /tmp/mails ]]' _ "${rc}" "${out}"
disks >/dev/null; rc=$?
expect "... a run mails root at once, the pool in the subject" bash -c '[[ $1 -eq 0 ]] && grep -qx "Subject: $2: storage hdd'"'"'s thin pool is 93% full" /tmp/mails && grep -q "^Storage hdd'"'"'s thin pool, hdd/hdd, has 93.10%" /tmp/mails' _ "${rc}" "${H}"
expect "... and keeps what it told" test "$(cat "${DFOUND}")" = "full hdd/hdd"
echo '1814.88 95.40 1.05' >"${FL}/lv-hdd-hdd"
disks >/dev/null
expect "fuller within the day: no second mail" test "$(grep -c '^Subject: ' /tmp/mails)" -eq 1
touch -d '25 hours ago' "${DFOUND}"
disks >/dev/null
expect "a day on, still full: reminded" bash -c '[[ "$(grep -c "^Subject: " /tmp/mails)" == 2 ]] && grep -qx "Subject: $1: storage hdd'"'"'s thin pool is 95% full" /tmp/mails' _ "${H}"
sed -i 's/ 32% \/$/ 87% \//' /fake/df
disks >/dev/null
expect "the root filesystem 87% full as well: told at once, with both" bash -c '[[ "$(grep -c "^Subject: " /tmp/mails)" == 3 ]] &&
  grep -qx "Subject: $1: storage hdd'"'"'s thin pool is 95% full, and 1 more" /tmp/mails && grep -qx "/ has used 87% of its space, past 85%." /tmp/mails' _ "${H}"
sed -i 's/ 2% \/$/ 91% \//' /fake/dfi
touch /tmp/mail-fails
disks >/dev/null; rc=$?
rm -f /tmp/mail-fails
expect "its inodes too, and mail failing: exit 1, and what it told kept" bash -c '[[ $1 -eq 1 && "$(paste -sd "|" "$2")" == "full hdd/hdd|space /" ]]' _ "${rc}" "${DFOUND}"
disks >/dev/null
expect "... so the next run tells it" bash -c '[[ "$(grep -c "^Subject: " /tmp/mails)" == 4 ]] && grep -qx "/ has used 91% of its inodes, past 85%: no file can be made once they are gone." /tmp/mails'
echo '1814.88 10.00 91.00' >"${FL}/lv-hdd-hdd"
sed -i 's/ 87% \/$/ 32% \//' /fake/df
sed -i 's/ 91% \/$/ 2% \//' /fake/dfi
disks >/dev/null
expect "the pool's metadata alone past 90%: named in the subject" grep -qx "Subject: ${H}: storage hdd's thin pool has used 91% of its metadata" /tmp/mails
mv "${FL}/lv-hdd-hdd" "${FL}/lv-hdd-hdd.gone"
disks >/dev/null
expect "the HDD's pool gone: told at once" grep -qx "Subject: ${H}: storage hdd's thin pool is missing" /tmp/mails
mv "${FL}/lv-hdd-hdd.gone" "${FL}/lv-hdd-hdd"
echo '1814.88 10.00 1.05' >"${FL}/lv-hdd-hdd"
disks >/dev/null
expect "all well again: told once, and nothing kept" bash -c 'grep -qx "Subject: $1: the disks are well again" /tmp/mails && [[ ! -e "$2" ]]' _ "${H}" "${DFOUND}"
n="$(grep -c '^Subject: ' /tmp/mails)"
disks >/dev/null
expect "... and not again" test "$(grep -c '^Subject: ' /tmp/mails)" -eq "${n}"

out="$(disk_apply --quiet-hours home.example.net)"
expect "the quiet hours on again, without --sleep" test -x "${QBIN}"
answer -60 60
echo "$(( $(date +%s) - 300 )) 0" >"${QSTATE}/sample"
rm -f "${SM}/sdb.asleep"
printf 'Self-test execution status:      ( 249)\tSelf-test routine in progress...\n\t\t\t\t\t90%% of test remaining.\n' >"${SM}/sdb.c"
out="$(PATH="/tmp/disks:${PATH}" "${QBIN}" --dry-run 2>&1)"
expect "the quiet hours held while a disk runs its self-test" has "${out}" "a disk's self-test runs (sdb)"
touch "${SM}/sdb.asleep"
out="$(PATH="/tmp/disks:${PATH}" "${QBIN}" --dry-run 2>&1)"
expect "... and a disk asleep not asked, so nothing holds" bash -c '[[ "$1" == *"Would poweroff now"* && "$1" != *"self-test runs"* ]]' _ "${out}"

section "16. the kernel's settings"
# Run as on the host itself again, beside what Proxmox VE 9 ships for a boot
# to apply, one of its files given a setting of the estate's too. The kernel
# here is the machine's, so systemd-sysctl is a stand-in, which prints the
# files a boot reads in the order it reads them and applies none.
KERNEL=/etc/sysctl.d/zz-selfhost-hardening.conf
mkdir -p /usr/lib/sysctl.d
printf 'net.bridge.bridge-nf-call-iptables = 0\nfs.aio-max-nr = 1048576\n' >/usr/lib/sysctl.d/10-pve.conf
printf 'net.ipv4.conf.all.rp_filter = 2\nkernel.printk = 7 4 1 7\n' >/usr/lib/sysctl.d/pve-firewall.conf
cat >/tmp/host/systemd-sysctl <<'STUB'
#!/bin/bash
echo "systemd-sysctl $*" >>/tmp/calls
[[ "$1" == --cat-config ]] || exit 0
while read -r _ file; do
  echo "# ${file}"
  grep -vE '^[[:space:]]*([#;]|$)' "${file}"
done < <(find /etc/sysctl.d /usr/lib/sysctl.d -name '*.conf' -printf '%f %p\n' | LC_ALL=C sort)
STUB
chmod 0755 /tmp/host/systemd-sysctl
kernel_apply() {
  sed -e "s#^SYS=/sys\$#SYS=${F}#" -e "s#^PROC=/proc\$#PROC=${P}#" \
    -e "s#^SYSCTL_APPLY=/usr/lib/systemd/systemd-sysctl\$#SYSCTL_APPLY=/tmp/host/systemd-sysctl#" "${S}" |
    PATH="/tmp/host:${PATH}" bash -s -- "$@" 2>&1
}
rm -f "${KERNEL}"
echo 'kernel.printk = 4 4 1 7' >/etc/sysctl.d/60-selfhost-hardening.conf
: >/tmp/calls
out="$(kernel_apply)"; rc=$?
expect "exit 0" test "${rc}" -eq 0
expect "... the file tools/kernel-hardening.conf is, and applied" bash -c 'cmp -s /tree/tools/kernel-hardening.conf "$1" && grep -qxF "systemd-sysctl $1" /tmp/calls' _ "${KERNEL}"
expect "... the one of its earlier name gone, saying so" bash -c '[[ ! -e /etc/sysctl.d/60-selfhost-hardening.conf &&
  "$2" == *"Removed /etc/sysctl.d/60-selfhost-hardening.conf, which $1 replaces."* ]]' _ "${KERNEL}" "${out}"
out="$(kernel_apply)"
expect "again: nothing to change" has "${out}" "Nothing to change"
out="$(kernel_apply --check)"
expect "--check: a boot reads it after every file of Proxmox's" has "${out}" "OK    ${KERNEL} holds the estate's kernel settings, and no other file has a boot set one otherwise"
echo 'kernel.printk = 3 4 1 3' >/etc/sysctl.d/zzz-later.conf
echo 'net.ipv4.conf.all.accept_redirects = 1' >/etc/sysctl.d/10-early.conf
out="$(kernel_apply --check)"; rc=$?
expect "a file read after it, and one that names a setting it gives by pattern: exit 1" test "${rc}" -eq 1
expect "... naming both, and the files" bash -c '[[ "$1" == *"FAIL  a boot sets the kernel otherwise than the estate: "* &&
  "$1" == *"kernel.printk 3 4 1 3 in /etc/sysctl.d/zzz-later.conf"* && "$1" == *"net.ipv4.conf.all.accept_redirects 1 in /etc/sysctl.d/10-early.conf"* ]]' _ "${out}"
rm -f /etc/sysctl.d/zzz-later.conf /etc/sysctl.d/10-early.conf

section "17. archives the host cannot look up"
# apt-get update answers as trixie's apt does under --error-on=any when the
# host's resolvers fail it, each archive's fetch an error and exit 100, or
# with /tmp/nodns/notfound a repository that answers 404. resolv.conf is a
# file of the test's.
mkdir -p /tmp/nodns
cat >/tmp/nodns/apt-get <<'STUB'
#!/bin/bash
echo "apt-get $*" >>/tmp/calls
[[ " $* " == *" update "* ]] || exec /usr/bin/apt-get "$@"
if [[ -e /tmp/nodns/notfound ]]; then
  echo "E: Failed to fetch http://download.proxmox.com/debian/pve/dists/trixie/InRelease  404  Not Found [IP: 192.0.2.80 80]" >&2
else
  for u in deb.debian.org/debian/dists/trixie/InRelease security.debian.org/debian-security/dists/trixie-security/InRelease \
    deb.debian.org/debian/dists/trixie-backports/InRelease download.proxmox.com/debian/pve/dists/trixie/InRelease; do
    echo "E: Failed to fetch http://${u}  Temporary failure resolving '${u%%/*}'" >&2
  done
fi
echo "E: Some index files failed to download. They have been ignored, or old ones used instead." >&2
exit 100
STUB
chmod 0755 /tmp/nodns/apt-get
nodns_apply() {
  sed -e "s#^RESOLV=/etc/resolv.conf\$#RESOLV=/tmp/resolv.conf#" -e "s#^SYS=/sys\$#SYS=${F}#" -e "s#^PROC=/proc\$#PROC=${P}#" \
    -e "s#^BYID=/dev/disk/by-id\$#BYID=${FB}#" "${S}" | PATH="/tmp/nodns:/tmp/disks:/tmp/lvm:${PATH}" bash -s 2>&1
}
printf 'search home.arpa\nnameserver 192.0.2.53\n' >/tmp/resolv.conf
: >/tmp/calls
out="$(nodns_apply)"; rc=$?
expect "every package in place: exit 0, apt's reasons shown" bash -c '[[ $1 -eq 0 &&
  "$2" == *"  E: Failed to fetch http://download.proxmox.com/debian/pve/dists/trixie/InRelease  Temporary failure resolving '"'"'download.proxmox.com'"'"'"* ]]' _ "${rc}" "${out}"
expect "... each name it could not look up once, and the resolver it asked" has "${out}" \
  "The host could not look up deb.debian.org, download.proxmox.com and security.debian.org, asking 192.0.2.53 (/tmp/resolv.conf)."
expect "... what to set, and what sets it" has "${out}" "Make its resolvers the gateway, then 1.1.1.1 (docs/08-proxmox.md §5): make proxmox-host on the Pi sets them, as --dns does."
expect "... and the rest goes on, installing nothing" bash -c '[[ "$1" == *"The rest goes on."* ]] && ! grep -q "^apt-get install" /tmp/calls' _ "${out}"
touch /tmp/nodns/notfound
out="$(nodns_apply)"; rc=$?
rm -f /tmp/nodns/notfound
expect "a repository answering 404: exit 0, no word of the resolvers" bash -c '[[ $1 -eq 0 && "$2" == *"404  Not Found"* &&
  "$2" == *"apt-get update failed, so the host fetches no update"* && "$2" != *"could not look up"* ]]' _ "${rc}" "${out}"
apt-get purge -y -qq unattended-upgrades >/dev/null 2>&1
printf 'search home.arpa\n' >/tmp/resolv.conf
: >/tmp/calls
out="$(nodns_apply)"; rc=$?
expect "unattended-upgrades to install: exit 1, nothing installed, saying so" bash -c '[[ $1 -eq 1 &&
  "$2" == *"apt-get update failed: the sources above are as written, and nothing was installed."* ]] &&
  ! grep -q "^apt-get install" /tmp/calls && ! dpkg-query -W unattended-upgrades >/dev/null 2>&1' _ "${rc}" "${out}"
expect "... and no resolver named" has "${out}" "asking no resolver (/tmp/resolv.conf)."

finish
