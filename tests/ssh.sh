#!/usr/bin/env bash
# shellcheck disable=SC2016  # expanded in the container's shells, not here
# tools/host-baseline.sh's SSH part run in a Debian 13 container, as a host
# takes it: the server installed once another apt at work is done, with the
# policy in place before it, keys checked and added, the policy read back by
# sshd -T and by --check, then logins tried against it, what it admits and
# what it refuses, and the earlier policy put back when a fresh login fails.
# Each case states what it expects, and the run exits 1 if any does not hold.
# The packages come from Debian's archive as it is that day, OpenSSH's from
# its backports through the source and pin tools/host-packages.sh writes, so
# a run tests what the hosts would install. The last section takes OpenSSH
# back to trixie's own build, as a host stands before its packages step. Run
# it when the baseline's SSH part or tools/apt-lock.sh changes, or OpenSSH's
# floor moves (the estate's AGENTS.md, section 6).
#
#   tests/ssh.sh             needs Podman, or Docker, and Debian's archive
#                            over HTTP
#
# The container runs on the host's network so that a proxy the caller's
# environment names is reachable, so its sshd listens on 127.0.0.1:22422
# alone. It has no systemd: a systemctl of the test's own starts and reloads
# sshd as ssh.service would, and hands every other request to Debian's.
# Each login comes from an address of 127.0.0.0/8 of its own, as sshd's
# PerSourcePenalties holds a refused one against the address it came from.
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"

if [[ "${1:-}" != --inside ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  exec "${engine}" run --rm --network host -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY \
    -e http_proxy -e https_proxy -e no_proxy -v "${ROOT}:/tree:ro" "${IMAGE}" \
    bash /tree/tests/ssh.sh --inside
fi

# --- inside the container, as root -------------------------------------------
B=/tree/tools/host-baseline.sh
H=/work/h
DROPIN=/etc/ssh/sshd_config.d/00-selfhost.conf
LOG=/var/log/sshd.log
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
# The function above is this test's. Expect, the program that answers the
# prompts, is called as command expect.
# A line of its own, as a command's output has it.
said() { grep -qxF -- "$2" < <(tr -d '\r' <<<"$1"); }
lacks() { ! grep -qF -- "$2" <<<"$1"; }
matches() { grep -qE -- "$2" <<<"$1"; }
up() { local p; p="$(cat /run/sshd.pid 2>/dev/null)"; [[ -n "${p}" ]] && kill -0 "${p}" 2>/dev/null; }
same() { cmp -s "$1" "$2"; }
# The baseline as setup's host step runs it, through sudo from owner's
# account, on no terminal.
apply() { SUDO_USER=owner "${B}" "${H}" 2>&1; }
check() { "${B}" "${H}" --check 2>&1; }
env_set() { sed -i "/^$1=/d" "${H}/.env"; printf '%s=%s\n' "$1" "$2" >>"${H}/.env"; }
# A login as USER with KEY from 127.0.0.SRC, running CMD, then any option.
login() {
  local src="$1" user="$2" key="$3" cmd="$4"
  shift 4
  timeout 60 ssh -b "127.0.0.${src}" -i "/keys/${key}" "$@" "${user}@127.0.0.1" "${cmd}" 2>&1
}
reload() { systemctl try-reload-or-restart ssh.service; }
OLD_POLICY='# Written by tools/host-baseline.sh at each run of setup'"'"'s host step. First in
# sshd_config.d, which sshd_config includes before its own lines, because
# sshd takes the first value it reads for each (sshd_config(5)).
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no'
old_policy() { printf '%s\n' "${OLD_POLICY}" >"${DROPIN}"; chmod 0644 "${DROPIN}"; reload; }

printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d
export DEBIAN_FRONTEND=noninteractive
# Whether the policy is in place when apt hands dpkg openssh-server's
# package, so before it is unpacked, let alone started.
cat >/usr/local/sbin/policy-before-dpkg <<HOOK
#!/bin/sh
grep -q '/openssh-server_' || exit 0
if [ -e ${DROPIN} ]; then echo yes; else echo no; fi >>/tmp/policy-before-dpkg
HOOK
chmod 0755 /usr/local/sbin/policy-before-dpkg
printf 'DPkg::Pre-Install-Pkgs { "/usr/local/sbin/policy-before-dpkg"; };\n' >/etc/apt/apt.conf.d/99policy-before-dpkg
apt-get update -qq >/dev/null 2>&1 || { echo "apt-get update failed: is Debian's archive reachable?"; exit 2; }
/tree/tools/host-packages.sh /tree/media --sources >/dev/null ||
  { echo "tools/host-packages.sh --sources could not write Debian's backports and their pin"; exit 2; }
apt-get install -y -qq --no-install-recommends sudo openssh-client iproute2 expect bsdutils python3 >/dev/null 2>&1 ||
  { echo "apt-get could not install the test's tools"; exit 2; }
rm -f /tmp/policy-before-dpkg
useradd -m -s /bin/bash -G sudo owner && echo 'owner:owner-pw' | chpasswd
useradd -m -s /bin/bash guest && echo 'guest:guest-pw' | chpasswd
useradd --system --home-dir /var/lib/status --no-create-home -s /bin/sh status
usermod -p '*' status
install -d -m 0700 /keys
for k in owner guest status stranger; do ssh-keygen -q -t ed25519 -N '' -C "${k}@test" -f "/keys/${k}"; done
ssh-keygen -q -t mldsa44-ed25519 -N '' -C mldsa@test -f /keys/mldsa
ssh-keygen -q -t ecdsa -b 256 -N '' -C ecdsa@test -f /keys/ecdsa
ssh-keygen -q -t rsa -b 3072 -N '' -C rsa3072@test -f /keys/rsa3072
ssh-keygen -q -t rsa -b 2048 -N '' -C rsa2048@test -f /keys/rsa2048
install -d -m 0700 /root/.ssh
cat >/root/.ssh/config <<'CONFIG'
Host jump
  HostName 127.0.0.1
  User owner
  IdentityFile /keys/owner
Host *
  Port 22422
  IdentitiesOnly yes
  BatchMode yes
  StrictHostKeyChecking no
  UserKnownHostsFile /dev/null
  LogLevel ERROR
  ConnectTimeout 15
CONFIG
# The test's own: where sshd listens, read after the policy, which sets
# neither.
install -d -m 0755 /etc/ssh/sshd_config.d
printf 'Port 22422\nListenAddress 127.0.0.1\n' >/etc/ssh/sshd_config.d/50-test.conf
cat >/usr/local/sbin/systemctl <<'SYSTEMCTL'
#!/bin/bash
# ssh.service as Debian's unit runs it, sshd -t and then a HUP for a reload,
# and every other request Debian's systemctl, offline, without --now.
pid="$(cat /run/sshd.pid 2>/dev/null)"
up() { [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; }
case "$*" in
  "is-active --quiet ssh.socket") exit 3 ;;
  "reload-or-restart ssh.service" | "try-reload-or-restart ssh.service")
    [[ "$(/usr/bin/systemctl is-enabled ssh.service 2>/dev/null)" == masked ]] && exit 1
    if up; then /usr/sbin/sshd -t && kill -HUP "${pid}" && sleep 1
    elif [[ "$1" == reload-or-restart ]]; then /usr/sbin/sshd -E /var/log/sshd.log; fi ;;
  *) args=(); for a in "$@"; do [[ "${a}" == --now ]] || args+=("${a}"); done
     exec /usr/bin/systemctl "${args[@]}" ;;
esac
SYSTEMCTL
chmod 0755 /usr/local/sbin/systemctl
install -d -m 0755 /work "${H}"
printf 'HOST_REBOOT_TIME=01:30\nADMIN_SSH_KEYS=\n' >"${H}/.env"
cp "${H}/.env" "${H}/.env.example"

section "1. a host with no SSH server, and no key"
# Another apt at work, as its locks show it, for eight seconds.
python3 -I -c '
import fcntl, time
held = [open(f, "a") for f in ("/var/lib/dpkg/lock-frontend", "/var/lib/dpkg/lock", "/var/lib/apt/lists/lock")]
for f in held:
    fcntl.lockf(f, fcntl.LOCK_EX)
open("/tmp/held", "w").close()
time.sleep(8)' &
until [[ -e /tmp/held ]]; do sleep 0.1; done
out="$(apply)"
expect "exit 0" test $? -eq 0
expect "another apt at work named and waited for" matches "${out}" "^Process [0-9]+ .* holds apt's lock, as the daily update does just after a boot. Waiting"
expect "openssh-server installed by the step" test "$(dpkg-query -W -f '${db:Status-Abbrev}' openssh-server 2>/dev/null)" = "ii "
echo "openssh-server $(dpkg-query -W -f '${Version}' openssh-server), openssh-client $(dpkg-query -W -f '${Version}' openssh-client)"
expect "the policy was in place before dpkg unpacked the server" test "$(cat /tmp/policy-before-dpkg 2>/dev/null)" = yes
expect "openssh-server from backports, 10.6 or later" matches "$(dpkg-query -W -f '${Version}' openssh-server)" '^1:10\.([6-9]|[1-9][0-9])'
expect "... post-quantum key exchange alone" grep -qx 'KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com' "${DROPIN}"
expect "... no compression" grep -qx 'Compression no' "${DROPIN}"
expect "... the post-quantum host key signing first" grep -qx 'HostKeyAlgorithms ssh-mldsa44-ed25519,ssh-ed25519,rsa-sha2-512,rsa-sha2-256' "${DROPIN}"
expect "... the post-quantum and Ed25519 host keys alone" bash -c "grep -qx 'HostKey /etc/ssh/ssh_host_mldsa44_ed25519_key' ${DROPIN} && grep -qx 'HostKey /etc/ssh/ssh_host_ed25519_key' ${DROPIN} && ! grep -q ssh_host_rsa_key ${DROPIN}"
expect "... and the package made those two alone, as the policy names no other" bash -c '[[ -s /etc/ssh/ssh_host_mldsa44_ed25519_key && -s /etc/ssh/ssh_host_ed25519_key && ! -e /etc/ssh/ssh_host_rsa_key && ! -e /etc/ssh/ssh_host_ecdsa_key ]]'
expect "started on it" up
expect "... and says so" has "${out}" "SSH: started on the estate's policy, and at each boot."
expect "... and that nobody holds a key yet" has "${out}" "no account that can sudo holds one yet"
expect "... with the host keys' fingerprints" matches "${out}" '256 SHA256:[^ ]+ .*\(ED25519\)'
expect "... the post-quantum one's too" matches "${out}" 'SHA256:[^ ]+ .*\(MLDSA44-ED25519\)'
expect "the group ssh-users exists" bash -c 'getent group ssh-users >/dev/null'
out="$(check)"
expect "--check: keys alone" has "${out}" "OK    SSH takes keys alone"
expect "--check: the policy holds" has "${out}" "OK    SSH holds the estate's policy: post-quantum key exchange alone, AES-GCM, no compression, host keys ML-DSA-44 with Ed25519, then Ed25519, logins"
expect "--check: no FAIL for the post-quantum host key" lacks "${out}" "has no post-quantum host key"
expect "--check: fails as nobody can log in" has "${out}" "FAIL  nobody can log in over SSH"
out="$(login 2 owner owner 'id -un')"
expect "a login is refused, as owner holds no key" has "${out}" "Permission denied (publickey)"
out=""

section "2. keys from ADMIN_SSH_KEYS"
env_set ADMIN_SSH_KEYS "$(cat /keys/rsa2048.pub)"
out="$(apply)"
expect "RSA of 2048 bits: exit 1" test $? -eq 1
expect "... saying why" has "${out}" "That key is RSA, of 2048 bits, and SSH here takes ML-DSA-44, Ed25519, ECDSA and RSA from 3072 bits"
expect "... and nothing added" test ! -e /home/owner/.ssh/authorized_keys
env_set ADMIN_SSH_KEYS "ssh-ed25519 AAAAnotakey"
out="$(apply)"
expect "what ssh-keygen cannot read: exit 1" test $? -eq 1
expect "... saying so" has "${out}" "ssh-keygen cannot read"
env_set ADMIN_SSH_KEYS "$(cat /keys/owner.pub)|$(cat /keys/ecdsa.pub)| $(cat /keys/rsa3072.pub) |$(cat /keys/mldsa.pub)"
out="$(apply)"
expect "Ed25519, ECDSA, RSA of 3072 bits and ML-DSA-44 with Ed25519: exit 0" test $? -eq 0
expect "... all four added" has "${out}" "ADMIN_SSH_KEYS: 4 of 4 key(s) added to owner's authorized_keys"
expect "... at 600, owner's" test "$(stat -c '%a %U' /home/owner/.ssh/authorized_keys)" = "600 owner"
out="$(apply)"
expect "again: none added twice" has "${out}" "ADMIN_SSH_KEYS: 0 of 4 key(s) added"
expect "... and the policy as before" has "${out}" "SSH: the estate's policy, as before (owner holds a key)."
out="$(check)"
expect "--check: no FAIL for SSH" lacks "$(grep -i ssh <<<"${out}")" "FAIL"

section "3. what the policy admits"
out="$(login 3 owner owner 'id -un' -v)"
expect "owner, by Ed25519" said "${out}" owner
expect "... over ML-KEM with X25519" has "${out}" "kex: algorithm: mlkem768x25519-sha256"
expect "... and AES-GCM" matches "${out}" 'kex: server->client cipher: aes(128|256)-gcm@openssh.com'
out="$(login 4 owner ecdsa 'id -un')"
expect "owner, by ECDSA" said "${out}" owner
out="$(login 5 owner rsa3072 'id -un')"
expect "owner, by RSA of 3072 bits" said "${out}" owner
out="$(login 23 owner mldsa 'id -un')"
expect "owner, by ML-DSA-44 with Ed25519" said "${out}" owner
expect "... and the log names it" grep -qE 'Accepted publickey for owner from 127\.0\.0\.23 .*MLDSA44-ED25519 SHA256:' "${LOG}"
out="$(login 24 owner owner 'id -un' -v -o HostKeyAlgorithms=ssh-mldsa44-ed25519)"
expect "the host signs with ML-DSA-44 and Ed25519 for a client that asks" has "${out}" "kex: host key algorithm: ssh-mldsa44-ed25519"
out="$(login 25 owner owner 'id -un' -v -o HostKeyAlgorithms=ssh-ed25519 -o Compression=yes)"
expect "... and with Ed25519 for one that knows only that, as OpenSSH before 10.6" has "${out}" "kex: host key algorithm: ssh-ed25519"
expect "a client that asks for compression gets none" has "${out}" "compression: none"
out="$(login 6 owner owner 'id -un' -o KexAlgorithms=sntrup761x25519-sha512@openssh.com)"
expect "sntrup761, as OpenSSH 9.0 to 9.8 would" said "${out}" owner
expect "each login's key in the log" grep -qE 'Accepted publickey for owner from 127\.0\.0\.3 .*ED25519 SHA256:' "${LOG}"

section "4. what the policy refuses"
# ssh says why it could not negotiate at INFO, which the test's own
# LogLevel ERROR hides.
out="$(login 7 owner owner true -o LogLevel=INFO -o KexAlgorithms=curve25519-sha256)"
expect "X25519 alone, as OpenSSH before 9.0" has "${out}" "no matching key exchange method found"
out="$(login 8 owner owner true -o LogLevel=INFO -o Ciphers=chacha20-poly1305@openssh.com)"
expect "ChaCha20-Poly1305" has "${out}" "no matching cipher found"
out="$(login 9 owner owner true -o LogLevel=INFO -o Ciphers=aes256-ctr)"
expect "AES-CTR" has "${out}" "no matching cipher found"
out="$(login 10 owner owner true -o LogLevel=INFO -o HostKeyAlgorithms=ecdsa-sha2-nistp256)"
expect "an ECDSA host key" has "${out}" "no matching host key type found"
out="$(login 11 owner owner true -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive)"
expect "a password: the server offers publickey alone" has "${out}" "Permission denied (publickey)."
cat /keys/rsa2048.pub >>/home/owner/.ssh/authorized_keys
out="$(login 12 owner rsa2048 true)"
expect "RSA of 2048 bits, though in authorized_keys" has "${out}" "Permission denied (publickey)"
sed -i '/rsa2048@test/d' /home/owner/.ssh/authorized_keys
install -m 0600 -o owner -g owner /keys/stranger.pub /home/owner/.ssh/authorized_keys2
out="$(login 13 owner stranger true)"
expect "a key in authorized_keys2" has "${out}" "Permission denied (publickey)"
rm -f /home/owner/.ssh/authorized_keys2
install -d -m 0700 /root/.ssh
cat /keys/owner.pub >/root/.ssh/authorized_keys
out="$(login 14 root owner true)"
expect "root, with a key" has "${out}" "Permission denied (publickey)"
rm -f /root/.ssh/authorized_keys
install -d -m 0700 -o guest -g guest /home/guest/.ssh
install -m 0600 -o guest -g guest /keys/guest.pub /home/guest/.ssh/authorized_keys
out="$(login 15 guest guest true)"
expect "guest, in neither sudo nor ssh-users" has "${out}" "Permission denied (publickey)"
expect "... and the log says why" grep -q "User guest from 127.0.0.15 not allowed because none of user's groups are listed in AllowGroups" "${LOG}"
usermod -aG ssh-users guest
out="$(login 16 guest guest 'id -un')"
expect "guest, once in ssh-users" said "${out}" guest

section "5. forwarding"
out="$(timeout 60 ssh -b 127.0.0.17 -i /keys/owner -J jump owner@127.0.0.1 'id -un' 2>&1)"
expect "ssh -J, through local forwarding" said "${out}" owner
timeout 60 ssh -b 127.0.0.18 -i /keys/owner -N -o ExitOnForwardFailure=yes -L 127.0.0.1:22423:127.0.0.1:22422 owner@127.0.0.1 &
fwd=$!
sleep 3
out="$(ssh-keyscan -T 10 -t ed25519 -p 22423 127.0.0.1 2>&1)"
expect "ssh -L" has "${out}" "ssh-ed25519"
kill "${fwd}" 2>/dev/null
wait "${fwd}" 2>/dev/null
out="$(login 19 owner owner true -o ExitOnForwardFailure=yes -R 127.0.0.1:22424:127.0.0.1:22422)"
expect "ssh -R" has "${out}" "remote port forwarding failed"
eval "$(ssh-agent -s)" >/dev/null
ssh-add -q /keys/owner 2>/dev/null
out="$(login 20 owner owner 'echo "agent:${SSH_AUTH_SOCK:-none}"' -A)"
expect "ssh -A: no agent on the far side" said "${out}" agent:none
ssh-agent -k >/dev/null 2>&1

section "6. host keys"
out="$(ssh-keyscan -T 10 -t ed25519,rsa,ecdsa -p 22422 127.0.0.1 2>&1)"
expect "Ed25519 offered" has "${out}" "ssh-ed25519"
expect "... and neither RSA nor ECDSA" bash -c "! grep -qE 'ssh-rsa|ecdsa-sha2' <<<'${out}'"
out="$(ssh-keyscan -T 10 -t mldsa44-ed25519 -p 22422 127.0.0.1 2>&1)"
expect "ML-DSA-44 with Ed25519 offered" has "${out}" "ssh-mldsa44-ed25519 AAAA"
rm -f /etc/ssh/ssh_host_mldsa44_ed25519_key /etc/ssh/ssh_host_mldsa44_ed25519_key.pub
out="$(apply)"
expect "a post-quantum host key gone: made again" has "${out}" "Made the post-quantum host key, /etc/ssh/ssh_host_mldsa44_ed25519_key."
expect "... and readable" bash -c "ssh-keygen -l -f /etc/ssh/ssh_host_mldsa44_ed25519_key.pub | grep -q '(MLDSA44-ED25519)'"
# An RSA host key as an older host holds one, which its clients know it by.
ssh-keygen -q -t rsa -b 3072 -N '' -f /etc/ssh/ssh_host_rsa_key
out="$(apply)"
expect "an RSA host key of 3072 bits: in the policy" grep -qx "HostKey /etc/ssh/ssh_host_rsa_key" "${DROPIN}"
out="$(ssh-keyscan -T 10 -t ed25519,rsa,ecdsa -p 22422 127.0.0.1 2>&1)"
expect "... and offered" has "${out}" "ssh-rsa"
expect "... ECDSA still not" lacks "${out}" "ecdsa-sha2"
mv /etc/ssh/ssh_host_rsa_key /tmp/rsa_key
mv /etc/ssh/ssh_host_rsa_key.pub /tmp/rsa_key.pub
ssh-keygen -q -t rsa -b 2048 -N '' -f /etc/ssh/ssh_host_rsa_key
out="$(apply)"
expect "one of 2048 bits: exit 0" test $? -eq 0
expect "... left out of the policy" bash -c "! grep -q ssh_host_rsa_key ${DROPIN}"
sleep 6
out="$(ssh-keyscan -T 10 -t ed25519,rsa -p 22422 127.0.0.1 2>&1)"
expect "... and not offered" lacks "${out}" "ssh-rsa"
out="$(check)"
expect "... --check notes it" has "${out}" "note  the RSA host key is 2048 bits, under 3072"
expect "... and passes the policy" has "${out}" "OK    SSH holds the estate's policy: post-quantum key exchange alone, AES-GCM, no compression, host keys ML-DSA-44 with Ed25519, then Ed25519, logins"
mv /tmp/rsa_key /etc/ssh/ssh_host_rsa_key
mv /tmp/rsa_key.pub /etc/ssh/ssh_host_rsa_key.pub
out="$(apply)"
expect "the one of 3072 bits back in the policy" grep -qx "HostKey /etc/ssh/ssh_host_rsa_key" "${DROPIN}"
expect "... and --check names it" has "$(check)" "host keys ML-DSA-44 with Ed25519, then Ed25519 and RSA of 3072 bits"

section "7. a forced command, as renovate-status holds"
install -d -m 0755 /var/lib/status /var/lib/status/.ssh
printf 'restrict,command="echo STATUS-OK" %s\n' "$(cat /keys/status.pub)" >/var/lib/status/.ssh/authorized_keys
usermod -aG ssh-users status
out="$(login 21 status status 'id -un')"
expect "it runs its command alone" said "${out}" STATUS-OK
mv /home/owner/.ssh/authorized_keys /tmp/owner_keys
printf 'command="true" %s\n' "$(cat /keys/owner.pub)" >/home/owner/.ssh/authorized_keys
chown owner:owner /home/owner/.ssh/authorized_keys
chmod 0600 /home/owner/.ssh/authorized_keys
out="$(check)"
expect "a key behind a forced command counts as no login key" has "${out}" "FAIL  nobody can log in over SSH"
mv /tmp/owner_keys /home/owner/.ssh/authorized_keys

section "8. --check against a setting another file overrides"
printf 'KexAlgorithms curve25519-sha256\nPasswordAuthentication yes\n' >/etc/ssh/sshd_config.d/0-local.conf
out="$(check)"
expect "fails, naming both" matches "${out}" "FAIL  SSH takes passwordauthentication yes, kexalgorithms curve25519-sha256, not the estate's policy"
expect "... and where to look" has "${out}" "grep -rniE 'passwordauthentication|kexalgorithms' /etc/ssh finds"
rm -f /etc/ssh/sshd_config.d/0-local.conf
out="$(check)"
expect "passes again once it is gone" has "${out}" "OK    SSH holds the estate's policy"

section "9. a configuration sshd -t refuses"
old_policy
printf 'NoSuchKeyword yes\n' >/etc/ssh/sshd_config.d/zz-bad.conf
out="$(apply)"
expect "exit 1" test $? -eq 1
expect "... saying why" has "${out}" "sshd -t refused the configuration"
expect "... and the earlier policy back" test "$(cat "${DROPIN}")" = "${OLD_POLICY}"
rm -f /etc/ssh/sshd_config.d/zz-bad.conf

section "10. no key the policy takes"
rm -f "${DROPIN}"
reload
mv /home/owner/.ssh/authorized_keys /tmp/owner_keys
env_set ADMIN_SSH_KEYS ""
out="$(apply)"
expect "no policy and no key: exit 0" test $? -eq 0
expect "... password logins left on" has "${out}" "Password logins stay on rather than lock you out."
expect "... and no policy written" test ! -e "${DROPIN}"
out="$(check)"
expect "... --check fails, naming passwords" has "${out}" "FAIL  SSH takes passwordauthentication yes"
expect "... and why" has "${out}" "so the host step leaves passwords on"
old_policy
install -m 0600 -o owner -g owner /keys/rsa2048.pub /home/owner/.ssh/authorized_keys
out="$(apply)"
expect "the earlier policy and an RSA key of 2048 bits: exit 0" test $? -eq 0
expect "... the earlier policy kept" test "$(cat "${DROPIN}")" = "${OLD_POLICY}"
expect "... saying why" has "${out}" "refuses"$'\n'"         an RSA key under 3072 bits"
mv /tmp/owner_keys /home/owner/.ssh/authorized_keys
out="$(apply)"
expect "with the Ed25519 key back: the policy written" has "${out}" "SSH: the estate's policy now."

section "11. a key pasted on a terminal"
mv /home/owner/.ssh/authorized_keys /tmp/owner_keys
cat >/tmp/paste.exp <<'EXPECT'
set timeout 120
spawn env SUDO_USER=owner /tree/tools/host-baseline.sh /work/h
expect "Public key: "
send "not a key\r"
expect "is not a public key"
expect "Public key: "
send "[exec cat /keys/rsa2048.pub]\r"
expect "That key is RSA, of 2048 bits"
expect "Public key: "
send "[exec cat /keys/owner.pub]\r"
expect "Added the key pasted to owner's authorized_keys."
expect eof
catch wait result
exit [lindex $result 3]
EXPECT
out="$(command expect /tmp/paste.exp 2>&1)"
expect "exit 0" test $? -eq 0
expect "asked, refused two, took the third" has "${out}" "Added the key pasted to owner's authorized_keys."
expect "... the key in authorized_keys" grep -qF "$(cut -d' ' -f2 /keys/owner.pub)" /home/owner/.ssh/authorized_keys
expect "... and not in .env" grep -qx 'ADMIN_SSH_KEYS=' "${H}/.env"
out="$(login 22 owner owner 'id -un')"
expect "a login by it" said "${out}" owner
rm -f /tmp/owner_keys

section "12. from an SSH session: kept on y, put back on n and on a hang-up"
printf 'owner ALL=(ALL:ALL) NOPASSWD: ALL\n' >/etc/sudoers.d/owner-test
chmod 0440 /etc/sudoers.d/owner-test
cat >/tmp/confirm.exp <<'EXPECT'
set timeout 120
set how [lindex $argv 0]
spawn ssh -tt -b [lindex $argv 1] -i /keys/owner owner@127.0.0.1 sudo /tree/tools/host-baseline.sh /work/h
expect "Logged in afresh over SSH?"
if {$how eq "hangup"} {
  exec kill -9 [exp_pid]
  exit 0
}
if {$how eq "y"} {
  catch {exec ssh -b 127.0.0.40 -i /keys/owner owner@127.0.0.1 id -un} fresh
  puts "FRESH:$fresh"
}
send "$how\r"
expect eof
catch wait result
exit [lindex $result 3]
EXPECT
old_policy
out="$(command expect /tmp/confirm.exp n 127.0.0.30 2>&1)"
expect "answered n: exit 1" test $? -eq 1
expect "... the earlier policy back" test "$(cat "${DROPIN}")" = "${OLD_POLICY}"
expect "... saying so" has "${out}" "Put the earlier SSH policy back."
expect "... and the login to try was shown" has "${out}" "ssh owner@"
old_policy
command expect /tmp/confirm.exp hangup 127.0.0.31 >/dev/null 2>&1
back=0
for _ in $(seq 1 20); do
  [[ "$(cat "${DROPIN}")" == "${OLD_POLICY}" ]] && { back=1; break; }
  sleep 1
done
expect "hung up at the question: the earlier policy back" test "${back}" -eq 1
old_policy
out="$(command expect /tmp/confirm.exp y 127.0.0.32 2>&1)"
expect "a fresh login, then y: exit 0" test $? -eq 0
expect "... the fresh login was owner's" has "${out}" "FRESH:owner"
expect "... the policy kept" grep -qx 'AllowGroups sudo ssh-users' "${DROPIN}"
out="$(check)"
expect "... and in force" has "${out}" "OK    SSH holds the estate's policy"
rm -f /etc/sudoers.d/owner-test

section "13. --keys"
out="$(runuser -u guest -- "${B}" "${H}" --keys 2>&1)"
expect "runs as any account" test $? -eq 0
host="$(hostname)"
expect "Ed25519, as known_hosts takes it" matches "${out}" "(^|,)${host} ssh-ed25519 AAAA"
expect "ML-DSA-44 with Ed25519 first" test "$(grep -v '^#' <<<"${out}" | head -n 1 | cut -d' ' -f2)" = ssh-mldsa44-ed25519
expect "RSA too" matches "${out}" "(^|,)${host} ssh-rsa AAAA"
grep -v '^#' <<<"${out}" >/tmp/known_hosts
out="$(login 33 owner owner 'id -un' -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/tmp/known_hosts -o HostKeyAlias="${host}")"
expect "a client trusts the host by them" said "${out}" owner
out="$(login 34 owner owner 'id -un' -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/tmp/known_hosts -o HostKeyAlias="${host}" -o HostKeyAlgorithms=ssh-mldsa44-ed25519)"
expect "... by the post-quantum one alone too" said "${out}" owner

section "14. stopped, then masked"
kill "$(cat /run/sshd.pid)"
sleep 1
out="$(check)"
expect "stopped: --check fails" has "${out}" "FAIL  SSH is not running"
out="$(apply)"
expect "... the step starts it" has "${out}" "SSH: started on the estate's policy"
expect "... and it is up" up
kill "$(cat /run/sshd.pid)"
sleep 1
systemctl mask ssh.service >/dev/null 2>&1
out="$(apply)"
expect "masked: the step leaves it off" has "${out}" "ssh.service is masked, so it stays off"
expect "... and it is" bash -c '! [[ -n "$(cat /run/sshd.pid 2>/dev/null)" ]] || ! kill -0 "$(cat /run/sshd.pid)" 2>/dev/null'
out="$(check)"
expect "... --check notes it" has "${out}" "note  ssh.service is masked, so SSH is off here by choice"
expect "... and does not fail for it" lacks "${out}" "FAIL  SSH is not running"
systemctl unmask ssh.service >/dev/null 2>&1

section "15. OpenSSH as trixie has it, before the packages step"
release="$(apt-cache policy openssh-server | awk '/^ +[0-9]+:10\.0p/ { print $1; exit }')"
apt-get install -y -qq --no-install-recommends --allow-downgrades "openssh-server=${release}" \
  "openssh-client=${release}" "openssh-sftp-server=${release}" >/dev/null 2>&1
expect "trixie's ${release:-build} in place" test "$(dpkg-query -W -f '${Version}' openssh-server)" = "${release}"
out="$(apply)"
expect "the step: exit 0" test $? -eq 0
expect "... the policy without the post-quantum host key, which this sshd refuses by name" bash -c "grep -qx 'HostKeyAlgorithms ssh-ed25519,rsa-sha2-512,rsa-sha2-256' ${DROPIN} && ! grep -q mldsa ${DROPIN}"
expect "... which sshd -t takes" /usr/sbin/sshd -t
out="$(check)"
expect "... --check fails, naming 10.6" has "${out}" "has no post-quantum host key, which 10.6 from Debian's backports brings"
out="$(login 35 owner owner 'id -un')"
expect "... and owner still logs in" said "${out}" owner

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
(( failed == 0 ))
