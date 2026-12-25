#!/usr/bin/env bash
# The media VM under Debian's own kernel, for what a sandbox box cannot show,
# as a box runs on its machine's kernel (docs/sandbox.md). The box image boots
# in QEMU with Debian's kernel and AppArmor added, takes the media VM's host
# step and runs two of its units: jellystat's Postgres and the Dozzle agent's
# socket proxy. Each case states what it expects, and the run exits 1 if any
# does not hold:
#
#   - Every process of a container runs under Podman's AppArmor profile alone,
#     one started from a path that a profile of the host's names among them,
#     and a container's processes can signal one another.
#   - Postgres turns healthy from an empty folder, and ends by itself when it
#     is stopped, before Podman would kill it.
#   - A purge's step puts back the profile that the host step turned off. A
#     container then under two profiles, as on a host set up before, is named
#     by the health check and made again by the setup's own steps, though its
#     unit is still starting, and no other is.
#   - Under a containers.conf that keeps Podman from giving a container any
#     profile, the health check names that file, and up restarts nothing for
#     it. Of a container run by hand it names the command that mends it.
#   - Every setting of tools/kernel-hardening.conf is in force, after a boot
#     over what Raspberry Pi OS ships for one to apply, and a PID and a memory
#     limit reach a container's cgroup.
#   - The journal is on the disk over Raspberry Pi OS's setting, which keeps
#     it in memory, and the next boot reads it.
#   - All of it holds once Debian's apparmor is installed again, and after a
#     reboot.
#
#   tests/kernel.sh            the cases
#   tests/kernel.sh --shell    the cases, then a shell in the guest as they
#                              left it. The guest goes when the shell ends
#
# Run it as root, on an amd64 machine with Podman, once tests/sandbox.sh build
# has made the box image. Where QEMU emulates the CPU it took 10 to 18 minutes
# on four busy cores, and should take less where /dev/kvm can be used. The
# first run also installs the kernel, AppArmor and QEMU from Debian's archive,
# into an image that later runs use again until it is removed,
# localhost/estate-kernel:trixie. The guest reaches no network. Its disks and
# its SSH key are in its container and go with it.
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BOX=localhost/estate-sandbox:trixie
GUEST=localhost/estate-kernel:trixie
NAME=estate-kernel
CHECKOUT=/opt/selfhost

die() { echo "$*" >&2; exit 2; }
shell=0
case "$*" in
  "") ;;
  --shell) shell=1 ;;
  *) die "usage: tests/kernel.sh [--shell]" ;;
esac
[[ ${EUID} -eq 0 ]] || die "Run it as root, as the box image is in root's Podman."
[[ "$(uname -m)" == x86_64 ]] || die "The guest is an amd64 one, and this machine is $(uname -m)."
podman image exists "${BOX}" || die "No box image yet: tests/sandbox.sh build"
! podman container exists "${NAME}" || die "${NAME} is there already, from another run: podman stop ${NAME}"
log="$(mktemp)"
trap 'podman stop -t 2 "${NAME}" >/dev/null 2>&1; rm -f "${log}"' EXIT
trap 'exit 130' INT TERM

passed=0
failed=0
out=""
told=""
section() { printf '\n== %s\n' "$1"; }
# A case and the test that holds it. A failure shows what was read, once.
expect() {
  local what="$1"
  shift
  if "$@"; then
    passed=$((passed + 1)); printf 'PASS  %s\n' "${what}"
  else
    failed=$((failed + 1)); printf 'FAIL  %s\n' "${what}"
    [[ "${out}" == "${told}" ]] || tail -n 15 <<<"${out}" | cut -c1-200 | sed 's/^/      | /'
    told="${out}"
  fi
}
has() { grep -qF -- "$2" <<<"$1"; }
line() { grep -qxF -- "$1" <<<"${out}"; }
fixture() { sed -n "s/^$1=//p" "${ROOT}/tests/fixtures/media.env" | tail -n 1; }

# --- the guest ---------------------------------------------------------------
address="$(fixture VM_MEDIA_HOST)"
nic="$(fixture LAN_IF)"

# A box with what a box takes from its machine: a kernel, AppArmor, a network
# card with the media VM's name and address, and an account that can sudo. The
# box's own set-up at boot (tests/sandbox/boot.sh) makes its host keys and
# finds its images. Debian's apparmor package stays on it, to be installed
# again without a network. Its disk is made here, beside QEMU.
build() {
  podman build --network host -t "${GUEST}" -f - "${ROOT}/tests/sandbox" <<EOF
FROM ${BOX} AS guest
RUN printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d && chmod 755 /usr/sbin/policy-rc.d && \\
    mkdir -p /etc/initramfs-tools/conf.d /usr/share/initramfs-tools/modules.d && \\
    echo MODULES=list >/etc/initramfs-tools/conf.d/estate && \\
    printf 'virtio_pci\nvirtio_blk\next4\n' >/usr/share/initramfs-tools/modules.d/estate && \\
    apt-get update -qq && \\
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \\
      linux-image-amd64 initramfs-tools apparmor >/dev/null && \\
    mkdir -p /var/cache/estate && cd /var/cache/estate && apt-get download -qq apparmor && \\
    rm -f /usr/sbin/policy-rc.d && apt-get clean && rm -rf /var/lib/apt/lists/*
RUN useradd --create-home --uid 1000 --user-group --groups sudo --shell /bin/bash estate && \\
    printf 'estate ALL=(ALL:ALL) NOPASSWD: ALL\n' >/etc/sudoers.d/estate-sandbox && \\
    chmod 440 /etc/sudoers.d/estate-sandbox && \\
    install -d -o estate -g estate -m 700 /home/estate/.ssh && \\
    install -d -o estate -g estate -m 755 ${CHECKOUT} && \\
    printf 'BOX_NETWORK=lan\n' >/etc/estate-sandbox/box.env && \\
    printf '/dev/vda / ext4 defaults 0 1\n/dev/vdb /var/lib/estate-sandbox/images ext4 ro 0 0\n' >/etc/fstab && \\
    printf '[Match]\nDriver=virtio_net\n[Link]\nName=${nic}\n' >/etc/systemd/network/10-lan.link && \\
    printf '[Match]\nName=${nic}\n[Network]\nAddress=${address}/24\nGateway=${address%.*}.1\nIPv6AcceptRA=no\n' \\
      >/etc/systemd/network/20-lan.network && \\
    systemctl enable -q ssh.service systemd-networkd.service && touch /etc/.updated /var/.updated

FROM ${IMAGE}
RUN apt-get update -qq && \\
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \\
      qemu-system-x86 qemu-utils e2fsprogs jq openssh-client >/dev/null && \\
    apt-get clean && rm -rf /var/lib/apt/lists/* && mkdir -m 700 /root/.ssh && \\
    printf '%s\n' 'Host guest' 'HostName 127.0.0.1' 'Port 2222' 'User estate' 'IdentityFile /run/estate/key' \\
      'StrictHostKeyChecking no' 'UserKnownHostsFile /dev/null' 'LogLevel ERROR' 'ConnectTimeout 10' \\
      'ServerAliveInterval 15' 'ControlMaster auto' 'ControlPath /run/estate/ssh' 'ControlPersist yes' >/root/.ssh/config
RUN --mount=type=bind,from=guest,target=/guest \\
    mkdir /disk && cp /guest/boot/vmlinuz-* /disk/vmlinuz && cp /guest/boot/initrd.img-* /disk/initrd && \\
    truncate -s 12G /tmp/root.img && mke2fs -q -t ext4 -d /guest /tmp/root.img && \\
    qemu-img convert -O qcow2 /tmp/root.img /disk/root.qcow2 && rm /tmp/root.img
EOF
}

# Run in the guest's container: this run's key and disks, then QEMU, by KVM
# where it can and in software where it cannot. The CPU it emulates is a plain
# one, as a boot costs half as much again on its fullest. The images' disk is
# a store that holds the images named and their layers, copied from this
# machine's, which the guest reads as a box made with --images does. The key
# reaches the guest as a credential for systemd-tmpfiles, with a hosts file and
# with no resolver, so that a lookup fails at once.
QEMU="$(cat <<'EOF'
set -euo pipefail
address="$1"
shift
images=() layers=()
for entry in "$@"; do
  if [[ "${entry}" == /* ]]; then layers+=("${entry##*/}"); else images+=("${entry}"); fi
done
mkdir -p /run/estate /tmp/store/overlay-images /tmp/store/overlay-layers
ssh-keygen -q -t ed25519 -N '' -C estate@kernel.test -f /run/estate/key
cd /store
cp -a --parents overlay/l "${layers[@]/#/overlay/}" "${images[@]/#/overlay-images/}" /tmp/store
only='[.[] | select(.id | IN($ARGS.positional[]))]'
jq -c "${only}" overlay-images/images.json --args "${images[@]}" >/tmp/store/overlay-images/images.json
jq -c "${only}" overlay-layers/layers.json --args "${layers[@]}" >/tmp/store/overlay-layers/layers.json
touch /tmp/store/overlay-images/images.lock /tmp/store/overlay-layers/layers.lock
truncate -s 4G /run/estate/images.img
mke2fs -q -t ext4 -d /tmp/store /run/estate/images.img
rm -rf /tmp/store
qemu-img create -q -f qcow2 -F qcow2 -b /disk/root.qcow2 /run/estate/root.qcow2
credential="$(printf '%s\n' "f+ /home/estate/.ssh/authorized_keys 0600 estate estate - $(cat /run/estate/key.pub)" \
  'f+ /etc/hosts 0644 root root - 127.0.0.1 localhost\n127.0.1.1 media\n' 'f+ /etc/resolv.conf 0644 root root - # none\n' | base64 -w0)"
if echo quit | qemu-system-x86_64 -accel kvm -machine none -display none -monitor stdio >/dev/null 2>&1; then
  cpu=(-accel kvm -cpu host)
else
  cpu=(-accel tcg,thread=multi,tb-size=1024 -cpu qemu64,+ssse3,+sse4.1,+sse4.2,+popcnt,+cx16)
fi
exec qemu-system-x86_64 -machine q35 "${cpu[@]}" -smp "$(($(nproc) < 4 ? $(nproc) : 4))" -m 2048 \
  -kernel /disk/vmlinuz -initrd /disk/initrd \
  -append "root=/dev/vda rw console=ttyS0 quiet systemd.hostname=media systemd.default_device_timeout_sec=900 systemd.set_credential_binary=tmpfiles.extra:${credential}" \
  -drive file=/run/estate/root.qcow2,if=virtio,format=qcow2,cache=unsafe \
  -drive file=/run/estate/images.img,if=virtio,format=raw,readonly=on \
  -netdev "user,id=lan,restrict=on,net=${address%.*}.0/24,host=${address%.*}.1,hostfwd=tcp:127.0.0.1:2222-${address}:22" \
  -device virtio-net-pci,netdev=lan -device virtio-rng-pci -display none -monitor none -serial file:/run/estate/console.log
EOF
)"

# A command in the guest, as its account.
guest() { podman exec -i "${NAME}" ssh guest "$@"; }

# Waits until the guest has booted, again where $1 is the boot before. In
# software on a busy machine that has taken over ten minutes, and its disks
# longer than the 90 seconds systemd gives them.
boot=""
booted() {
  local now deadline=$((SECONDS + 1800))
  while ((SECONDS < deadline)) && [[ -n "$(jobs -pr)" ]]; do
    now="$(guest cat /proc/sys/kernel/random/boot_id </dev/null 2>/dev/null)"
    if [[ -n "${now}" && "${now}" != "${1:-}" ]]; then
      boot="${now}"
      guest systemctl is-system-running --wait </dev/null >/dev/null
      return 0
    fi
    sleep 2
  done
  { podman exec "${NAME}" tail -n 20 /run/estate/console.log 2>/dev/null; cat "${log}"; } >&2
  die "The guest did not boot. Its console and QEMU end above."
}

# Each running container, and the label its processes run under where that is
# not the profile Podman gave it and that alone. Given an image, the same of a
# new container of it, of a program that starts there from a path Debian's
# profile for Chromium names, its processes' signals and its limits, then the
# kernel's settings. It reads the labels itself, not through tools/podman.sh,
# so it judges any tree alike.
look() {
  guest sudo bash -s -- "$@" 2>&1 <<'EOF'
profiles=/sys/kernel/security/apparmor/profiles
if [[ -r "${profiles}" ]]; then echo "AppArmor: on"; else echo "AppArmor: off"; fi
if grep -q '^crun ' "${profiles}"; then echo "Debian's profile for crun: loaded"; else echo "Debian's profile for crun: not loaded"; fi
under() {
  if [[ "$2" == "$3 (enforce)" ]]; then echo "$1: Podman's profile alone"; else echo "$1: ${2//$'\n'/, }"; fi
}
for name in $(podman ps --format '{{.Names}}'); do
  read -r profile cgroup < <(podman inspect -f '{{.AppArmorProfile}} {{.State.CgroupPath}}' "${name}")
  under "${name}" "$(find "/sys/fs/cgroup${cgroup}" -name cgroup.procs -exec cat {} + |
    sed 's|.*|/proc/&/attr/apparmor/current|' | xargs cat 2>/dev/null | sort -u)" "${profile}"
done
[[ -n "${1:-}" ]] || exit 0
mapfile -t new < <(podman run --rm --network none --cap-drop ALL --security-opt no-new-privileges --pids-limit 100 --memory 64m \
  --entrypoint sh "$1" -c 'exec 2>&1
    cat /proc/self/attr/apparmor/current
    mkdir -p /usr/lib/chromium && cp /lib/ld-musl-*.so.1 /usr/lib/chromium/chromium &&
      /usr/lib/chromium/chromium /bin/cat /proc/self/attr/apparmor/current
    sleep 60 & if kill -s URG $! 2>/dev/null; then echo pass; else echo refused; fi
    echo "$(cat /sys/fs/cgroup/pids.max) PIDs, $(cat /sys/fs/cgroup/memory.max) bytes"' </dev/null)
profile="$(sed -n 's/^\(containers-default-[^ ]*\) .*/\1/p' "${profiles}")"
under "a new container" "${new[0]:-}" "${profile}"
under "its program at Chromium's path" "${new[1]:-}" "${profile}"
echo "its processes' signals: ${new[2]:-}"
echo "its limits: ${new[3]:-}"
count=0 unset=()
while read -r key _ value; do
  for file in /proc/sys/${key//.//}; do
    count=$((count + 1))
    read -r -a now 2>/dev/null <"${file}" || now=()
    [[ "${now[*]}" == "${value}" ]] || unset+=("${file}")
  done
done < <(sed -n 's/^-\([a-z].* = .*\)/\1/p' /opt/selfhost/tools/kernel-hardening.conf)
echo "the kernel's settings: ${count} read, not as the file has them: ${unset[*]:-none}"
EOF
}

# What must hold at every stage. Postgres is stopped and started first, so its
# container is one made at this stage.
holds() {
  out="$(guest sudo bash -s 2>&1 <<'EOF'
at=${EPOCHSECONDS}
systemctl stop media-jellystat-db
echo "stopped in $((EPOCHSECONDS - at)) s"
journalctl --sync
journalctl CONTAINER_NAME=media-jellystat-db -n 1 -o cat
systemctl start media-jellystat-db
podman inspect -f 'started: {{.State.Health.Status}}' media-jellystat-db
EOF
)"
  expect "Postgres ends by itself, $(sed -n 's/^stopped //p' <<<"${out}")" has "${out}" "LOG:  database system is shut down"
  expect "... and turns healthy again" line "started: healthy"
  out="$(look "${images[0]}")"
  expect "AppArmor is on, without Debian's profile for crun" line "Debian's profile for crun: not loaded"
  expect "each process of Postgres under Podman's profile alone" line "media-jellystat-db: Podman's profile alone"
  expect "a new container too" line "a new container: Podman's profile alone"
  expect "... with a program it starts from Chromium's path" line "its program at Chromium's path: Podman's profile alone"
  expect "its processes can signal one another" line "its processes' signals: pass"
  expect "its PID and memory limits are in its cgroup" line "its limits: 100 PIDs, 67108864 bytes"
  expect "every setting of tools/kernel-hardening.conf is in force" has "${out}" "read, not as the file has them: none"
}

# The count, then the shell where one was asked for.
finish() {
  printf '\n%d passed, %d failed, in %d s\n' "${passed}" "${failed}" "${SECONDS}"
  if ((shell)); then
    echo "The guest as the cases left it. The account estate can sudo, and the guest goes when this shell ends."
    podman exec -it "${NAME}" ssh -t guest "cd ${CHECKOUT}/media && exec bash -l"
  fi
  exit "$((failed > 0))"
}

# --- the cases ---------------------------------------------------------------
images=()
for name in media-jellystat-db media-dozzle-socket-proxy; do
  image="$(awk -v name="container_name: ${name}" '$1 == "image:" { image = $2 } index($0, name) { print image; exit }' \
    "${ROOT}"/media/stacks/*.yaml)"
  [[ -n "${image}" ]] || die "No stack of media/ names an image for ${name}."
  podman image exists "${image}" || podman pull -q "${image}" >/dev/null || die "Could not pull ${image}."
  images+=("${image}")
done
out="$(build 2>&1)" || { tail -n 20 <<<"${out}" >&2; die "The guest's image did not build."; }
mapfile -t store < <(podman image inspect -f '{{.Id}}:{{.GraphDriver.Data.UpperDir}}:{{.GraphDriver.Data.LowerDir}}' "${images[@]}" |
  tr : '\n' | sed -n 's|/diff$||; /^[/0-9a-f]/p')
podman run --rm --init --name "${NAME}" --privileged --network none \
  -v "$(podman info --format '{{.Store.GraphRoot}}'):/store:ro" "${GUEST}" \
  bash -c "${QEMU}" qemu "${address}" "${store[@]}" </dev/null >"${log}" 2>&1 &
booted

section "1. Debian's kernel, with its packages as they install"
(cd "${ROOT}" && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf -) | guest "tar -C ${CHECKOUT} -xf -" ||
  die "The tree did not reach the guest."
{ grep -vE '^(COMPOSE_PROFILES|ADMIN_SSH_KEYS)=' "${ROOT}/tests/fixtures/media.env"
  printf 'COMPOSE_PROFILES=stats,logs\nADMIN_SSH_KEYS=%s\n' "$(podman exec "${NAME}" cat /run/estate/key.pub)"; } |
  guest "umask 077 && cat >${CHECKOUT}/media/.env" || die "The .env did not reach the guest."
out="$(look "${images[0]}")"
expect "AppArmor is on: $(guest uname -r </dev/null)" line "AppArmor: on"
expect "Debian's profile for crun is loaded" line "Debian's profile for crun: loaded"
expect "... which a container's own is stacked on, the fault the host step answers" has "${out}" "//&crun"

section "2. the media VM's host step"
# The kernel settings Raspberry Pi OS gives both Pis, as raspberrypi-sys-mods
# ships them, and the estate's own under their name before 2026-12-25, which a
# boot read before those.
guest sudo bash -s <<'EOF'
printf '%s\n' 'kernel.printk = 3 4 1 3' 'vm.min_free_kbytes = 16384' 'net.ipv4.ping_group_range = 0 2147483647' >/etc/sysctl.d/98-rpi.conf
cp /opt/selfhost/tools/kernel-hardening.conf /etc/sysctl.d/60-selfhost-hardening.conf
EOF
# Its journal too, in memory alone.
guest sudo bash -s <<'EOF'
install -d /usr/lib/systemd/journald.conf.d
printf '[Journal]\nStorage=volatile\n' >/usr/lib/systemd/journald.conf.d/40-rpi-volatile-storage.conf
systemctl restart systemd-journald
EOF
baseline="sudo ${CHECKOUT}/tools/host-baseline.sh ${CHECKOUT}/media --check"
out="$(guest "${baseline}" 2>&1 </dev/null)"
expect "before it the journal is in memory, as on a Pi, and the baseline's check fails that" has "${out}" "FAIL  the journal is in memory alone"
setup="cd ${CHECKOUT}/media && ./scripts/setup.sh --only host"
up="sudo timeout 600 ${CHECKOUT}/tools/stack.sh ${CHECKOUT}/media up"
out="$(guest "${setup}" 2>&1 </dev/null)"; rc=$?
expect "it runs to its end" test "${rc}" -eq 0
expect "... and turns Debian's profile for crun off" has "${out}" "Turned off AppArmor's empty profile for crun"
out="$(guest ls /etc/sysctl.d </dev/null)"
expect "... and leaves its kernel settings one file, read last" test "$(grep selfhost <<<"${out}")" = zz-selfhost-hardening.conf
out="$(guest "logger -t estate 'written before the reboot'; ${baseline}" 2>&1 </dev/null)"
expect "... and the journal on the disk" has "${out}" "OK    the journal is kept on the disk"

section "3. jellystat's Postgres, from an empty folder"
out="$(guest "${up} jellystat-db" 2>&1 </dev/null)"; rc=$?
expect "its unit starts, once it is healthy" test "${rc}" -eq 0
holds
# Each case below starts from a container that is right, so it ends here
# where none is.
((failed == 0)) || finish

section "4. containers left under two profiles, as on a host set up before"
out="$(guest "sudo bash -c 'source ${CHECKOUT}/tools/podman.sh && stack_apparmor_undo' && ${up} dozzle-socket-proxy" 2>&1 </dev/null)"
expect "a purge's own step puts Debian's profile for crun back" line "AppArmor's profile for crun is back, as Debian ships it"
out+=$'\n'"$(look)"
expect "... so the socket proxy, started now, runs under two" has "${out}" "media-dozzle-socket-proxy: containers-default"
expect "... and Postgres, started before, does not" line "media-jellystat-db: Podman's profile alone"
health="sudo ${CHECKOUT}/tools/host-health.sh ${CHECKOUT}/media --check"
postgres="$(guest "sudo podman inspect -f '{{.Id}}' media-jellystat-db" </dev/null)"
out="$(guest "${health}" 2>&1 </dev/null)"
expect "the health check fails, naming it alone" has "${out}" "FAIL  1 container runs under another AppArmor label than Podman's profile alone: media-dozzle-socket-proxy ("
expect "... and names what AppArmor refused the container of section 1" has "${out}" ": sh (signal). sudo journalctl"
out="$(guest "${setup} && ${up} jellystat-db dozzle-socket-proxy" 2>&1 </dev/null)"; rc=$?
expect "the host step and the stack step run to their ends" test "${rc}" -eq 0
expect "... making the socket proxy again, and nothing else" line "Restarting what changed: media-dozzle-socket-proxy"
out="$(look)"
expect "it runs under Podman's profile alone now" line "media-dozzle-socket-proxy: Podman's profile alone"
expect "Postgres is the container it was" test "$(guest "sudo podman inspect -f '{{.Id}}' media-jellystat-db" </dev/null)" = "${postgres:-none}"
# The same of a unit still starting, where a container that hangs under two
# leaves it. Waiting on a health check that fails keeps the socket proxy's
# there.
out="$(guest sudo bash -s -- "${CHECKOUT}" 2>&1 <<'EOF'
source "$1/tools/podman.sh"
proxy=media-dozzle-socket-proxy
own="/etc/containers/systemd/media/${proxy}.container.d"
stack_apparmor_undo
mkdir "${own}"
printf '[Container]\nNotify=healthy\nHealthCmd=false\n' >"${own}/fail.conf"
systemctl daemon-reload
systemctl stop "${proxy}"
systemctl start --no-block "${proxy}"
for _ in {1..60}; do
  sleep 1
  [[ "$(podman inspect -f '{{.State.Status}}' "${proxy}" 2>/dev/null)" != running ]] || break
done
rm -r "${own}"
systemctl daemon-reload
stack_apparmor_prepare
label="$(cat "/proc/$(podman inspect -f '{{.State.Pid}}' "${proxy}")/attr/apparmor/current")"
echo "$(systemctl is-active "${proxy}"), under ${label}"
EOF
)"
expect "a unit still starting, its container under two" has "${out}" "activating, under containers-default"
out="$(guest "${up} jellystat-db dozzle-socket-proxy" 2>&1 </dev/null)"
expect "... has it made again too" line "Restarting what changed: media-dozzle-socket-proxy"
out="$(guest "${health}" 2>&1 </dev/null)"
expect "the health check passes both" has "${out}" "OK    2 containers' processes each under Podman's AppArmor profile alone"

section "5. a containers.conf that keeps Podman's profile off, and a container run by hand"
out="$(guest sudo bash -s -- "${CHECKOUT}" "${images[1]}" 2>&1 <<'EOF'
key=/etc/containers/containers.conf.d/planted.conf
mkdir -p "${key%/*}"
for none in '""' '"unconfined"'; do
  printf '[containers]\napparmor_profile = %s\n' "${none}" >"${key}"
  systemctl restart media-dozzle-socket-proxy
  "$1/tools/host-health.sh" "$1/media" --check | grep 'AppArmor label'
  timeout 600 "$1/tools/stack.sh" "$1/media" up jellystat-db dozzle-socket-proxy
done
rm "${key}"
source "$1/tools/podman.sh"
stack_apparmor_undo
podman run -d --name byhand --network none --security-opt no-new-privileges --entrypoint sleep "$2" 3600 >/dev/null
stack_apparmor_prepare
timeout 600 "$1/tools/stack.sh" "$1/media" up jellystat-db dozzle-socket-proxy
"$1/tools/host-health.sh" "$1/media" --check | grep 'AppArmor label'
podman restart -t 0 byhand >/dev/null
"$1/tools/host-health.sh" "$1/media" --check | grep 'AppArmor profile'
podman rm -f -t 0 byhand >/dev/null
EOF
)"
expect "the health check names that file, for either value that does so" test 2 -eq "$(grep -cF \
  "media-dozzle-socket-proxy (unconfined). /etc/containers/containers.conf.d/planted.conf sets apparmor_profile" <<<"${out}")"
expect "up restarts nothing for it until the file is gone" test 1 -eq "$(grep -cx "Restarting what changed: media-dozzle-socket-proxy" <<<"${out}")"
expect "the container run by hand is named with what mends it" has "${out}" \
  "make setup puts this right. No unit of the stack runs byhand, so sudo podman restart it after that"
expect "... which does" line "OK    3 containers' processes each under Podman's AppArmor profile alone"

section "6. Debian's apparmor installed again"
out="$(guest 'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --reinstall /var/cache/estate/apparmor_*.deb' 2>&1 </dev/null)"; rc=$?
expect "it installs, and loads its profiles again" test "${rc}" -eq 0
holds

# The boot starts every unit installed, so those whose images the guest does
# not have go first.
section "7. after a reboot"
guest "sudo find /etc/containers/systemd/media -name '*.container' ! -name media-jellystat-db.container ! -name media-dozzle-socket-proxy.container -delete" </dev/null
podman exec "${NAME}" ssh -O exit guest 2>/dev/null
guest 'sudo systemctl reboot' </dev/null 2>/dev/null
booted "${boot}"
holds
expect "the socket proxy too, as the boot started it" line "media-dozzle-socket-proxy: Podman's profile alone"
out="$(guest 'sudo journalctl -q -b -1 -t estate -o cat' 2>&1 </dev/null)"
expect "journalctl -b -1 reads what the boot before wrote" line "written before the reboot"

section "8. files that would undo a kernel setting at the next boot"
out="$(guest "${baseline}" 2>&1 </dev/null)"
expect "the baseline's check says a boot keeps every setting" has "${out}" "of the estate's settings, and a boot keeps them: "
out="$(guest sudo bash -s 2>&1 <<'EOF'
echo 'kernel.printk = 7 4 1 7' >/etc/sysctl.d/zzz-later.conf
echo 'net.ipv4.conf.all.accept_redirects = 1' >/etc/sysctl.d/10-early.conf
EOF
guest "${baseline}" 2>&1 </dev/null)"
expect "one read after the estate's, and one that names a setting it gives by pattern, fail it" has "${out}" "FAIL  a boot sets the kernel otherwise than the estate: "
expect "... each named, with its file" bash -c '[[ "$1" == *"kernel.printk 7 4 1 7 in /etc/sysctl.d/zzz-later.conf"* &&
  "$1" == *"net.ipv4.conf.all.accept_redirects 1 in /etc/sysctl.d/10-early.conf"* ]]' _ "${out}"
expect "... though the kernel still holds every setting" has "${out}" "OK    the kernel holds "
out="$(guest "sudo systemctl restart systemd-sysctl && ${baseline}" 2>&1 </dev/null)"
expect "... until the unit a boot applies them with runs, which undoes those two alone" has "${out}" \
  "settings: kernel.printk 7 4 1 7, not 4 4 1 7, then net.ipv4.conf.all.accept_redirects 1, not 0. make reload"

finish
