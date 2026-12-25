#!/usr/bin/env bash
# Waits for another apt, before each call a script here makes of its own:
# sourced by them, never run. Debian's daily update runs just after a boot, a
# few minutes in which apt-get would give up at once.
#
#   wait_for_apt || exit 1    before each apt-get, its message on the terminal
#   apt_holder                the process that holds a lock, or nothing
#
# apt-get install then takes -o DPkg::Lock::Timeout=60 as well, for a lock
# taken since. That option does not cover the lock on the package lists, so
# apt-get update has the wait alone.
LOCK_WAIT=1800

# The process holding apt's or dpkg's lock, as "PID (name)", or nothing. apt
# and dpkg lock by fcntl, which /proc/locks lists by the file's inode.
apt_holder() {
  local f ino pid
  for f in /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock; do
    ino="$(stat -c %i "${f}" 2>/dev/null)" || continue
    pid="$(awk -v ino="${ino}" '$2 == "POSIX" { n = split($6, d, ":"); if (d[n] == ino && $5 > 0) { print $5; exit } }' /proc/locks 2>/dev/null)"
    [[ -n "${pid}" ]] || continue
    echo "${pid} ($(cat "/proc/${pid}/comm" 2>/dev/null || echo gone))"
    return 0
  done
  return 0
}

# Waits up to LOCK_WAIT seconds for another apt, as the daily update just
# after a boot runs, saying once what it waits on. One that has held the lock
# for over an hour, longer than the daily update takes, is not waited for.
wait_for_apt() {
  local who pid age cmd hours waited=0
  who="$(apt_holder)"
  [[ -n "${who}" ]] || return 0
  pid="${who%% *}"
  age="$(ps -o etimes= -p "${pid}" 2>/dev/null | tr -d ' ')"
  cmd="$(ps -o args= -p "${pid}" 2>/dev/null)"
  [[ -n "${cmd}" ]] && who="${pid} (${cmd})"
  if (( ${age:-0} > 3600 )); then
    hours=$((age / 3600))
    (( hours == 1 )) && hours="1 hour" || hours="${hours} hours"
    cat >&2 <<STUCK
Process ${who} has held apt's lock for ${hours}. The daily update
takes minutes, so this is an upgrade run by hand or one that is stuck, often
on a question with no terminal to answer it. Nothing was installed. See what
it is doing with:
  ps -o pid,stat,etime,args --ppid ${pid}
  sudo tail -n 30 /var/log/apt/term.log
Let it finish, or stop it with sudo kill ${pid} and finish what dpkg began
with sudo dpkg --configure -a. Then run this again.
STUCK
    return 1
  fi
  echo "Process ${who} holds apt's lock, as the daily update does just after a boot. Waiting for it to finish, for up to $((LOCK_WAIT / 60)) minutes."
  while [[ -n "${who}" ]]; do
    if (( waited >= LOCK_WAIT )); then
      echo "Process ${who} still holds apt's lock after $((LOCK_WAIT / 60)) minutes. See what it is doing with ps -fp ${who%% *}, then run this again." >&2
      return 1
    fi
    sleep 5
    waited=$((waited + 5))
    who="$(apt_holder)"
  done
  echo "apt's lock is free after ${waited} seconds."
}
