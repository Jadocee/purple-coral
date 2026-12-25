#!/bin/sh
# keepalived's health probes. Byte-identical on the gateway and the standby
# (gateway/ and standby/ each carry a copy, which the gateway's make validate
# compares), so a given failure costs both nodes the same weight and the
# priority order holds.
#
# Every probe answers without the WAN: the rewrite is AdGuard's own answer,
# alive.gw-health is a TTL-0 local-data record in Unbound, and the clock stays
# good for DNSSEC once NTP has set it. A WAN outage fails both nodes alike and
# must never move DNS_VIP, so smoke.sh reports it instead.
#
# TCP, because AdGuard rate-limits UDP only, and a probe that the limiter drops
# would read as a dead resolver.
#
#   dns-health.sh adguard SERVER NAME EXPECTED   the *.DOMAIN rewrite answers
#   dns-health.sh unbound SERVER                 Unbound answers its local zone
#   dns-health.sh clock                          NTP has set it, so DNSSEC holds
set -u

first_a() {
  dig +tcp +time=2 +tries=1 +short A "$1" "@$2" 2>/dev/null | head -n 1
}

case "${1:-}" in
  adguard)
    [ "$#" -eq 4 ] || exit 2
    [ "$(first_a "$3" "$2")" = "$4" ]
    ;;
  unbound)
    [ "$#" -eq 2 ] || exit 2
    [ "$(first_a alive.gw-health "$2")" = "127.0.0.53" ]
    ;;
  clock)
    [ "$#" -eq 1 ] || exit 2
    # timesyncd leaves this file once NTP has set the clock, and it goes at the
    # reboot. The kernel's own answer lapses 32,000 s after a node's last poll,
    # so a long WAN outage would change it on one node before the other. It is
    # asked where a restart of timesyncd has taken the file.
    [ -e /run/systemd/timesync/synchronized ] ||
      [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = "yes" ]
    ;;
  *)
    exit 2
    ;;
esac
