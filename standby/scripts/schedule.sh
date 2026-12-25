#!/usr/bin/env bash
# Installs the standby's scheduled checks: the takeover watch and the resource
# check, each every five minutes, the daily smoke test, the alert handler they
# report through, and the off-site heartbeat when HEARTBEAT_URL is set.
#
# The watch is the reason this exists. A Pi 4 that is off cannot say so, and
# the standby quietly answering the LAN in its place looks, from any client,
# exactly like everything working. standby-watch.sh fails while this host holds
# DNS_VIP, and OnFailure= turns that into an alert. alert.sh holds the first
# failure, so a Pi `make restart` does not page anyone.
set -euo pipefail
# Every unit below is written by a redirection and read by root's systemd, so
# a new one takes this process's umask, and a caller's 000 would leave it
# writable by any local account. One already there keeps its mode, so each is
# set to 0644 once all are written. The VMs install theirs with an explicit
# 0644.
umask 022

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# The sandbox of each unit here that runs no container
# (../tools/unit-sandbox.conf), its directives alone.
SANDBOX="$(sed '/^#/d;/^$/d' "$(cd "${ROOT}/.." && pwd)/tools/unit-sandbox.conf")"

require_root
load_env "${ROOT}/.env"

# Every OnCalendar= below names TZ's zone, so each time is TZ's whatever zone
# the Zero was installed with: nothing here sets the host's own. systemd
# refuses a timer whose zone it cannot read, so one is refused here, before
# any unit.
systemd-analyze calendar "daily ${TZ:?TZ must be set in .env}" >/dev/null 2>&1 ||
  { echo "TZ=${TZ} in .env is not a zone systemd reads, and every timer names it: pick one from timedatectl list-timezones" >&2; exit 1; }

for script in standby-watch.sh smoke.sh alert.sh heartbeat.sh; do
  [[ -x "${ROOT}/scripts/${script}" ]] ||
    { echo "scripts/${script} is missing or not executable." >&2; exit 1; }
done

mkdir -p /var/lib/standby-alert
chmod 0700 /var/lib/standby-alert

# Alerting is an optional feature, so it is guarded rather than commented out:
# with ALERT_URL unset, neither the handler nor the OnFailure= lines are
# installed, and both are removed if they were there before. A stale OnFailure=
# pointing at a handler that sends nothing is exactly the half that gets
# forgotten.
if [[ -n "${ALERT_URL:-}" ]]; then
  ONFAILURE="OnFailure=standby-alert@%n.service"
else
  ONFAILURE=""
fi
# Clearing the consecutive-failure counter, and the record of the last report,
# belongs on success. For Type=oneshot ExecStartPost only runs once ExecStart
# has succeeded, so this is the reset, and the next takeover is reported afresh.
CLEARCOUNT="ExecStartPost=-/bin/rm -f /var/lib/standby-alert/%n.failures /var/lib/standby-alert/%n.sent"

# Every five minutes, no catch-up: a missed run is simply the next one. The
# timeout is far above the two dig probes and one arping it makes, and exists
# so a wedged run fails rather than sitting in "activating", where no
# OnFailure= can fire and every later tick is skipped.
cat >/etc/systemd/system/standby-watch.service <<WATCH
[Unit]
Description=Fail while this standby holds DNS_VIP, or cannot take it
Wants=network-online.target
After=network-online.target keepalived.service
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/standby-watch.sh
${CLEARCOUNT}
TimeoutStartSec=2min
WATCH

cat >/etc/systemd/system/standby-watch.timer <<WATCHTIMER
[Unit]
Description=Five-minute watch for a takeover of DNS_VIP

[Timer]
OnCalendar=*:0/5 ${TZ}
Persistent=false

[Install]
WantedBy=timers.target
WATCHTIMER

systemctl daemon-reload
systemctl enable --now standby-watch.timer

# Daily, and --strict, so a check that could not run fails rather than passing
# quietly while nobody is looking. Persistent=false: a catch-up run at boot would
# fire into a half-started stack and report the operator's own reboot. 07:40 plus
# up to ten minutes keeps it clear of the gateway's :52 sync, whose user-rule
# changes rebuild this AdGuard's filters. After the stack's target, which it
# does not pull in: smoke.sh then runs even when a container failed to start,
# and fails saying what is down, rather than starting the stack itself.
# Requires= would fail the job as a dependency instead, which systemd 257 still
# reports through OnFailure= (src/core/job.c), but with no smoke run behind it.
cat >/etc/systemd/system/standby-smoke.service <<SMOKE
[Unit]
Description=Prove the standby resolver still works and can take over
Wants=network-online.target
After=network-online.target ${STACK_PROJECT}.target keepalived.service
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/smoke.sh --strict
${CLEARCOUNT}
TimeoutStartSec=10min
SMOKE

cat >/etc/systemd/system/standby-smoke.timer <<SMOKETIMER
[Unit]
Description=Daily standby smoke test

[Timer]
OnCalendar=*-*-* 07:40:00 ${TZ}
Persistent=false
RandomizedDelaySec=10m

[Install]
WantedBy=timers.target
SMOKETIMER

systemctl daemon-reload
systemctl enable --now standby-smoke.timer

# Resources every five minutes, by the estate's tools/host-health.sh: each
# filesystem's space and inodes, the memory available, the SoC's temperature
# and the firmware's throttling, against .env's HEALTH_* thresholds. alert.sh
# holds the first failure and reports the second, then hourly. Where tools/
# is not checked out it is removed, saying so.
if [[ -x "$(cd "${ROOT}/.." && pwd)/tools/host-health.sh" ]]; then
  cat >/etc/systemd/system/standby-health.service <<HEALTH
[Unit]
Description=Check the Zero's disks, memory and temperature against their thresholds
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=$(cd "${ROOT}/.." && pwd)/tools/host-health.sh ${ROOT}
${CLEARCOUNT}
TimeoutStartSec=2min
HEALTH

  cat >/etc/systemd/system/standby-health.timer <<'HEALTHTIMER'
[Unit]
Description=Every five minutes, the Zero's disks, memory and temperature

[Timer]
OnBootSec=5min
OnUnitActiveSec=5min
AccuracySec=30s

[Install]
WantedBy=timers.target
HEALTHTIMER

  systemctl daemon-reload
  systemctl enable --now standby-health.timer
  HEALTHLINE="standby-health.timer                  every 5 minutes: disks, memory, PIDs, temperature (HEALTH_*)"
else
  systemctl disable --now standby-health.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/standby-health.{service,timer}
  HEALTHLINE="resources NOT watched                 tools/ is not checked out: git -C ${ROOT}/.. sparse-checkout add tools"
fi

# The off-site heartbeat, guarded on HEARTBEAT_URL: a ping every five minutes
# that says this standby could take DNS over, or what is wrong, so that silence
# from it (this host off, a power cut, the WAN down) is an alert raised
# outside the house. Its own check, never the gateway's. At a minute past the
# watch's, and clear of the gateway's sync at :07, :22, :37 and :52, which
# rebuilds this AdGuard's filters. Persistent=false: a missed run is simply the
# next one, which the check's grace time allows for.
if [[ -n "${HEARTBEAT_URL:-}" ]]; then
  cat >/etc/systemd/system/standby-heartbeat.service <<HEARTBEAT
[Unit]
Description=Tell HEARTBEAT_URL whether this standby could take DNS over
Wants=network-online.target
After=network-online.target
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/heartbeat.sh
${CLEARCOUNT}
TimeoutStartSec=2min
${SANDBOX}
HEARTBEAT

  cat >/etc/systemd/system/standby-heartbeat.timer <<HEARTBEATTIMER
[Unit]
Description=Five-minute heartbeat to HEARTBEAT_URL

[Timer]
OnCalendar=*:01/5 ${TZ}
Persistent=false

[Install]
WantedBy=timers.target
HEARTBEATTIMER

  systemctl daemon-reload
  systemctl enable --now standby-heartbeat.timer
  HEARTBEAT="standby-heartbeat.timer               every 5 minutes to HEARTBEAT_URL: healthy, or what is wrong"
else
  # Removed rather than left behind: a timer pinging a check the operator has
  # since deleted fails every five minutes for a reason nowhere in .env.
  systemctl disable --now standby-heartbeat.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/standby-heartbeat.{service,timer}
  systemctl daemon-reload
  HEARTBEAT="heartbeat not configured              set HEARTBEAT_URL, this host's own check: until then a dead standby tells nobody"
fi

# The handler is a template so each failing unit gets its own instance. A single
# shared handler named by several units makes systemd drop every MONITOR_*
# variable, because it cannot say which unit it is reporting on.
if [[ -n "${ALERT_URL:-}" ]]; then
  cat >/etc/systemd/system/standby-alert@.service <<ALERT
[Unit]
Description=Report that %i failed
# No Requires= of the stack's: nothing this reports depends on it, and the
# smoke test's most useful failure is that the stack is down.
Wants=network-online.target
After=network-online.target
# The handler is the one unit whose own start limit could silence this path.
StartLimitIntervalSec=0

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/alert.sh %i
TimeoutStartSec=90s
${SANDBOX}
ALERT
  chmod 0644 /etc/systemd/system/standby-alert@.service
  ALERTS="standby-alert@.service                to ALERT_URL: the watch, the heartbeat and the resources after 2 runs, then hourly, and smoke after 2 days, or at once for a container restart"
else
  # Removed rather than left behind: a handler reporting to a URL the operator
  # has since cleared fails every time for a reason nowhere in the configuration.
  rm -f /etc/systemd/system/standby-alert@.service
  ALERTS="alerts not configured                 set ALERT_URL, its own ntfy topic, and re-run: until then a takeover tells nobody"
fi
chmod 0644 /etc/systemd/system/standby-*.service /etc/systemd/system/standby-*.timer
systemctl daemon-reload

cat <<SUMMARY

Installed:
  standby-watch.timer                   every 5 minutes: DNS_VIP held here, split-brain, keepalived
  standby-smoke.timer                   daily at 07:40, --strict
  ${HEALTHLINE}
  ${HEARTBEAT}
  ${ALERTS}

Schedules:  systemctl list-timers 'standby-*'
Times:      in ${TZ}, named in each timer, and list-timers shows them in this host's zone
Failures:   systemctl list-units --failed 'standby-*'
Last watch: journalctl -u standby-watch.service -n 5
SUMMARY
