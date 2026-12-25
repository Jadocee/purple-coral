#!/usr/bin/env bash
# The operating system under each host's stack: security updates applied
# unattended, sudo-rs as sudo, su for its group alone and SSH by key alone,
# hardened (docs/decisions.md). The containers are pinned and read release by
# release. This is what is under them, which until 2026-11-06 was patched when
# someone remembered.
#
#   tools/host-baseline.sh <dir>            apply. Each host-prep.sh runs it
#   tools/host-baseline.sh <dir> --check    report. Each smoke.sh reads it
#   tools/host-baseline.sh <dir> --keys     print the host keys SSH offers, as
#                                           a computer's known_hosts takes them
#
# Applied:
#   - unattended-upgrades, installed if it is not, with Debian's own origins:
#     the security suite and the stable release's point updates. Debian's
#     backports as well, from which apt takes only what
#     tools/host-packages.sh pins there, OpenSSH. On Raspberry Pi OS, the
#     Raspberry Pi archive too, which alone carries the Pi's kernel and
#     firmware. Podman and its dependencies are Debian's own packages, so
#     their updates arrive the same way.
#   - a reboot, when an upgrade asks for one, at HOST_REBOOT_TIME in <dir>/.env
#     (HH:MM, local time). Empty, the host waits for a person, and --check
#     says so, and fails once a week has passed. A .env with no such line at
#     all, as one made before the key existed, takes .env.example's value.
#   - sudo-rs as sudo, with the original kept beside it and no longer setuid
#     (tools/sudo-rs.sh, 2026-11-23). It is switched only once sudo-rs reads
#     the host's policy cleanly and lets every account that can sudo do so.
#     Until then the original stays, the step goes on, and --check fails.
#   - su for the group sudo alone, as sudo is: /usr/bin/su root's, of the
#     group sudo and mode 4750, under a dpkg-statoverride, which dpkg applies
#     to the su each upgrade of util-linux unpacks (2026-12-12).
#   - the kernel's settings in tools/kernel-hardening.conf, written to
#     /etc/sysctl.d/zz-selfhost-hardening.conf and applied at once by
#     systemd-sysctl, which applies the file at every boot, after every other
#     by its name (2026-12-25). --check reads each one back, notes a setting
#     the kernel lacks and fails one that another file has a boot set
#     otherwise.
#   - the journal, kept on the disk, where it outlives a crash and a reboot
#     (2026-12-25). Raspberry Pi OS keeps it in memory. Each Pi's host step
#     caps its size.
#   - the SSH server, installed if it is not, with the policy below in place
#     before its first start, and started.
#   - the keys ADMIN_SSH_KEYS in <dir>/.env gives, public keys as a .pub file
#     holds each, several separated by '|', added to the authorized_keys of
#     the account that runs setup through sudo, if missing. None is removed.
#     With none in either, on a terminal, it asks for one to add.
#   - /etc/ssh/sshd_config.d/00-selfhost.conf, the policy: keys alone, for the
#     groups sudo and ssh-users, never root. Post-quantum key exchange alone,
#     AES-GCM, no compression, the post-quantum ML-DSA-44 and Ed25519 host
#     key first where OpenSSH has it (10.6), then the Ed25519 one and an RSA
#     one of 3072 bits or more where the host has it already. RSA logins from
#     3072 bits. Local forwarding alone, which ssh -L and ssh -J use.
#     Three tries, 30 seconds to log in, and each login's key in the log.
#     Written only while an account that can sudo holds a key it takes, so it
#     never locks its own operator out, or while no SSH server runs, when
#     there is no login to lock out. From an SSH session on a terminal it is
#     kept only once a fresh login works, and put back otherwise. Until it is
#     in place it says so, and --check fails.
#
# --check also names the system, Debian 13 (trixie) on every host, and prints
# OK, FAIL and note lines, as the smoke tests do.
set -uo pipefail

dir="$(cd "${1:?usage: tools/host-baseline.sh <dir> [--check | --keys]}" && pwd)"
mode="${2:-apply}"
[[ "${mode}" == apply || "${mode}" == --check || "${mode}" == --keys ]] ||
  { echo "usage: tools/host-baseline.sh <dir> [--check | --keys]" >&2; exit 2; }
[[ "${mode}" == --keys || $EUID -eq 0 ]] || { echo "Run as root: sshd -T and apt need it." >&2; exit 1; }
# What applies this again. The standby has no reload: its setup does.
again="make setup"
! grep -q '^reload:' "${dir}/Makefile" 2>/dev/null || again="make reload"

# The value .env gives a key, the last line's, as each host's load_env reads it.
env_value() { sed -n "s/^$1=//p" "${dir}/.env" 2>/dev/null | tail -n1; }

TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tools/apt-lock.sh
source "${TOOLS}/apt-lock.sh"
DROPIN=/etc/ssh/sshd_config.d/00-selfhost.conf
UUCONF=/etc/apt/apt.conf.d/52selfhost-unattended-upgrades
STAMP=/var/lib/apt/periodic/upgrade-stamp
LISTS_STAMP=/var/lib/apt/periodic/update-stamp
SSHD=/usr/sbin/sshd
KERNEL_CONF=/etc/sysctl.d/zz-selfhost-hardening.conf
# Its name before 2026-12-25, which a boot read before Raspberry Pi OS's own
# 98-rpi.conf.
KERNEL_WAS=/etc/sysctl.d/60-selfhost-hardening.conf
SYSCTL_APPLY=/usr/lib/systemd/systemd-sysctl
JOURNAL_CONF=/etc/systemd/journald.conf.d/zz-selfhost.conf
SU=/usr/bin/su
# As dpkg-statoverride --list prints it.
SU_OVERRIDE="root sudo 4750 ${SU}"

# The SSH policy's choices, which the drop-in sets and --check reads back.
# Every key exchange is a hybrid of a post-quantum one with X25519: ML-KEM,
# OpenSSH's default since 10.0, and sntrup761, which OpenSSH 9.0 and PuTTY
# 0.78 already speak. AES-GCM alone, which the Terrapin attack does not
# reach, whatever the client. The host signs first with ML-DSA-44 joined to
# Ed25519, OpenSSH 10.6's post-quantum signature, which a client that knows
# it can ask for, and every other client passes over for Ed25519.
SSH_GROUP=ssh-users
SSH_KEX=mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com
SSH_CIPHERS=aes256-gcm@openssh.com,aes128-gcm@openssh.com
SSH_MACS=hmac-sha2-512-etm@openssh.com,hmac-sha2-256-etm@openssh.com
SSH_PQ_ALG=ssh-mldsa44-ed25519
RSA_MIN=3072
PQ_KEY=/etc/ssh/ssh_host_mldsa44_ed25519_key
ED_KEY=/etc/ssh/ssh_host_ed25519_key
RSA_KEY=/etc/ssh/ssh_host_rsa_key
# A public key as authorized_keys and a .pub file hold it: its type, then its
# base64.
KEY_RE='(ssh-ed25519|ssh-mldsa44-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)[[:blank:]]+AAAA[0-9A-Za-z+/]+=*'

# Whether this OpenSSH signs with the post-quantum host key: 10.6 or later,
# from Debian's backports (tools/host-packages.txt). An older one refuses
# the algorithm's name, so the policy leaves it out until the packages step
# has run.
pq_host_key() { grep -qx "${SSH_PQ_ALG}" < <(ssh -Q HostKeyAlgorithms 2>/dev/null); }
hostkey_algs() {
  if pq_host_key; then
    echo "${SSH_PQ_ALG},ssh-ed25519,rsa-sha2-512,rsa-sha2-256"
  else
    echo "ssh-ed25519,rsa-sha2-512,rsa-sha2-256"
  fi
}

# A source line, one-line or deb822, that is not commented out.
raspberry_pi_os() {
  grep -rqsE '^[^#]*archive\.raspberrypi\.com' /etc/apt/sources.list /etc/apt/sources.list.d/
}

# Owned by the account or root, and writable by neither group nor others:
# sshd's StrictModes refuses a key whose file, .ssh or home others can write,
# and a key it refuses is no key at all. Debian's sshd also takes a file the
# owner's private group can write. This does not, and errs to leaving
# passwords on.
private_to() {
  local u="$1" path owner
  for path in "${@:2}"; do
    owner="$(stat -c %U "${path}" 2>/dev/null)" || return 1
    [[ "${owner}" == "${u}" || "${owner}" == root ]] || return 1
    [[ -z "$(find "${path}" -maxdepth 0 -perm /022)" ]] || return 1
  done
}

# A public key's size and type, printed as "256 ED25519". It returns 0 for a
# key the policy takes for a login, Ed25519 or ECDSA, in a file or on a FIDO
# key, or RSA of RSA_MIN bits or more, 2 for any other key, and 1 for what is
# no key at all.
key_kind() {
  local out bits kind
  out="$(ssh-keygen -l -f /dev/stdin <<<"$1" 2>/dev/null)" || return 1
  bits="${out%% *}"
  kind="${out##*(}"
  kind="${kind%)}"
  printf '%s %s\n' "${bits}" "${kind}"
  case "${kind}" in
    ED25519 | ED25519-SK | ECDSA | ECDSA-SK | MLDSA44-ED25519) return 0 ;;
    RSA) [[ "${bits}" =~ ^[0-9]+$ ]] && (( bits >= RSA_MIN )) && return 0 ;;
  esac
  return 2
}

# One key as a .pub file holds it, its comment optional, that the policy
# takes. For any other, it says why on standard error.
usable_key() {
  local key="$1" kind rc
  if [[ ! "${key}" =~ ^${KEY_RE}([[:blank:]][^|[:cntrl:]]*)?$ ]]; then
    echo "'${key:0:40}...' is not a public key as a .pub file holds one, its type and base64 first." >&2
    return 1
  fi
  kind="$(key_kind "${key}")"
  rc=$?
  case "${rc}" in
    0) return 0 ;;
    2) echo "That key is ${kind#* }, of ${kind%% *} bits, and SSH here takes ML-DSA-44, Ed25519, ECDSA and RSA from ${RSA_MIN} bits: ssh-keygen -t ed25519 makes an Ed25519 pair." >&2 ;;
    *) echo "ssh-keygen cannot read '${key:0:40}...' as a public key." >&2 ;;
  esac
  return 1
}

# Whether an authorized_keys file holds a key the policy takes for a login of
# the account's own: not one behind a forced command, which runs that alone.
login_keys() {
  local line key prefix
  [[ -r "$1" ]] || return 1
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ "${line}" =~ ^[[:space:]]*(#|$) ]] && continue
    [[ "${line}" =~ (^|[[:blank:]])(${KEY_RE})([[:blank:]]|$) ]] || continue
    key="${BASH_REMATCH[2]}"
    prefix="${line%%"${key}"*}"
    [[ "${prefix,,}" == *command=* ]] && continue
    key_kind "${key}" >/dev/null && return 0
  done <"$1"
  return 1
}

# An account that can sudo, with a key the policy takes for a login of its
# own, in an authorized_keys only it can write: the one that ran this under
# sudo first, then the members of sudo. Options before a key are allowed.
keyed_account() {
  local u home f
  for u in ${SUDO_USER:-} $(getent group sudo | cut -d: -f4 | tr ',' ' '); do
    [[ -n "${u}" && "${u}" != root ]] || continue
    home="$(getent passwd "${u}" | cut -d: -f6)"
    [[ -n "${home}" ]] || continue
    f="${home}/.ssh/authorized_keys"
    private_to "${u}" "${f}" "${home}/.ssh" "${home}" || continue
    if login_keys "${f}"; then
      echo "${u}"
      return 0
    fi
  done
  return 1
}

# Whether su is for the group sudo alone, and held there through upgrades.
su_held() {
  [[ "$(dpkg-statoverride --list "${SU}")" == "${SU_OVERRIDE}" &&
     "$(stat -c '%U %G %a' "${SU}" 2>/dev/null)" == "root sudo 4750" ]]
}

# Whether the policy's AllowGroups admits an account.
admitted() { grep -qxE "sudo|${SSH_GROUP}" < <(id -nG "$1" 2>/dev/null | tr ' ' '\n'); }

# The RSA host key's size, and whether the policy offers it, from RSA_MIN
# bits. A smaller one is left on disk and not offered, rather than replaced,
# which would change what every client knows the host by.
rsa_host_bits() { ssh-keygen -l -f "${RSA_KEY}.pub" 2>/dev/null | awk '{ print $1; exit }'; }
rsa_offered() {
  local bits
  bits="$(rsa_host_bits)"
  [[ -e "${RSA_KEY}" && "${bits}" =~ ^[0-9]+$ ]] && (( bits >= RSA_MIN ))
}

# The policy, as the drop-in holds it.
policy() {
  cat <<SSHD
# Written by tools/host-baseline.sh at each run of setup's host step. First in
# sshd_config.d, which sshd_config includes before its own lines, because
# sshd takes the first value it reads for each (sshd_config(5)).
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
AuthenticationMethods publickey
AuthorizedKeysFile .ssh/authorized_keys
AllowGroups sudo ${SSH_GROUP}
# Post-quantum key exchange alone: OpenSSH 9.0 or later, PuTTY 0.78 or later.
KexAlgorithms ${SSH_KEX}
Ciphers ${SSH_CIPHERS}
MACs ${SSH_MACS}
# No compression, whose dictionary, shared by every channel, can leak one
# channel's secrets to another (OpenSSH 10.6's release notes).
Compression no
HostKeyAlgorithms $(hostkey_algs)
RequiredRSASize ${RSA_MIN}
SSHD
  if pq_host_key; then
    echo "HostKey ${PQ_KEY}"
  fi
  cat <<SSHD
HostKey ${ED_KEY}
SSHD
  if rsa_offered; then
    echo "HostKey ${RSA_KEY}"
  fi
  cat <<'SSHD'
# ssh -L and ssh -J use local forwarding, the one kind left.
AllowTcpForwarding local
AllowAgentForwarding no
AllowStreamLocalForwarding no
X11Forwarding no
PermitTunnel no
MaxAuthTries 3
LoginGraceTime 30
ClientAliveInterval 120
ClientAliveCountMax 3
MaxStartups 10:30:60
LogLevel VERBOSE
SSHD
}

# What the policy sets beyond its first three lines, as sshd -T prints it:
# each name in lower case, and each group AllowGroups names a line of its own.
policy_settings() {
  policy | awk '!/^#/ && NF {
    k = tolower($1)
    if (k ~ /^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin)$/) next
    if (k == "allowgroups") { for (i = 2; i <= NF; i++) print k " " $i; next }
    $1 = k
    print
  }' | sort -u
}

# Whether anyone could be logged in over SSH: a process of sshd's, or the
# socket that starts one for each connection.
ssh_on() {
  systemctl is-active --quiet ssh.socket 2>/dev/null || grep -qsxE 'sshd|sshd-session' /proc/[0-9]*/comm
}

# Whether whoever runs this is logged in over SSH: sshd in this run's own
# ancestry, or a session of SUDO_USER's, as under tmux, whose server is not.
operator_on_ssh() {
  local pid=$$ uid f
  while [[ "${pid}" =~ ^[0-9]+$ ]] && (( pid > 1 )); do
    grep -qsxE 'sshd|sshd-session' "/proc/${pid}/comm" && return 0
    pid="$(awk '/^PPid:/ { print $2 }' "/proc/${pid}/status" 2>/dev/null)"
  done
  [[ -n "${SUDO_USER:-}" ]] && uid="$(id -u "${SUDO_USER}" 2>/dev/null)" || return 1
  for f in /proc/[0-9]*/comm; do
    grep -qsx sshd-session "${f}" && [[ "$(stat -c %u "${f%/comm}" 2>/dev/null)" == "${uid}" ]] && return 0
  done
  return 1
}

# The address this host's default route leaves from, which the LAN knows it by.
host_address() { ip -4 -o route get 192.0.2.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p'; }

# The host keys the policy offers: their fingerprints, which ssh shows at a
# first login, or with "lines" as a computer's known_hosts takes them.
host_keys() {
  local pub names fp
  names="$(host_address)"
  names="${names:+${names},}$(hostname 2>/dev/null)"
  for pub in "${PQ_KEY}.pub" "${ED_KEY}.pub" "${RSA_KEY}.pub"; do
    [[ "${pub}" != "${PQ_KEY}.pub" ]] || pq_host_key || continue
    [[ "${pub}" != "${RSA_KEY}.pub" ]] || rsa_offered || continue
    [[ -r "${pub}" ]] || continue
    if [[ "${1:-}" == lines ]]; then
      printf '%s %s\n' "${names}" "$(cut -d' ' -f1-2 "${pub}")"
    elif fp="$(ssh-keygen -l -f "${pub}" 2>/dev/null)"; then
      printf '  %s\n' "${fp}"
    fi
  done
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

# The kernel's settings as tools/kernel-hardening.conf gives them: a line of
# "path value" for each file under /proc/sys a setting names, a pattern's every
# match among them, or "missing key" for one this kernel lacks.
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
  done <"${TOOLS}/kernel-hardening.conf"
}

# Each setting the kernel holds otherwise, as "name value, not wanted", one to
# a line. A file the kernel will not let this read counts as differing.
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

# Whether journald writes the journal to the disk, by the file it has open. It
# falls back to one in memory, under /run/log, where its settings say so or the
# disk refuses it, and /var/log may be in memory itself.
journal_kept() {
  local pid file
  pid="$(systemctl show -p MainPID --value systemd-journald.service 2>/dev/null)"
  file="$(find "/proc/${pid:-0}/fd" -lname '*/system.journal' -printf '%l\n' 2>/dev/null | sort | head -n 1)"
  [[ "${file}" == /var/log/journal/* && ! "$(findmnt -no SOURCE,FSTYPE -T "${file}")" =~ tmpfs|zram ]]
}

if [[ "${mode}" == --keys ]]; then
  echo "# $(hostname 2>/dev/null)'s SSH host keys, from tools/host-baseline.sh --keys on $(date +%F)"
  host_keys lines
  exit 0
fi

reboot_at="$(env_value HOST_REBOOT_TIME)"
# A .env made before the key existed has no line for it, and takes the
# example's choice. A line left empty is a choice too, and keeps it.
reboot_from=.env
if ! grep -q '^HOST_REBOOT_TIME=' "${dir}/.env" 2>/dev/null; then
  reboot_at="$(sed -n 's/^HOST_REBOOT_TIME=//p' "${dir}/.env.example" 2>/dev/null | tail -n1)"
  reboot_from=.env.example
fi
if [[ -n "${reboot_at}" && ! "${reboot_at}" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; then
  echo "HOST_REBOOT_TIME, from ${reboot_from}, is '${reboot_at}', not a time of day as HH:MM." >&2
  exit 1
fi

if [[ "${mode}" == --check ]]; then
  ok()   { printf 'OK    %s\n' "$1"; }
  bad()  { printf 'FAIL  %s\n' "$1"; }
  note() { printf 'note  %s\n' "$1"; }

  # Debian 13 on every host: Debian itself on the VMs, and Raspberry Pi OS,
  # which is Debian 13 with the Pi's own archive beside it, on the Pis (the
  # estate's AGENTS.md, section 6). The floors, the baseline and Podman's
  # packages are all trixie's.
  os="$(. /etc/os-release 2>/dev/null && printf '%s|%s|%s' "${ID:-}" "${VERSION_CODENAME:-}" "${PRETTY_NAME:-}")"
  IFS='|' read -r os_id os_codename os_name <<<"${os}"
  if [[ "${os_id}" == debian && "${os_codename}" == trixie ]]; then
    if raspberry_pi_os; then
      ok "Raspberry Pi OS on Debian 13 (trixie), as the estate's Pis run"
    else
      ok "Debian 13 (trixie), as the estate's VMs run"
    fi
  else
    bad "this host runs ${os_name:-a system /etc/os-release does not name}, where every host in the estate runs Debian 13 (trixie), whose packages and floors the scripts hold it to"
  fi

  # sshd -T's keywords in lower case, as it printed them before OpenSSH 10.6,
  # which prints them as sshd_config(5) spells them.
  if [[ ! -x "${SSHD}" ]]; then
    bad "no SSH server here: setup's host step installs one, with the estate's policy in place before it starts"
  elif ! effective="$(set -o pipefail; "${SSHD}" -T 2>/dev/null | sed 's/^[^ ]*/\L&/')"; then
    bad "sshd -T could not read the SSH server's configuration, so how it lets anyone in is unknown: sshd -t says why"
  else
    account="$(keyed_account)" || account=""
    if [[ "$(systemctl is-enabled ssh.service 2>/dev/null)" == masked ]]; then
      note "ssh.service is masked, so SSH is off here by choice"
    elif ! ssh_on; then
      bad "SSH is not running, so this host takes no login over the network: ${again} starts it, and systemctl status ssh says why it stopped"
    fi
    # The first three, which make SSH keys alone, then the rest of the
    # policy, each setting as sshd -T reads it against what the drop-in sets.
    keys_alone=1
    differ=""
    for want in "passwordauthentication no" "kbdinteractiveauthentication no" "permitrootlogin no"; do
      grep -qx "${want}" <<<"${effective}" || { keys_alone=0; differ+="${want% *}"$'\n'; }
    done
    want="$(policy_settings)"
    names="$(cut -d' ' -f1 <<<"${want}" | sort -u | paste -sd'|')"
    have="$(grep -E "^(${names}) " <<<"${effective}" | sort -u)"
    differ+="$( { comm -23 <(printf '%s\n' "${want}") <(printf '%s\n' "${have}")
                  comm -13 <(printf '%s\n' "${want}") <(printf '%s\n' "${have}"); } | cut -d' ' -f1 | sort -u)"
    differ="$(sed '/^$/d' <<<"${differ}")"
    if (( keys_alone )); then
      ok "SSH takes keys alone: no passwords, no keyboard-interactive logins and no root (sshd -T)"
      [[ -n "${account}" ]] ||
        bad "nobody can log in over SSH: no account that can sudo holds a key the policy takes. Put yours (ML-DSA-44, Ed25519, ECDSA or RSA of ${RSA_MIN} bits or more) in ADMIN_SSH_KEYS in .env, then run ${again}"
    fi
    if [[ -z "${differ}" ]]; then
      keys="Ed25519"
      pq_host_key && keys="ML-DSA-44 with Ed25519, then Ed25519"
      rsa_offered && keys+=" and RSA of $(rsa_host_bits) bits"
      ok "SSH holds the estate's policy: post-quantum key exchange alone, AES-GCM, no compression, host keys ${keys}, logins for the groups sudo and ${SSH_GROUP}, local forwarding alone, three tries and each login's key logged (sshd -T)"
      pq_host_key ||
        bad "OpenSSH here, $("${SSHD}" -V 2>&1 | sed -n '1s/,.*//p'), has no post-quantum host key, which 10.6 from Debian's backports brings: make packages installs it, then ${again}"
    else
      # Five settings by name, as sshd -T has them, and the rest counted.
      found=""
      count=0
      while IFS= read -r name; do
        count=$((count + 1))
        (( count <= 5 )) || continue
        value="$(grep "^${name} " <<<"${effective}" | cut -d' ' -f2- | paste -sd' ')"
        (( ${#value} > 48 )) && value="${value:0:48}..."
        found+="${name} ${value:-unset}, "
      done <<<"${differ}"
      found="${found%, }"
      (( count > 5 )) && found+=" and $((count - 5)) other settings"
      found="SSH takes ${found}, not the estate's policy"
      if [[ -z "${account}" ]] && (( ! keys_alone )); then
        bad "${found}: no account that can sudo holds a key it takes, so the host step leaves passwords on. Put yours (ML-DSA-44, Ed25519, ECDSA or RSA of ${RSA_MIN} bits or more) in ADMIN_SSH_KEYS in .env, then run ${again}"
      elif cmp -s <(policy) "${DROPIN}"; then
        bad "${found}: another line under /etc/ssh decides it, which grep -rniE '$(paste -sd'|' <<<"${differ}")' /etc/ssh finds"
      elif [[ -z "${account}" ]]; then
        bad "${found}: no account that can sudo holds a key it takes, so the host step has not written it"
      else
        bad "${found}, which the host step has not written since it changed: ${again} writes it"
      fi
    fi
    if [[ -n "${account}" ]] && grep -q '^allowgroups ' <<<"${effective}" && ! admitted "${account}"; then
      bad "${account} holds a key and is in neither sudo nor ${SSH_GROUP}, the groups SSH admits: sudo usermod -aG ${SSH_GROUP} ${account}"
    fi
    bits="$(rsa_host_bits)"
    if [[ "${bits}" =~ ^[0-9]+$ ]] && (( bits < RSA_MIN )); then
      note "the RSA host key is ${bits} bits, under ${RSA_MIN}, so SSH offers the Ed25519 key alone. A client that knew this host by RSA asks once whether to trust it"
    fi
  fi

  if ! grep -q 'ok installed' < <(dpkg-query -W -f '${Status}' unattended-upgrades 2>/dev/null); then
    bad "unattended-upgrades is not installed: security updates wait for a person. Make setup's host step installs it"
  else
    eval "$(apt-config shell lists APT::Periodic::Update-Package-Lists runs APT::Periodic::Unattended-Upgrade)"
    if [[ "${lists:-0}" == 0 || "${runs:-0}" == 0 ]]; then
      bad "unattended-upgrades is installed and switched off (APT::Periodic::Unattended-Upgrade '${runs:-0}'). Make setup's host step switches it on"
    elif [[ "$(systemctl is-enabled apt-daily.timer apt-daily-upgrade.timer 2>/dev/null | sort -u)" != enabled ]]; then
      bad "apt-daily.timer or apt-daily-upgrade.timer, which fetch and install the updates, is not enabled: systemctl enable --now apt-daily.timer apt-daily-upgrade.timer"
    elif [[ ! -e "${STAMP}" ]]; then
      if [[ -e "${UUCONF}" && $(( $(date +%s) - $(stat -c %Y "${UUCONF}") )) -lt 172800 ]]; then
        note "unattended-upgrades has not finished a run yet, and was set up less than two days ago"
      else
        bad "unattended-upgrades has never finished a run: journalctl -u apt-daily-upgrade.service says why"
      fi
    else
      hours=$(( ($(date +%s) - $(stat -c %Y "${STAMP}")) / 3600 ))
      # Daily at 06:00, up to an hour late (apt-daily-upgrade.timer), so two
      # days and two hours is a run missed twice.
      if (( hours < 50 )); then
        ok "unattended-upgrades last finished a run ${hours}h ago"
      else
        bad "unattended-upgrades last finished a run ${hours}h ago: security updates have stopped. journalctl -u apt-daily-upgrade.service says why"
      fi
      if [[ -e "${LISTS_STAMP}" ]]; then
        hours=$(( ($(date +%s) - $(stat -c %Y "${LISTS_STAMP}")) / 3600 ))
        (( hours < 50 )) ||
          bad "apt last fetched every package list ${hours}h ago, so no newer update reaches this host: sudo apt-get update says which source fails"
      fi
    fi
  fi

  if [[ -e /run/reboot-required ]]; then
    days=$(( ($(date +%s) - $(stat -c %Y /run/reboot-required)) / 86400 ))
    pkgs="$(sort -u /run/reboot-required.pkgs 2>/dev/null | paste -sd ' ')"
    what="a reboot has been needed for ${days} day(s), for ${pkgs:-an upgrade}"
    if [[ -n "${reboot_at}" ]] && (( days >= 2 )); then
      bad "${what}, and HOST_REBOOT_TIME (${reboot_at}) has passed without one: journalctl -u unattended-upgrades says why"
    elif [[ -z "${reboot_at}" ]] && (( days >= 7 )); then
      bad "${what}: what it fixed is not running until the host restarts. Reboot it, or set HOST_REBOOT_TIME"
    else
      note "${what}${reboot_at:+; due at ${reboot_at}}"
    fi
  fi

  # The kernel, as tools/kernel-hardening.conf sets it at each boot and each
  # host step. A setting this kernel lacks is noted, not failed: a Pi's kernel
  # is Raspberry Pi's build, and leaves some out.
  if in_container; then
    note "this host is a container, whose kernel is its machine's, so the estate's kernel settings are neither written nor read here"
  else
    wanted="$(kernel_wanted)"
    total="$(grep -cE '^-?[a-z]' "${TOOLS}/kernel-hardening.conf")"
    lacks="$(grep -c '^missing ' <<<"${wanted}")"
    count="all ${total} of the estate's settings"
    (( lacks == 0 )) || count="the estate's settings it has, $((total - lacks)) of ${total}"
    differ="$(kernel_differs)"
    kept=""
    if ! cmp -s "${TOOLS}/kernel-hardening.conf" "${KERNEL_CONF}"; then
      bad "${KERNEL_CONF} is not tools/kernel-hardening.conf, so a boot does not apply the estate's kernel settings: ${again} writes it"
    else
      undone="$(kernel_undone)"
      if [[ -z "${undone}" ]]; then
        kept=", and a boot keeps them"
      else
        bad "a boot sets the kernel otherwise than the estate: $(first_three "${undone}"). Take each line out of its file, as it holds over ${KERNEL_CONF}"
      fi
    fi
    if [[ -z "${differ}" ]]; then
      ok "the kernel holds ${count}${kept}: its addresses and log hidden, errors alone on the console, ptrace, BPF, perf, kexec and userfaultfd held to root, no keystroke pushed into a terminal, shared directories protected and no ICMP redirect taken or sent (tools/kernel-hardening.conf)"
    else
      bad "the kernel differs from the estate's settings: $(first_three "${differ}"). ${again} applies them, and sudo ${SYSCTL_APPLY} ${KERNEL_CONF} says what refuses one"
    fi
    while read -r _ key; do
      note "this kernel has no ${key}, so it goes without that setting of tools/kernel-hardening.conf"
    done < <(grep '^missing ' <<<"${wanted}")
  fi

  if in_container; then
    note "this host is a container, so whether its journal outlives a boot is not read here"
  elif journal_kept; then
    ok "the journal is kept on the disk, so journalctl -b -1 reads the boot before, after a crash too"
  else
    bad "the journal is in memory alone, so a crash or a reboot loses it: ${again} keeps it on the disk. If it does not, systemd-analyze cat-config systemd/journald.conf, findmnt -T /var/log/journal and systemctl status systemd-journald say why"
  fi

  "${TOOLS}/sudo-rs.sh" --check
  if su_held; then
    ok "su runs for the group sudo alone, and dpkg keeps it so through util-linux's upgrades (dpkg-statoverride)"
  else
    bad "su is $(stat -c '%U %G %a' "${SU}" 2>/dev/null), not root sudo 4750 under a dpkg-statoverride, so an account outside sudo, a service's among them, can try another's password through it: ${again} holds it to the group sudo"
  fi
  exit 0
fi

# --- apply ---------------------------------------------------------------------
# One package, from the lists apt holds or, where those lack it, from new ones.
install_package() {
  local get=(apt-get -y -q -o DPkg::Lock::Timeout=60)
  export DEBIAN_FRONTEND=noninteractive
  wait_for_apt || exit 1
  "${get[@]}" install --no-install-recommends "$1" >/dev/null 2>&1 && return 0
  wait_for_apt || exit 1
  "${get[@]}" update >/dev/null && "${get[@]}" install --no-install-recommends "$1" >/dev/null && return 0
  echo "apt-get could not install $1, as it says above." >&2
  exit 1
}
if ! grep -q 'ok installed' < <(dpkg-query -W -f '${Status}' unattended-upgrades 2>/dev/null); then
  echo "Installing unattended-upgrades"
  install_package unattended-upgrades
fi

# After the package's 50unattended-upgrades and the 20auto-upgrades its
# configuration writes, so what is set here holds. An origin listed here is
# added to the package's, which apt.conf(5) keeps when a scope is reopened.
reboot=false
[[ -n "${reboot_at}" ]] && reboot=true
tmp="$(mktemp "${UUCONF}.XXXXXX")"
{
  echo "// Written by tools/host-baseline.sh from ${dir}/.env, and again at each"
  echo "// run of setup's host step: set HOST_REBOOT_TIME there, not here."
  echo 'APT::Periodic::Update-Package-Lists "1";'
  echo 'APT::Periodic::Unattended-Upgrade "1";'
  echo "// A source that cannot be fetched fails the update, so its stamp stays old."
  echo 'APT::Update::Error-Mode "any";'
  echo "Unattended-Upgrade::Automatic-Reboot \"${reboot}\";"
  [[ -z "${reboot_at}" ]] || echo "Unattended-Upgrade::Automatic-Reboot-Time \"${reboot_at}\";"
  echo "// Debian's backports, from which apt takes only what tools/host-packages.sh"
  echo "// pins there."
  raspberry_pi_os && echo "// The Raspberry Pi archive alone carries the Pi's kernel and firmware."
  echo 'Unattended-Upgrade::Origins-Pattern {'
  # shellcheck disable=SC2016  # expanded by unattended-upgrades, not here
  echo '  "origin=Debian Backports,codename=${distro_codename}-backports,label=Debian Backports";'
  if raspberry_pi_os; then
    # shellcheck disable=SC2016
    echo '  "origin=Raspberry Pi Foundation,codename=${distro_codename},label=Raspberry Pi Foundation";'
  fi
  echo '};'
} >"${tmp}"
chmod 0644 "${tmp}"
if [[ "$(tail -n 1 "${tmp}")" == '};' ]]; then
  mv -f "${tmp}" "${UUCONF}"
else
  rm -f "${tmp}"
  echo "Could not write ${UUCONF}, so it stays as it was: df -h /etc says whether the disk is full." >&2
  exit 1
fi
systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 ||
  echo "note: could not enable apt-daily-upgrade.timer, which runs unattended-upgrades" >&2
if [[ -n "${reboot_at}" ]]; then
  echo "Security updates: daily and unattended. A reboot they need at ${reboot_at} (HOST_REBOOT_TIME, from ${reboot_from})."
else
  echo "Security updates: daily and unattended. A reboot they need waits for a person (HOST_REBOOT_TIME)."
fi

# sudo-rs in sudo's place, before SSH, whose part can end the script early.
# A policy sudo-rs cannot read cleanly leaves sudo as it is, and the step goes
# on, as SSH waits below for a key. Only a switch that could not put the
# original back stops it.
"${TOOLS}/sudo-rs.sh"
case $? in
  0) ;;
  1) echo "WARNING: make smoke fails until sudo is sudo-rs and reads the policy cleanly." >&2 ;;
  *) exit 1 ;;
esac

# --- su ------------------------------------------------------------------------
# For the group sudo alone. The override replaces any other on su, and sets
# the file as it is added.
if ! su_held; then
  dpkg-statoverride --remove "${SU}" >/dev/null 2>&1
  dpkg-statoverride --update --add root sudo 4750 "${SU}"
fi
if su_held; then
  echo "su: for the group sudo alone (dpkg-statoverride)."
else
  echo "WARNING: su still runs for every account, and make smoke fails until it does not: dpkg-statoverride says why." >&2
fi

# --- the kernel ----------------------------------------------------------------
# tools/kernel-hardening.conf where a boot applies it, and applied now by the
# same program. A setting the kernel lacks is passed over, and --check names
# it.
if in_container; then
  echo "Kernel: this host is a container, whose kernel is its machine's, so the estate's settings are left to the machine."
else
  if ! cmp -s "${TOOLS}/kernel-hardening.conf" "${KERNEL_CONF}"; then
    if ! install -m 0644 "${TOOLS}/kernel-hardening.conf" "${KERNEL_CONF}.new" ||
       ! mv -f "${KERNEL_CONF}.new" "${KERNEL_CONF}"; then
      echo "Could not write ${KERNEL_CONF}." >&2
      exit 1
    fi
  fi
  rm -f "${KERNEL_WAS}"
  [[ -x "${SYSCTL_APPLY}" ]] && "${SYSCTL_APPLY}" "${KERNEL_CONF}"
  refused="$(kernel_differs | wc -l)"
  if (( refused == 0 )); then
    echo "Kernel: the estate's settings in force (tools/kernel-hardening.conf)."
  else
    echo "note: the kernel holds ${refused} of the estate's settings otherwise. make smoke names them, and ${SYSCTL_APPLY} ${KERNEL_CONF} says why" >&2
  fi
fi

# --- the journal ---------------------------------------------------------------
# On the disk. journald takes the setting at a restart and goes on in memory
# until it is told to move, which moves this boot's lines too. --flush tells it
# so once a boot, and one still in memory after that, as when its file could
# not be opened, moves at another restart alone.
if ! in_container; then
  if [[ "$(cat "${JOURNAL_CONF}" 2>/dev/null)" != $'[Journal]\nStorage=persistent' ]]; then
    install -d -m 0755 "${JOURNAL_CONF%/*}"
    printf '[Journal]\nStorage=persistent\n' >"${JOURNAL_CONF}"
  fi
  for _ in 1 2; do
    journal_kept && break
    systemctl restart systemd-journald
    journalctl --flush
  done
  if journal_kept; then
    echo "Journal: kept on the disk across a boot."
  else
    echo "WARNING: the journal is still in memory alone, and make smoke fails until it is on the disk: systemctl status systemd-journald may say why." >&2
  fi
fi

# --- SSH ---------------------------------------------------------------------
# With no SSH server running, nobody is logged in over SSH, so the policy goes
# in place whether or not a key does, and the server then starts on it.
was_on=0
ssh_on && was_on=1
getent group "${SSH_GROUP}" >/dev/null || groupadd --system "${SSH_GROUP}"
if [[ ! -x "${SSHD}" ]]; then
  install -d -m 0755 /etc/ssh/sshd_config.d
  if ! { policy >"${DROPIN}" && chmod 0644 "${DROPIN}" && cmp -s "${DROPIN}" <(policy); }; then
    echo "Could not write the SSH policy, so no SSH server is installed: df -h /etc says whether the disk is full." >&2
    exit 1
  fi
  echo "Installing the SSH server, which takes keys alone from its first start"
  install_package openssh-server
fi
# Debian's package makes the host keys the configuration names, so on a host
# that had no SSH server, the Ed25519 key alone. One missing is made here.
if [[ ! -s "${ED_KEY}" ]]; then
  rm -f "${ED_KEY}" "${ED_KEY}.pub"
  ssh-keygen -q -t ed25519 -N '' -f "${ED_KEY}" </dev/null
fi
# OpenSSH 10.6's package makes the post-quantum one at its upgrade. One that
# is missing, or that an earlier, experimental build left, is made here.
if pq_host_key && ! grep -q '(MLDSA44-ED25519)$' < <(ssh-keygen -l -f "${PQ_KEY}.pub" 2>/dev/null); then
  rm -f "${PQ_KEY}" "${PQ_KEY}.pub"
  ssh-keygen -q -t mldsa44-ed25519 -N '' -f "${PQ_KEY}" </dev/null
  echo "Made the post-quantum host key, ${PQ_KEY}."
fi

# ADMIN_SSH_KEYS, for the account that ran this through sudo. With none there
# and no key in place, on a terminal, the operator's own, pasted. Each key is
# checked as ssh-keygen reads a .pub file and against the policy, then added
# to that account's authorized_keys if it is not there, owner and modes as
# sshd's StrictModes asks, removing nothing. Neither file may be a link, which
# root here would write through.
owner="${SUDO_USER:-}"
admin_keys="$(env_value ADMIN_SSH_KEYS)"
from=ADMIN_SSH_KEYS
if [[ -z "${admin_keys//[[:space:]|]/}" && -n "${owner}" && "${owner}" != root && -t 0 && -t 1 ]] &&
   ! keyed_account >/dev/null; then
  echo
  echo "No account that can sudo holds an SSH key here. Paste your public key, the one line"
  echo "of ~/.ssh/id_ed25519.pub on your computer (ssh-keygen -t ed25519 makes the pair there),"
  echo "and it is added to ${owner}'s authorized_keys. Enter alone goes on without one."
  while :; do
    pasted=""
    read -r -p "Public key: " pasted || echo
    pasted="$(sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' <<<"${pasted}")"
    [[ -n "${pasted}" ]] || break
    if usable_key "${pasted}"; then
      admin_keys="${pasted}"
      from="The key pasted"
      break
    fi
  done
fi
if [[ -n "${admin_keys//[[:space:]|]/}" ]]; then
  if [[ -z "${owner}" || "${owner}" == root ]]; then
    echo "ADMIN_SSH_KEYS is set, but this was not run through sudo from your own account, so there is" >&2
    echo "no account to give the keys to: run setup, or sudo ./scripts/host-prep.sh, as yourself." >&2
    exit 1
  fi
  home="$(getent passwd "${owner}" | cut -d: -f6)"
  group="$(id -gn "${owner}")"
  ssh_dir="${home}/.ssh"
  ak="${ssh_dir}/authorized_keys"
  if [[ -z "${home}" || ! -d "${home}" || -L "${ssh_dir}" || -L "${ak}" ]]; then
    echo "${owner}'s home is missing, or ${ssh_dir} or ${ak} is a link: no key was added." >&2
    exit 1
  fi
  IFS='|' read -r -a wanted <<<"${admin_keys}"
  checked=()
  for key in "${wanted[@]}"; do
    key="$(sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' <<<"${key}")"
    [[ -n "${key}" ]] || continue
    usable_key "${key}" || { echo "ADMIN_SSH_KEYS in .env: no key was added." >&2; exit 1; }
    checked+=("${key}")
  done
  install -d -m 0700 -o "${owner}" -g "${group}" "${ssh_dir}"
  chown "${owner}:${group}" "${ssh_dir}"
  chmod 0700 "${ssh_dir}"
  [[ -e "${ak}" ]] || install -m 0600 -o "${owner}" -g "${group}" /dev/null "${ak}"
  # A last line with no newline would run into the first key added.
  [[ -s "${ak}" && -n "$(tail -c1 "${ak}")" ]] && printf '\n' >>"${ak}"
  added=0
  for key in "${checked[@]}"; do
    blob="$(awk '{ print $2 }' <<<"${key}")"
    grep -qE "(^|[[:space:]])${blob//+/\\+}([[:space:]]|$)" "${ak}" && continue
    printf '%s\n' "${key}" >>"${ak}"
    added=$((added + 1))
  done
  chown "${owner}:${group}" "${ak}"
  chmod 0600 "${ak}"
  if [[ "${from}" == ADMIN_SSH_KEYS ]]; then
    echo "ADMIN_SSH_KEYS: ${added} of ${#checked[@]} key(s) added to ${owner}'s authorized_keys, the rest already there."
  elif (( added )); then
    echo "Added the key pasted to ${owner}'s authorized_keys."
  else
    echo "The key pasted was in ${owner}'s authorized_keys already."
  fi
fi

account="$(keyed_account)" || account=""
if [[ -z "${account}" ]] && (( was_on )); then
  echo "WARNING: no account that can sudo has an SSH key the policy takes, in a" >&2
  echo "         ~/.ssh/authorized_keys that only it can write. Put your public key in" >&2
  echo "         ADMIN_SSH_KEYS in .env, an ML-DSA-44, Ed25519, ECDSA or RSA key of ${RSA_MIN} bits or more," >&2
  echo "         or ssh-copy-id it, then ${again}. make smoke fails until then." >&2
  if [[ -e "${DROPIN}" ]]; then
    echo "         SSH's policy stays as it was rather than lock you out, as the new one refuses" >&2
    echo "         an RSA key under ${RSA_MIN} bits and any key in authorized_keys2." >&2
  else
    echo "         Password logins stay on rather than lock you out." >&2
  fi
  exit 0
fi
# The account with the key, in a group the policy admits.
if [[ -n "${account}" ]] && ! admitted "${account}"; then
  usermod -aG "${SSH_GROUP}" "${account}"
  echo "Added ${account} to ${SSH_GROUP}, the group SSH admits beside sudo."
fi

reload_ssh() {
  systemctl try-reload-or-restart ssh.service >/dev/null 2>&1 ||
    echo "note: ssh.service did not reload. The policy holds from its next start" >&2
}
old="$(mktemp)"
had=0
put_back() {
  if (( had )); then cp -p "${old}" "${DROPIN}"; else rm -f "${DROPIN}"; fi
}
changed=0
tmp="$(mktemp "${DROPIN}.XXXXXX")"
# A full disk cuts what is written, and an empty policy is one sshd takes, with
# passwords let in again.
if ! { policy >"${tmp}" && chmod 0644 "${tmp}" && sync "${tmp}" && cmp -s "${tmp}" <(policy); }; then
  rm -f "${tmp}" "${old}"
  echo "Could not write the SSH policy, so it stays as it was: df -h /etc says whether the disk is full." >&2
  exit 1
fi
if cmp -s "${tmp}" "${DROPIN}"; then
  rm -f "${tmp}"
else
  changed=1
  [[ -e "${DROPIN}" ]] && { cp -p "${DROPIN}" "${old}"; had=1; }
  mv -f "${tmp}" "${DROPIN}"
  err="$(mktemp)"
  if ! "${SSHD}" -t 2>"${err}"; then
    echo "sshd -t refused the configuration with ${DROPIN}, so it is put back as it was:" >&2
    sed 's/^/  /' "${err}" >&2
    put_back
    rm -f "${err}" "${old}"
    exit 1
  fi
  rm -f "${err}"
fi

# A server that was off starts now, and at each boot. Its package may have
# started it on the policy written before it, which a restart brings up to
# date. One a person masked stays off.
if (( ! was_on )); then
  if [[ "$(systemctl is-enabled ssh.service 2>/dev/null)" == masked ]]; then
    echo "SSH: ssh.service is masked, so it stays off. The policy is in place for when it is unmasked."
  elif systemctl enable ssh.service >/dev/null 2>&1 && systemctl reload-or-restart ssh.service >/dev/null 2>&1; then
    echo "SSH: started on the estate's policy, and at each boot."
  else
    echo "note: ssh.service did not start: systemctl status ssh says why" >&2
  fi
elif (( changed )); then
  reload_ssh
  # This session survives the reload whatever the policy says, so only a
  # fresh login proves the next one works. Asked for while the earlier policy
  # can still go back, and put back on no answer, or a hang-up.
  if [[ -t 0 && -t 1 ]] && operator_on_ssh; then
    trap 'put_back; reload_ssh; rm -f "${old}"; exit 1' HUP INT TERM
    echo
    echo "SSH's policy changed. This session survives the change whatever it says, so it proves"
    echo "nothing about the next login. In another terminal on your computer:"
    echo
    echo "  ssh ${owner:-${account}}@$(host_address || true) true"
    echo
    echo "If that logs in with your key, answer y within 120 seconds. Anything else, or no answer,"
    echo "puts the earlier policy back."
    answer=""
    read -r -t 120 -p "Logged in afresh over SSH? [y/N] " answer || echo
    trap - HUP INT TERM
    if [[ "${answer}" != [yY] ]]; then
      put_back
      reload_ssh
      rm -f "${old}"
      echo "Put the earlier SSH policy back. The new one refuses a login for its key exchange," >&2
      echo "which needs OpenSSH 9.0 or later or PuTTY 0.78 or later, its key, which must be Ed25519," >&2
      echo "ECDSA or RSA of ${RSA_MIN} bits or more, or its account, which must be in sudo or ${SSH_GROUP}." >&2
      echo "The server's log says which: journalctl -u ssh -n 30. Then ${again} again." >&2
      exit 1
    fi
  fi
fi
rm -f "${old}"

if [[ -z "${account}" ]]; then
  echo "SSH takes keys alone, and no account that can sudo holds one yet: put yours in"
  echo "ADMIN_SSH_KEYS in .env, then ${again}. make smoke fails until then."
elif (( changed )); then
  echo "SSH: the estate's policy now. Keys alone, post-quantum key exchange alone, logins for the"
  echo "groups sudo and ${SSH_GROUP}, no root (${account} holds a key)."
else
  echo "SSH: the estate's policy, as before (${account} holds a key)."
fi
if (( changed || ! was_on )); then
  echo "Its host keys, as ssh shows them at a first login (lines for a computer's known_hosts:"
  echo "${TOOLS}/host-baseline.sh ${dir} --keys):"
  host_keys
fi
exit 0
