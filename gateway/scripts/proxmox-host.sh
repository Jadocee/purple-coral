#!/usr/bin/env bash
# The Proxmox host's own setup (docs/08-proxmox.md §6). No checkout runs on
# the host, so the script travels over SSH from the admin machine's, as root,
# the host's one account:
#
#   ssh root@<host> bash -s < gateway/scripts/proxmox-host.sh
#   ssh root@<host> bash -s -- --check < gateway/scripts/proxmox-host.sh
#
# The gateway's ALERT_URL goes ahead of the script on the same stdin, never
# in argv, where any process on either machine could read it. From the Pi's
# gateway/, make proxmox-host sends it so from .env, with FROM_PI=1, then has
# the Pi's ssh take this host's post-quantum host key alone and restarts the
# host where a run says one is due (scripts/proxmox-ssh.sh). From another
# machine, read waits, showing nothing, for the URL and Enter:
#
#   read -rs ALERT_URL
#   { printf 'ALERT_URL=%q\n' "${ALERT_URL}"; cat gateway/scripts/proxmox-host.sh; } |
#     ssh root@<host> bash -s
#
# Each run changes only what differs from this, and --check compares alone:
# - With --dns <address>, the host's resolvers as docs/08-proxmox.md §5 gives
#   them, set first, through Proxmox's own API: that address, the gateway's,
#   then 1.1.1.1 while it does not answer, searching home.arpa. Refused, with
#   nothing changed, for anything but an IPv4 address other than the host's.
#   A run without it leaves them as they are.
# - Proxmox's enterprise repositories off, as they refuse a host without a
#   subscription, and its no-subscription repository on.
# - Debian's trixie-backports as a source, pinned at 990 to OpenSSH alone, as
#   ../../tools/host-packages.sh pins it on every other host, and OpenSSH from
#   there, 10.6 or later, for its post-quantum host key.
# - unattended-upgrades for Debian's security suite, its point releases and
#   the backports' OpenSSH. Proxmox's own packages stay an upgrade by hand, as
#   one stops the guests. A source apt cannot fetch stops a run with these to
#   install before it installs anything, naming an archive the host could
#   not look up and the resolvers it asked (docs/08-proxmox.md §5).
# - The daily update job's notice of pending updates, which pveupdate sends
#   by default only from a host with a subscription.
# - With ALERT_URL, a webhook target that sends every notification there,
#   the topic or path and any password kept in the secrets only root reads.
#   Without it, a target written before stays as it is.
# - The estate's SSH policy, with root's logins by key alone, written only
#   while root's authorized_keys holds a key it takes beside the host's own,
#   which Proxmox adds there for itself, and taken back if sshd -t refuses it.
# - The estate's kernel settings, tools/kernel-hardening.conf, as
#   /etc/sysctl.d/zz-selfhost-hardening.conf, applied at once by
#   systemd-sysctl, which applies the file at every boot, after every other by
#   its name. A setting the kernel lacks is passed over, and --check notes it.
# - With --gpu <address>, the card at that PCI address, as lspci prints it,
#   or with --gpu auto the one display controller here, or the one of
#   several the host does not boot on, handed to vfio-pci at every boot from
#   the next, for the media VM to take whole: its functions' IDs to vfio-pci
#   ahead of each host driver, vfio's modules loaded, the IOMMU in
#   passthrough mode, and the firmware's framebuffer left alone when the
#   host boots on the card. Refused, with nothing changed, while the IOMMU
#   is off or another device shares the card's IOMMU group. A run without it
#   leaves a card handed over before as it is (media/docs/01-proxmox.md
#   section 3).
# - With --firewall <address or CIDR>[,...], the host's firewall on, its web
#   UI, SSH and consoles answering those alone: the local_network alias the
#   host's own address, so that the LAN is no management network, and the
#   management set the entries given. Refused, with nothing changed, for an
#   entry that holds the host's own address, and over SSH from an address
#   none of them holds. A run without it leaves the firewall as it is.
# - Every core on the schedutil governor, its frequency following its load,
#   from each boot, where the kernel offers it. Proxmox's kernel starts them
#   on performance (docs/08-proxmox.md §14).
# - With --quiet-hours <domain>, the host asleep through the quiet hours the
#   gateway at that domain names, once its guests are idle, and awake at their
#   end or by Wake-on-LAN: selfhost-quiet, its timer and its units, with
#   --sleep poweroff, the default, or suspend. --quiet-hours off removes them,
#   and a run without it leaves them as they are (docs/08-proxmox.md §14).
# - Wi-Fi and Bluetooth off: no driver for either from the next boot, as each
#   needs cfg80211 or bluetooth, whose loading modprobe.d refuses, and every
#   radio rfkill knows blocked at once. Refused, with nothing changed, while
#   Wi-Fi is up. --radios on leaves them on, and a run without --radios keeps
#   the choice made before (docs/08-proxmox.md §6).
# - vmbr0 VLAN-aware, as the web UI's VLAN aware tick makes it, now and from
#   every boot. Each LAN VM takes VLAN tag 1, which keeps it on the LAN on
#   such a bridge alone (docs/08-proxmox.md §5). Refused, with nothing
#   changed, while the web UI holds network changes not yet applied, or where
#   /etc/network/interfaces has no stanza for it. An ifreload that fails puts
#   the file back as it was.
# - With --hdd <disk>, a whole disk by its name under /dev/disk/by-id, or
#   with --hdd auto the one disk here that is blank, built in and no VM's, an
#   LVM thin pool across it as storage hdd, which holds the apps and personal
#   VMs' data disks: the volume group, pool and storage that Proxmox's Disks >
#   LVM-Thin makes by the name hdd, so that one made there is adopted.
#   Refused, with nothing changed, for a disk that holds anything. A run
#   without it leaves the pool as it is (docs/08-proxmox.md §10).
# - The disks watched: smartd reading a file of its own beside Proxmox's, with
#   a short self-test each day and a long one each month, and selfhost-disks,
#   by its timer each hour, telling of a thin pool or a filesystem that is
#   filling. Each mails root, whose mail Proxmox's notifications take, so
#   bsd-mailx is installed where /usr/bin/mail, which smartd mails by, is
#   missing (docs/08-proxmox.md §15).
# --check also notes, without failing, the upgrades waiting, a kernel
# installed that has not booted, a firewall that is off, no storage hdd and a
# data disk there that no guest claims.
# It checks that the host can start a VM and that vmbr0 is VLAN-aware, a
# card handed over and a firewall that is on, if any, the node's own address,
# how full each LVM thin pool is and each disk's own health.
set -euo pipefail

usage() {
  echo "usage: proxmox-host.sh [--check] [--dns <address>] [--gpu <address> | auto] [--firewall <address or CIDR>[,...]]" >&2
  echo "                       [--quiet-hours <domain> | off] [--sleep poweroff | suspend] [--radios on | off]" >&2
  echo "                       [--hdd /dev/disk/by-id/<disk> | auto]" >&2
  exit 2
}
mode=apply dns="" gpu="" firewall="" quiet="" sleep_mode="" radios="" hdd=""
while (( $# )); do
  case "$1" in
    --check) mode=check; shift ;;
    --dns) [[ $# -ge 2 && -n "$2" ]] || usage; dns="$2"; shift 2 ;;
    --gpu) [[ $# -ge 2 && -n "$2" ]] || usage; gpu="$2"; shift 2 ;;
    --firewall) [[ $# -ge 2 && -n "$2" ]] || usage; firewall="$2"; shift 2 ;;
    --quiet-hours) [[ $# -ge 2 && -n "$2" ]] || usage; quiet="$2"; shift 2 ;;
    --sleep) [[ $# -ge 2 && -n "$2" ]] || usage; sleep_mode="$2"; shift 2 ;;
    --radios) [[ $# -ge 2 && -n "$2" ]] || usage; radios="$2"; shift 2 ;;
    --hdd) [[ $# -ge 2 && -n "$2" ]] || usage; hdd="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[[ $EUID -eq 0 ]] || { echo "Run as root, as ssh root@ does." >&2; exit 1; }
command -v pveversion >/dev/null || { echo "This is no Proxmox host: pveversion is missing." >&2; exit 1; }
# shellcheck source=/dev/null
. /etc/os-release
codename="${VERSION_CODENAME:-}"
[[ "${codename}" == trixie ]] ||
  { echo "Proxmox here runs on Debian ${codename:-unknown}, and this script knows trixie, Proxmox VE 9's, alone." >&2; exit 1; }

SOURCES=/etc/apt/sources.list.d
NOSUB="${SOURCES}/proxmox.sources"
BP_SOURCE="${SOURCES}/debian-backports.sources"
BP_PIN=/etc/apt/preferences.d/selfhost-backports
UUCONF=/etc/apt/apt.conf.d/52selfhost-unattended-upgrades
DROPIN=/etc/ssh/sshd_config.d/00-selfhost.conf
AUTH_KEYS=/root/.ssh/authorized_keys
RESOLV=/etc/resolv.conf
# tools/host-packages.txt's floor for OpenSSH, which tests/proxmox-host.sh
# holds this to.
SSH_FLOOR="1:10.6p2-1~bpo13+1"
SSH_PACKAGES=(openssh-server openssh-client openssh-sftp-server)
PQ_ALG=ssh-mldsa44-ed25519
PQ_KEY=/etc/ssh/ssh_host_mldsa44_ed25519_key
ED_KEY=/etc/ssh/ssh_host_ed25519_key
RSA_KEY=/etc/ssh/ssh_host_rsa_key
RSA_MIN=3072
KEX=mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com
KERNEL_CONF=/etc/sysctl.d/zz-selfhost-hardening.conf
# Its name before 2026-12-25.
KERNEL_WAS=/etc/sysctl.d/60-selfhost-hardening.conf
SYSCTL_APPLY=/usr/lib/systemd/systemd-sysctl
DCCFG=/etc/pve/datacenter.cfg
NOTIFY_CFG=/etc/pve/notifications.cfg
NOTIFY_PRIV=/etc/pve/priv/notifications.cfg
# Two names, as a target and a matcher share one namespace in the file.
TARGET=selfhost-alert
MATCHER=selfhost-alert-every
export DEBIAN_FRONTEND=noninteractive

# Proxmox's webhook takes a URL of https://<host>, then anything, so the
# path, which holds an ntfy topic or a token, becomes a secret. So does a
# user part, which the Pi's own ntfy signs in by: Proxmox sends it as a Basic
# Authorization header made from the secret, by printf and base64 on a pipe,
# never in an argument.
alert_base="" alert_path="" alert_auth=""
if [[ -n "${ALERT_URL:-}" ]]; then
  [[ "${ALERT_URL}" =~ ^https://(([^/@?#:[:space:]]*):([^/@?#[:space:]]*)@)?([^/@?#[:space:]]+)/([^[:space:]]+)$ ]] ||
    { echo "ALERT_URL is not https://[<user>:<password>@]<host>/<topic or path>, the form Proxmox's webhook takes. Nothing was changed." >&2; exit 1; }
  alert_base="https://${BASH_REMATCH[4]}"
  alert_path="${BASH_REMATCH[5]}"
  if [[ -n "${BASH_REMATCH[1]}" ]]; then
    alert_auth="$(printf '%s:%s' "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" | base64 -w0)"
  fi
fi

failed=0
ok() { printf 'OK    %s\n' "$*"; }
# The Pi's make proxmox-host restarts the host, waits for it and checks it.
restart_hint() {
  if [[ "${FROM_PI:-}" == 1 ]]; then echo "restart it with make proxmox-host REBOOT=1"; else echo "reboot the host"; fi
}
bad() { printf 'FAIL  %s\n' "$*"; failed=1; }
note() { printf 'NOTE  %s\n' "$*"; }
refuse() { printf '%s\n' "$@" "Nothing was changed." >&2; exit 1; }

debian_keyring() {
  local k=/usr/share/keyrings/debian-archive-keyring
  if [[ -e "${k}.pgp" || ! -e "${k}.gpg" ]]; then echo "${k}.pgp"; else echo "${k}.gpg"; fi
}

nosub_text() {
  cat <<EOF
# Written by gateway/scripts/proxmox-host.sh: Proxmox's repository for hosts
# without a subscription (docs/08-proxmox.md §6).
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: ${codename}
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF
}

backports_text() {
  cat <<EOF
# Written by gateway/scripts/proxmox-host.sh: Debian's backports, from which
# the pin beside it in preferences.d takes OpenSSH alone.
Types: deb
URIs: http://deb.debian.org/debian/
Suites: ${codename}-backports
Components: main
Signed-By: $(debian_keyring)
EOF
}

pin_text() {
  cat <<EOF
# Written by gateway/scripts/proxmox-host.sh: OpenSSH from ${codename}-backports
# at 990, which every build of theirs newer than the release's wins. The
# suite's NotAutomatic keeps the rest of it out of apt's reach.
Package: src:openssh
Pin: release n=${codename}-backports
Pin-Priority: 990
EOF
}

uu_text() {
  cat <<'EOF'
// Written by gateway/scripts/proxmox-host.sh: Debian's own origins, which
// 50unattended-upgrades names, and the backports' OpenSSH. Proxmox's
// packages are upgraded by hand, as an upgrade stops the guests.
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Origins-Pattern {
        "origin=Debian Backports,codename=${distro_codename}-backports,label=Debian Backports";
};
EOF
}

# Whether this runs in a container, as the sandbox's boxes and the tests do.
# A container shares its machine's kernel, and no host of the estate is one,
# so there the kernel's settings are the machine's, and left to it.
in_container() {
  if command -v systemd-detect-virt >/dev/null 2>&1; then
    systemd-detect-virt --container --quiet
  else
    [[ -e /run/.containerenv || -e /.dockerenv ]]
  fi
}

# tools/kernel-hardening.conf, which every other host installs from its
# checkout. tools/estate.py check holds this copy equal to it.
kernel_text() {
  cat <<'KERNEL'
# The estate's kernel settings, alike on every host: the Pi, the standby, each
# VM and the Proxmox host. tools/host-baseline.sh installs this file as
# /etc/sysctl.d/zz-selfhost-hardening.conf at each host step, applies it and
# reads it back with --check. A boot applies every sysctl.d file in the order
# of their names, so the name puts this one after each that Debian, Raspberry
# Pi OS or Proxmox ships. gateway/scripts/proxmox-host.sh carries a copy, which
# tools/estate.py check holds equal to this one. The leading '-' lets
# systemd-sysctl pass over a setting the running kernel lacks, and --check
# names each one passed over. Why each is set, and what not to undo, is in
# docs/decisions.md, "The kernel hardened on every host".

# Kernel addresses hidden from every account, root's included, and the
# kernel's log from accounts without CAP_SYSLOG.
-kernel.kptr_restrict = 2
-kernel.dmesg_restrict = 1

# Only errors and worse on the console, where an operator logs in, and not
# each notice of the firewall or AppArmor. The journal keeps every line, and
# a kernel that panics or oopses still prints it all.
-kernel.printk = 4 4 1 7

# ptrace of a process's own descendants alone (Yama).
-kernel.yama.ptrace_scope = 1

# No BPF without CAP_BPF, until the next boot. Its compiler hardened for
# every caller, and no perf events without CAP_PERFMON.
-kernel.unprivileged_bpf_disabled = 1
-net.core.bpf_jit_harden = 2
-kernel.perf_event_paranoid = 3

# No other kernel loaded over the running one, until the next boot.
-kernel.kexec_load_disabled = 1

# No line discipline or userfaultfd for an account without the capability,
# and no keystroke pushed into another's terminal (TIOCSTI).
-dev.tty.ldisc_autoload = 0
-vm.unprivileged_userfaultfd = 0
-dev.tty.legacy_tiocsti = 0

# No core dump of a setuid program. Links, FIFOs and files in shared sticky
# directories followed or opened only by their owners.
-fs.suid_dumpable = 0
-fs.protected_symlinks = 1
-fs.protected_hardlinks = 1
-fs.protected_fifos = 2
-fs.protected_regular = 2

# Every address randomised.
-kernel.randomize_va_space = 2

# No ICMP redirect taken or sent on any interface, a container's included.
# The Pi forwards into the DMZ and out of wg0 through interfaces other than
# the one a packet arrived on, so no host here has a redirect to send.
-net.ipv4.conf.*.accept_redirects = 0
-net.ipv4.conf.*.secure_redirects = 0
-net.ipv4.conf.*.send_redirects = 0
-net.ipv6.conf.*.accept_redirects = 0

# SYN cookies under a flood, and no TIME-WAIT socket ended by a stray RST.
-net.ipv4.tcp_syncookies = 1
-net.ipv4.tcp_rfc1337 = 1
KERNEL
}

# A line of "path value" for each file under /proc/sys a setting names, or
# "missing key" for one this kernel lacks, as tools/host-baseline.sh reads it.
kernel_wanted() {
  local key value path found
  local -a words
  while IFS='=' read -r key value; do
    key="${key//[[:space:]]/}"
    key="${key#-}"
    [[ -n "${key}" && "${key}" != \#* ]] || continue
    read -r -a words <<<"${value}"
    found=0
    for path in /proc/sys/${key//.//}; do
      [[ -e "${path}" ]] || continue
      found=1
      printf '%s %s\n' "${path}" "${words[*]}"
    done
    (( found )) || printf 'missing %s\n' "${key}"
  done < <(kernel_text)
}

# Each setting the kernel holds otherwise, as "name value, not wanted".
kernel_differs() {
  local path want have
  local -a words
  while read -r path want; do
    [[ "${path}" != missing ]] || continue
    read -r -a words <"${path}" 2>/dev/null || words=(unreadable)
    have="${words[*]}"
    [[ "${have}" == "${want}" ]] && continue
    path="${path#/proc/sys/}"
    printf '%s %s, not %s\n' "${path//\//.}" "${have}" "${want}"
  done < <(kernel_wanted)
}

# Each setting of the estate's that a boot sets otherwise, as "name value in
# file", one to a line. systemd-sysctl reads the files of every sysctl.d in the
# order of their names and keeps the last value a setting is given, and a line
# that names one in full holds over any pattern, wherever it stands. Such a
# line with no value keeps the patterns off it.
kernel_undone() {
  local file="" line key path want got
  local -a words
  local -A named=() matched=()
  while IFS= read -r line; do
    case "${line}" in
      "# /"*) file="${line#\# }"; continue ;;
      *=*) read -r -a words <<<"${line#*=}" ;;
      -*) words=("left as it is") ;;
      *) continue ;;
    esac
    key="${line%%=*}"
    key="${key//[[:space:]]/}"
    key="${key#-}"
    for path in /proc/sys/${key//.//}; do
      if [[ "${key}" == *[*?[]* ]]; then
        matched["${path}"]="${words[*]} in ${file}"
      else
        named["${path}"]="${words[*]} in ${file}"
      fi
    done
  done < <("${SYSCTL_APPLY}" --cat-config --tldr 2>/dev/null)
  while read -r path want; do
    [[ "${path}" != missing ]] || continue
    got="${named["${path}"]:-${matched["${path}"]:-set by no file}}"
    [[ "${got% in /*}" == "${want}" ]] && continue
    path="${path#/proc/sys/}"
    printf '%s %s\n' "${path//\//.}" "${got}"
  done < <(kernel_wanted)
}

# The first three lines of a list as one, and how many more there are.
first_three() {
  local n
  n="$(wc -l <<<"$1")"
  head -n 3 <<<"$1" | paste -sd'|' | sed 's/|/, then /g' | tr -d '\n'
  (( n <= 3 )) || printf ', and %d more' "$((n - 3))"
}

pq_host_key() { grep -qx "${PQ_ALG}" < <(ssh -Q HostKeyAlgorithms 2>/dev/null); }

# The host's RSA key's bits, or 0 without one.
rsa_bits() {
  local l
  l="$(ssh-keygen -l -f "${RSA_KEY}.pub" 2>/dev/null)" || { echo 0; return; }
  echo "${l%% *}"
}

policy_text() {
  local algs="ssh-ed25519" keys=("${ED_KEY}")
  if pq_host_key; then algs="${PQ_ALG},${algs}"; keys=("${PQ_KEY}" "${keys[@]}"); fi
  if (( $(rsa_bits) >= RSA_MIN )); then algs="${algs},rsa-sha2-512,rsa-sha2-256"; keys+=("${RSA_KEY}"); fi
  cat <<EOF
# Written by gateway/scripts/proxmox-host.sh. First in sshd_config.d, which
# sshd_config includes before its own lines, as sshd takes the first value
# it reads for each. The estate's policy (docs/03-security.md, SSH on every
# host), with root's logins by key, as root is this host's one account.
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
AuthenticationMethods publickey
AuthorizedKeysFile .ssh/authorized_keys
KexAlgorithms ${KEX}
Ciphers aes256-gcm@openssh.com,aes128-gcm@openssh.com
MACs hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com
Compression no
HostKeyAlgorithms ${algs}
EOF
  printf 'HostKey %s\n' "${keys[@]}"
  cat <<EOF
RequiredRSASize ${RSA_MIN}
X11Forwarding no
MaxAuthTries 3
LoginGraceTime 30
LogLevel VERBOSE
EOF
}

# The keys in root's authorized_keys that the policy takes, root's own on
# this host aside: Proxmox adds it there for itself, and it logs in from
# this host alone, so it is no way in for the operator.
root_keys() {
  local bits fp rest kind f own="" n=0
  [[ -s "${AUTH_KEYS}" ]] || { echo 0; return; }
  for f in "${AUTH_KEYS%/*}"/id_*.pub; do
    if [[ -e "${f}" ]]; then own+="$(ssh-keygen -l -f "${f}" 2>/dev/null | awk '{ print $2 }')"$'\n'; fi
  done
  while read -r bits fp rest; do
    if grep -qxF -- "${fp}" <<<"${own}"; then continue; fi
    kind="${rest##*(}"; kind="${kind%)}"
    case "${kind}" in
      MLDSA44-ED25519 | ED25519 | ED25519-SK | ECDSA | ECDSA-SK) n=$((n + 1)) ;;
      RSA) (( bits >= RSA_MIN )) && n=$((n + 1)) ;;
    esac
  done < <(ssh-keygen -l -f "${AUTH_KEYS}" 2>/dev/null)
  echo "${n}"
}

# The stanzas of Proxmox's enterprise repositories left on, file by file.
enterprise_on() {
  local f
  for f in "${SOURCES}"/*.sources; do
    [[ -e "${f}" ]] || continue
    awk -v f="${f}" '
      function flush() { if (ent && !off) print f; ent = 0; off = 0 }
      /^[ \t]*$/ { flush(); next }
      /^URIs:.*enterprise\.proxmox\.com/ { ent = 1 }
      /^Enabled:[ \t]*(no|false)[ \t]*$/ { off = 1 }
      END { flush() }' "${f}"
  done
  for f in "${SOURCES}"/*.list /etc/apt/sources.list; do
    [[ -e "${f}" ]] || continue
    grep -qE '^[[:space:]]*deb[[:space:]].*enterprise\.proxmox\.com' "${f}" && echo "${f}"
  done
  return 0
}

nosub_on() {
  local f
  for f in "${SOURCES}"/*.sources; do
    [[ -e "${f}" ]] || continue
    awk '
      function flush() { if (ns && !off) found = 1; ns = 0; off = 0 }
      /^[ \t]*$/ { flush(); next }
      /^Components:.*pve-no-subscription/ { ns = 1 }
      /^Enabled:[ \t]*(no|false)[ \t]*$/ { off = 1 }
      END { flush(); exit !found }' "${f}" && return 0
  done
  grep -qsE '^[[:space:]]*deb[[:space:]].*pve-no-subscription' "${SOURCES}"/*.list /etc/apt/sources.list
}

same() { [[ -f "$1" ]] && cmp -s "$1" <(printf '%s\n' "$2"); }

put_file() {
  local path="$1" text="$2" tmp
  same "${path}" "${text}" && return 1
  mkdir -p "${path%/*}"
  tmp="$(mktemp "${path}.XXXXXX")"
  printf '%s\n' "${text}" >"${tmp}"
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${path}"
  echo "Wrote ${path}."
}

openssh_version() { dpkg-query -W -f='${Version}' openssh-server 2>/dev/null || true; }

# Lines as one phrase: a, b and c.
and_list() { paste -sd ',' | sed -E 's/,([^,]*)$/ and \1/; s/,/, /g'; }

effective() { sshd -T 2>/dev/null | sed 's/^[^ ]*/\L&/'; }

# /etc/pve is Proxmox's cluster file system, which sets each file's mode
# itself and refuses a chmod, so a file there is written and renamed alone.
put_pve() {
  local path="$1" text="$2" tmp
  same "${path}" "${text}" && return 1
  tmp="${path}.tmp.$$"
  (umask 077 && printf '%s\n' "${text}" >"${tmp}")
  mv -f "${tmp}" "${path}"
  echo "Wrote ${path}."
}

# datacenter.cfg with package-updates=always in its notify line, the rest of
# that line and of the file as they were. pveupdate's default, auto, sends the
# notice only from a host with a subscription.
dc_text() {
  { cat "${DCCFG}" 2>/dev/null || true; } | awk '
    /^notify:/ {
      seen = 1; v = $0; sub(/^notify:[ \t]*/, "", v); out = ""
      n = split(v, kv, ",")
      for (i = 1; i <= n; i++) if (kv[i] != "" && kv[i] !~ /^package-updates=/) out = out kv[i] ","
      print "notify: " out "package-updates=always"
      next
    }
    { print }
    END { if (!seen) print "notify: package-updates=always" }'
}

# A notifications file less this script's sections and its trailing blank
# lines, so that the sections appended to it make the same file at each run.
without_ours() {
  [[ -f "$1" ]] || return 0
  awk -v a="${TARGET}" -v b="${MATCHER}" '
    /^[^ \t#][^ \t:]*:[ \t]*[^ \t]+[ \t]*$/ {
      id = $0; sub(/^[^:]*:[ \t]*/, "", id); sub(/[ \t]+$/, "", id); skip = (id == a || id == b)
    }
    !skip { line[++n] = $0 }
    END { while (n > 0 && line[n] ~ /^[ \t]*$/) n--; for (i = 1; i <= n; i++) print line[i] }' "$1"
}

b64() { printf '%s' "$1" | base64 -w0; }

# Written as Proxmox writes the file, its properties in order of name, so a
# save from the web UI leaves the sections as they are.
notify_text() {
  local rest
  rest="$(without_ours "${NOTIFY_CFG}")"
  [[ -z "${rest}" ]] || printf '%s\n\n' "${rest}"
  printf 'webhook: %s\n' "${TARGET}"
  printf '\tbody %s\n' "$(b64 '{{ message }}')"
  printf '\tcomment Written by gateway/scripts/proxmox-host.sh: ALERT_URL\n'
  [[ -z "${alert_auth}" ]] || printf '\theader name=Authorization,value=%s\n' "$(b64 'Basic {{ secrets.auth }}')"
  printf '\theader name=Title,value=%s\n' "$(b64 '{{ title }}')"
  printf '\tmethod post\n'
  printf '\turl %s/{{ secrets.path }}\n\n' "${alert_base}"
  printf 'matcher: %s\n' "${MATCHER}"
  printf '\tcomment Written by gateway/scripts/proxmox-host.sh: every notification to ALERT_URL\n'
  printf '\tmode all\n'
  printf '\ttarget %s\n' "${TARGET}"
}

priv_text() {
  local rest
  rest="$(without_ours "${NOTIFY_PRIV}")"
  [[ -z "${rest}" ]] || printf '%s\n\n' "${rest}"
  printf 'webhook: %s\n' "${TARGET}"
  [[ -z "${alert_auth}" ]] || printf '\tsecret name=auth,value=%s\n' "$(b64 "${alert_auth}")"
  printf '\tsecret name=path,value=%s\n' "$(b64 "${alert_path}")"
}

dc_notify() { grep -qE '^notify:[[:space:]]*([^[:space:]]*,)?package-updates=always(,|[[:space:]]*$)' "${DCCFG}" 2>/dev/null; }

section_in() { grep -qxE "$2:[[:space:]]+$3[[:space:]]*" "$1" 2>/dev/null; }
alert_on() {
  section_in "${NOTIFY_CFG}" webhook "${TARGET}" && section_in "${NOTIFY_PRIV}" webhook "${TARGET}" &&
    section_in "${NOTIFY_CFG}" matcher "${MATCHER}"
}

# The upgrades apt would make now, from the lists pveupdate refreshes daily.
waiting() { apt-get -s -o Debug::NoLocking=true dist-upgrade 2>/dev/null | awk '/^Inst /{print $2}'; }

# The newest kernel installed, when it is not the one running.
kernel_waiting() {
  local f k newest=""
  for f in /boot/vmlinuz-*; do
    [[ -e "${f}" ]] || continue
    k="${f#/boot/vmlinuz-}"
    if [[ -z "${newest}" ]] || [[ "$(printf '%s\n%s\n' "${newest}" "${k}" | sort -V | tail -n1)" == "${k}" ]]; then
      newest="${k}"
    fi
  done
  [[ -n "${newest}" && "${newest}" != "$(uname -r)" ]] && echo "${newest}"
  return 0
}

# --- the host's firewall ------------------------------------------------------
CLUSTER_FW=/etc/pve/firewall/cluster.fw
NODE_FW=/etc/pve/local/host.fw

ip4_ok() {
  [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})(/([0-9]{1,2}))?$ ]] || return 1
  (( 10#${BASH_REMATCH[1]} < 256 && 10#${BASH_REMATCH[2]} < 256 && 10#${BASH_REMATCH[3]} < 256 &&
     10#${BASH_REMATCH[4]} < 256 && 10#${BASH_REMATCH[6]:-32} <= 32 ))
}
ip4_int() { local a b c d; IFS=. read -r a b c d <<<"${1%/*}"; echo $(( (10#$a << 24) | (10#$b << 16) | (10#$c << 8) | 10#$d )); }
# Whether the address $1 is inside $2, an address or a CIDR.
ip4_in() {
  local bits=32 mask
  [[ "$2" == */* ]] && bits=$((10#${2#*/}))
  mask=$(( bits == 0 ? 0 : (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF ))
  (( ($(ip4_int "$1") & mask) == ($(ip4_int "$2") & mask) ))
}

# The node's address as Proxmox finds its own: its name, looked up.
node_ip() { getent ahostsv4 "$(hostname)" 2>/dev/null | awk 'NR == 1 {print $1}'; }

manage=()
host_ip=""
fw_plan() {
  local e client
  IFS=, read -ra manage <<<"${firewall}"
  (( ${#manage[@]} > 0 )) || usage
  for e in "${manage[@]}"; do
    ip4_ok "${e}" || refuse "'${e}' is no IPv4 address or CIDR. --firewall takes them separated by commas."
    ip4_in "${host_ip}" "${e}" &&
      refuse "${e} holds the host's own address, ${host_ip}, so it is the LAN, which the management set keeps out."
  done
  client="${SSH_CONNECTION:-}"
  client="${client%% *}"
  if [[ "${mode}" == apply && -n "${client}" ]]; then
    for e in "${manage[@]}"; do ip4_ok "${client}" && ip4_in "${client}" "${e}" && return 0; done
    refuse "This session comes from ${client}, which ${firewall} does not hold, so the firewall would refuse your" \
      "next login. Run it from a machine in ADMIN_SUBNET."
  fi
  return 0
}

# --- the host's resolvers -----------------------------------------------------
DNS_SEARCH=home.arpa
DNS_FALLBACK=1.1.1.1

# resolv.conf as Proxmox reads it, a line each: the last search or domain
# line's first domain, then every resolver in order (PVE/INotify.pm).
dns_state() {
  { cat "${RESOLV}" 2>/dev/null || true; } | awk '
    $1 == "search" || $1 == "domain" { s = $2 }
    $1 == "nameserver" { ns[++n] = $2 }
    END { print "search " s; for (i = 1; i <= n; i++) print "nameserver " ns[i] }'
}
dns_wanted() { printf 'search %s\nnameserver %s\nnameserver %s\n' "${DNS_SEARCH}" "${dns}" "${DNS_FALLBACK}"; }

dns_check() {
  [[ -n "${dns}" ]] || return 0
  if [[ "$(dns_state)" == "$(dns_wanted)" ]]; then
    ok "the host asks ${dns} for names, then ${DNS_FALLBACK}, searching ${DNS_SEARCH}"
  else
    bad "${RESOLV} does not ask ${dns}, then ${DNS_FALLBACK} alone, searching ${DNS_SEARCH}: run this script with --dns ${dns}"
  fi
}

# root@pam's second factors as the web UI adds them (docs/08-proxmox.md §7),
# noted rather than failed, as no run of this script sets them. Proxmox's
# login asks for more than the password while an enabled factor or recovery
# keys remain, and lists the keys as one entry. Perl's JSON::PP reads the
# list, as Proxmox's own code is Perl and python3 is not among its packages.
tfa_check() {
  command -v pvesh >/dev/null || return 0
  local list got=""
  if list="$(pvesh get /access/tfa/root@pam --output-format json 2>/dev/null)"; then
    got="$(perl -MJSON::PP -e '
      my ($factors, $keys) = (0, 0);
      for my $e (@{ decode_json(join "", <STDIN>) }) {
        if ($e->{type} eq "recovery") { $keys = 1 }
        elsif (!exists $e->{enable} || $e->{enable}) { $factors++ }
      }
      print $factors ? 1 : 0, " $keys\n";' <<<"${list}" 2>/dev/null)" || got=""
  fi
  case "${got}" in
    "1 1") ok "root@pam signs in to the web UI with a second factor, and has recovery keys" ;;
    "1 0") note "root@pam has no recovery keys for a lost phone: add them (docs/08-proxmox.md §7)" ;;
    "0 1") note "root@pam has recovery keys alone, so each login to the web UI spends one: give it TOTP (docs/08-proxmox.md §7)" ;;
    "0 0") note "root@pam's password alone signs it in to the web UI: give it TOTP and recovery keys (docs/08-proxmox.md §7)" ;;
    *) note "Proxmox's API did not say which second factors root@pam has (pvesh get /access/tfa/root@pam)" ;;
  esac
}

# What cluster.fw says of the things --firewall sets, a line each, sorted:
# whether the firewall is on, what it does with what no rule takes, which is
# DROP unless it says otherwise, the local_network alias and each entry of the
# management set.
fw_state() {
  { cat "${CLUSTER_FW}" 2>/dev/null || true; } | awk '
    /^\[/ {
      k = tolower($0)
      sec = k ~ /^\[options\][ \t]*$/ ? "o" : k ~ /^\[aliases\][ \t]*$/ ? "a" : k ~ /^\[ipset[ \t]+management\]/ ? "m" : ""
      next
    }
    /^[ \t]*(#|$)/ { next }
    sec == "o" && $1 == "enable:" { on = $2 }
    sec == "o" && $1 == "policy_in:" { policy = $2 }
    sec == "a" && tolower($1) == "local_network" { print "local_network " $2 }
    sec == "m" { print "management " $1 }
    END { print "enable " (on == "1" ? 1 : 0); print "policy_in " (policy == "" ? "DROP" : policy) }' | LC_ALL=C sort
}

fw_wanted() { { echo "enable 1"; echo "policy_in DROP"; echo "local_network ${host_ip}/32"; printf 'management %s\n' "${manage[@]}"; } | LC_ALL=C sort; }

# cluster.fw with them as --firewall sets them, first and as Proxmox
# writes them, and every other section and line as it was.
fw_text() {
  { cat "${CLUSTER_FW}" 2>/dev/null || true; } | awk -v ip="${host_ip}/32" -v set="$(IFS=,; echo "${manage[*]}")" '
    /^\[/ {
      k = tolower($0)
      sec = k ~ /^\[options\][ \t]*$/ ? "o" : k ~ /^\[aliases\][ \t]*$/ ? "a" : k ~ /^\[ipset[ \t]+management\]/ ? "m" : "x"
      if (sec == "x") rest[++nr] = $0
      next
    }
    sec == "o" && $1 == "policy_in:" { $0 = "policy_in: DROP" }
    sec == "o" { if ($0 !~ /^[ \t]*$/ && $1 != "enable:") opt[++no] = $0; next }
    sec == "a" { if ($0 !~ /^[ \t]*$/ && tolower($1) != "local_network") al[++na] = $0; next }
    sec == "m" { next }
    { rest[++nr] = $0 }
    END {
      print "[OPTIONS]\n\nenable: 1"
      for (i = 1; i <= no; i++) print opt[i]
      print "\n[ALIASES]\n"
      for (i = 1; i <= na; i++) print al[i]
      print "local_network " ip " # the host alone, not the LAN (gateway/docs/08-proxmox.md)"
      print "\n[IPSET management] # written by gateway/scripts/proxmox-host.sh --firewall\n"
      n = split(set, e, ",")
      for (i = 1; i <= n; i++) print e[i]
      s = 1
      while (s <= nr && rest[s] ~ /^[ \t]*$/) s++
      while (nr >= s && rest[nr] ~ /^[ \t]*$/) nr--
      if (s <= nr) print ""
      for (i = s; i <= nr; i++) print rest[i]
    }'
}

fw_check() {
  local state alias set wrong=0
  state="$(fw_state)"
  if [[ -n "${firewall}" ]]; then
    if [[ "${state}" == "$(fw_wanted)" ]]; then ok "the firewall is on, the web UI and SSH answering ${firewall} alone"
    else bad "${CLUSTER_FW} is not as --firewall ${firewall} writes it: run this script with it"; fi
  elif ! grep -qx 'enable 1' <<<"${state}"; then
    note "the firewall is off, so the web UI and SSH answer the whole LAN: --firewall <ADMIN_SUBNET>,<PI_LAN_IP> turns it on (docs/08-proxmox.md §8)"
    return 0
  else
    alias="$(sed -n 's/^local_network //p' <<<"${state}")"
    set="$(sed -n 's/^management //p' <<<"${state}" | paste -sd, -)"
    if [[ -z "${alias}" ]]; then
      bad "the firewall is on without the local_network alias, so Proxmox makes the whole LAN a management network: run this script with --firewall"
      wrong=1
    elif [[ "${alias%/32}" != "${host_ip}" ]]; then
      bad "local_network is ${alias}, not this host alone (${host_ip}/32), so the web UI and SSH answer all of it"
      wrong=1
    fi
    if ! grep -qx 'policy_in DROP' <<<"${state}"; then
      bad "${CLUSTER_FW} lets in what no rule takes (policy_in: $(sed -n 's/^policy_in //p' <<<"${state}")), so every device on the LAN reaches the web UI and SSH: run this script with --firewall"
      wrong=1
    fi
    if [[ -z "${set}" ]]; then
      bad "the firewall is on with an empty management set, so the host's own console alone reaches the web UI or SSH"
      wrong=1
    fi
    (( wrong )) || ok "the firewall is on, local_network this host alone and the management set ${set}"
  fi
  if awk '/^\[/ { o = tolower($0) ~ /^\[options\]/; next } o && $1 == "enable:" && $2 == 0 { f = 1 } END { exit !f }' "${NODE_FW}" 2>/dev/null; then
    bad "the firewall is off on this node alone (${NODE_FW}), so every device on the LAN reaches the web UI and SSH: turn it on under the node's Firewall > Options"
  fi
  if command -v pve-firewall >/dev/null && ! grep -q 'enabled/running' < <(pve-firewall status 2>/dev/null); then
    bad "pve-firewall status does not say enabled/running, so ${CLUSTER_FW} is not in force"
  fi
  return 0
}

# --- the card for the media VM -------------------------------------------------
SYS=/sys
PROC=/proc
KVM=/dev/kvm
VFIO_CONF=/etc/modprobe.d/selfhost-vfio.conf
VFIO_MODULES=/etc/modules-load.d/selfhost-vfio.conf
VFIO_PENDING=/var/lib/selfhost-proxmox/vfio-unfinished
GRUB_DROPIN=/etc/default/grub.d/selfhost-passthrough.cfg
SDBOOT_CMDLINE=/etc/kernel/cmdline
BOOT_UUIDS=/etc/kernel/proxmox-boot-uuids

dev_path() { echo "${SYS}/bus/pci/devices/$1"; }
hex_of() { local v; v="$(cat "$1" 2>/dev/null)"; echo "${v#0x}"; }
driver_of() { local l; l="$(readlink "$(dev_path "$1")/driver" 2>/dev/null)" || { echo none; return 0; }; echo "${l##*/}"; }

# The card --gpu auto takes: the one display controller of NVIDIA, Intel or
# AMD here, or of several, the one the host does not boot on, as an iGPU
# beside a card it has. Refused while that leaves none or more than one.
gpu_auto() {
  local dev all=() spare=()
  for dev in "${SYS}"/bus/pci/devices/*.0; do
    [[ "$(hex_of "${dev}/class")" == 03* ]] || continue
    case "$(hex_of "${dev}/vendor")" in 10de | 8086 | 1002) ;; *) continue ;; esac
    all+=("${dev##*/}")
    [[ "$(cat "${dev}/boot_vga" 2>/dev/null)" == 1 ]] || spare+=("${dev##*/}")
  done
  (( ${#all[@]} )) ||
    refuse "--gpu auto found no display controller of NVIDIA, Intel or AMD here: lspci -nn | grep -iE 'vga|3d|display' lists the cards."
  if (( ${#all[@]} == 1 )); then echo "${all[0]%.0}"; return 0; fi
  if (( ${#spare[@]} == 1 )); then echo "${spare[0]%.0}"; return 0; fi
  refuse "--gpu auto found ${#all[@]} cards (${all[*]}) and cannot tell which the media VM takes: give its address, --gpu 01:00 or the like."
}

slot=""
if [[ "${gpu}" == auto ]]; then
  gpu="$(gpu_auto)"
  echo "--gpu auto: the card at ${gpu}, $(hex_of "$(dev_path "${gpu}.0")/vendor"):$(hex_of "$(dev_path "${gpu}.0")/device")."
fi
if [[ -n "${gpu}" ]]; then
  [[ "${gpu,,}" =~ ^(([0-9a-f]{4}):)?([0-9a-f]{2}):([0-9a-f]{2})(\.[0-7])?$ ]] ||
    refuse "'${gpu}' is no PCI address. lspci prints the card's as 01:00.0, and --gpu takes 01:00 for all of its functions."
  slot="${BASH_REMATCH[2]:-0000}:${BASH_REMATCH[3]}:${BASH_REMATCH[4]}"
fi

# The card at slot, read from sysfs alone: its functions and their IDs, the
# host drivers that would claim them, and the kernel's options it needs.
# Refused while the IOMMU is off, or while a device that is neither one of
# its functions nor a bridge shares one of their groups, as Proxmox passes a
# group whole.
gpu_plan() {
  local dev fn member mfn id
  [[ -e "$(dev_path "${slot}.0")" ]] ||
    refuse "No PCI device is at ${slot}.0 here: lspci -nn | grep -iE 'vga|3d|display' names the card's address."
  [[ "$(hex_of "$(dev_path "${slot}.0")/class")" == 03* ]] ||
    refuse "${slot}.0 is no display controller: lspci -nn | grep -iE 'vga|3d|display' names the card's address."
  case "$(hex_of "$(dev_path "${slot}.0")/vendor")" in
    10de) card=NVIDIA host_drivers=(nouveau nvidia nvidiafb) ;;
    8086) card=Intel host_drivers=(i915 xe) ;;
    1002) card=AMD host_drivers=(amdgpu radeon) ;;
    *) refuse "${slot}.0 is a card of a vendor this script does not know: NVIDIA, Intel and AMD alone." ;;
  esac
  [[ -n "$(ls -A "${SYS}/kernel/iommu_groups" 2>/dev/null)" ]] ||
    refuse "The IOMMU is off, so no device can pass to a VM. In the firmware's setup, turn on SVM and IOMMU (AMD)" \
      "or VT-d (Intel), then run this again (media/docs/01-proxmox.md section 3)."
  functions=() ids=() audio=0
  for dev in "$(dev_path "${slot}")".[0-7]; do
    [[ -e "${dev}" ]] || continue
    functions+=("${dev##*/}")
    id="$(hex_of "${dev}/vendor"):$(hex_of "${dev}/device")"
    [[ " ${ids[*]} " == *" ${id} "* ]] || ids+=("${id}")
    [[ "$(hex_of "${dev}/class")" == 0403* ]] && audio=1
  done
  for fn in "${functions[@]}"; do
    for member in "$(dev_path "${fn}")"/iommu_group/devices/*; do
      [[ -e "${member}" ]] || continue
      mfn="${member##*/}"
      [[ "${mfn}" == "${slot}".? || "$(hex_of "${member}/class")" == 0604* ]] && continue
      refuse "${mfn} shares the IOMMU group of ${fn}, and Proxmox passes a group whole: move the card to another slot," \
        "the top x16 one wired to the CPU, where it normally has a group of its own (media/docs/01-proxmox.md section 3)."
    done
  done
  tokens=(iommu=pt)
  [[ "$(cat "$(dev_path "${slot}.0")/boot_vga" 2>/dev/null)" == 1 ]] && tokens+=(initcall_blacklist=sysfb_init)
  return 0
}

vfio_text() {
  local d
  cat <<EOF
# Written by gateway/scripts/proxmox-host.sh --gpu ${slot}: the ${card} card's
# functions to vfio-pci at boot, ahead of each host driver that would claim
# one, for the media VM to take it whole (media/docs/01-proxmox.md section 3).
options vfio-pci ids=$(IFS=,; echo "${ids[*]}")
EOF
  for d in "${host_drivers[@]}"; do echo "softdep ${d} pre: vfio-pci"; done
  (( audio )) && echo "softdep snd_hda_intel pre: vfio-pci"
  [[ "${card}" == NVIDIA ]] && echo "blacklist nouveau"
  return 0
}

modules_text() {
  cat <<'EOF'
# Written by gateway/scripts/proxmox-host.sh --gpu: vfio's modules at every
# boot, for the card the media VM takes.
vfio
vfio_iommu_type1
vfio_pci
EOF
}

grub_text() {
  local why="the IOMMU in passthrough mode"
  (( ${#tokens[@]} > 1 )) && why="${why}, and the firmware's framebuffer left alone, as the host boots on the card"
  printf '# Written by gateway/scripts/proxmox-host.sh --gpu %s: %s.\n' "${slot}" "${why}"
  printf '%s="%s{%s} %s"\n' GRUB_CMDLINE_LINUX_DEFAULT '$' GRUB_CMDLINE_LINUX_DEFAULT "${tokens[*]}"
}

# The devices vfio-pci takes by the IDs in VFIO_CONF, each as its address and
# the driver that holds it now.
vfio_devices() {
  local ids_line dev id
  ids_line="$(sed -n 's/^options vfio-pci ids=//p' "${VFIO_CONF}" 2>/dev/null)"
  [[ -n "${ids_line}" ]] || return 0
  for dev in "${SYS}"/bus/pci/devices/*; do
    [[ -e "${dev}/vendor" ]] || continue
    id="$(hex_of "${dev}/vendor"):$(hex_of "${dev}/device")"
    [[ ",${ids_line}," == *",${id},"* ]] && echo "${dev##*/} $(driver_of "${dev##*/}")"
  done
  return 0
}

# Why this host can start no VM, or nothing where it can, in the words of
# proxmox-vm.sh, which makes none then. qemu-server starts none without
# /dev/kvm (kvm_version() in QemuServer.pm), which the kernel makes once
# kvm_amd or kvm_intel loads, and the kernel takes the svm or vmx flag away
# while the firmware has the feature off (amd.c and feat_ctl.c), so the flag
# tells the firmware from the module. tools/estate.py check holds the two
# copies alike.
no_kvm() {
  local vendor flag feature module setting
  [[ ! -c "${KVM}" ]] || return 0
  vendor="$(sed -n '/^vendor_id[[:space:]]*:[[:space:]]*/{s///p;q;}' "${PROC}/cpuinfo" 2>/dev/null)" || vendor=""
  case "${vendor}" in
    AuthenticAMD | HygonGenuine) flag=svm feature=SVM module=kvm_amd setting="SVM Mode" ;;
    GenuineIntel) flag=vmx feature=VT-x module=kvm_intel setting="Intel Virtualization Technology" ;;
    *)
      echo "${KVM} is missing. Turn the processor's virtualisation on in the firmware's setup (docs/08-proxmox.md §2)"
      return 0 ;;
  esac
  if grep -qE "^flags[[:space:]]*:.* ${flag}( |\$)" "${PROC}/cpuinfo" 2>/dev/null; then
    echo "${KVM} is missing, though the processor offers ${feature}. ${module} is not loaded, and modprobe ${module} says why"
  else
    echo "${KVM} is missing, as ${feature} is off in the firmware. Turn on ${setting} in its setup (docs/08-proxmox.md §2)"
  fi
}

kvm_check() {
  local why
  why="$(no_kvm)"
  if [[ -z "${why}" ]]; then ok "${KVM} is there, so the host can start a VM"
  else bad "the host can start no VM: ${why}"; fi
}

gpu_check() {
  local devs loose dev boot written token need=(iommu=pt)
  [[ -e "${VFIO_CONF}" || -n "${slot}" ]] || return 0
  if [[ -n "${slot}" ]] && ! { same "${VFIO_CONF}" "$(vfio_text)" && same "${VFIO_MODULES}" "$(modules_text)"; }; then
    bad "${VFIO_CONF} or ${VFIO_MODULES} is not as --gpu ${slot} writes it: run this script with --gpu ${slot}"
  fi
  devs="$(vfio_devices)"
  if [[ -z "${devs}" ]]; then
    bad "no device here has the IDs ${VFIO_CONF} hands to vfio-pci: the card is gone, or moved to other IDs"
    return 0
  fi
  loose="$(awk '$2 != "vfio-pci" {printf "%s%s on %s", sep, $1, $2; sep = ", "}' <<<"${devs}")"
  boot="$(awk '/^btime / {print $2}' "${PROC}/stat" 2>/dev/null)"
  written="$(stat -c %Y "${VFIO_CONF}" 2>/dev/null || echo 0)"
  if [[ -z "${loose}" ]]; then
    ok "the card's functions are vfio-pci's, for the media VM: $(awk '{printf "%s%s", sep, $1; sep = ", "}' <<<"${devs}")"
  elif [[ -n "${boot}" ]] && (( written > boot )); then
    bad "${VFIO_CONF} was written after this boot, so the card is not yet vfio-pci's (${loose}): $(restart_hint)"
  else
    bad "a host driver claimed the card before vfio-pci (${loose}), though ${VFIO_CONF} hands it over (media/docs/01-proxmox.md section 3)"
  fi
  while read -r dev _; do
    [[ "${dev}" == *.0 && "$(cat "$(dev_path "${dev}")/boot_vga" 2>/dev/null)" == 1 ]] && need+=(initcall_blacklist=sysfb_init)
  done <<<"${devs}"
  for token in "${need[@]}"; do
    [[ " $(cat "${PROC}/cmdline" 2>/dev/null) " == *" ${token} "* ]] ||
      bad "the running kernel was not started with ${token}: run this script with --gpu, then $(restart_hint)"
  done
  [[ -n "$(ls -A "${SYS}/kernel/iommu_groups" 2>/dev/null)" ]] ||
    bad "the IOMMU is off, so the card cannot pass to the VM: turn it on in the firmware's setup"
  return 0
}

# --- power: the cores' governor and the quiet hours ---------------------------
GOV_CONF=/etc/tmpfiles.d/selfhost-cpufreq.conf
GOVERNOR=schedutil
QUIET_CONF=/etc/default/selfhost-quiet
QUIET_BIN=/usr/local/sbin/selfhost-quiet
QUIET_UNIT=/etc/systemd/system/selfhost-quiet.service
QUIET_TIMER=/etc/systemd/system/selfhost-quiet.timer
WAKE_UNIT=/etc/systemd/system/selfhost-wake.service
SLEEP_HOOK=/usr/lib/systemd/system-sleep/selfhost-quiet
CPUS="${SYS}/devices/system/cpu"
RTC="${SYS}/class/rtc/rtc0/wakealarm"

# Each core's governor now, as "schedutil" when all agree, or every one.
gov_now() { cat "${CPUS}"/cpu[0-9]*/cpufreq/scaling_governor 2>/dev/null | sort -u | paste -sd ' '; }
gov_offered() { grep -qw "${GOVERNOR}" "${CPUS}/cpu0/cpufreq/scaling_available_governors" 2>/dev/null; }

gov_text() {
  cat <<EOF
# Written by gateway/scripts/proxmox-host.sh: every core on ${GOVERNOR}, its
# frequency following its load, from each boot. Proxmox's kernel starts them
# on performance, at the highest frequency busy or idle (docs/08-proxmox.md §14).
w ${CPUS}/cpu*/cpufreq/scaling_governor - - - - ${GOVERNOR}
EOF
}

# The bridge's physical port, which the magic packet reaches.
host_nic() {
  local p n
  for p in "${SYS}"/class/net/vmbr0/brif/*; do
    n="${p##*/}"
    [[ -e "${SYS}/class/net/${n}/device" ]] && { echo "${n}"; return 0; }
  done
  return 0
}

# Nothing from a host without the quiet hours, where sed's failure on the
# missing file would end the script under pipefail.
conf_value() {
  [[ -r "${QUIET_CONF}" ]] || return 0
  sed -n "s/^$1=//p" "${QUIET_CONF}" | head -n 1
}
nic_mac() { cat "${SYS}/class/net/$1/address" 2>/dev/null || true; }

quiet_conf_text() {
  cat <<EOF
# Written by gateway/scripts/proxmox-host.sh --quiet-hours: what
# selfhost-quiet asks the Pi, how the host sleeps, and the port its magic
# packet reaches (docs/08-proxmox.md §14).
URL=${quiet_url}
SLEEP=${quiet_sleep}
NIC=${quiet_nic}
EOF
}

quiet_bin_text() {
  cat <<'QUIET'
#!/usr/bin/env bash
# Written by gateway/scripts/proxmox-host.sh --quiet-hours (docs/08-proxmox.md
# §14). selfhost-quiet.timer runs it every five minutes. Within the quiet
# hours the Pi names, once no request has reached a guest for IDLE minutes,
# the guests move no more than KBPS between them and nothing holds the host
# up, it sleeps as SLEEP says until the hours end, by the clock's alarm. Its
# magic packet wakes it sooner, from the Pi's wake page.
#   selfhost-quiet            decide, and sleep if it is time
#   selfhost-quiet --dry-run  say what it would do, and do nothing
#   selfhost-quiet --woke     what each boot and resume runs: Wake-on-LAN
#                             armed, the alarm cleared, and the guests it
#                             stopped started again
# touch /run/selfhost-quiet.hold keeps the host up until its next boot.
set -uo pipefail

CONF=/etc/default/selfhost-quiet
STATE=/var/lib/selfhost-quiet
HOLD=/run/selfhost-quiet.hold
SYS=/sys
IDLE=30
AWAKE=30
KBPS=64
URL="" SLEEP=poweroff NIC=""
# shellcheck source=/dev/null
[[ -r "${CONF}" ]] && . "${CONF}"
RTC="${SYS}/class/rtc/rtc0/wakealarm"
mkdir -p "${STATE}"
now="$(date +%s)"
say() { printf '%s\n' "$*"; }
arm() { [[ -z "${NIC}" ]] || ethtool -s "${NIC}" wol g || say "Wake-on-LAN could not be armed on ${NIC}."; }
verb=poweroff
[[ "${SLEEP}" == suspend ]] && verb=suspend

# Each guest stopped for the sleep, or running at a power-off, as "qm <id>"
# or "pct <id>", started again unless it runs.
restart() {
  local kind id
  [[ -s "${STATE}/restart" ]] || return 0
  while read -r kind id; do
    [[ ( "${kind}" == qm || "${kind}" == pct ) && "${id}" =~ ^[0-9]+$ ]] || continue
    "${kind}" status "${id}" 2>/dev/null | grep -q 'status: running' && continue
    "${kind}" start "${id}" || say "${kind} start ${id} failed."
  done <"${STATE}/restart"
  rm -f "${STATE}/restart"
}
rollback() { echo 0 >"${RTC}"; restart; }

if [[ "${1:-}" == --woke ]]; then
  echo "${now}" >"${STATE}/woke"
  [[ -w "${RTC}" ]] && echo 0 >"${RTC}"
  arm
  restart
  exit 0
fi
dry=0
[[ "${1:-}" == --dry-run ]] && dry=1

# The guests' traffic since the last run, over their tap and veth ports.
bytes=0
for d in "${SYS}"/class/net/tap* "${SYS}"/class/net/veth*; do
  [[ -r "${d}/statistics/rx_bytes" ]] || continue
  bytes=$(( bytes + $(<"${d}/statistics/rx_bytes") + $(<"${d}/statistics/tx_bytes") ))
done
read -r was before 2>/dev/null <"${STATE}/sample" || { was=0; before=0; }
(( dry )) || echo "${now} ${bytes}" >"${STATE}/sample"

[[ -n "${URL}" ]] || { say "${CONF} names no URL, so the host stays up."; exit 0; }
# AdGuard's rewrite gives the waker's name the Pi's own address
# (docs/01-install.md), so the address curl reached is the Pi's. curl writes it
# after its error line on a failure too.
if ! answer="$(curl -fsS --max-time 15 --proto =https -w '\npi=%{remote_ip}\n' "${URL}" 2>&1)"; then
  say "The Pi did not answer at ${URL}, so the host stays up: $(head -n 1 <<<"${answer}")"
  exit 0
fi
get() { sed -n "s/^$1=//p" <<<"${answer}" | head -n 1; }
window="$(get window)" zone="$(get tz)" last="$(get last)"
if [[ -z "${window}" ]]; then
  say "The Pi names no quiet hours (its PROXMOX_QUIET_HOURS), so the host stays up."
  exit 0
fi
if ! [[ "${window}" =~ ^([01][0-9]|2[0-3]):([0-5][0-9])-([01][0-9]|2[0-3]):([0-5][0-9])$ ]]; then
  say "The Pi's quiet hours, ${window}, are not HH:MM-HH:MM, so the host stays up."
  exit 1
fi
start=$(( 10#${BASH_REMATCH[1]} * 60 + 10#${BASH_REMATCH[2]} ))
end=$(( 10#${BASH_REMATCH[3]} * 60 + 10#${BASH_REMATCH[4]} ))
in_zone() { if [[ -n "${zone}" ]]; then TZ="${zone}" "$@"; else "$@"; fi; }
minute=$(( 10#$(in_zone date -d "@${now}" +%H) * 60 + 10#$(in_zone date -d "@${now}" +%M) ))
if (( start < end )); then inside=$(( minute >= start && minute < end ))
else inside=$(( minute >= start || minute < end )); fi
if (( ! inside )); then
  (( dry )) && say "Outside the quiet hours, ${window} ${zone:-here}."
  exit 0
fi

held=()
[[ -e "${HOLD}" ]] && held+=("${HOLD} holds it up until the next boot")
woke="$(cat "${STATE}/woke" 2>/dev/null || echo 0)"
(( now - woke < AWAKE * 60 )) && held+=("it woke $(( (now - woke) / 60 )) minutes ago, and stays up ${AWAKE} at least")
users="$(who 2>/dev/null | awk '{print $1}' | sort -u | paste -sd ' ')"
[[ -n "${users}" ]] && held+=("${users} logged in")
# who lists no SSH session without a terminal, and the web UI or SPICE reached
# at the host's own address sends no request through Traefik. The Pi's own
# connections to those two, its probes and Traefik's, are no operator's. Its
# SSH session is one, make proxmox-host or make proxmox-vm at work.
peers="$(ss -Htn state established '( sport = :22 or sport = :8006 or sport = :3128 )' 2>/dev/null | awk -v pi="$(get pi)" '
  { ssh = $3 ~ /:22$/; p = $4; sub(/:[0-9]+$/, "", p); gsub(/\[|\]/, "", p); sub(/%.*/, "", p); sub(/^::ffff:/, "", p) }
  (p != pi || ssh) && p != "127.0.0.1" && p != "::1" && !(p in seen) { seen[p]; list = list (list == "" ? "" : " ") p }
  END { print list }')"
[[ -n "${peers}" ]] && held+=("${peers} connected to its SSH, web UI or SPICE proxy")
# Proxmox names each task's worker "task UPID:node:pid:pstart:start:type:id:user:"
# (fork_worker in RESTEnvironment.pm), so a backup by its schedule runs with
# no process named vzdump. A console, a migration or an upgrade from the web
# UI is a task as well.
tasks="$(pgrep -af '^task UPID:' 2>/dev/null | awk -F: '
  { t = $6 ($7 == "" ? "" : " " $7) }
  !(t in seen) { seen[t]; list = list (list == "" ? "" : ", ") t }
  END { print list }')"
[[ -n "${tasks}" ]] && held+=("a Proxmox task runs (${tasks})")
# unattended-upgrade-shutdown waits all day under the same truncated name, so
# unattended-upgrade is matched by its path.
if pgrep -x 'apt|apt-get|aptitude|dpkg' >/dev/null 2>&1 || pgrep -f '/unattended-upgrade( |$)' >/dev/null 2>&1; then
  held+=("apt, dpkg or unattended-upgrades runs")
fi
locked="$(grep -l '^lock:' /etc/pve/qemu-server/*.conf /etc/pve/lxc/*.conf 2>/dev/null | sed 's#.*/##; s#\.conf$##' | paste -sd ' ')"
[[ -n "${locked}" ]] && held+=("guest ${locked} is locked, by a backup, a snapshot or a migration")
# smartd runs each self-test inside the disk, and a sleep ends one unfinished,
# so a long test that always met the quiet hours would never finish
# (docs/08-proxmox.md §15). A disk asleep is asked nothing.
if command -v smartctl >/dev/null; then
  testing="$(smartctl --scan 2>/dev/null | while read -r dev _ type _; do
    smartctl -n standby -c -d "${type}" "${dev}" 2>/dev/null | grep -q 'Self-test routine in progress' && echo "${dev##*/}"
  done | paste -sd ' ')"
  [[ -n "${testing}" ]] && held+=("a disk's self-test runs (${testing})")
fi
if (( was == 0 || now <= was || now - was > 900 )); then
  held+=("the guests' traffic has no measure from a run in the last 15 minutes yet")
else
  rate=$(( (bytes - before) / (now - was) / 1024 ))
  (( rate > KBPS )) && held+=("the guests move ${rate} KiB/s, more than ${KBPS}")
fi
if [[ -z "${last}" ]]; then
  held+=("the Pi could not read Traefik's request counts, so a request within ${IDLE} minutes cannot be ruled out")
elif ! at="$(date -d "${last}" +%s 2>/dev/null)"; then
  held+=("the Pi's time of the last request, ${last}, is not a time")
elif (( now - at < IDLE * 60 )); then
  held+=("a guest was asked $(( (now - at) / 60 )) minutes ago, within ${IDLE}")
fi
# Without a terminal, systemctl looks for systemd's inhibitors only when
# asked, and --dry-run looks before it stops (systemctl-logind.c and
# systemctl-start-special.c at v257).
if ! why="$(systemctl "${verb}" --check-inhibitors=yes --dry-run 2>&1)"; then
  why="$(grep -Ev '^(Please retry|Alternatively)' <<<"${why}" | paste -sd ' ')"
  held+=("systemd would refuse to ${verb}: ${why%.}")
fi
if (( ${#held[@]} )); then
  printf 'Within the quiet hours, and staying up: %s.\n' "${held[@]}"
  exit 0
fi

hhmm="$(printf '%02d:%02d' $(( end / 60 )) $(( end % 60 )))"
wake_at="$(in_zone date -d "${hhmm}" +%s)"
(( wake_at > now )) || wake_at="$(in_zone date -d "tomorrow ${hhmm}" +%s)"
until="$(in_zone date -d "@${wake_at}" '+%F %H:%M %Z')"
if (( dry )); then
  say "Would ${SLEEP} now, until ${until}."
  exit 0
fi
if [[ ! -w "${RTC}" ]]; then
  say "The clock has no wake alarm here (${RTC}), so the host would not wake by itself: it stays up."
  exit 1
fi
echo 0 >"${RTC}"
echo "${wake_at}" >"${RTC}"
arm
: >"${STATE}/restart"
if [[ "${SLEEP}" == suspend ]]; then
  # A card or USB device passed through does not live through the host's
  # suspend, so a VM holding one stops first and starts again after it.
  for conf in /etc/pve/qemu-server/*.conf; do
    [[ -e "${conf}" ]] || continue
    id="${conf##*/}"
    id="${id%.conf}"
    sed '/^\[/,$d' "${conf}" | grep -qE '^(hostpci|usb)[0-9]+:' || continue
    qm status "${id}" 2>/dev/null | grep -q 'status: running' || continue
    if ! qm shutdown "${id}" --timeout 300; then
      say "VM ${id} did not shut down within five minutes, so the host stays up."
      rollback
      exit 1
    fi
    echo "qm ${id}" >>"${STATE}/restart"
  done
  say "Suspending until ${until}."
else
  { qm list 2>/dev/null | awk 'NR > 1 && $3 == "running" {print "qm " $1}'
    pct list 2>/dev/null | awk 'NR > 1 && $2 == "running" {print "pct " $1}'; } >"${STATE}/restart"
  say "Powering off until ${until}."
fi
# logind refuses an inhibited sleep even unasked (logind-dbus.c at v257), so a
# refusal puts back what the run changed.
if ! why="$(systemctl "${verb}" --check-inhibitors=yes 2>&1)"; then
  say "systemctl refused to ${verb}, so the host stays up: ${why//$'\n'/ }"
  rollback
  exit 1
fi
QUIET
}

quiet_unit_text() {
  cat <<'EOF'
# Written by gateway/scripts/proxmox-host.sh --quiet-hours.
[Unit]
Description=Sleep through the quiet hours once the guests are idle (docs/08-proxmox.md §14)
After=pve-guests.service selfhost-wake.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/selfhost-quiet
TimeoutStartSec=20min
EOF
}

quiet_timer_text() {
  cat <<'EOF'
# Written by gateway/scripts/proxmox-host.sh --quiet-hours.
[Unit]
Description=Ask every five minutes whether the host may sleep

[Timer]
OnCalendar=*:0/5
AccuracySec=30s

[Install]
WantedBy=timers.target
EOF
}

wake_unit_text() {
  cat <<'EOF'
# Written by gateway/scripts/proxmox-host.sh --quiet-hours.
[Unit]
Description=Arm Wake-on-LAN, clear the wake alarm and start the guests the quiet hours stopped
Wants=network-online.target
After=network-online.target pve-guests.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/selfhost-quiet --woke

[Install]
WantedBy=multi-user.target
EOF
}

sleep_hook_text() {
  cat <<'EOF'
#!/bin/sh
# Written by gateway/scripts/proxmox-host.sh --quiet-hours: after a resume,
# what a boot runs.
[ "$1" = post ] && systemctl --no-block start selfhost-wake.service
exit 0
EOF
}

quiet_on() { [[ -e "${QUIET_CONF}" ]]; }

quiet_url="" quiet_sleep="" quiet_nic=""
if [[ -n "${quiet}" && "${quiet}" != off ]]; then
  [[ "${quiet}" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] ||
    refuse "'${quiet}' is no domain: --quiet-hours takes the gateway's DOMAIN, whose wake.<DOMAIN> the host asks, or off."
  quiet_url="https://wake.${quiet}/cgi-bin/quiet"
  quiet_sleep="${sleep_mode:-$(conf_value SLEEP)}"
  quiet_sleep="${quiet_sleep:-poweroff}"
  quiet_nic="$(host_nic)"
  [[ -n "${quiet_nic}" ]] ||
    refuse "vmbr0 has no physical port here, so no port can take the magic packet (docs/08-proxmox.md §14)."
elif [[ -n "${sleep_mode}" ]]; then
  refuse "--sleep goes with --quiet-hours <domain>."
fi
case "${sleep_mode:-poweroff}" in poweroff|suspend) ;; *) refuse "--sleep takes poweroff or suspend." ;; esac

power_check() {
  local nic url w
  if in_container; then
    note "this host is a container, whose cores are its machine's, so their governor is neither written nor read here"
  elif [[ -z "$(gov_now)" ]]; then
    note "the kernel shows no cpufreq governor here, so the firmware sets the cores' frequency"
  elif ! gov_offered; then
    note "the cores offer no ${GOVERNOR}, so they stay on $(gov_now)"
  elif [[ "$(gov_now)" == "${GOVERNOR}" ]] && same "${GOV_CONF}" "$(gov_text)"; then
    ok "every core on ${GOVERNOR}, from each boot (${GOV_CONF})"
  else
    bad "the cores run $(gov_now), or ${GOV_CONF} is not as this script writes it: this script without --check sets ${GOVERNOR}"
  fi
  if ! quiet_on; then
    note "the quiet hours are off, so the host never sleeps (docs/08-proxmox.md §14)"
    return 0
  fi
  url="$(conf_value URL)" nic="$(conf_value NIC)"
  if [[ -x "${QUIET_BIN}" ]] && same "${QUIET_BIN}" "$(quiet_bin_text)" && same "${QUIET_UNIT}" "$(quiet_unit_text)" &&
     same "${QUIET_TIMER}" "$(quiet_timer_text)" && same "${WAKE_UNIT}" "$(wake_unit_text)" && same "${SLEEP_HOOK}" "$(sleep_hook_text)"; then
    ok "the quiet hours' script and units are as this script writes them ($(conf_value SLEEP), asking ${url})"
  else
    bad "selfhost-quiet or its units are not as this script writes them: run it with --quiet-hours <domain>"
  fi
  systemctl is-enabled --quiet selfhost-quiet.timer 2>/dev/null || bad "selfhost-quiet.timer is not enabled, so the host never sleeps: run this script with --quiet-hours <domain>"
  systemctl is-enabled --quiet selfhost-wake.service 2>/dev/null || bad "selfhost-wake.service is not enabled, so the guests a sleep stops stay stopped: run this script with --quiet-hours <domain>"
  [[ -w "${RTC}" ]] || bad "the clock has no wake alarm here (${RTC}), so the host would not wake by itself at the hours' end"
  # A port that is gone fails it, and the message below names that.
  w="$({ ethtool "${nic}" 2>/dev/null || true; } | sed -n 's/^[[:space:]]*Wake-on: //p')"
  if [[ "${w}" == *g* ]]; then ok "Wake-on-LAN is armed on ${nic}, whose address, the Pi's PROXMOX_MAC, is $(nic_mac "${nic}")"
  else bad "Wake-on-LAN is not armed on ${nic:-no port} (Wake-on: ${w:-unknown}), so the Pi's magic packet wakes nothing"; fi
  if out="$("${QUIET_BIN}" --dry-run 2>&1)"; then ok "selfhost-quiet --dry-run: ${out//$'\n'/ }"
  else bad "selfhost-quiet --dry-run: ${out//$'\n'/ }"; fi
  return 0
}

# --- Wi-Fi and Bluetooth ------------------------------------------------------
RADIO_CONF=/etc/modprobe.d/selfhost-radios.conf
RFKILL_SAVED=/var/lib/systemd/rfkill

radios_off_text() {
  cat <<EOF
# Written by gateway/scripts/proxmox-host.sh: no Wi-Fi or Bluetooth on the
# host, which reaches the LAN by its cable alone. Every Wi-Fi driver needs
# cfg80211 and every Bluetooth driver needs bluetooth, and modprobe fails a
# driver whose dependency's install command fails, so none of them loads
# (docs/08-proxmox.md §6).
install cfg80211 /bin/false
install bluetooth /bin/false
EOF
}

radios_on_text() {
  cat <<EOF
# Written by gateway/scripts/proxmox-host.sh --radios on: Wi-Fi and Bluetooth
# left to their drivers. --radios off takes the drivers away from the next
# boot (docs/08-proxmox.md §6).
EOF
}

case "${radios}" in ""|on|off) ;; *) refuse "--radios takes on or off." ;; esac
radios_wanted="${radios:-off}"
if [[ -z "${radios}" ]] && same "${RADIO_CONF}" "$(radios_on_text)"; then radios_wanted=on; fi
radios_text() { if [[ "${radios_wanted}" == on ]]; then radios_on_text; else radios_off_text; fi; }

# Each Wi-Fi and Bluetooth radio with a driver, as rfkill shows it: its entry,
# its name, and 1 or 0 for its block by software and by a switch.
radio_list() {
  local r t
  for r in "${SYS}"/class/rfkill/rfkill*; do
    t="$(cat "${r}/type" 2>/dev/null)" || continue
    [[ "${t}" == wlan || "${t}" == bluetooth ]] || continue
    printf '%s %s %s %s\n' "${r}" "$(cat "${r}/name" 2>/dev/null)" "$(cat "${r}/soft" 2>/dev/null || echo 0)" \
      "$(cat "${r}/hard" 2>/dev/null || echo 0)"
  done
}
# The names of the radios that are on, or of those that are blocked.
radio_names() {
  awk -v on="$1" '(on == "on") == ($3 != 1 && $4 != 1) {print $2}' <<<"$2" | paste -sd ',' | sed 's/,/, /g'
}

# The Wi-Fi interfaces that are up, which the host would lose with their driver.
wifi_up() {
  local n
  for n in "${SYS}"/class/net/*; do
    [[ -e "${n}/phy80211" && "$(cat "${n}/operstate" 2>/dev/null)" == up ]] && echo "${n##*/}"
  done
  return 0
}

radio_check() {
  local list on blocked
  if [[ "${radios_wanted}" == on ]]; then
    if same "${RADIO_CONF}" "$(radios_on_text)"; then note "Wi-Fi and Bluetooth are left on, by --radios on (docs/08-proxmox.md §6)"
    else bad "${RADIO_CONF} is not as --radios on writes it, so Wi-Fi and Bluetooth may have no driver at the next boot"; fi
    return 0
  fi
  if same "${RADIO_CONF}" "$(radios_off_text)"; then ok "Wi-Fi and Bluetooth get no driver from each boot (${RADIO_CONF})"
  else bad "${RADIO_CONF} is not as this script writes it, so a Wi-Fi or Bluetooth driver may load at boot: this script without --check writes it"; fi
  if in_container; then
    note "this host is a container, whose radios are its machine's, so they are neither blocked nor read here"
    return 0
  fi
  list="$(radio_list)"
  on="$(radio_names on "${list}")" blocked="$(radio_names blocked "${list}")"
  if [[ -n "${on}" ]]; then bad "Wi-Fi or Bluetooth is on (${on}): this script without --check blocks it"
  elif [[ -n "${blocked}" ]]; then ok "Wi-Fi and Bluetooth are blocked (${blocked})"
  else ok "no Wi-Fi or Bluetooth radio has a driver on the host"; fi
  return 0
}

# --- the bridge every guest is on --------------------------------------------
BRIDGE=vmbr0
BRIDGE_SYS=/sys/class/net/vmbr0/bridge
IFACES=/etc/network/interfaces
VIDS=2-4094

# Whether the running bridge filters by VLAN, as pve-common's tap_plug reads it
# when it plugs a guest in (src/PVE/Network.pm).
bridge_aware() { [[ "$(cat "${BRIDGE_SYS}/vlan_filtering" 2>/dev/null)" == 1 ]]; }
# Whether IFACES says so for the next boot, in any of the bridge's stanzas,
# each running to the next line that starts with a keyword.
bridge_said() {
  awk -v b="${BRIDGE}" '
    $1 == "iface" { s = ($2 == b); next }
    /^[^ \t#]/ { s = 0 }
    s && $1 == "bridge-vlan-aware" && $2 == "yes" { found = 1 }
    END { exit !found }' "${IFACES}" 2>/dev/null
}
# IFACES with the bridge VLAN-aware, as the web UI's VLAN aware tick writes it:
# bridge-vlan-aware set to yes where the bridge's stanzas name it, and else
# added after the first stanza's last option line, with bridge-vids where no
# stanza names them.
bridge_text() {
  awk -v b="${BRIDGE}" -v vids="${VIDS}" '
    NR == FNR {
      if ($1 == "iface") { s = ($2 == b); first = s && !seen; if (s) seen = 1; if (first) end = FNR; next }
      if ($0 ~ /^[^ \t#]/) { s = 0; first = 0; next }
      if (s && $1 == "bridge-vlan-aware") aware = FNR
      if (s && $1 == "bridge-vids") listed = 1
      if (first && $0 ~ /^[ \t]+[^ \t#]/) end = FNR
      next
    }
    FNR == aware { sub(/bridge-vlan-aware[ \t]+[^ \t]+/, "bridge-vlan-aware yes") }
    { print }
    FNR == end && !aware { print "\tbridge-vlan-aware yes" }
    FNR == end && !listed { print "\tbridge-vids " vids }' "${IFACES}" "${IFACES}"
}

# Whether the run makes the bridge VLAN-aware. Refused, with nothing changed,
# where the web UI holds network changes of its own or no stanza names the
# bridge.
bridge_fix=0
bridge_plan() {
  [[ -d "${BRIDGE_SYS}" ]] || return 0
  bridge_aware && bridge_said && return 0
  [[ ! -e "${IFACES}.new" ]] ||
    refuse "The web UI holds network changes not yet applied, in ${IFACES}.new, so ${BRIDGE} is not made VLAN-aware" \
      "beside them: under System > Network, apply or revert them, then run this again."
  grep -qE "^iface[[:space:]]+${BRIDGE}[[:space:]]" "${IFACES}" 2>/dev/null ||
    refuse "${IFACES} has no stanza for ${BRIDGE}, so it is not made VLAN-aware here: tick VLAN aware on it under System >" \
      "Network (docs/08-proxmox.md §5)."
  command -v ifreload >/dev/null ||
    refuse "ifreload is missing here, so ${BRIDGE} is not made VLAN-aware: Proxmox's ifupdown2 provides it."
  bridge_fix=1
}

# The bridge VLAN-aware from now and from every boot. An ifreload that fails,
# or leaves the bridge as it was, puts IFACES back and reloads it.
bridge_make() {
  local backup out
  backup="$(mktemp)"
  cp -p "${IFACES}" "${backup}"
  put_file "${IFACES}" "$(bridge_text)" >/dev/null || true
  if ! out="$(ifreload -a 2>&1)" || ! bridge_aware; then
    cp -p "${backup}" "${IFACES}"
    rm -f "${backup:?}"
    ifreload -a >/dev/null 2>&1 || true
    echo "ifreload -a did not make ${BRIDGE} VLAN-aware, so ${IFACES} is as it was. What it said:" >&2
    printf '%s\n' "${out:-nothing}" | tail -n 15 | sed 's/^/  /' >&2
    exit 1
  fi
  rm -f "${backup:?}"
  echo "${BRIDGE} is VLAN-aware now, so each LAN VM's VLAN tag 1 keeps it on the LAN, untagged on the wire."
  untagged_guests | while read -r guest; do echo "Note: ${guest}"; done
}

# Each guest with a port on the bridge and no VLAN tag: on a VLAN-aware bridge
# such a port carries every VLAN, the DMZ's among them. A snapshot's settings
# follow a heading, and are no guest's.
untagged_guests() {
  local f id kind net
  for f in "${VM_CONFS}"/*.conf "${CT_CONFS}"/*.conf; do
    [[ -e "${f}" ]] || continue
    id="${f##*/}" id="${id%.conf}" kind="qm set"
    [[ "${f}" != "${CT_CONFS}"/* ]] || kind="pct set"
    while read -r net; do
      echo "guest ${id}'s ${net} on ${BRIDGE} has no VLAN tag, so root in it reaches the DMZ's VLAN past the Pi: give it tag 1 under its Hardware or Network, or with ${kind} ${id} --${net} and its line with ,tag=1 added"
    done < <(awk -v b="${BRIDGE}" '
      /^\[/ { exit }
      /^net[0-9]+:/ && "," $2 "," ~ ",bridge=" b "," && $2 !~ /(^|,)(tag|trunks)=/ { sub(/:.*/, "", $1); print $1 }' "${f}")
  done
}

bridge_check() {
  if [[ ! -d "${BRIDGE_SYS}" ]]; then
    bad "there is no bridge ${BRIDGE}, which every guest is on: Proxmox's installer makes it (docs/08-proxmox.md §5)"
  elif ! bridge_aware; then
    bad "${BRIDGE} is not VLAN-aware, so a LAN VM, given VLAN tag 1, sends its traffic tagged and reaches nothing: this script without --check makes it so (docs/08-proxmox.md §5)"
  elif ! bridge_said; then
    bad "${BRIDGE} is VLAN-aware until the next boot alone, as ${IFACES} does not say so: this script without --check writes it"
  else
    ok "${BRIDGE} is VLAN-aware, so each LAN VM's VLAN tag 1 keeps it on the LAN"
    while read -r guest; do bad "${guest}"; done < <(untagged_guests)
  fi
}

# --- the HDD's thin pool, for the apps and personal VMs -----------------------
BYID=/dev/disk/by-id
STORAGE_CFG=/etc/pve/storage.cfg
VM_CONFS=/etc/pve/qemu-server
CT_CONFS=/etc/pve/lxc
# One name for the volume group, its thin pool and the storage, as Proxmox's
# Disks > LVM-Thin > Create gives them, so that a pool made there is adopted.
POOL=hdd
POOL_FULL=90

# A storage's setting in storage.cfg, or its type for "type".
storage_get() {
  [[ -r "${STORAGE_CFG}" ]] || return 0
  awk -v id="$1" -v key="$2" '
    /^[a-z]+:[ \t]/ { cur = ($2 == id); if (cur && key == "type") print substr($1, 1, length($1) - 1); next }
    cur && $1 == key { print $2 }' "${STORAGE_CFG}"
}
re_quote() { sed 's#[][\\.*^$+?(){}|]#\\&#g' <<<"$1"; }

# The VM whose configuration names the disk at $1, by its device or by any
# of its names under /dev/disk/by-id.
disk_vm() {
  local real="$1" n f
  for n in "${real}" "${BYID}"/*; do
    [[ "$(readlink -f "${n}")" == "${real}" ]] || continue
    f="$(grep -lE "(^|[ =:,])$(re_quote "${n}")(,|$)" "${VM_CONFS}"/*.conf 2>/dev/null || true)"
    f="${f%%$'\n'*}"
    [[ -z "${f}" ]] || { f="${f##*/}"; echo "${f%.conf}"; return 0; }
  done
  return 1
}

# Why the disk at $1 cannot take the pool, or nothing when it can. An empty
# partition table, as Proxmox's Initialize Disk with GPT leaves, counts as
# blank, as Proxmox's own Disks > LVM-Thin counts it.
disk_unfit() {
  local real="$1" held sigs vmid
  [[ "$(lsblk -ndro TYPE "${real}" 2>/dev/null)" == disk ]] || { echo "is no whole disk"; return 0; }
  held="$(lsblk -nro NAME "${real}" | sed 1d | paste -sd ',' | sed 's/,/, /g')"
  [[ -z "${held}" ]] || { echo "holds ${held}"; return 0; }
  sigs="$(wipefs --noheadings --output TYPE "${real}" 2>/dev/null | { grep -vxE 'PMBR|gpt|dos' || true; } | sort -u |
    paste -sd ',' | sed 's/,/, /g')"
  [[ -z "${sigs}" ]] || { echo "holds ${sigs}"; return 0; }
  if vmid="$(disk_vm "${real}")"; then echo "is VM ${vmid}'s"; fi
  return 0
}

# The disk --hdd auto takes: the one here that is blank, built in rather than
# removable or on USB, and no VM's. Each disk goes by its maker's name, not
# its WWN, where it has both. Refused while that leaves none or more than one.
hdd_auto() {
  local l real name blank=()
  local -A named=()
  for l in "${BYID}"/*; do
    [[ "${l}" != *-part[0-9]* ]] || continue
    real="$(readlink -f "${l}")"
    [[ "$(lsblk -ndro TYPE "${real}" 2>/dev/null)" == disk ]] || continue
    name="${named[${real}]:-}"
    if [[ -z "${name}" || "${name##*/}" == wwn-* || "${name##*/}" == nvme-eui.* ]]; then named[${real}]="${l}"; fi
  done
  for real in "${!named[@]}"; do
    [[ "$(lsblk -ndro RM "${real}")" == 0 && "$(lsblk -ndro TRAN "${real}")" != usb ]] || continue
    [[ -n "$(disk_unfit "${real}")" ]] || blank+=("${named[${real}]}")
  done
  (( ${#blank[@]} )) ||
    refuse "--hdd auto found no disk here that is blank and no VM's. ls -l /dev/disk/by-id/ | grep -v part lists the disks," \
      "and --hdd /dev/disk/by-id/<disk> says what one holds."
  (( ${#blank[@]} == 1 )) ||
    refuse "--hdd auto found ${#blank[@]} blank disks ($(printf '%s\n' "${blank[@]}" | sort | paste -sd ',' | sed 's/,/, /g'))" \
      "and cannot tell which takes the pool: give its name, --hdd /dev/disk/by-id/<disk>. Once the media VM has its library disk," \
      "by proxmox-vm.sh --data-disk, --hdd auto passes that one over (docs/08-proxmox.md §10)."
  echo "${blank[0]}"
}

# The disk the pool goes on, or none where volume group hdd is there to adopt.
# Refused, with nothing changed, for a disk that holds anything, as the pool
# takes it whole, and for a storage or volume group hdd that is not the pool.
hdd_dev=""
hdd_plan() {
  local type pv why
  type="$(storage_get "${POOL}" type)"
  if [[ -n "${type}" ]] && [[ "${type}" != lvmthin || "$(storage_get "${POOL}" vgname)" != "${POOL}" ||
                               "$(storage_get "${POOL}" thinpool)" != "${POOL}" ]]; then
    refuse "Storage ${POOL} in ${STORAGE_CFG} is not the thin pool ${POOL}/${POOL} that --hdd makes: under Datacenter > Storage," \
      "give it another ID, then run this again."
  fi
  if vgs "${POOL}" >/dev/null 2>&1; then
    [[ "$(lvs --noheadings -o lv_attr "${POOL}/${POOL}" 2>/dev/null | tr -d ' ')" == t* ]] ||
      refuse "Volume group ${POOL} holds no thin pool ${POOL}, which --hdd makes: lvs ${POOL} lists what it holds."
    if [[ "${hdd}" != auto ]]; then
      pv="$(pvs --noheadings -o pv_name,vg_name 2>/dev/null | awk -v vg="${POOL}" '$2 == vg && !n++ {print $1}' || true)"
      [[ "$(readlink -f "${hdd}")" == "$(readlink -f "${pv}")" ]] || refuse "Volume group ${POOL} is on ${pv} already, not ${hdd}."
    fi
    return 0
  fi
  if [[ "${hdd}" == auto ]]; then
    hdd_dev="$(hdd_auto)"
    echo "--hdd auto: ${hdd_dev}, $(lsblk -ndro SIZE "$(readlink -f "${hdd_dev}")")."
    return 0
  fi
  [[ "${hdd}" == "${BYID}"/* && "${hdd#"${BYID}"/}" =~ ^[A-Za-z0-9._:-]+$ && "${hdd}" != *-part[0-9]* ]] ||
    refuse "'${hdd}' is not a whole disk under /dev/disk/by-id, whose names stay the same from boot to boot:" \
      "ls -l /dev/disk/by-id/ | grep -v part lists them."
  [[ -b "${hdd}" ]] || refuse "${hdd} is no disk here: ls -l /dev/disk/by-id/ | grep -v part lists them."
  why="$(disk_unfit "$(readlink -f "${hdd}")")"
  case "${why}" in
    "") hdd_dev="${hdd}" ;;
    holds*) refuse "${hdd} ${why}, and the pool takes the disk whole. wipefs -a $(readlink -f "${hdd}") clears it, if nothing on it is wanted." ;;
    *) refuse "${hdd} ${why}, so the pool cannot take it." ;;
  esac
}

# The pool across the whole disk, sized as Proxmox's Disks > LVM-Thin > Create
# sizes it (PVE/API2/Disks/LVMThin.pm in pve-storage): its metadata a
# hundredth of the disk, held to 1 GiB at least and LVM's 16 GiB at most, and
# its data the rest, less 128 MiB and three times the metadata, which leaves
# the volume group room for the metadata's spare and for lvconvert --repair.
hdd_make() {
  local real size data meta
  real="$(readlink -f "${hdd_dev}")"
  [[ -z "$(wipefs --noheadings --output TYPE "${real}")" ]] || quietly wipefs -q -a "${real}"
  quietly pvcreate --metadatasize 250k "${real}"
  quietly vgcreate "${POOL}" "${real}"
  size="$(pvs --noheadings --nosuffix --units k -o pv_size "${real}" | tr -d ' ')"
  data=$(( ${size%.*} - 128 * 1024 ))
  meta=$(( data / 100 ))
  (( meta >= 1024 * 1024 )) || meta=$(( 1024 * 1024 ))
  (( meta <= 16 * 1024 * 1024 )) || meta=$(( 16 * 1024 * 1024 ))
  data=$(( data - 3 * meta ))
  (( data > 0 )) || { echo "${hdd_dev} is too small for a thin pool: volume group ${POOL} is on it, empty." >&2; exit 1; }
  quietly lvcreate --type thin-pool -L "${data}K" --poolmetadatasize "${meta}K" -n "${POOL}" "${POOL}"
}

# Each LVM thin storage's pool, failing at POOL_FULL% of its data or of its
# metadata, as a full pool fails every write of every guest disk on it, and
# noting guest disks that add up to more than it holds.
pool_check() {
  local id vg pool size data meta virt
  while read -r id; do
    vg="$(storage_get "${id}" vgname)" pool="$(storage_get "${id}" thinpool)"
    size="" data="" meta=""
    read -r size data meta < <(lvs --noheadings --nosuffix --units g -o lv_size,data_percent,metadata_percent "${vg}/${pool}" 2>/dev/null) || true
    if [[ ! "${data}" =~ ^[0-9] || ! "${meta}" =~ ^[0-9] ]]; then
      bad "storage ${id}'s thin pool, ${vg}/${pool}, is missing or inactive: its disk is gone or failed, and with it every guest disk it holds"
      continue
    fi
    size="$(printf '%.0f' "${size}")"
    if (( ${data%.*} >= POOL_FULL || ${meta%.*} >= POOL_FULL )); then
      bad "storage ${id}'s thin pool, ${vg}/${pool}, has ${data}% of its ${size} GiB and ${meta}% of its metadata in use. Full, it fails every write of every guest disk on it (docs/08-proxmox.md §10)"
    else
      ok "storage ${id}'s thin pool, ${vg}/${pool}, has ${data}% of its ${size} GiB and ${meta}% of its metadata in use"
    fi
    # An lvs that fails counts no guest disk rather than ending the check.
    virt="$(lvs --noheadings --nosuffix --units g -o lv_size,pool_lv "${vg}" 2>/dev/null | awk -v p="${pool}" '$2 == p {s += $1} END {printf "%.0f", s}' || true)"
    (( virt <= size )) ||
      note "the guest disks on ${vg}/${pool} add up to ${virt} GiB of its ${size}, which holds while what they write fits it (docs/08-proxmox.md §10)"
  done < <(awk '/^lvmthin:[ \t]/ {print $2}' "${STORAGE_CFG}" 2>/dev/null)
  return 0
}

hdd_check() {
  local vol owner
  if [[ -n "$(storage_get "${POOL}" type)" ]]; then
    # A volume whose guest is gone is a data disk kept through a lost SSD or
    # a rebuild, archives and all, which no VM mounts until one is given it.
    while read -r vol owner; do
      [[ -f "${VM_CONFS}/${owner}.conf" || -f "${CT_CONFS}/${owner}.conf" ]] ||
        note "storage ${POOL} holds ${vol}, which no guest claims: the data disk of a VM ${owner} now gone. proxmox-vm.sh --vmid ${owner} --hdd keep attaches it to that VM made again, and pvesm free ${vol} removes it, archives and all (docs/08-proxmox.md §12)"
    done < <(pvesm list "${POOL}" </dev/null 2>/dev/null | awk 'NR > 1 && $NF ~ /^[0-9]+$/ {print $1, $NF}')
    return 0
  fi
  if [[ -n "${hdd}" ]]; then
    bad "there is no storage ${POOL}: this script without --check makes it, on ${hdd_dev:-volume group ${POOL}}"
  else
    note "there is no storage ${POOL}, so the apps and personal VMs keep their images and archives on the SSD: --hdd auto makes it on the second HDD (docs/08-proxmox.md §10)"
  fi
  return 0
}

# --- the disks' health ---------------------------------------------------------
# smartd watches every disk, and selfhost-disks how full each thin pool and
# filesystem is. Each mails root, and Proxmox hands root's mail to its
# notifications (§9 of docs/08-proxmox.md), so a warning reaches ALERT_URL.
SMART_CONF=/etc/smartmontools/selfhost.conf
SMART_DROPIN=/etc/systemd/system/smartmontools.service.d/selfhost.conf
DISKS_BIN=/usr/local/sbin/selfhost-disks
DISKS_UNIT=/etc/systemd/system/selfhost-disks.service
DISKS_TIMER=/etc/systemd/system/selfhost-disks.timer
FORWARD=/root/.forward
MAIL_FORWARD='|/usr/libexec/proxmox-mail-forward'
FS_FULL=85

smart_conf_text() {
  cat <<'EOF'
# Written by gateway/scripts/proxmox-host.sh, and read by smartd in place of
# /etc/smartd.conf, which stays Proxmox's (docs/08-proxmox.md §15). Every
# disk, as Proxmox's file has it: its health, attributes and error and
# self-test logs (-a), a warning mailed to root by Debian's smartd-runner, and
# a disk asleep left asleep, here for a day at most. Beside those, a short
# self-test each day at 13:00 and a long one on each month's first Sunday at
# 13:00, which smartd runs once the disk or the host wakes if either slept
# through it, and a warning repeated daily while it lasts.
DEVICESCAN -d removable -a -n standby,48,q -s (S/../.././13|L/../0[1-7]/7/13) -m root -M daily -M exec /usr/share/smartmontools/smartd-runner
EOF
}

smart_dropin_text() {
  cat <<EOF
# Written by gateway/scripts/proxmox-host.sh: smartd reads ${SMART_CONF}
# (docs/08-proxmox.md §15).
[Service]
ExecStart=
ExecStart=/usr/sbin/smartd -n \$smartd_opts --configfile=${SMART_CONF}
EOF
}

disks_bin_text() {
  sed -e "s/@POOL_FULL@/${POOL_FULL}/" -e "s/@FS_FULL@/${FS_FULL}/" <<'DISKS'
#!/usr/bin/env bash
# Written by gateway/scripts/proxmox-host.sh (docs/08-proxmox.md §15).
# selfhost-disks.timer runs it hourly. It mails root, whose mail Proxmox hands
# to its notifications, when a thin pool a storage names is missing or has
# POOL_FULL% of its data or metadata in use, or a local filesystem FS_FULL% of
# its space or inodes: at once when what it finds changes, again daily while
# it lasts, and once more when all is well. A full pool fails every write of
# every guest disk on it, and a full root stops Proxmox's own files.
#   selfhost-disks            check, and mail what changed
#   selfhost-disks --dry-run  say what it finds, mailing nothing, and exit 1
#                             while anything is past its limit
set -uo pipefail
POOL_FULL=@POOL_FULL@
FS_FULL=@FS_FULL@
STATE=/var/lib/selfhost-disks
STORAGE_CFG=/etc/pve/storage.cfg
DAY=86400
dry=0
[[ "${1:-}" == --dry-run ]] && dry=1
host="$(hostname)"
keys=() short=() long=()
found() { keys+=("$1"); short+=("$2"); long+=("$3"); }
get() {
  awk -v id="$1" -v key="$2" '
    /^[a-z]+:[ \t]/ { cur = ($2 == id); next }
    cur && $1 == key { print $2 }' "${STORAGE_CFG}"
}

while read -r id; do
  vg="$(get "${id}" vgname)" pool="$(get "${id}" thinpool)"
  size="" data="" meta=""
  read -r size data meta < <(lvs --noheadings --nosuffix --units g -o lv_size,data_percent,metadata_percent "${vg}/${pool}" 2>/dev/null) || true
  if [[ ! "${data}" =~ ^[0-9] || ! "${meta}" =~ ^[0-9] ]]; then
    found "gone ${vg}/${pool}" "storage ${id}'s thin pool is missing" \
      "Storage ${id}'s thin pool, ${vg}/${pool}, is missing or inactive: its disk is gone or failed, and with it every guest disk it holds."
    continue
  fi
  if (( ${data%.*} >= POOL_FULL )); then what="is ${data%.*}% full"
  elif (( ${meta%.*} >= POOL_FULL )); then what="has used ${meta%.*}% of its metadata"
  else continue; fi
  found "full ${vg}/${pool}" "storage ${id}'s thin pool ${what}" \
    "Storage ${id}'s thin pool, ${vg}/${pool}, has ${data}% of its $(printf '%.0f' "${size}") GiB and ${meta}% of its metadata in use, past ${POOL_FULL}% of either. Full, it fails every write of every guest disk on it."
done < <(awk '/^lvmthin:[ \t]/ {print $2}' "${STORAGE_CFG}" 2>/dev/null)

types=(-x tmpfs -x devtmpfs -x overlay -x squashfs -x iso9660 -x efivarfs -x nsfs -x ramfs -x fuse)
while read -r _ _ _ _ pct mount; do
  used="${pct%\%}"
  [[ "${used}" =~ ^[0-9]+$ ]] && (( used >= FS_FULL )) || continue
  found "space ${mount}" "${mount} is ${used}% full" "${mount} has used ${used}% of its space, past ${FS_FULL}%."
done < <(df -P --local "${types[@]}" 2>/dev/null | tail -n +2)
while read -r _ _ _ _ pct mount; do
  used="${pct%\%}"
  [[ "${used}" =~ ^[0-9]+$ ]] && (( used >= FS_FULL )) || continue
  found "inodes ${mount}" "${mount} has used ${used}% of its inodes" \
    "${mount} has used ${used}% of its inodes, past ${FS_FULL}%: no file can be made once they are gone."
done < <(df -Pi --local "${types[@]}" 2>/dev/null | tail -n +2)

if (( dry )); then
  if (( ${#keys[@]} )); then printf '%s\n' "${long[@]}"; exit 1; fi
  echo "Each thin pool is under ${POOL_FULL}% and each filesystem under ${FS_FULL}%."
  exit 0
fi
mkdir -p "${STATE}"
if (( ${#keys[@]} == 0 )); then
  [[ -e "${STATE}/found" ]] || exit 0
  echo "Each thin pool on ${host} is there and under ${POOL_FULL}%, and each filesystem under ${FS_FULL}%." |
    mail -s "${host}: the disks are well again" root || exit 1
  rm -f "${STATE}/found"
  exit 0
fi
now="$(date +%s)"
list="$(printf '%s\n' "${keys[@]}")"
if [[ "${list}" == "$(cat "${STATE}/found" 2>/dev/null)" ]] &&
   (( now - $(stat -c %Y "${STATE}/found" 2>/dev/null || echo 0) < DAY )); then
  exit 0
fi
subject="${host}: ${short[0]}"
(( ${#keys[@]} > 1 )) && subject+=", and $(( ${#keys[@]} - 1 )) more"
{ printf '%s\n' "${long[@]}"; echo; echo "selfhost-disks checks hourly, and says this again daily while it lasts (docs/08-proxmox.md §15)."; } |
  mail -s "${subject}" root || exit 1
printf '%s\n' "${list}" >"${STATE}/found"
DISKS
}

disks_unit_text() {
  cat <<'EOF'
# Written by gateway/scripts/proxmox-host.sh.
[Unit]
Description=Mail root when a thin pool or a filesystem is nearly full (docs/08-proxmox.md §15)

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/selfhost-disks
EOF
}

disks_timer_text() {
  cat <<'EOF'
# Written by gateway/scripts/proxmox-host.sh.
[Unit]
Description=Check hourly how full the thin pools and filesystems are

[Timer]
OnCalendar=hourly
Persistent=true

[Install]
WantedBy=timers.target
EOF
}

disks_written() {
  [[ -x "${DISKS_BIN}" ]] && same "${DISKS_BIN}" "$(disks_bin_text)" && same "${DISKS_UNIT}" "$(disks_unit_text)" &&
    same "${DISKS_TIMER}" "$(disks_timer_text)"
}

disk_check() {
  local dev type out rc
  if ! command -v smartctl >/dev/null; then
    note "smartctl is not installed here, so no disk's health is watched: Proxmox VE installs smartmontools, and apt-get install smartmontools puts it back"
    return 0
  fi
  if same "${SMART_CONF}" "$(smart_conf_text)" && same "${SMART_DROPIN}" "$(smart_dropin_text)"; then
    ok "smartd reads ${SMART_CONF}: every disk's health and logs, a short self-test daily and a long one monthly"
  else
    bad "${SMART_CONF} or ${SMART_DROPIN} is not as this script writes it: this script without --check writes them"
  fi
  if systemctl is-active --quiet smartmontools.service; then ok "smartd runs"
  else bad "smartd is not running, so no disk's health is watched: systemctl enable --now smartmontools.service"; fi
  if [[ -x /usr/bin/mail ]]; then ok "/usr/bin/mail is there for smartd's warnings"
  else bad "/usr/bin/mail is missing, so smartd's warnings never leave the host: this script without --check installs bsd-mailx"; fi
  if grep -qF "${MAIL_FORWARD}" "${FORWARD}" 2>/dev/null; then ok "root's mail goes to Proxmox's notifications (${FORWARD})"
  else bad "${FORWARD} does not hand root's mail to Proxmox's notifications, so no disk's warning reaches them: dpkg-reconfigure proxmox-mail-forward writes it"; fi
  if disks_written; then ok "selfhost-disks and its timer are as this script writes them"
  else bad "selfhost-disks or its units are not as this script writes them: this script without --check writes them"; fi
  systemctl is-enabled --quiet selfhost-disks.timer 2>/dev/null ||
    bad "selfhost-disks.timer is not enabled, so nobody is told that a thin pool or a filesystem is filling"
  if [[ -x "${DISKS_BIN}" ]]; then
    if out="$("${DISKS_BIN}" --dry-run 2>&1)"; then ok "selfhost-disks --dry-run: ${out//$'\n'/ }"
    else bad "selfhost-disks --dry-run: ${out//$'\n'/ }"; fi
  fi
  # A disk asleep is asked nothing, as smartd waits for it too.
  while read -r dev _ type _; do
    [[ "${dev}" == /dev/* ]] || continue
    out="$(smartctl -n standby -H -d "${type}" "${dev}" 2>&1)" && rc=0 || rc=$?
    if (( rc & 8 )); then
      bad "${dev} says it is failing (smartctl -H): copy what it holds elsewhere, and replace it"
    elif grep -qE 'self-assessment test result: PASSED|SMART Health Status: OK' <<<"${out}"; then
      ok "${dev} passes its own health check"
    elif grep -q 'Device is in .* mode' <<<"${out}"; then
      note "${dev} is asleep, so it was not asked, as smartd waits for it too"
    else
      note "${dev} gave no health verdict (smartctl -H, exit ${rc}): $(tail -n 1 <<<"${out}")"
    fi
  done < <(smartctl --scan 2>/dev/null)
  return 0
}

[[ -z "${slot}" ]] || gpu_plan
[[ -z "${hdd}" ]] || hdd_plan
[[ "${mode}" != apply ]] || bridge_plan
host_ip="$(node_ip)"
node_named() { [[ -n "${host_ip}" && "${host_ip}" != 127.* ]]; }
node_why="this node's name, $(hostname), is ${host_ip:-nowhere} in /etc/hosts, where Proxmox looks its own address up: make it the host's address (docs/08-proxmox.md §5)"
if [[ -n "${firewall}" ]]; then
  node_named || refuse "${node_why^}."
  fw_plan
fi
if [[ -n "${dns}" ]]; then
  { ip4_ok "${dns}" && [[ "${dns}" != */* ]]; } || refuse "'${dns}' is no IPv4 address. --dns takes the gateway's."
  [[ "${dns}" != "${host_ip}" ]] || refuse "${dns} is this host's own address, which answers no lookup. --dns takes the gateway's."
fi
if [[ "${mode}" == apply && "${radios_wanted}" == off ]] && ! in_container; then
  up_now="$(wifi_up | paste -sd ',' | sed 's/,/, /g')"
  [[ -z "${up_now}" ]] ||
    refuse "Wi-Fi is up here (${up_now}), and turning it off would take that network from the host." \
      "Cable the host's port (docs/08-proxmox.md §2), or keep the radios with --radios on."
fi

if [[ "${mode}" == check ]]; then
  left="$(enterprise_on | sort -u | tr '\n' ' ')"
  if [[ -n "${left}" ]]; then bad "Proxmox's enterprise repositories are on in ${left% }: without a subscription they refuse every update"
  else ok "Proxmox's enterprise repositories are off"; fi
  if nosub_on; then ok "Proxmox's no-subscription repository is on"
  else bad "Proxmox's no-subscription repository is not on, so Proxmox's packages get no updates"; fi
  if same "${BP_SOURCE}" "$(backports_text)" && same "${BP_PIN}" "$(pin_text)"; then
    ok "Debian's ${codename}-backports is a source, pinned to OpenSSH alone"
  else
    bad "${BP_SOURCE} or ${BP_PIN} is not as this script writes it"
  fi
  have="$(openssh_version)"
  if [[ -n "${have}" ]] && dpkg --compare-versions "${have}" ge "${SSH_FLOOR}"; then
    ok "openssh-server ${have}, at or above ${SSH_FLOOR}"
  else
    bad "openssh-server ${have:-is not installed}, below ${SSH_FLOOR}: this script without --check installs it from the backports"
  fi
  if grep -q 'ok installed' < <(dpkg-query -W -f='${Status}' unattended-upgrades 2>/dev/null) && same "${UUCONF}" "$(uu_text)"; then
    ok "unattended-upgrades installed, with ${UUCONF}"
  else
    bad "unattended-upgrades is not installed, or ${UUCONF} is not as this script writes it"
  fi
  if same "${DROPIN}" "$(policy_text)"; then ok "${DROPIN} holds the estate's policy"
  else bad "${DROPIN} is not the estate's policy for this host's keys"; fi
  if pq_host_key && [[ ! -s "${PQ_KEY}" ]]; then bad "${PQ_KEY} is missing"; fi
  conf="$(effective)"
  for want in "passwordauthentication no" "kbdinteractiveauthentication no" "compression no" "kexalgorithms ${KEX}" \
              "hostkeyalgorithms $(policy_text | sed -n 's/^HostKeyAlgorithms //p')"; do
    grep -qxF -- "${want}" <<<"${conf}" || bad "sshd -T does not say ${want}: another file in /etc/ssh sets it first"
  done
  grep -qxE 'permitrootlogin (prohibit-password|without-password)' <<<"${conf}" ||
    bad "sshd -T does not say permitrootlogin prohibit-password"
  if (( $(root_keys) == 0 )); then bad "root's ${AUTH_KEYS} holds no key the policy takes beside the host's own, so nobody can log in over SSH"; fi
  (( failed == 0 )) && ok "SSH holds the estate's policy (sshd -T)"
  if in_container; then
    note "this host is a container, whose kernel is its machine's, so the estate's kernel settings are neither written nor read here"
  else
    if ! same "${KERNEL_CONF}" "$(kernel_text)"; then
      bad "${KERNEL_CONF} is not the estate's kernel settings, so a boot does not apply them: this script without --check writes it"
    else
      undone="$(kernel_undone)"
      if [[ -z "${undone}" ]]; then
        ok "${KERNEL_CONF} holds the estate's kernel settings, and no other file has a boot set one otherwise"
      else
        bad "a boot sets the kernel otherwise than the estate: $(first_three "${undone}"). Take each line out of its file, as it holds over ${KERNEL_CONF}"
      fi
    fi
    differ="$(kernel_differs)"
    if [[ -z "${differ}" ]]; then
      ok "the kernel holds the estate's settings: its addresses and log hidden, errors alone on the console, ptrace, BPF, perf, kexec and userfaultfd held to root, no keystroke pushed into a terminal, shared directories protected and no ICMP redirect taken or sent"
    else
      bad "the kernel differs from the estate's settings: $(first_three "${differ}"). This script without --check applies them"
    fi
    while read -r _ key; do
      note "this kernel has no ${key}, so it goes without that setting"
    done < <(kernel_wanted | grep '^missing ')
  fi
  if dc_notify; then ok "the daily update job tells of pending updates (${DCCFG}: package-updates=always)"
  else bad "${DCCFG} does not say package-updates=always, so a host without a subscription is told of no update"; fi
  if [[ -n "${alert_base}" ]]; then
    if same "${NOTIFY_CFG}" "$(notify_text)" && same "${NOTIFY_PRIV}" "$(priv_text)"; then
      ok "every notification goes to ALERT_URL, through the target ${TARGET}"
    else
      bad "the target ${TARGET} or the matcher ${MATCHER} is not as this script writes it for this ALERT_URL"
    fi
  elif alert_on; then
    ok "every notification goes to the webhook target ${TARGET}"
  else
    note "no target sends Proxmox's notifications to ALERT_URL, so they reach root's mail alone (docs/08-proxmox.md §9)"
  fi
  if node_named; then
    ok "this node's name, $(hostname), is ${host_ip}, the address Proxmox serves on"
    fw_check
  else
    bad "${node_why}"
  fi
  dns_check
  tfa_check
  kvm_check
  bridge_check
  gpu_check
  power_check
  radio_check
  pool_check
  hdd_check
  disk_check
  mapfile -t pending < <(waiting)
  if (( ${#pending[@]} > 0 )); then
    more=""
    (( ${#pending[@]} > 8 )) && more=" and more"
    note "${#pending[@]} upgrades wait for apt-get dist-upgrade (docs/08-proxmox.md §6): $(printf '%s\n' "${pending[@]:0:8}" | paste -sd ',' | sed 's/,/, /g')${more}"
  fi
  k="$(kernel_waiting)"
  [[ -z "${k}" ]] || note "kernel ${k} is installed and $(uname -r) runs: when the guests can stop, $(restart_hint)"
  exit "${failed}"
fi

# --- apply -------------------------------------------------------------------
changed=0
# First, as everything after may look a name up: apt, and the test
# notification, whose ntfy only the gateway's rewrite names.
if [[ -n "${dns}" && "$(dns_state)" != "$(dns_wanted)" ]]; then
  if ! out="$(pvesh set "/nodes/$(hostname)/dns" --search "${DNS_SEARCH}" --dns1 "${dns}" --dns2 "${DNS_FALLBACK}" 2>&1)"; then
    printf '%s\n' "Proxmox did not take the resolvers, and nothing was changed. pvesh said:" >&2
    printf '%s\n' "${out}" | sed 's/^/  /' >&2
    exit 1
  fi
  echo "The host asks ${dns} for names, then ${DNS_FALLBACK} while it does not answer, searching ${DNS_SEARCH}."
  changed=1
fi
for f in $(enterprise_on | sort -u); do
  if [[ "${f}" == *.sources ]]; then
    tmp="$(mktemp "${f}.XXXXXX")"
    awk '
      function flush(  i, l) {
        for (i = 1; i <= n; i++) {
          l = buf[i]
          if (ent && l ~ /^Enabled:/) { l = "Enabled: no"; seen = 1 }
          print l
        }
        if (n && ent && !seen) print "Enabled: no"
        n = 0; ent = 0; seen = 0
      }
      /^[ \t]*$/ { flush(); print; next }
      { buf[++n] = $0; if ($0 ~ /^URIs:.*enterprise\.proxmox\.com/) ent = 1 }
      END { flush() }' "${f}" >"${tmp}"
    chmod --reference="${f}" "${tmp}"
    mv -f "${tmp}" "${f}"
  else
    sed -i -E 's/^([[:space:]]*deb[[:space:]].*enterprise\.proxmox\.com)/# \1/' "${f}"
  fi
  echo "Turned Proxmox's enterprise repository off in ${f}."
  changed=1
done
if ! nosub_on; then put_file "${NOSUB}" "$(nosub_text)" && changed=1; fi
[[ -e "$(debian_keyring)" ]] || { echo "Debian's archive key, $(debian_keyring), is missing." >&2; exit 1; }
put_file "${BP_SOURCE}" "$(backports_text)" && changed=1
put_file "${BP_PIN}" "$(pin_text)" && changed=1
put_file "${UUCONF}" "$(uu_text)" && changed=1
if in_container; then
  echo "This host is a container, whose kernel is its machine's, so the estate's kernel settings are left to the machine."
else
  put_file "${KERNEL_CONF}" "$(kernel_text)" && changed=1
  if [[ -e "${KERNEL_WAS}" ]]; then
    rm -f "${KERNEL_WAS}"
    echo "Removed ${KERNEL_WAS}, which ${KERNEL_CONF} replaces."
    changed=1
  fi
  [[ -x "${SYSCTL_APPLY}" ]] && "${SYSCTL_APPLY}" "${KERNEL_CONF}"
  refused="$(kernel_differs | wc -l)"
  (( refused == 0 )) ||
    echo "The kernel holds ${refused} of the estate's settings otherwise: --check names them, and ${SYSCTL_APPLY} ${KERNEL_CONF} says why." >&2
fi
if ! dc_notify; then
  put_pve "${DCCFG}" "$(dc_text)"
  echo "The daily update job now tells of pending updates, as it does by default only with a subscription."
  changed=1
fi
if [[ -n "${alert_base}" ]]; then
  target_changed=0
  # The secret first, so that the target never names one Proxmox lacks.
  put_pve "${NOTIFY_PRIV}" "$(priv_text)" && target_changed=1
  put_pve "${NOTIFY_CFG}" "$(notify_text)" && target_changed=1
  if (( target_changed )); then
    changed=1
    if command -v pvesh >/dev/null; then
      if out="$(pvesh create "/cluster/notifications/targets/${TARGET}/test" 2>&1)"; then
        echo "Proxmox sent a test notification to ALERT_URL: look for it there."
      else
        echo "Proxmox could not send a test notification to ALERT_URL. What it said:" >&2
        printf '%s\n' "${out}" | sed 's/^/  /' >&2
      fi
    fi
  fi
elif ! alert_on; then
  echo "ALERT_URL was not given, so Proxmox's notifications reach root's mail alone (docs/08-proxmox.md §9)."
fi
if [[ -n "${firewall}" && "$(fw_state)" != "$(fw_wanted)" ]]; then
  mkdir -p "${CLUSTER_FW%/*}"
  policy_was="$(fw_state | sed -n 's/^policy_in //p' | grep -vx DROP || true)"
  put_pve "${CLUSTER_FW}" "$(fw_text)"
  [[ -z "${policy_was}" ]] || echo "Its input policy was ${policy_was}, which let every device in, and is DROP now."
  echo "The firewall is on, and within 10 seconds the web UI, SSH and the consoles answer ${firewall} alone."
  echo "Prove it from a machine outside them (docs/08-proxmox.md §8)."
  changed=1
fi

have="$(openssh_version)"
install=0
if ! grep -q 'ok installed' < <(dpkg-query -W -f='${Status}' unattended-upgrades 2>/dev/null) ||
   [[ -z "${have}" ]] || ! dpkg --compare-versions "${have}" ge "${SSH_FLOOR}"; then
  install=1
fi
# Unless told otherwise, apt-get update exits 0 when a fetch fails, and the
# install then finds no package. Its reasons are read in C's words, the same
# on every host, and an archive it could not look up points at the resolvers.
if ! out="$(LC_ALL=C apt-get update -qq --error-on=any 2>&1)"; then
  printf '%s\n' "${out}" | sed 's/^/  /' >&2
  lost="$(grep -oE "resolv(e|ing) '[^':]+" <<<"${out}" | cut -d"'" -f2 | sort -u | and_list || true)"
  if [[ -n "${lost}" ]]; then
    asks="$(awk '$1 == "nameserver" { print $2 }' "${RESOLV}" 2>/dev/null | and_list || true)"
    echo "The host could not look up ${lost}, asking ${asks:-no resolver} (${RESOLV})." >&2
    echo "Make its resolvers the gateway, then 1.1.1.1 (docs/08-proxmox.md §5): make proxmox-host on the Pi sets them, as --dns does. If they already are, ip route show default must name the router. Then run this again." >&2
  fi
  (( install == 0 )) || { echo "apt-get update failed: the sources above are as written, and nothing was installed." >&2; exit 1; }
  echo "apt-get update failed, so the host fetches no update until it succeeds. The rest goes on." >&2
fi
if (( install )); then
  apt-get install -y -qq --no-install-recommends -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
    unattended-upgrades "${SSH_PACKAGES[@]}" >/dev/null
  have="$(openssh_version)"
  dpkg --compare-versions "${have}" ge "${SSH_FLOOR}" ||
    { echo "openssh-server is ${have} after the install, below ${SSH_FLOOR}: is ${codename}-backports reachable?" >&2; exit 1; }
  echo "OpenSSH ${have} and unattended-upgrades installed."
fi

if pq_host_key && ! grep -q '(MLDSA44-ED25519)$' < <(ssh-keygen -l -f "${PQ_KEY}" 2>/dev/null); then
  rm -f "${PQ_KEY:?}" "${PQ_KEY:?}.pub"
  ssh-keygen -q -t mldsa44-ed25519 -N '' -C "root@$(hostname)" -f "${PQ_KEY}"
  echo "Made the post-quantum host key, ${PQ_KEY}."
fi
[[ -s "${ED_KEY}" ]] || { ssh-keygen -q -t ed25519 -N '' -C "root@$(hostname)" -f "${ED_KEY}"; echo "Made ${ED_KEY}."; }

policy="$(policy_text)"
if ! same "${DROPIN}" "${policy}"; then
  if (( $(root_keys) == 0 )); then
    echo "Root's ${AUTH_KEYS} holds no key the policy takes (ML-DSA-44, Ed25519, ECDSA or RSA of ${RSA_MIN} bits or more)" >&2
    echo "beside the host's own, which logs in from here alone, so SSH stays as it is." >&2
    echo "From the admin machine: ssh-copy-id root@<host>, then run this again." >&2
    exit 1
  fi
  backup=""
  if [[ -e "${DROPIN}" ]]; then backup="$(mktemp /root/.00-selfhost.conf.XXXXXX)"; cp -p "${DROPIN}" "${backup}"; fi
  put_file "${DROPIN}" "${policy}" >/dev/null
  if ! out="$(sshd -t 2>&1)"; then
    if [[ -n "${backup}" ]]; then mv -f "${backup}" "${DROPIN}"; else rm -f "${DROPIN:?}"; fi
    echo "sshd -t refused the policy, so the earlier one is back:" >&2
    printf '%s\n' "${out}" | sed 's/^/  /' >&2
    exit 1
  fi
  [[ -z "${backup}" ]] || rm -f "${backup:?}"
  systemctl reload ssh.service
  echo "SSH holds the estate's policy. Log in afresh from another terminal before closing this one."
  changed=1
fi

# What a tool printed, shown only when it fails.
quietly() {
  local out
  out="$("$@" 2>&1)" && return 0
  echo "$* failed. What it said:" >&2
  printf '%s\n' "${out}" | tail -n 15 | sed 's/^/  /' >&2
  exit 1
}

if [[ -n "${slot}" ]]; then
  initramfs=0 boot=0
  put_file "${VFIO_CONF}" "$(vfio_text)" && initramfs=1
  put_file "${VFIO_MODULES}" "$(modules_text)" && initramfs=1
  if [[ -e "${SDBOOT_CMDLINE}" ]]; then
    line="$(head -n 1 "${SDBOOT_CMDLINE}")"
    new="${line}"
    for t in "${tokens[@]}"; do [[ " ${new} " == *" ${t} "* ]] || new="${new} ${t}"; done
    if [[ "${new}" != "${line}" ]]; then
      put_file "${SDBOOT_CMDLINE}" "${new}" && boot=1
    fi
  else
    install -d -m 0755 "${GRUB_DROPIN%/*}"
    put_file "${GRUB_DROPIN}" "$(grub_text)" && boot=1
  fi
  # The marker stands until each tool has passed, so a run after one that
  # failed, whose files are then as they should be, makes them again.
  if (( initramfs || boot )); then
    install -D -m 0644 /dev/null "${VFIO_PENDING}"
  elif [[ -e "${VFIO_PENDING}" ]]; then
    initramfs=1 boot=1
  fi
  (( initramfs )) && quietly update-initramfs -u -k all
  if (( boot )); then
    if [[ -s "${BOOT_UUIDS}" ]]; then quietly proxmox-boot-tool refresh; else quietly update-grub; fi
  fi
  rm -f "${VFIO_PENDING:?}"
  # Handed over by this run, or by an earlier one that no boot has followed:
  # a card a driver took despite the files is --check's to name.
  since="$(awk '/^btime / {print $2}' "${PROC}/stat" 2>/dev/null)"
  due=$(( initramfs || boot ))
  if (( ! due )) && [[ -n "${since}" ]] && (( $(stat -c %Y "${VFIO_CONF}" 2>/dev/null || echo 0) > since )) &&
    awk '$2 != "vfio-pci" {f = 1} END {exit !f}' < <(vfio_devices); then
    due=1
  fi
  if (( due )); then
    (( ! (initramfs || boot) )) || changed=1
    # The Pi's make proxmox-host offers the restart on this line's word.
    if [[ "${FROM_PI:-}" == 1 ]]; then
      echo "Restart due: the ${card} card at ${slot} goes to vfio-pci from the host's next boot."
    else
      echo "The ${card} card at ${slot} goes to vfio-pci from the host's next boot: reboot the host, then run"
      echo "this script with --check, which says whether it did."
    fi
    if (( ${#tokens[@]} > 1 )); then
      echo "The host boots on this card, so from then on its screen goes dark as its kernel starts. Reach it by"
      echo "its web UI or SSH from ADMIN_SUBNET (media/docs/01-proxmox.md section 3 gives the screen back for a boot)."
    fi
  fi
  others="$(vfio_devices | awk -v s="${slot}." 'index($1, s) != 1 {printf "%s%s", sep, $1; sep = ", "}')"
  [[ -z "${others}" ]] || echo "Note: ${others} share the card's IDs, so vfio-pci takes them too."
fi
if in_container; then
  echo "This host is a container, whose cores are its machine's, so their governor is left to the machine."
elif [[ -n "$(gov_now)" ]] && gov_offered; then
  put_file "${GOV_CONF}" "$(gov_text)" && changed=1
  if [[ "$(gov_now)" != "${GOVERNOR}" ]]; then
    for f in "${CPUS}"/cpu[0-9]*/cpufreq/scaling_governor; do echo "${GOVERNOR}" >"${f}" 2>/dev/null; done
    echo "The cores run $(gov_now) now, and from every boot."
    changed=1
  fi
fi
if [[ "${quiet}" == off ]]; then
  if quiet_on || [[ -e "${QUIET_TIMER}" ]]; then
    systemctl disable --now selfhost-quiet.timer >/dev/null 2>&1 || true
    systemctl disable selfhost-wake.service >/dev/null 2>&1 || true
    rm -f "${QUIET_CONF:?}" "${QUIET_BIN:?}" "${QUIET_UNIT:?}" "${QUIET_TIMER:?}" "${WAKE_UNIT:?}" "${SLEEP_HOOK:?}"
    systemctl daemon-reload
    echo "The quiet hours are off: the host no longer sleeps."
    changed=1
  fi
elif [[ -n "${quiet}" ]]; then
  if ! command -v ethtool >/dev/null; then
    quietly apt-get install -y -qq --no-install-recommends ethtool
    echo "Installed ethtool, which arms Wake-on-LAN."
  fi
  quiet_changed=0
  put_file "${QUIET_CONF}" "$(quiet_conf_text)" && quiet_changed=1
  put_file "${QUIET_BIN}" "$(quiet_bin_text)" && quiet_changed=1
  put_file "${QUIET_UNIT}" "$(quiet_unit_text)" && quiet_changed=1
  put_file "${QUIET_TIMER}" "$(quiet_timer_text)" && quiet_changed=1
  put_file "${WAKE_UNIT}" "$(wake_unit_text)" && quiet_changed=1
  put_file "${SLEEP_HOOK}" "$(sleep_hook_text)" && quiet_changed=1
  chmod 0755 "${QUIET_BIN}" "${SLEEP_HOOK}"
  # Not on the files alone: a run that failed here left them as they should be.
  for f in selfhost-quiet.timer selfhost-wake.service; do
    systemctl is-enabled --quiet "${f}" 2>/dev/null || quiet_changed=1
  done
  if (( quiet_changed )); then
    quietly systemctl daemon-reload
    quietly systemctl enable --now selfhost-quiet.timer
    quietly systemctl enable selfhost-wake.service
    echo "Within the quiet hours wake.${quiet} names, the host now sleeps (${quiet_sleep}) once its guests are idle,"
    echo "and wakes at their end or by its magic packet on ${quiet_nic}. selfhost-quiet --dry-run says what it would do now."
    [[ -z "$(nic_mac "${quiet_nic}")" ]] || echo "The Pi's PROXMOX_MAC is $(nic_mac "${quiet_nic}"), ${quiet_nic}'s address."
    changed=1
  fi
  supports="$({ ethtool "${quiet_nic}" 2>/dev/null || true; } | sed -n 's/^[[:space:]]*Supports Wake-on: //p')"
  [[ "${supports}" == *g* ]] ||
    echo "${quiet_nic} offers no wake by magic packet (Supports Wake-on: ${supports:-nothing}): the firmware's Wake on LAN may be off (docs/08-proxmox.md §2)." >&2
  ethtool -s "${quiet_nic}" wol g 2>/dev/null || echo "Wake-on-LAN could not be armed on ${quiet_nic}." >&2
fi
if put_file "${RADIO_CONF}" "$(radios_text)"; then
  changed=1
  if [[ "${radios_wanted}" == on ]]; then
    echo "Wi-Fi and Bluetooth are left to their drivers at every boot."
    if ! in_container; then
      while read -r r name soft _; do
        [[ "${soft}" == 1 ]] || continue
        { echo 0 >"${r}/soft"; } 2>/dev/null && echo "Unblocked ${name}."
      done < <(radio_list)
      rm -f "${RFKILL_SAVED:?}"/*:wlan "${RFKILL_SAVED:?}"/*:bluetooth
    fi
  else
    echo "Wi-Fi and Bluetooth get no driver from the next boot."
  fi
fi
if [[ "${radios_wanted}" == off ]] && ! in_container; then
  while read -r r name soft _; do
    [[ "${soft}" != 1 ]] || continue
    if { echo 1 >"${r}/soft"; } 2>/dev/null; then echo "Blocked ${name} now."; changed=1
    else echo "${name} could not be blocked: --check names it while it stays on." >&2; fi
  done < <(radio_list)
fi
if (( bridge_fix )); then
  bridge_make </dev/null
  changed=1
fi
if [[ -n "${hdd_dev}" ]]; then
  hdd_make </dev/null
  echo "Made the thin pool ${POOL}/${POOL} across ${hdd_dev}, of $(lvs --noheadings --nosuffix --units g -o lv_size "${POOL}/${POOL}" | awk '{printf "%.0f", $1}') GiB."
  changed=1
fi
if [[ -n "${hdd}" && -z "$(storage_get "${POOL}" type)" ]]; then
  quietly pvesm add lvmthin "${POOL}" --vgname "${POOL}" --thinpool "${POOL}" --content rootdir,images </dev/null
  echo "Storage ${POOL} holds the apps and personal VMs' data disks: proxmox-vm.sh gives each new one 64 GiB there,"
  echo "and docs/08-proxmox.md §10 adds one to a VM made before."
  changed=1
fi
if command -v smartctl >/dev/null; then
  if [[ ! -x /usr/bin/mail ]]; then
    quietly apt-get install -y -qq --no-install-recommends bsd-mailx </dev/null
    echo "Installed bsd-mailx, whose mail command smartd's warnings leave the host by."
    changed=1
  fi
  smart_changed=0 disks_changed=0
  put_file "${SMART_CONF}" "$(smart_conf_text)" && smart_changed=1
  put_file "${SMART_DROPIN}" "$(smart_dropin_text)" && smart_changed=1
  put_file "${DISKS_BIN}" "$(disks_bin_text)" && disks_changed=1
  put_file "${DISKS_UNIT}" "$(disks_unit_text)" && disks_changed=1
  put_file "${DISKS_TIMER}" "$(disks_timer_text)" && disks_changed=1
  chmod 0755 "${DISKS_BIN}"
  if (( smart_changed || disks_changed )); then
    systemctl daemon-reload
    changed=1
  fi
  if (( smart_changed )) || ! systemctl is-active --quiet smartmontools.service; then
    systemctl enable smartmontools.service >/dev/null 2>&1 || true
    systemctl restart smartmontools.service >/dev/null 2>&1 || true
    if systemctl is-active --quiet smartmontools.service; then
      echo "smartd watches every disk, with a short self-test daily and a long one monthly."
      changed=1
    else
      echo "smartd did not start, so no disk's health is watched: journalctl -u smartmontools.service says why." >&2
    fi
  fi
  if (( smart_changed )); then
    if printf '%s\n' "smartd watches each disk on $(hostname), and selfhost-disks how full each thin pool and filesystem is." \
         "Their warnings come here, as this one did when gateway/scripts/proxmox-host.sh set them up (docs/08-proxmox.md §15)." |
       mail -s "$(hostname): its disks' warnings come here" root; then
      echo "Mailed root a test of the way the disks' warnings go: it should arrive where Proxmox's notifications go (docs/08-proxmox.md §9)."
    else
      echo "mail could not send root a test, so the disks' warnings would not leave the host either." >&2
    fi
  fi
  if (( disks_changed )) || ! systemctl is-enabled --quiet selfhost-disks.timer; then
    systemctl enable --now selfhost-disks.timer >/dev/null 2>&1
    echo "selfhost-disks checks hourly how full each thin pool and filesystem is, mailing root past ${POOL_FULL}% and ${FS_FULL}%."
    changed=1
  fi
else
  echo "smartctl is not installed, so no disk's health is watched: apt-get install smartmontools, then run this again."
fi
(( changed )) || echo "Nothing to change: the host is as this script leaves it."

echo
echo "The host keys, as a known_hosts file takes them after the host's name:"
for k in "${PQ_KEY}" "${ED_KEY}"; do
  [[ -s "${k}.pub" ]] && printf '  %s\n' "$(cut -d' ' -f1,2 "${k}.pub")"
done
# The Pi's make proxmox-host holds its own ssh to the first, so the steps by
# hand are for another machine's.
if pq_host_key && [[ "${FROM_PI:-}" != 1 ]]; then
  echo "For ssh to take the post-quantum one alone, add it to known_hosts first, then put this under the host's Host line in ~/.ssh/config:"
  echo "  HostKeyAlgorithms ${PQ_ALG}"
  echo "From the Pi's gateway/, make proxmox-host does both (docs/08-proxmox.md §6)."
fi
why="$(no_kvm)"
[[ -z "${why}" ]] || { echo; echo "The host can start no VM yet: ${why}." >&2; }
