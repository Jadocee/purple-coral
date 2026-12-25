#!/usr/bin/env bash
# The gateway's and the standby's own scripts, each host a box of the
# sandbox's image on a stand-in LAN, as a Pi runs them. Each installs its
# firewall with an operator's answers. What the host then runs is asked after
# as setup.sh and smoke.sh ask: as installed, when a second firewall step must
# ask nothing, and with one thing changed at a time, which must be named. While
# the standby holds DNS_VIP, whatever would stop its AdGuard must refuse.
#
# Each case states what it expects, and the run exits 1 if any does not hold.
# Run it when a script of either Pi's that it runs, tools/in-force.sh or
# tools/keepalived-log.sh changes.
#
#   sudo tests/pi.sh [gateway|standby]
#                         needs root's Podman and the image tests/sandbox.sh
#                         build makes, and no network. The standby's stack
#                         runs where root's Podman holds its two images
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
if [[ "${1:-}" != --inside ]]; then
  IMAGE=localhost/estate-sandbox:trixie
  declare -A address=([gateway]=192.168.0.2 [standby]=192.168.0.3)
  [[ $EUID -eq 0 ]] || { echo "Run it as root: a box is a privileged container." >&2; exit 2; }
  podman image exists "${IMAGE}" || { echo "No box image yet: tests/sandbox.sh build" >&2; exit 2; }
  work="$(mktemp -d)" status=0 box=""
  trap '[[ -z "${box}" ]] || podman stop -t 10 "${box}" >/dev/null 2>&1; rm -rf -- "${work:?}"' EXIT
  (($#)) || set -- gateway standby
  for host in "$@"; do
    [[ -n "${address[${host}]:-}" ]] || { echo "No such Pi: ${host}" >&2; exit 2; }
    box="estate-pi-test-${host}"
    # tests/sandbox/boot.sh makes the LAN from this, with the router and an
    # administrator's computer on it.
    printf '%s\n' BOX_NETWORK=isolated BOX_NIC=eth0 "BOX_ADDRESS=${address[${host}]}/24" \
      BOX_ROUTER=192.168.0.1 BOX_ADMIN=192.168.0.225 >"${work}/box.env"
    podman run -d --rm --name "${box}" --hostname "${host}" --privileged --systemd=always --network none \
      -v /var/lib/containers -v "$(podman info --format '{{.Store.GraphRoot}}'):/var/lib/estate-sandbox/images:ro" \
      -v "${work}/box.env:/etc/estate-sandbox/box.env:ro" -v "${ROOT}:/tree:ro" "${IMAGE}" >/dev/null || exit 2
    for _ in $(seq 180); do
      case "$(podman exec "${box}" systemctl is-system-running --wait 2>/dev/null)" in running | degraded) break ;; esac
      sleep 1
    done
    podman exec -i "${box}" systemd-run --pipe --quiet --wait --collect -p KillMode=process \
      bash /tree/tests/pi.sh --inside "${host}" || status=1
    podman stop -t 10 "${box}" >/dev/null 2>&1
  done
  exit "${status}"
fi

# --- inside a box, as root ----------------------------------------------------
HOST="$2"
mkdir -p /opt/selfhost
cp -r "/tree/${HOST}" /tree/tools /opt/selfhost/
cp "/tree/tests/fixtures/${HOST}.env" "/opt/selfhost/${HOST}/.env"
chmod 0600 "/opt/selfhost/${HOST}/.env"
useradd -m -G sudo pi
echo 'pi ALL=(ALL) NOPASSWD: ALL' >/etc/sudoers.d/pi
chown -R pi: /opt/selfhost
cd "/opt/selfhost/${HOST}" || exit 2

# A step of setup.sh as the account that owns the checkout, with what is typed
# at it on its standard input. applies: the firewall step, to its end.
step() { out="$(runuser -u pi -- ./scripts/setup.sh --only "$1" 2>&1)"; }
applies() { step firewall <<<"$1" && has "${out}" "Ruleset persisted to /etc/nftables.conf"; }
asks_nothing() { step firewall </dev/null && has "${out}" "skipped: every rule of the firewall"; }
# The question a script's --check answers. agrees: it finds what the host runs
# as the checkout gives it. differs: it does not, and says so with each PART.
ask() { out="$("${CHECK[@]}" 2>&1)"; }
agrees() { ask; }
differs() {
  local part
  ! ask || return 1
  for part in "$@"; do has "${out}" "${part}" || return 1; done
}
envset() { sed -i "s|^$1=.*|$1=$2|" .env; }
refuses() { ! out="$(runuser -u pi -- make "$1" YES=1 2>&1 </dev/null)" && has "${out}" "Refusing: this standby holds DNS_VIP"; }

case "${HOST}" in
  gateway)
    TABLE="inet gateway" DROPIN=/etc/systemd/system/nftables.service.d/gateway.conf
    CHECK=(./scripts/dmz-setup.sh --check) FIRST=$'y\ny\nkeep' ;;
  standby)
    TABLE="inet standby" DROPIN=/etc/systemd/system/nftables.service.d/60-standby.conf
    CHECK=(./scripts/firewall-setup.sh --check) FIRST=$'y\nkeep' ;;
esac
read -r -a table <<<"${TABLE}"

section "${HOST}: the firewall, asked after"
expect "before it is installed, what is missing is named" \
  differs "/etc/nftables.conf is not as" "${DROPIN} is missing." "table ${TABLE} is not loaded."
expect "the step applies it, answered as an operator does" applies "${FIRST}"
expect "it is then as .env gives it" agrees
expect "the step again asks nothing" asks_nothing
nft insert rule "${table[@]}" input counter accept
nft insert rule "${table[@]}" forward counter accept
expect "an accept put ahead of both chains' rules is shown as the host's" \
  differs "table ${TABLE}, as loaded, is not as" $'-\t\tcounter accept'
systemctl restart nftables.service
expect "a restart of nftables puts the repository's rules back" agrees
handle="$(nft -a list chain "${table[@]}" forward | sed -n 's/.*ct state invalid drop.* # handle //p' | head -n 1)"
nft delete rule "${table[@]}" forward handle "${handle}"
expect "a rule gone from the loaded table is shown as missing" differs $'+\t\tct state invalid'
systemctl restart nftables.service
if [[ "${HOST}" == gateway ]]; then
  nft 'flush set inet gateway geo_allow; add element inet gateway geo_allow { 198.51.100.0/24, 203.0.113.0/24 }'
  expect "the countries geo-allow.sh loads later are no difference" agrees
  nft insert rule ip gateway_nat postrouting masquerade
  expect "a rule put into the translation of addresses is shown" \
    differs "table ip gateway_nat, as loaded, is not as" $'-\t\tmasquerade'
  systemctl restart nftables.service
fi
envset ROUTER_IP 192.168.0.9
expect "a value changed in .env is named in the file and in the table" \
  differs "/etc/nftables.conf is not as" "/etc/systemd/network/12-lan.network is not as" "table ${TABLE}, as loaded, is not as"
envset ROUTER_IP 192.168.0.1
rm "${DROPIN}"
systemctl daemon-reload
systemctl disable --quiet nftables.service
expect "nftables.service left to Debian's stop, and not loaded at boot, is named" \
  differs "${DROPIN} is missing." "nftables.service is disabled" "nftables.service does not stop by"
expect "the step then runs again" applies $'y\nkeep'
expect "and puts both back" agrees

if [[ "${HOST}" == standby ]]; then
  expect "setup.sh says how it is used from any directory" \
    eval 'out="$(cd / && opt/selfhost/standby/scripts/setup.sh --help 2>&1)" && has "${out}" "--from adguard"'

  section "standby: keepalived, asked after"
  CHECK=(./scripts/failover-setup.sh --check)
  expect "before it is installed, what is missing is named" \
    differs "/etc/keepalived/keepalived.conf is missing." "/etc/keepalived/dns-health.sh is missing."
  expect "the step installs it" step failover
  expect "it is then as .env and the checkout give it" agrees
  sed -i 's/^    interval 5$/    interval 6/' config/templates/keepalived/keepalived.conf.tmpl
  echo ': another probe' >>config/static/keepalived/dns-health.sh
  expect "a template and a probe that a pull changed are each named" \
    differs "/etc/keepalived/keepalived.conf is not as" "/etc/keepalived/dns-health.sh is not as"
  # A setting that only a restart can change.
  sed -i 's/^    max_auto_priority$/&\n    disable_local_igmp/' config/templates/keepalived/keepalived.conf.tmpl
  watch() { out="$(./scripts/standby-watch.sh 2>&1)"; has "${out}" "keepalived refused a reload"; }
  expect "a reload that keepalived refuses fails the step" eval '! step failover && has "${out}" "keepalived refused the reload"'
  expect "... and is among what the watch reports" watch
  systemctl restart keepalived
  expect "once it is restarted, the step passes and the watch reports no such thing" eval 'step failover && ! watch'
  # A boot whose USB adapter comes up late.
  ip link set dev eth0 down
  ip link set dev eth0 name late0
  systemctl restart keepalived 2>/dev/null || true
  expect "without its interface, keepalived does not run" eval '! systemctl is-active --quiet keepalived'
  ip link set dev late0 name eth0 up
  runs() { for _ in $(seq 30); do ! systemctl is-active --quiet keepalived || return 0; sleep 1; done; return 1; }
  expect "... and it is started again once the interface is there" runs

  section "standby: what stops AdGuard while DNS_VIP is here"
  # No gateway answers on this LAN, so keepalived takes the address.
  for _ in $(seq 30); do [[ -z "$(ip -4 -o addr show to 192.168.0.53)" ]] || break; sleep 1; done
  for target in down restart update purge reinstall; do
    expect "make ${target} refuses" refuses "${target}"
  done

  section "standby: the reboot the host step needs"
  # A Zero's boot partition, and its /sys: no memory controller and both radios.
  boot=/boot/firmware sys=/fake/sys
  mkdir -p "${boot}" "${sys}/fs/cgroup" "${sys}/class/net/wlan0/wireless" "${sys}/class/bluetooth/hci0"
  echo "console=tty1 rootwait" >"${boot}/cmdline.txt"
  echo "arm_64bit=1" >"${boot}/config.txt"
  echo "cpuset cpu io pids" >"${sys}/fs/cgroup/cgroup.controllers"
  sed -i "s|^SYS=/sys$|SYS=${sys}|" scripts/host-prep.sh
  asks_reboot() {
    step host && has "${out}" "- the memory cgroup controller (${boot}/cmdline.txt)" && has "${out}" "- radios off (${boot}/config.txt)" &&
      has "${out}" "paused after host"
  }
  expect "the first run edits the boot partition and asks for it" asks_reboot
  expect "... both files as the firmware reads them" test "$(cat "${boot}/cmdline.txt"; tail -n 3 "${boot}/config.txt" | paste -sd ' ')" = \
    "console=tty1 rootwait cgroup_enable=memory cgroup_memory=1"$'\n'"[all] dtoverlay=disable-wifi dtoverlay=disable-bt"
  expect "a second run before the reboot asks again" asks_reboot
  echo "cpuset cpu io memory pids" >"${sys}/fs/cgroup/cgroup.controllers"
  rm -r "${sys}/class/net/wlan0" "${sys}/class/bluetooth/hci0"
  expect "after it, the step asks for none" eval 'step host && lacks "${out}" "REBOOT REQUIRED"'

  section "standby: AdGuard's certificate, through a purge"
  if ! python3 -I ../tools/quadlet.py config . --images | xargs -n 1 podman image exists; then
    skip "a purge and the next install: root's Podman does not hold the standby's two images"
    finish
  fi
  # AdGuard can fetch no list here, and Unbound cannot recurse, so nothing waits
  # for it to turn healthy.
  adguard_up() { step host && ../tools/stack.sh . install && systemctl start sb-adguardhome; } >/dev/null
  certificate() { openssl x509 -in tls/adguard.crt -noout -fingerprint; }
  went_on() {
    ! out="$(runuser -u pi -- ./scripts/setup.sh --from adguard 2>&1 </dev/null)" || return 1
    systemctl is-active --quiet standby-watch.timer standby-smoke.timer && has "${out}" "FAIL  could not add HaGeZi's Pro mini" &&
      test "$(tail -n 2 <<<"${out}")" = "  make adguard"$'\n'"      each blocklist the adguard step could not add"
  }
  expect "the stack starts" adguard_up
  sed -i '/tif\.mini\|doh-vpn/d' config/static/adguard/filters.tsv
  expect "a blocklist nobody can fetch stops no step after it, and is named last" went_on
  conf="$(podman volume inspect --format '{{.Mountpoint}}' sb_adguard_conf)/AdGuardHome.yaml"
  linked() {
    mv "${conf}" "${conf}.own" && ln -s "${conf}.own" "${conf}"
    out="$(../tools/reinstall.sh . --root key 2>&1)"
    mv -f "${conf}.own" "${conf}"
    has "${out}" "root follows no link" && ! has "${out}" "PRIVATE KEY"
  }
  expect "a link put at AdGuard's file gives root no key" linked
  was="$(certificate)"
  out="$(runuser -u pi -- make purge YES=1 FORCE=1 2>&1 </dev/null)"
  expect "FORCE=1 purges, holding DNS_VIP or not" has "${out}" "2 volumes and 1 network removed"
  expect "its key is then the checkout owner's alone" test "$(stat -c '%U %a' tls/adguard.key)" = "pi 600"
  sed -i '/^HaGeZi/d' config/static/adguard/filters.tsv
  expect "the next install takes the same pair" eval 'adguard_up && step adguard'
  expect "... for the Pi's sync to go on trusting" test "$(certificate)" = "${was}"
  expect "... and keeps the key in AdGuard alone" test ! -e tls/adguard.key
fi

finish
