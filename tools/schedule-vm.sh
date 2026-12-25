# shellcheck shell=bash
# What a VM's scripts/schedule.sh writes its units with. Sourced, never
# executed, once the caller has sourced its lib.sh. The caller begins with
# schedule_begin and ends with schedule_end, and every unit's name, time and
# script stand in its own file, where tools/estate.py reads them.
#
#   schedule_begin ALERT-SCRIPT     reads .env and writes the failure handler
#   service NAME TIMEOUT EXEC DESCRIPTION [LINE...]
#   timer NAME DESCRIPTION LINE...  and has schedule_end enable it
#   retire NAME                     removes a timer this .env has no use for
#   clears_alert                    prints the LINE of a unit alert.sh holds
#   health_timer VM                 the resources check, every five minutes
#   offbox_timers PUSH-SCRIPT PUSH-TIME READ-TIME
#   schedule_end [WHOSE]
#
# Each runs as root and stops the caller, through set -e, on what fails.

units=/etc/systemd/system
timers=()

# Reads .env, refuses a TZ no timer could name, and writes the unit that every
# other names in OnFailure=, <project>-alert@.service, or removes it while
# ALERT_URL is unset. Sets SANDBOX, the directives a unit that runs no
# container takes as a LINE (unit-sandbox.conf).
schedule_begin() {
  local handler="${units}/${STACK_PROJECT:?}-alert@.service"
  require_root
  load_env "${ROOT}/.env"
  # Every OnCalendar= names TZ's zone, so each time is TZ's whatever zone the
  # VM was installed with: nothing here sets the host's own. systemd refuses
  # a timer whose zone it cannot read, so one is refused here, before any
  # unit.
  systemd-analyze calendar "daily ${TZ:?TZ must be set in .env}" >/dev/null 2>&1 ||
    { echo "TZ=${TZ} in .env is not a zone systemd reads, and every timer names it: pick one from timedatectl list-timezones" >&2; exit 1; }
  SANDBOX="$(sed '/^#/d;/^$/d' "${STACK_TOOLS}/unit-sandbox.conf")"
  on_failure=""
  if [[ -z "${ALERT_URL:-}" ]]; then
    rm -f "${handler}"
    return 0
  fi
  on_failure="OnFailure=${STACK_PROJECT}-alert@%n.service"
  install -T -m 0644 /dev/stdin "${handler}" <<UNIT
[Unit]
Description=Report the failure of %i
Wants=network-online.target
After=network-online.target
# The handler is the one unit whose own start limit could silence this path.
StartLimitIntervalSec=0

[Service]
Type=oneshot
TimeoutStartSec=2min
ExecStart=${1:?} %i
${SANDBOX}
UNIT
}

# One oneshot service. Each LINE is a directive, or several: those the [Unit]
# section holds go there, the rest under [Service]. Each unit is installed
# 0644, as root runs what it names: written by a redirection, it would take
# the caller's umask, or keep an earlier file's mode.
#
# Type=oneshot has no start timeout by default, so a wedged container or a
# hung copy would sit in 'activating' forever and never reach 'failed', and
# so never alert. TIMEOUT bounds the run, from the unit's start. The job's
# own bound runs from its queueing, through any wait for what After= names
# (systemd.unit(5)): TIMEOUT and fifteen minutes, which systemd adds up,
# unless a LINE gives JobTimeoutSec=. A job that runs out ends 'timeout' and
# triggers OnFailure= (systemd 257, job.c).
service() {
  local name="$1" timeout="$2" exec="$3" description="$4" line unit="" rest=""
  local job="JobTimeoutSec=${timeout} 15min" failure="${on_failure}" settle=""
  shift 4
  for line in "$@"; do
    case "${line}" in
      After=*|Wants=*|Requires=*|StartLimit*=*) unit+="${line}"$'\n' ;;
      JobTimeoutSec=*) job="${line}" ;;
      OnFailure=*) failure="${line}" ;;
      *) rest+="${line}"$'\n' ;;
    esac
  done
  # A run missed while the VM was off starts with the boot, ahead of the stack
  # it dumps or judges, so these two wait for it.
  case "${name}" in
    *-backup | *-smoke) settle="ExecStartPre=-${STACK_TOOLS}/stack.sh ${ROOT} settled"$'\n' ;;
  esac
  install -T -m 0644 /dev/stdin "${units}/${name}.service" <<UNIT
[Unit]
Description=${description}
${unit}${job}
${failure}

[Service]
Type=oneshot
TimeoutStartSec=${timeout}
WorkingDirectory=${ROOT}
${settle}ExecStart=${exec}
${rest}
UNIT
}

timer() {
  local name="$1" description="$2"
  shift 2
  {
    printf '[Unit]\nDescription=%s\n\n[Timer]\n' "${description}"
    printf '%s\n' "$@"
    printf '\n[Install]\nWantedBy=timers.target\n'
  } | install -T -m 0644 /dev/stdin "${units}/${name}.timer"
  timers+=("${name}")
}

# A timer that is off for this .env: stopped, disabled and removed with its
# service, so none keeps firing on a setting that is gone, and failing every
# night for a reason that is nowhere in the configuration.
retire() {
  systemctl disable --now "$1.timer" >/dev/null 2>&1 || true
  rm -f "${units}/$1.timer" "${units}/$1.service"
}

# The line a unit alert.sh holds the first failure of takes, so that a
# success clears the count alert.sh keeps.
clears_alert() {
  local kept="${STACK_PROJECT}-alert/%n"
  echo "ExecStartPost=-/bin/rm -f /var/lib/${kept}.failures /var/lib/${kept}.sent /run/${kept}.failures /run/${kept}.sent"
}

# Resources every five minutes, by host-health.sh: each filesystem's space and
# inodes and the memory available, against .env's HEALTH_* thresholds.
# alert.sh holds its first failure and reports the second, then hourly, so a
# moment's spike pages nobody. A success clears the count. It needs neither
# Podman nor the network.
health_timer() {
  local vm="${1:?}"
  service "${STACK_PROJECT}-health" 2min "${STACK_TOOLS}/host-health.sh ${ROOT}" \
    "Check ${vm}'s disks and memory against their thresholds" JobTimeoutSec=2min "$(clears_alert)"
  timer "${STACK_PROJECT}-health" "Every five minutes, ${vm}'s disks and memory" \
    "OnBootSec=5min" "OnUnitActiveSec=5min" "AccuracySec=30s"
}

# The off-box copy, its own unit rather than a step at the end of backup.sh:
# the header of backup-push.sh says why. It needs the network, not Podman.
# After= orders it behind the backup only while both are queued at once: after
# a night the VM was off, each catch-up draws its own delay. Bounded by a home
# upstream rather than anything on the VM, so its bound is generous, and
# still finite. A failed copy is tried again 10 minutes on, four tries at
# most, and alerts after the last alone: the router's Sunday reboot or the
# Pi's can cut one short (docs/decisions.md, Off-box copies tried again).
#
# Read back on the days READ-TIME names by offbox-verify.sh, which reads every
# byte of the newest copy and checks it against its marker: what the push
# checked as it uploaded, asked again weeks later.
#
# Both only with BACKUP_OFFBOX_REMOTE and BACKUP_AGE_RECIPIENT set.
offbox_timers() {
  local push="$1" push_at="$2" read_at="$3" p="${STACK_PROJECT}"
  if [[ -z "${BACKUP_OFFBOX_REMOTE:-}" || -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
    retire "${p}-backup-push"
    retire "${p}-offbox-verify"
    if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
      echo "note: BACKUP_OFFBOX_REMOTE is set and BACKUP_AGE_RECIPIENT is not, so no off-box copy"
      echo "      is installed: backup-push.sh sends nothing off the VM in the clear."
    else
      echo "note: no off-box copy. The archives stay on the Proxmox host, and outlive nothing that"
      echo "      takes it. BACKUP_OFFBOX_REMOTE adds one (the estate's docs/backups.md)."
    fi
    return 0
  fi
  service "${p}-backup-push" 2h "${push}" "Copy each new ${p} backup off the VM, encrypted" \
    "Wants=network-online.target" "After=network-online.target ${p}-backup.service" \
    "StartLimitIntervalSec=3h" "StartLimitBurst=4" \
    "Restart=on-failure" "RestartSec=10min" "RestartMode=direct" "$(clears_alert)" "${SANDBOX}"
  timer "${p}-backup-push" "Nightly off-box copy of the ${p} backup" \
    "${push_at}" "RandomizedDelaySec=20min" "Persistent=true"
  service "${p}-offbox-verify" 1h "${STACK_TOOLS}/offbox-verify.sh ${ROOT}" \
    "Read the newest off-box copy of the ${p} backup back" \
    "Wants=network-online.target" "After=network-online.target ${p}-backup-push.service" "${SANDBOX}"
  timer "${p}-offbox-verify" "Twice-monthly read-back of the ${p} backup's off-box copy" \
    "${read_at}" "RandomizedDelaySec=20min" "Persistent=true"
}

schedule_end() {
  local t
  systemctl daemon-reload
  for t in "${timers[@]}"; do
    systemctl enable --now "${t}.timer" >/dev/null
  done
  echo "Times are ${TZ}'s,${1:+ $1,} named in each timer. list-timers shows them in this host's zone:"
  systemctl list-timers "${STACK_PROJECT}-*" --no-pager
}
