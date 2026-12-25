#!/usr/bin/env bash
# Installs the gateway's scheduled host maintenance: log rotation, archive
# pruning, the nightly backup, its off-box copy when BACKUP_OFFBOX_REMOTE and
# BACKUP_AGE_RECIPIENT are set, the weekly restore drill, the daily smoke test,
# the admin dashboard's summaries of CrowdSec and of the pins with an update,
# the standby sync once failover is on and both AdGuard accounts are in .env,
# the off-box heartbeat when HEARTBEAT_URL is set, the Proxmox host's wake on
# request when PROXMOX_HOST and PROXMOX_MAC are, the WireGuard geoblock's
# weekly list when GEO_ALLOW is, and the Pi's weekly reboot when WEEKLY_REBOOT
# is.
#
# All of it runs outside the stack because it has to. Rotating Traefik's access
# log needs a USR1 signal to the container, which the socket proxy refuses by
# design (POST=0). Pruning the archive needs the volume's real path, and a
# backup that depends on the stack being healthy is no use when it is not.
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
# the Pi was installed with: nothing here sets the host's own. systemd refuses
# a timer whose zone it cannot read, so one is refused here, before any unit.
systemd-analyze calendar "daily ${TZ:?TZ must be set in .env}" >/dev/null 2>&1 ||
  { echo "TZ=${TZ} in .env is not a zone systemd reads, and every timer names it: pick one from timedatectl list-timezones" >&2; exit 1; }
# The weekly reboot's day and time, .env.example's while .env has no line for
# it (scripts/lib.sh, env_default), refused before any unit as TZ is.
env_default "${ROOT}" WEEKLY_REBOOT
[[ -z "${WEEKLY_REBOOT}" || "${WEEKLY_REBOOT}" =~ ^(Mon|Tue|Wed|Thu|Fri|Sat|Sun)\ ([01][0-9]|2[0-3]):[0-5][0-9]$ ]] ||
  { echo "WEEKLY_REBOOT=${WEEKLY_REBOOT} in .env is not a day and a time, as Sun 04:45, nor empty for none" >&2; exit 1; }

: "${LOG_RETENTION_DAYS:=14}"
: "${BACKUP_DEST:=/srv/backup/gateway}"

command -v logrotate >/dev/null ||
  { echo "Install logrotate first: apt install logrotate" >&2; exit 1; }
# With failover off nothing else here installs dig, and without it the heartbeat
# would report a healthy AdGuard as one that could not be asked.
[[ -z "${HEARTBEAT_URL:-}" ]] || command -v dig >/dev/null ||
  { echo "Install dig first, which the heartbeat asks AdGuard with: apt install bind9-dnsutils" >&2; exit 1; }

for vol in gw_traefik_logs gw_logs_archive; do
  pm volume exists "${vol}" 2>/dev/null ||
    { echo "Volume ${vol} does not exist: run scripts/host-prep.sh first." >&2; exit 1; }
done

TRAEFIK_LOGS="$(volume_path gw_traefik_logs)"
ARCHIVE="$(volume_path gw_logs_archive)"

# Alerting is an optional feature, so it is guarded rather than commented out
# (AGENTS.md §6): with ALERT_URL unset, neither the handler nor the OnFailure=
# lines are installed, and both are removed if they were there before. Leaving
# a stale OnFailure= pointing at a script that now sends nothing is exactly the
# half that gets forgotten.
if [[ -n "${ALERT_URL:-}" ]]; then
  ONFAILURE="OnFailure=gateway-alert@%n.service"
else
  ONFAILURE=""
fi
# Clearing the consecutive-failure counter belongs on success. For Type=oneshot
# ExecStartPost only runs once ExecStart has succeeded, so this is the reset.
# The .sent time goes with it, so the next outage alerts from its start.
CLEARCOUNT="ExecStartPost=-/bin/rm -f /var/lib/gateway-alert/%n.failures /var/lib/gateway-alert/%n.sent /run/gateway-alert/%n.failures /run/gateway-alert/%n.sent"
# The other half: a job that stops running fails nothing, so each also tells
# its push monitor in Uptime Kuma that it succeeded, and silence past the
# monitor's interval is the alert. The leading '-' keeps Kuma being down from
# failing the job it reports on.
KUMAPUSH="ExecStartPost=-${ROOT}/scripts/uptime-kuma.sh --push %N"

# Rotation, not truncation: Traefik reopens its access log on USR1
# (listenSignals and the access log's Rotate at v3.8.3), and copytruncate
# loses whatever it writes between the copy and the truncation. Vector drains
# the renamed file to its end. CrowdSec moves to the new file at the rename and
# never reads what Traefik writes there before the USR1, so the postrotate
# stays short.
cat >/etc/logrotate.d/gateway-traefik <<ROTATE
${TRAEFIK_LOGS}/access.log {
    daily
    rotate 7
    missingok
    notifempty
    compress
    delaycompress
    create 0644 root root
    sharedscripts
    postrotate
        # Traefik reopens its access log on USR1. If the signal fails while the
        # container IS running, Traefik keeps writing to the rotated inode and
        # every HTTP detection stops, so that case is logged rather than
        # discarded. A container that is simply absent is not an error.
        # Each podman call is bounded: logrotate runs this synchronously and
        # saves its state only at the end, so a wedged podman would otherwise
        # stop every later log on the host from rotating.
        running=\$(/usr/bin/timeout 20 /usr/bin/podman inspect -f '{{.State.Running}}' gw-traefik 2>/dev/null)
        if [ \$? -eq 124 ]; then
            logger -t gateway-logrotate -p daemon.err \
                "podman did not answer within 20 s, so Traefik is still writing to the rotated file"
        elif [ "\${running}" = true ]; then
            /usr/bin/timeout 20 /usr/bin/podman kill --signal=USR1 gw-traefik >/dev/null 2>&1 ||
                logger -t gateway-logrotate -p daemon.err \
                    "USR1 to gw-traefik failed or timed out, so Traefik is still writing to the rotated file"
        fi
    endscript
}
ROTATE
chmod 0644 /etc/logrotate.d/gateway-traefik

cat >/etc/systemd/system/gateway-log-prune.service <<PRUNE
[Unit]
Description=Prune the gateway log archive beyond ${LOG_RETENTION_DAYS} days

[Service]
Type=oneshot
# By the day each directory names, in the zone Vector names them in.
Environment=TZ=${TZ}
ExecStart=${ROOT}/scripts/log-prune.sh ${ARCHIVE} ${LOG_RETENTION_DAYS}
# Type=oneshot disables TimeoutStartSec= by default, so without this a unit that
# hangs never reaches the failed state: it sits in "activating" forever, the
# timer shows as running, and no OnFailure= can fire. Deliberately no alert on
# this one: a failed prune costs disk, slowly, and is visible in the archive.
TimeoutStartSec=10min
${SANDBOX}
PRUNE

cat >/etc/systemd/system/gateway-log-prune.timer <<TIMER
[Unit]
Description=Daily prune of the gateway log archive

[Timer]
OnCalendar=daily ${TZ}
Persistent=true
RandomizedDelaySec=1h

[Install]
WantedBy=timers.target
TIMER

systemctl daemon-reload
systemctl enable --now gateway-log-prune.timer

# The admin dashboard's Security group: CrowdSec's last day and its active
# decisions, as the file Homepage serves from gw_dashboard_security
# (scripts/crowdsec-summary.sh). Every two minutes, at half past, clear of the
# jobs that start on the minute: AccuracySec=1s holds it there, since with the
# default of a minute systemd may fire it with them. No OnFailure= and no push
# monitor: it is a view, a run that fails leaves the last summary in place, and
# the dashboard shows how old that is. CrowdSec's own outage is the smoke
# test's and the heartbeat's to raise. One run now, so the dashboard need not
# wait for the first tick.
cat >/etc/systemd/system/gateway-crowdsec-summary.service <<CSSUMMARY
[Unit]
Description=Summarise CrowdSec for the admin dashboard's Security group
After=gateway.target

[Service]
Type=oneshot
ExecStart=${ROOT}/scripts/crowdsec-summary.sh
Nice=10
TimeoutStartSec=3min
CSSUMMARY

cat >/etc/systemd/system/gateway-crowdsec-summary.timer <<CSSUMMARYTIMER
[Unit]
Description=Two-minute summary of CrowdSec for the admin dashboard

[Timer]
OnCalendar=*:0/2:30 ${TZ}
AccuracySec=1s
Persistent=false

[Install]
WantedBy=timers.target
CSSUMMARYTIMER

systemctl daemon-reload
systemctl enable --now gateway-crowdsec-summary.timer
systemctl start --no-block gateway-crowdsec-summary.service

# The admin dashboard's Hardware group: the Pi's temperature over the last day
# and its firmware's account of throttling, as the file Homepage serves from
# gw_dashboard_hardware (scripts/hardware-summary.sh). Every two minutes, each
# run a sample of the day's, ten seconds into each odd minute, clear of the jobs
# that start on the minute and of the Security group's on the even ones. As
# for that group's, no OnFailure= and no push monitor: it is a view, and heat
# and throttling are gateway-health.timer's to raise. It needs no container,
# so it waits for none. One run now.
cat >/etc/systemd/system/gateway-hardware-summary.service <<HWSUMMARY
[Unit]
Description=Summarise the Pi's temperature and throttling for the admin dashboard's Hardware group

[Service]
Type=oneshot
ExecStart=${ROOT}/scripts/hardware-summary.sh
Nice=10
TimeoutStartSec=1min
HWSUMMARY

cat >/etc/systemd/system/gateway-hardware-summary.timer <<HWSUMMARYTIMER
[Unit]
Description=Two-minute summary of the Pi's temperature and throttling for the admin dashboard

[Timer]
OnCalendar=*:1/2:10 ${TZ}
AccuracySec=1s
Persistent=false

[Install]
WantedBy=timers.target
HWSUMMARYTIMER

systemctl daemon-reload
systemctl enable --now gateway-hardware-summary.timer
systemctl start --no-block gateway-hardware-summary.service

# CrowdSec's own upkeep (scripts/crowdsec-setup.sh --hub): the hub's index and
# every item installed moved to the hub's newest, and a reload when one moved,
# which the entrypoint does only at a start, so new virtual patches arrive
# between restarts too. The same run registers again with the Central API
# where a first start without egress left no credentials, puts the console
# options it keeps off back off, and the allowlist back to .env. It fails,
# which alerts, while the hub or the Central API does not answer, and alert.sh
# holds the first failure: one morning's outage upstream is not the Pi's.
# Daily, ahead of the smoke test, which then checks what it left.
cat >/etc/systemd/system/gateway-crowdsec-hub.service <<CSHUB
[Unit]
Description=Keep CrowdSec's hub items current and its own state as declared
After=gateway.target network-online.target
Wants=network-online.target
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/crowdsec-setup.sh --hub
${CLEARCOUNT}
${KUMAPUSH}
Nice=10
TimeoutStartSec=20min
CSHUB

cat >/etc/systemd/system/gateway-crowdsec-hub.timer <<CSHUBTIMER
[Unit]
Description=Daily upkeep of CrowdSec's hub

[Timer]
OnCalendar=*-*-* 05:15:00 ${TZ}
Persistent=true
RandomizedDelaySec=30m

[Install]
WantedBy=timers.target
CSHUBTIMER

systemctl daemon-reload
systemctl enable --now gateway-crowdsec-hub.timer

# The admin dashboard's Updates group: the pins with a release at least three
# days old, from each checkout's own check-tags.sh, as the file Homepage serves
# from gw_dashboard_updates (scripts/updates-summary.sh). Every six hours, at a
# time spread over twenty minutes so the registries are not all asked on the
# hour, and once at boot for a run the Pi was off for. As for the Security
# group's, no OnFailure= and no push monitor: a check that fails shows on the
# dashboard as not checked, a run that cannot write leaves the last summary,
# whose age the dashboard shows, and make smoke fails one thirteen hours old.
# A VM's directory that .env places elsewhere than beside this one, by
# MEDIA_REPO, APPS_REPO or PERSONAL_REPO as make validate reads them, is
# carried into the unit, escaped for systemd. One run now.
UPDATES_ENV=""
for key in MEDIA_REPO APPS_REPO PERSONAL_REPO; do
  value="${!key:-}"
  [[ -n "${value}" ]] || continue
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//%/%%}"
  UPDATES_ENV+="${UPDATES_ENV:+$'\n'}Environment=\"${key}=${value}\""
done
cat >/etc/systemd/system/gateway-updates-summary.service <<UPSUMMARY
[Unit]
Description=Summarise the pins with an update at least three days old for the admin dashboard
After=gateway.target network-online.target
Wants=network-online.target

[Service]
Type=oneshot
${UPDATES_ENV}
ExecStart=${ROOT}/scripts/updates-summary.sh
Nice=10
TimeoutStartSec=15min
UPSUMMARY

cat >/etc/systemd/system/gateway-updates-summary.timer <<UPSUMMARYTIMER
[Unit]
Description=Six-hourly summary of the pins for the admin dashboard

[Timer]
OnCalendar=00/6:10 ${TZ}
RandomizedDelaySec=20min
Persistent=true

[Install]
WantedBy=timers.target
UPSUMMARYTIMER

systemctl daemon-reload
systemctl enable --now gateway-updates-summary.timer
systemctl start --no-block gateway-updates-summary.service

# Nothing scheduled a backup, so the drill below had nothing to verify and
# exited "No backup found" every Sunday. Nightly, an hour before the drill.
cat >/etc/systemd/system/gateway-backup.service <<BACKUP
[Unit]
Description=Snapshot gateway volumes and the Authentik database
After=gateway.target
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/backup.sh
${CLEARCOUNT}
${KUMAPUSH}
# A wedged pg_dump or an SD card that stopped answering would otherwise hang
# here indefinitely without ever failing. See the prune unit above.
TimeoutStartSec=45min
BACKUP

cat >/etc/systemd/system/gateway-backup.timer <<BACKUPTIMER
[Unit]
Description=Nightly gateway backup

[Timer]
OnCalendar=*-*-* 03:00:00 ${TZ}
Persistent=true
RandomizedDelaySec=15m

[Install]
WantedBy=timers.target
BACKUPTIMER

systemctl daemon-reload
systemctl enable --now gateway-backup.timer

# The drill is only worth having if it runs unattended. Weekly is enough to
# catch a dump that stopped replaying without waiting for a real outage.
cat >/etc/systemd/system/gateway-restore-drill.service <<DRILL
[Unit]
Description=Verify the newest gateway backup can be restored
After=gateway.target gateway-backup.service
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/restore.sh --drill
${CLEARCOUNT}
${KUMAPUSH}
TimeoutStartSec=45min
DRILL

cat >/etc/systemd/system/gateway-restore-drill.timer <<DRILLTIMER
[Unit]
Description=Weekly gateway restore drill

[Timer]
OnCalendar=Sun 04:00 ${TZ}
Persistent=true
RandomizedDelaySec=30m

[Install]
WantedBy=timers.target
DRILLTIMER

systemctl daemon-reload
systemctl enable --now gateway-restore-drill.timer

# Daily, because it is the only thing that can see a stale public DNS record
# from inside the house (AGENTS.md §5): certificates keep renewing and
# AdGuard answers *.${DOMAIN} locally, so nothing else here notices.
# Persistent=false on purpose: a catch-up run at boot would fire into a
# half-started stack, fail the crash-loop check and report the operator's own
# reboot as an outage. --strict makes a check that could not run a failure
# rather than a silent pass, which matters far more unattended than by hand.
cat >/etc/systemd/system/gateway-smoke.service <<SMOKE
[Unit]
Description=Prove the running gateway deployment still works
After=gateway.target network-online.target
Wants=network-online.target
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/smoke.sh --strict
${CLEARCOUNT}
${KUMAPUSH}
TimeoutStartSec=15min
SMOKE

cat >/etc/systemd/system/gateway-smoke.timer <<SMOKETIMER
[Unit]
Description=Daily gateway smoke test

[Timer]
OnCalendar=*-*-* 07:30:00 ${TZ}
Persistent=false
RandomizedDelaySec=20m

[Install]
WantedBy=timers.target
SMOKETIMER

systemctl daemon-reload
systemctl enable --now gateway-smoke.timer

# Resources every five minutes, by the estate's tools/host-health.sh: each
# filesystem's space and inodes, the memory available, the SoC's temperature
# and the firmware's throttling, against .env's HEALTH_* thresholds. alert.sh
# holds the first failure and reports the second, then hourly. Each success
# tells Uptime Kuma, so a timer that stopped shows too. The Pi's clone is
# whole, so tools/ is beside this directory.
cat >/etc/systemd/system/gateway-health.service <<HEALTH
[Unit]
Description=Check the Pi's disks, memory and temperature against their thresholds
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=$(cd "${ROOT}/.." && pwd)/tools/host-health.sh ${ROOT}
${CLEARCOUNT}
${KUMAPUSH}
TimeoutStartSec=2min
HEALTH

cat >/etc/systemd/system/gateway-health.timer <<'HEALTHTIMER'
[Unit]
Description=Every five minutes, the Pi's disks, memory and temperature

[Timer]
OnBootSec=5min
OnUnitActiveSec=5min
AccuracySec=30s

[Install]
WantedBy=timers.target
HEALTHTIMER

systemctl daemon-reload
systemctl enable --now gateway-health.timer

# Recursion every five minutes, by a name no cache holds (scripts/recursion.sh):
# Unbound serves what it has cached for an hour after recursion stops, so
# every other check of a public name stays green while each name not yet
# asked fails. Its success alone tells Uptime Kuma, whose push monitor is in
# the gateway group, held through both weekly reboots' windows, and pages
# once three runs have gone silent. It has no OnFailure=: a WAN outage fails
# it by design, and the monitor's hold is the one to wait out.
cat >/etc/systemd/system/gateway-recursion.service <<RECURSION
[Unit]
Description=Ask Unbound a name no cache holds, to prove it recurses now

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/recursion.sh
${KUMAPUSH}
TimeoutStartSec=1min
RECURSION

cat >/etc/systemd/system/gateway-recursion.timer <<'RECURSIONTIMER'
[Unit]
Description=Every five minutes, Unbound's recursion of a name no cache holds

[Timer]
OnBootSec=5min
OnUnitActiveSec=5min
AccuracySec=30s

[Install]
WantedBy=timers.target
RECURSIONTIMER

systemctl daemon-reload
systemctl enable --now gateway-recursion.timer

# The off-box copy, guarded on both variables it needs. AGENTS.md §5: the local backup
# survives a bad upgrade but not the SD card, and the drill verifies what is
# there rather than where it is. Its own unit rather than a step inside
# backup.sh: see the header of backup-push.sh for why that distinction is not
# cosmetic. 03:45 leaves the 03:00 backup (plus its 15m jitter) time to finish,
# and After= holds the order if a catch-up run ever queues both at once. A
# failed copy is tried again 10 minutes on, four tries at most, since one
# that starts by 04:05 can meet the router's Sunday reboot (the estate's
# docs/decisions.md, Off-box copies tried again). RestartMode=direct keeps
# the alert for the last try alone, and a retry holds the weekly reboot as a
# running copy does.
if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" && -n "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  cat >/etc/systemd/system/gateway-backup-push.service <<PUSH
[Unit]
Description=Copy each new gateway backup off the device, encrypted
Wants=network-online.target
After=network-online.target gateway-backup.service
StartLimitIntervalSec=3h
StartLimitBurst=4
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/backup-push.sh
Restart=on-failure
RestartSec=10min
RestartMode=direct
${CLEARCOUNT}
${KUMAPUSH}
# Generous, because this one is bounded by an upstream home connection rather
# than by anything on the Pi. Still finite: see the prune unit above for why a
# Type=oneshot without this never reaches the failed state at all.
TimeoutStartSec=2h
PUSH

  cat >/etc/systemd/system/gateway-backup-push.timer <<PUSHTIMER
[Unit]
Description=Nightly off-box copy of the gateway backup

[Timer]
OnCalendar=*-*-* 03:45:00 ${TZ}
Persistent=true
RandomizedDelaySec=20m

[Install]
WantedBy=timers.target
PUSHTIMER

  systemctl daemon-reload
  systemctl enable --now gateway-backup-push.timer

  # Read back on the 1st and the 15th by the estate's tools/offbox-verify.sh,
  # which reads every byte of the newest copy and checks it against the
  # marker: what the push checked as it uploaded, asked again weeks later.
  # Twice a month, so a copy gone bad shows within about a fortnight, and its
  # push monitor waits out the longest gap, 17 days. The Pi's clone is whole,
  # so tools/ is beside this directory.
  cat >/etc/systemd/system/gateway-offbox-verify.service <<VERIFY
[Unit]
Description=Read the newest off-box copy of the gateway backup back
Wants=network-online.target
After=network-online.target gateway-backup-push.service
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=$(cd "${ROOT}/.." && pwd)/tools/offbox-verify.sh ${ROOT}
${CLEARCOUNT}
${KUMAPUSH}
# Every byte of one archive down a home connection: generous, and finite.
TimeoutStartSec=1h
VERIFY

  cat >/etc/systemd/system/gateway-offbox-verify.timer <<VERIFYTIMER
[Unit]
Description=Twice-monthly read-back of the gateway backup's off-box copy

[Timer]
OnCalendar=*-*-01,15 10:20:00 ${TZ}
Persistent=true
RandomizedDelaySec=20m

[Install]
WantedBy=timers.target
VERIFYTIMER

  systemctl daemon-reload
  systemctl enable --now gateway-offbox-verify.timer
  # Not repeated when it is a connection string, which carries the credential.
  # The push refuses one, and so the unit will fail until it is named.
  offbox_to="${BACKUP_OFFBOX_REMOTE}"
  [[ "${offbox_to}" == *:* && -n "${offbox_to%%:*}" && "${offbox_to%%:*}" != *[,=]* ]] ||
    offbox_to="a connection string, not shown, which backup-push.sh refuses"
  OFFBOX="gateway-backup-push.timer             nightly at 03:45 to ${offbox_to}
  gateway-offbox-verify.timer           the 1st and 15th at 10:20, the newest copy read back"
else
  # Removed rather than left behind: a timer still firing at a remote the
  # operator has since removed from .env fails every night for a reason that is
  # nowhere in the configuration.
  systemctl disable --now gateway-backup-push.timer gateway-offbox-verify.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/gateway-backup-push.{service,timer} /etc/systemd/system/gateway-offbox-verify.{service,timer}
  systemctl daemon-reload
  if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
    OFFBOX="off-box copy NOT installed            BACKUP_OFFBOX_REMOTE is set but BACKUP_AGE_RECIPIENT is not"
  else
    OFFBOX="off-box copy not configured           set BACKUP_OFFBOX_REMOTE, with BACKUP_AGE_RECIPIENT (docs/01-install.md)"
  fi
fi

# The standby's copy of this AdGuard's settings, guarded on failover being on
# and on both accounts it logs in with. adguardhome-sync exits 0 whatever
# happened, so the unit runs standby-sync.sh, which judges the push by reading
# both AdGuards back. Only then does OnFailure= mean anything. With --name, a
# run container left behind by the timeout would block every later run, so
# ExecStopPost removes it, under standby-sync.sh's own lock: a run that lost
# the lock to `make standby-sync FORCE=1` must not remove that run's container
# mid-push. At :07, :22, :37 and :52, clear of the 07:30 smoke run and its
# container listing.
# Persistent=false: a catch-up at boot would push from a half-started stack.
if [[ -n "${STANDBY_LAN_IP:-}" && -n "${ADGUARD_USER:-}" && -n "${ADGUARD_PASSWORD:-}" &&
      -n "${STANDBY_ADGUARD_USER:-}" && -n "${STANDBY_ADGUARD_PASSWORD:-}" ]]; then
  cat >/etc/systemd/system/gateway-standby-sync.service <<SYNC
[Unit]
Description=Mirror this AdGuard's settings to the standby resolver, and verify them
Wants=network-online.target
After=network-online.target gateway.target
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/standby-sync.sh
${CLEARCOUNT}
${KUMAPUSH}
ExecStopPost=-/usr/bin/flock -n /var/lib/gateway-standby-sync/lock /usr/bin/podman rm -f gw-adguardhome-sync
# Bounded by two AdGuards and the LAN between them. The tool's own requests time
# out at 30 s, so this is reached only by something wedged.
TimeoutStartSec=5min
SYNC

  cat >/etc/systemd/system/gateway-standby-sync.timer <<SYNCTIMER
[Unit]
Description=Mirror this AdGuard to the standby every 15 minutes

[Timer]
OnCalendar=*:07/15 ${TZ}
Persistent=false

[Install]
WantedBy=timers.target
SYNCTIMER

  systemctl daemon-reload
  systemctl enable --now gateway-standby-sync.timer
  STANDBY_SYNC="gateway-standby-sync.timer            every 15 minutes to ${STANDBY_LAN_IP}, verified"
else
  # A timer left pushing with credentials the operator has since removed fails
  # every 15 minutes for a reason that is nowhere in the configuration.
  systemctl disable --now gateway-standby-sync.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/gateway-standby-sync.{service,timer}
  systemctl daemon-reload
  if [[ -z "${STANDBY_LAN_IP:-}" ]]; then
    STANDBY_SYNC="standby sync not installed            failover is off (STANDBY_LAN_IP is empty), so there is no standby"
  elif [[ -n "${STANDBY_ADGUARD_USER:-}" || -n "${STANDBY_ADGUARD_PASSWORD:-}" ]]; then
    STANDBY_SYNC="standby sync NOT installed            it needs ADGUARD_USER/PASSWORD and STANDBY_ADGUARD_USER/PASSWORD, all four"
  else
    STANDBY_SYNC="standby sync not configured           set STANDBY_ADGUARD_USER and STANDBY_ADGUARD_PASSWORD (docs/07-standby.md)"
  fi
fi

# The off-box heartbeat, guarded on HEARTBEAT_URL (AGENTS.md §5): a ping every
# five minutes that says this Pi is healthy, or what is wrong, so that silence
# from it is an alert raised outside the house. Its success report is that
# ping, which the check misses when it stops, so it reports nothing to Uptime
# Kuma, which it judges. No Requires= or After= on the stack: a stack that is
# down is one of the things the ping reports, and a unit that waited on it
# would fail as a dependency and send nothing. On the hour's fives, clear of
# the standby sync's :07, :22, :37 and :52.
# Persistent=false: a missed run is simply the next one, which the check's grace
# time already allows for.
if [[ -n "${HEARTBEAT_URL:-}" ]]; then
  cat >/etc/systemd/system/gateway-heartbeat.service <<HEARTBEAT
[Unit]
Description=Tell HEARTBEAT_URL whether this gateway is healthy
Wants=network-online.target
After=network-online.target
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/heartbeat.sh
${CLEARCOUNT}
# Every probe and the ping are bounded inside the script, at about two minutes
# together, so this is reached only by something wedged.
TimeoutStartSec=3min
HEARTBEAT

  cat >/etc/systemd/system/gateway-heartbeat.timer <<HEARTBEATTIMER
[Unit]
Description=Five-minute heartbeat to HEARTBEAT_URL

[Timer]
OnCalendar=*:0/5 ${TZ}
Persistent=false

[Install]
WantedBy=timers.target
HEARTBEATTIMER

  systemctl daemon-reload
  systemctl enable --now gateway-heartbeat.timer
  HEARTBEAT="gateway-heartbeat.timer               every 5 minutes to HEARTBEAT_URL: healthy, or what is wrong"
else
  # A timer left pinging a check the operator has since deleted fails every
  # five minutes for a reason that is nowhere in the configuration.
  systemctl disable --now gateway-heartbeat.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/gateway-heartbeat.{service,timer}
  systemctl daemon-reload
  HEARTBEAT="heartbeat not configured              set HEARTBEAT_URL: a Pi that is off, or offline, tells nobody (docs/01-install.md)"
fi

# Wake on request, guarded on PROXMOX_HOST and PROXMOX_MAC (docs/08-proxmox.md
# §14). gw-waker's page writes the time to its request file when a guest's
# route fails, at most once in 10 seconds, and this path unit starts
# scripts/wake.sh, which sends the host its magic packet only while the host
# does not answer. A page asked for again while the service runs is one start,
# not two. The service has no limit on its starts: once the unit a path starts
# reaches its limit, systemd stops the path until the next boot or make reload
# (path.c at v257). No alert and no push monitor: a host that does not wake
# tells whoever asked, and Uptime Kuma watches the waker.
if [[ -n "${PROXMOX_HOST:-}" && -n "${PROXMOX_MAC:-}" ]]; then
  cat >/etc/systemd/system/gateway-wake.service <<WAKE
[Unit]
Description=Wake the Proxmox host for a page that asked one of its guests
StartLimitIntervalSec=0

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/wake.sh
TimeoutStartSec=30s
${SANDBOX}
WAKE

  cat >/etc/systemd/system/gateway-wake.path <<WAKEPATH
[Unit]
Description=Watch gw-waker's request to wake the Proxmox host

[Path]
PathModified=/var/lib/gateway-wake/request

[Install]
WantedBy=paths.target
WAKEPATH

  chmod 0644 /etc/systemd/system/gateway-wake.path
  systemctl daemon-reload
  systemctl enable --now gateway-wake.path
  WAKE="gateway-wake.path                     the Proxmox host's magic packet when a page asks a guest it holds"
else
  systemctl disable --now gateway-wake.path >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/gateway-wake.{service,path}
  systemctl daemon-reload
  unset_vars=()
  [[ -n "${PROXMOX_HOST:-}" ]] || unset_vars+=(PROXMOX_HOST)
  [[ -n "${PROXMOX_MAC:-}" ]] || unset_vars+=(PROXMOX_MAC)
  WAKE="wake on request not configured        set ${unset_vars[0]}${unset_vars[1]:+ and ${unset_vars[1]}} (docs/08-proxmox.md §14)"
  # Only the quiet hours put the host to sleep, and only their setup on the
  # host arms its Wake-on-LAN, so without them there is nothing to wake.
  if [[ -n "${PROXMOX_HOST:-}" && -z "${PROXMOX_QUIET_HOURS:-}" ]]; then
    WAKE="wake on request not needed            the Proxmox host never sleeps: PROXMOX_QUIET_HOURS is empty (docs/08-proxmox.md §14)"
  fi
fi

# The WireGuard geoblock's list, guarded on GEO_ALLOW (docs/03-security.md).
# Every load of the ruleset declares geo_allow as every address again: a boot,
# an nftables restart, the try-restart Debian's package runs on each upgrade,
# a reload. So gateway-geo-restore.service puts the last list back after each:
# nftables.service wants it, so each start of that unit starts it too, and
# RemainAfterExit= keeps it active, without which ReloadPropagatedFrom= would
# pass it by. Being active, it is restarted only through PartOf=. No
# OnFailure= there: a list it cannot put back leaves every country admitted,
# which make smoke fails.
# The fetch is weekly although DB-IP publishes monthly: a week that finds the
# month's list loaded downloads nothing and still reports to Uptime Kuma, so a
# timer that stopped is missed within eight days. Mondays at 04:40, clear of
# the backup, its push and the drill. Persistent=true fetches a week missed
# while the Pi was off at the next boot. It runs once now, because until a
# list loads the geoblock admits every country.
if [[ -n "${GEO_ALLOW:-}" ]]; then
  cat >/etc/systemd/system/gateway-geo-restore.service <<GEORESTORE
[Unit]
Description=Put GEO_ALLOW's countries back in the WireGuard geoblock after each ruleset load
After=nftables.service
PartOf=nftables.service
ReloadPropagatedFrom=nftables.service

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/geo-allow.sh --cached
ExecReload=${ROOT}/scripts/geo-allow.sh --cached
# A load takes seconds. A GEO_ALLOW changed since reads the kept download
# whole, and another run may hold the lock for five minutes.
TimeoutStartSec=10min

[Install]
WantedBy=nftables.service
GEORESTORE

  cat >/etc/systemd/system/gateway-geo.service <<GEO
[Unit]
Description=Fetch DB-IP's country list and load GEO_ALLOW's countries into the WireGuard geoblock
Wants=network-online.target
After=network-online.target nftables.service gateway-geo-restore.service
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/geo-allow.sh
${CLEARCOUNT}
${KUMAPUSH}
# Two downloads of five minutes at most, the build, and five more for the lock.
TimeoutStartSec=20min
GEO

  cat >/etc/systemd/system/gateway-geo.timer <<GEOTIMER
[Unit]
Description=Weekly refresh of the WireGuard geoblock's country list

[Timer]
OnCalendar=Mon *-*-* 04:40:00 ${TZ}
Persistent=true
RandomizedDelaySec=30m

[Install]
WantedBy=timers.target
GEOTIMER

  systemctl daemon-reload
  systemctl enable --now gateway-geo-restore.service
  systemctl enable --now gateway-geo.timer
  # Without geo.nft loaded there is no set to fill, and a first run would
  # alert on the make dmz still to come rather than on anything broken.
  if ! nft -t list set inet gateway geo_allow >/dev/null 2>&1; then
    GEO="gateway-geo.timer                     weekly, for ${GEO_ALLOW}, from the first make dmz, which loads geo.nft"
  elif systemctl start gateway-geo.service; then
    GEO="gateway-geo.timer                     weekly, Mondays at 04:40, for ${GEO_ALLOW}, and restored after every ruleset load"
  else
    GEO="gateway-geo.timer                     its first run FAILED, so every country may reach WireGuard: journalctl -u gateway-geo"
  fi
else
  # A list left loading at every boot would keep refusing countries .env no
  # longer names, until make dmz removed the set it loads into.
  systemctl disable --now gateway-geo.timer gateway-geo-restore.service >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/gateway-geo.{service,timer} /etc/systemd/system/gateway-geo-restore.service
  systemctl daemon-reload
  GEO="geoblock not configured               GEO_ALLOW is empty: WireGuard's port takes a handshake from any country"
fi

# The weekly reboot, guarded on WEEKLY_REBOOT (docs/decisions.md, The Pi
# reboots once a week, after the router). scripts/weekly-reboot.sh waits up to
# 30 minutes for what holds it, then hands DNS_VIP to the standby and reboots,
# so its bound is above that. It runs no container, so it carries the sandbox,
# with keepalived's directory left writable for the handover's flag. logind
# lets root reboot by its user ID, whatever its capabilities (bus-polkit.c at
# systemd v257). OnFailure= reports a reboot systemd refused. A week held fails
# nothing, since make smoke reports a Pi that goes without its reboot. The
# shutdown it starts may stop it before it exits, and a oneshot ended by
# SIGTERM has otherwise failed. No push monitor: a run that succeeds is a Pi
# going down. Persistent=false: a reboot missed while the Pi was off is not
# owed, and a catch-up at boot would reboot a Pi that has just booted.
if [[ -n "${WEEKLY_REBOOT}" ]]; then
  cat >/etc/systemd/system/gateway-reboot.service <<REBOOT
[Unit]
Description=Reboot the gateway for the week, once nothing holds it
${ONFAILURE}

[Service]
Type=oneshot
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/weekly-reboot.sh
${CLEARCOUNT}
TimeoutStartSec=40min
SuccessExitStatus=SIGTERM
${SANDBOX}
ReadWritePaths=-/etc/keepalived
REBOOT

  cat >/etc/systemd/system/gateway-reboot.timer <<REBOOTTIMER
[Unit]
Description=Weekly gateway reboot

[Timer]
OnCalendar=${WEEKLY_REBOOT} ${TZ}
Persistent=false

[Install]
WantedBy=timers.target
REBOOTTIMER

  systemctl daemon-reload
  systemctl enable --now gateway-reboot.timer
  REBOOT="gateway-reboot.timer                  weekly, ${WEEKLY_REBOOT}, once nothing holds it, DNS_VIP handed over first"
else
  systemctl disable --now gateway-reboot.timer >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/gateway-reboot.{service,timer}
  systemctl daemon-reload
  REBOOT="weekly reboot off                     WEEKLY_REBOOT is empty"
fi

# The handler is a template so each failing unit gets its own instance. A single
# shared handler named by several units makes systemd drop every MONITOR_*
# variable, it cannot say which unit it is reporting on, which systemd's own
# documentation calls out and prescribes this exact pattern for.
if [[ -n "${ALERT_URL:-}" ]]; then
  cat >/etc/systemd/system/gateway-alert@.service <<ALERT
[Unit]
Description=Report that %i failed
# No Requires= on the stack: the most common thing this has to report is that
# the stack is broken, and an alert that depends on its own subject cannot
# report on it.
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
  chmod 0644 /etc/systemd/system/gateway-alert@.service
else
  rm -f /etc/systemd/system/gateway-alert@.service
fi
chmod 0644 /etc/systemd/system/gateway-*.service /etc/systemd/system/gateway-*.timer
systemctl daemon-reload

if logrotate -d /etc/logrotate.d/gateway-traefik >/dev/null 2>&1; then
  echo "logrotate configuration parses."
else
  echo "WARNING: logrotate rejected the generated configuration." >&2
fi

cat <<SUMMARY

Installed:
  /etc/logrotate.d/gateway-traefik      daily, 7 generations
  gateway-smoke.timer                   daily at 07:30, --strict
  gateway-health.timer                  every 5 minutes: disks, memory, PIDs, temperature (HEALTH_*)
  gateway-recursion.timer               every 5 minutes: Unbound's recursion of a name no cache holds
  gateway-log-prune.timer               archive kept ${LOG_RETENTION_DAYS} days
  gateway-crowdsec-summary.timer        every 2 minutes, for the admin dashboard's Security group
  gateway-hardware-summary.timer        every 2 minutes, for the admin dashboard's Hardware group
  gateway-crowdsec-hub.timer            daily at 05:15: CrowdSec's hub items, Central API, console options and allowlist
  gateway-updates-summary.timer         every 6 hours, for the admin dashboard's Updates group
  gateway-backup.timer                  nightly at 03:00
  gateway-restore-drill.timer           weekly, Sundays at 04:00
  ${OFFBOX}
  ${STANDBY_SYNC}
  ${HEARTBEAT}
  ${WAKE}
  ${GEO}
  ${REBOOT}

Archive:  ${ARCHIVE}
Backups:  ${BACKUP_DEST}
Schedules:  systemctl list-timers 'gateway-*'
Times:      in ${TZ}, named in each timer, and list-timers shows them in this host's zone
Failures:   systemctl list-units --failed 'gateway-*'
SUMMARY
