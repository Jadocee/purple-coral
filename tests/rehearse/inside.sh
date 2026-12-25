#!/usr/bin/env bash
# Run as root in a rehearsal's box (rehearse.sh): makes the box the VM as its
# build leaves it, and its namespace lan the rest of the world.
#
#   inside.sh prepare        the world, trust, the account and the Pi's ssh
#   inside.sh world          the world alone, again at each boot of the box
#   inside.sh resolver       systemd-resolved, as the VM's image has it
#   inside.sh lean           without what the VM's image lacks and only the
#                            other hosts install
#   inside.sh pve on|off     what Proxmox's firewall around the VM lets out
#   inside.sh gateway up|no-authentik|absent
#   inside.sh disk DEVICE    a loop device as the VM's data disk, scsi1
#   inside.sh pi COMMAND...  COMMAND as the Pi, whose address it calls from
#   inside.sh state          what a second run of setup must leave alone
#
# R is where the machine reaches the box: root's Podman volume, which the
# rootless VMs never use.
set -euo pipefail
# Podman gives the box the machine's own, which reach nothing from here.
unset http_proxy https_proxy no_proxy all_proxy HTTP_PROXY HTTPS_PROXY NO_PROXY ALL_PROXY
R=/var/lib/containers/rehearsal
# state alone is run where there is no such file, VMNAME in its environment.
# shellcheck source=/dev/null
[[ ! -e "${R}/world.env" ]] || source "${R}/world.env" # DOMAIN PI VM PREFIX NIC VMNAME ACCOUNT
PEER="${NIC:-}"
PEER="${PEER:0:10}-peer"

world() {
  ip netns exec lan true
  grep -qF " ${PI}/" < <(ip -n lan address show dev "${PEER}") || ip -n lan address add "${PI}/${PREFIX##*/}" dev "${PEER}"
  # Every address but the LAN's is the namespace's own, so whatever the VM
  # opens is answered there (lan.py). The LAN's others stay silent.
  # A rule of one's own splits the local table from the main one, without
  # which the kernel looks past neither.
  grep -q '^10:' < <(ip -n lan rule show) || ip -n lan rule add pref 10 lookup main
  ip -n lan route replace throw "${PREFIX}" table local
  ip -n lan route replace local 0.0.0.0/0 dev lo table local
  ip netns exec lan sysctl -qw net.ipv4.icmp_echo_ignore_all=0
  [[ -L /etc/resolv.conf ]] || printf 'nameserver %s\n' "${PI}" >/etc/resolv.conf
  ip route show type unreachable | awk '{print $2}' | while read -r to; do ip route del unreachable "${to}"; done
}

unit() {
  cat >/etc/systemd/system/rehearsal-lan.service <<UNIT
[Unit]
Description=The rest of the world, to this rehearsal's box
After=estate-sandbox.service
Before=ssh.service

[Service]
ExecStartPre=${R}/inside.sh world
ExecStart=/usr/sbin/ip netns exec lan /usr/bin/python3 -I ${R}/lan.py ${DOMAIN} ${PI} ${R}/way-out.sock ${R}/world.crt ${R}/world.key /etc/ssl/certs/ca-certificates.crt ${R}/gateway-mode ${R}/world.log
Restart=on-failure

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable -q --now rehearsal-lan.service
}

# The machine's proxy ends TLS itself, so its authority is trusted here, in
# each container and in each build, as every root is. Verification is as it
# was. Docker Hub is read through Google's mirror of it first, by digest
# alone, since the Hub refuses a crowd.
trust() {
  python3 -I - "${R}/extra-roots.pem" <<'PY'
import re, sys
have = set(re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", open("/etc/ssl/certs/ca-certificates.crt").read(), re.S))
n = 0
for cert in re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", open(sys.argv[1]).read(), re.S):
    if cert not in have:
        n += 1
        open("/usr/local/share/ca-certificates/rehearsal-%03d.crt" % n, "w").write(cert + "\n")
print("%d roots of the machine's and the rehearsal's added" % n)
PY
  update-ca-certificates >/dev/null 2>&1
  mkdir -p /etc/containers/containers.conf.d /etc/containers/registries.conf.d
  cat >/etc/containers/containers.conf.d/95-rehearsal.conf <<'CONF'
[containers]
volumes = ["/etc/ssl/certs/ca-certificates.crt:/etc/ssl/certs/ca-certificates.crt:ro"]
env = ["SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt", "NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt", "REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt", "CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt"]
CONF
  cat >/etc/containers/registries.conf.d/95-rehearsal.conf <<'CONF'
[[registry]]
prefix = "docker.io"
location = "docker.io"
[[registry.mirror]]
location = "mirror.gcr.io"
pull-from-mirror = "digest-only"
CONF
}

# Debian's cloud image resolves names through systemd-resolved, as the VM's
# build leaves it, and the sandbox's image does not.
resolver() {
  local p missing=()
  for p in systemd-resolved libnss-resolve libnss-myhostname; do
    grep -q ' installed$' < <(dpkg-query -W -f '${Status}' "${p}" 2>/dev/null) || missing+=("${p}")
  done
  if (( ${#missing[@]} )); then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "${missing[@]}" >/dev/null
  fi
  install -d /etc/systemd/resolved.conf.d
  printf '[Resolve]\nDNS=%s\n' "${PI}" >/etc/systemd/resolved.conf.d/95-rehearsal.conf
  systemctl enable -q systemd-resolved.service
  systemctl restart systemd-resolved.service
  # The box's own file is a mount of Podman's, which nothing can replace.
  ! mountpoint -q /etc/resolv.conf || umount /etc/resolv.conf
  ln -sfn ../run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
  grep '^hosts:' /etc/nsswitch.conf
}

# The sandbox's image serves every host and has Podman already. What the VM's
# image lacks is taken out: what the packages step is to install, and what
# only the other hosts have, so that a step that would miss it on the VM
# misses it here.
lean() {
  local p have=()
  for p in jq bind9-dnsutils logrotate qrencode keepalived iputils-arping python3-venv \
    podman netavark aardvark-dns crun conmon catatonit libgpgme11t64 gpg gnupg passt uidmap rclone; do
    grep -q ' installed$' < <(dpkg-query -W -f '${Status}' "${p}" 2>/dev/null) && have+=("${p}")
  done
  (( ${#have[@]} == 0 )) || DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq "${have[@]}" >/dev/null 2>&1
}

# The account the VM's build makes: a password sudo asks for, and the Pi's
# key. The box's own let it sudo with none.
account() {
  rm -f /etc/sudoers.d/estate-sandbox
  [[ -e "${R}/pi/password" ]] || (umask 077; python3 -I -c 'import secrets; print(secrets.token_urlsafe(18))' >"${R}/pi/password")
  printf '%s:%s\n' "${ACCOUNT}" "$(<"${R}/pi/password")" | chpasswd
  loginctl disable-linger "${ACCOUNT}" 2>/dev/null || true
  [[ -e "${R}/pi/key" ]] || ssh-keygen -q -t ed25519 -N '' -C pi@estate.test -f "${R}/pi/key"
  install -d -o "${ACCOUNT}" -g "${ACCOUNT}" -m 0700 "/home/${ACCOUNT}/.ssh"
  install -o "${ACCOUNT}" -g "${ACCOUNT}" -m 0600 "${R}/pi/key.pub" "/home/${ACCOUNT}/.ssh/authorized_keys"
  systemctl enable -q --now ssh.service
}

# The Pi's ssh: its key, and the VM's post-quantum host key alone, as
# scripts/ssh-hold.sh holds it.
pi_ssh() {
  local alg=ssh-mldsa44-ed25519 key=/etc/ssh/ssh_host_mldsa44_ed25519_key.pub
  [[ -e "${key}" ]] || { alg=ssh-ed25519 key=/etc/ssh/ssh_host_ed25519_key.pub; echo "note  this box's ssh has no post-quantum host key, so its Ed25519 one is held"; }
  printf '%s %s\n' "${VM}" "$(cut -d' ' -f1,2 "${key}")" >"${R}/pi/known_hosts"
  cat >"${R}/pi/config" <<CONF
Host *
  User ${ACCOUNT}
  IdentityFile ${R}/pi/key
  IdentitiesOnly yes
  UserKnownHostsFile ${R}/pi/known_hosts
  GlobalKnownHostsFile /dev/null
  StrictHostKeyChecking yes
  HostKeyAlgorithms ${alg}
  BindAddress ${PI}
  SendEnv LANG LC_*
CONF
  mkdir -p "${R}/pi/bin"
  printf '#!/bin/sh\nexec /usr/bin/ssh -F %s "$@"\n' "${R}/pi/config" >"${R}/pi/bin/ssh"
  chmod 0755 "${R}/pi/bin/ssh"
}

# What /etc/pve/firewall/<vmid>.fw lets this VM open, imposed where the host
# would: past its network device. Its rules are the VM directory's own
# proxmox-firewall.sh's: DNS and 443 and 3128 on the Pi, and the internet.
pve() {
  ip netns exec lan nft delete table inet pve 2>/dev/null || true
  [[ "$1" == on ]] || return 0
  ip netns exec lan nft -f - <<NFT
table inet pve {
  chain in {
    type filter hook input priority 0; policy drop;
    iifname "lo" accept
    ct state established,related accept
    ip saddr ${VM} ip daddr ${PI} udp dport 53 accept
    ip saddr ${VM} ip daddr ${PI} tcp dport { 53, 443, 3128 } accept
    ip saddr ${VM} ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16 } counter drop
    ip saddr ${VM} accept
  }
}
NFT
}

gateway() {
  ip netns exec lan nft delete table inet gateway 2>/dev/null || true
  printf '%s\n' "$1" >"${R}/gateway-mode"
  [[ "$1" == absent ]] || return 0
  ip netns exec lan nft -f - <<NFT
table inet gateway {
  chain in {
    type filter hook input priority -10; policy accept;
    iifname "${PEER}" ip daddr ${PI} tcp dport { 80, 443 } reject with tcp reset
  }
}
NFT
}

# udev's part for a disk's partitions, as tests/data-disk.sh plays it: the
# box's /dev is its own, so a node for each partition the kernel shows, and
# the name Proxmox's scsi1 has.
disk() {
  local dev="$1"
  [[ -b "${dev}" ]] || mknod "${dev}" b 7 "${dev#/dev/loop}"
  mkdir -p /dev/disk/by-id
  ln -sfn "${dev}" /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1
  cat >/usr/local/sbin/udevadm <<STUB
#!/bin/bash
# A rehearsal's stand-in: a node for each partition of ${dev}.
for p in /sys/class/block/${dev##*/}/${dev##*/}p*; do
  [[ -e "\${p}/dev" ]] || continue
  n="/dev/\${p##*/}"
  rm -f "\${n}"; mknod "\${n}" b \$(tr ':' ' ' <"\${p}/dev")
done
exit 0
STUB
  chmod 0755 /usr/local/sbin/udevadm
}

pi() {
  # What a Pi's terminal has, a locale the VM lacks among it.
  export PATH="${R}/pi/bin:/usr/local/bin:/usr/bin:/bin" LANG=en_GB.UTF-8 TERM="${TERM:-xterm-256color}" HOME="${R}/pi"
  VM_NAME="the ${VMNAME} VM" VM_SUDO_PASSWORD="$(<"${R}/pi/password")" VM_MULLVAD_ACCOUNT="" \
    exec ip netns exec lan "$@"
}

# One line for each thing setup makes, that a second run must leave as it is.
# A command as the stack's account, with its session and home.
as_stack() {
  local uid
  uid="$(id -u "${VMNAME}")"
  systemd-run --quiet --wait --collect --pipe "--uid=${uid}" "--setenv=XDG_RUNTIME_DIR=/run/user/${uid}" "--setenv=HOME=$(getent passwd "${uid}" | cut -d: -f6)" --working-directory=/ "$@"
}
# A service as if no setup had ever made it: its unit, its container, its
# image, and the layers a build would take up again.
forget() {
  local name="${VMNAME}-$1" image
  image="$(as_stack podman inspect --format '{{.Image}}' "${name}" </dev/null)" || { echo "no container ${name}" >&2; return 1; }
  rm -f "/etc/containers/systemd/users/$(id -u "${VMNAME}")/${name}.container"
  as_stack systemctl --user stop "${name}.service" </dev/null
  as_stack systemctl --user daemon-reload </dev/null
  as_stack podman image rm --force "${image}" </dev/null >/dev/null
  as_stack podman image prune --force </dev/null >/dev/null
  ! as_stack podman image exists "${image}" </dev/null || { echo "the image of ${name} is still there" >&2; return 1; }
  echo "${name}: its unit, container and image are gone."
}

state() {
  local u uid
  find /opt/selfhost/"${VMNAME}" -maxdepth 1 -name .env -printf 'env %p %m %u ' -exec sha256sum {} + | sed 's/  .*//'
  # Every file under /etc, but what a login or a boot writes, and what sudo's
  # switch and the box itself keep.
  find /etc -xdev -type f ! -path '/etc/ssl/certs/*' ! -name '*.lock' ! -path '/etc/estate-sandbox/*' ! -path '/etc/ld.so.cache' -print0 |
    sort -z | xargs -0 sha256sum
  find /etc /usr/local /opt/selfhost/"${VMNAME}" -xdev \( -type l -printf 'link %p -> %l\n' \) -o \( -printf 'mode %p %m %U:%G\n' \) |
    grep -v -E '^(mode|link) (/etc/ssl/certs/|/opt/selfhost/[a-z]+/scripts/__pycache__)' | sort
  find /usr/local -xdev -type f -print0 | sort -z | xargs -0 -r sha256sum
  # The apps' own folders: whose each is, and never what an app writes there.
  find "$(sed -n 's/^CONFIG_ROOT=//p' /opt/selfhost/"${VMNAME}"/.env)" -maxdepth 3 -type d -printf 'tree %p %m %U:%G\n' 2>/dev/null | sort
  uid="$(id -u "${VMNAME}" 2>/dev/null)" && [[ -d "/run/user/${uid}" ]] || return 0
  cat /etc/passwd /etc/group /etc/subuid | sed 's/^/account /'
  u=(systemd-run --quiet --wait --collect --pipe "--uid=${uid}" "--setenv=XDG_RUNTIME_DIR=/run/user/${uid}" "--setenv=HOME=$(getent passwd "${uid}" | cut -d: -f6)" --working-directory=/)
  "${u[@]}" podman ps -a --no-trunc --format 'container {{.Names}} {{.ID}} started {{.StartedAt}} {{.Status}}' </dev/null | sed -E 's/ (Up|Exited)[^)]*(\([^)]*\))?.*/ \1 \2/' | sort
  "${u[@]}" podman images --no-trunc --format 'image {{.Repository}}:{{.Tag}} {{.ID}}' </dev/null | sort
  "${u[@]}" podman network ls --format 'network {{.Name}} {{.ID}}' </dev/null | sort
  "${u[@]}" podman volume ls --format 'volume {{.Name}}' </dev/null | sort
  nft list ruleset | grep -vE 'counter packets' | sha256sum | sed 's/^/ruleset /'
  systemctl list-unit-files --state=enabled --no-legend | awk '{print "enabled", $1}'
}

case "${1:-}" in
  prepare) trust; mkdir -p "${R}/pi"; unit; resolver; lean; account; pi_ssh; gateway up ;;
  resolver | lean) "$1" ;;
  world) world ;;
  pve | gateway | disk | forget) "$@" ;;
  pi) shift; pi "$@" ;;
  state) state ;;
  *) echo "usage: inside.sh prepare | world | pve on|off | gateway MODE | disk DEVICE | forget SERVICE | pi COMMAND... | state" >&2; exit 2 ;;
esac
