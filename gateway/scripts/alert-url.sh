# shellcheck shell=bash
# ntfy's address on gw_edge, for the scripts that run on the Pi itself, whose
# lookups reach no container's hosts line. Sourced, never executed, by those
# that send an alert and by heartbeat.sh, which asks ntfy whether it is well.
# Kept out of lib.sh, which is byte-identical with the standby's. validate.sh
# holds it to the address ntfy fixes.
OWN_NTFY=172.28.0.19:8080

# Points ALERT_URL straight at that address while it is the Pi's own ntfy, as
# make ntfy sets it, and fails while it is anything else. By its name an alert
# passes AdGuard, Traefik and the certificate, so one about any of the three
# reached nobody. The user part stays, which curl sends as a header.
alert_url_direct() {
  [[ "${ALERT_URL:-}" =~ ^https://([^/@]*@)?ntfy\.([^/:@]+)(:443)?(/.*)$ && "${BASH_REMATCH[2]}" == "${DOMAIN}" ]] || return
  ALERT_URL="http://${BASH_REMATCH[1]}${OWN_NTFY}${BASH_REMATCH[4]}"
}
