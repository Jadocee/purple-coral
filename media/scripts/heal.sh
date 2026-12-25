#!/usr/bin/env bash
# Rejoins gluetun's namespace members to the namespace gluetun actually has.
#
# A member joins gluetun's network namespace once, when it starts. Each
# member's unit Requires= gluetun's and is PartOf= it, so systemd restarts
# the members with gluetun, whether gluetun's unit was restarted or its
# container died and its Restart= brought it back. Even a podman restart
# outside systemd comes back that way: the unit sees its container stop,
# restarts, and the members follow (observed on Podman 5.4.2). Whatever
# else leaves a member in an old namespace, with no interfaces at all,
# fails closed, which is right, and stays broken until someone notices,
# which is not.
#
# Run every two minutes by media-heal.timer. It compares each member's
# namespace with gluetun's by inode, and restarts only the units whose
# member differs, and a member's unit systemd gave up on. A member no unit
# runs, one started by hand, fails the run by name, after the rest have
# rejoined.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
cd "${ROOT}"

gluetun_pid="$(pm inspect -f '{{if .State.Running}}{{.State.Pid}}{{end}}' media-gluetun 2>/dev/null || true)"
if [[ -z "${gluetun_pid}" || "${gluetun_pid}" == "0" ]]; then
  echo "media-gluetun is not running. Its members have no network, as intended."
  exit 0
fi
want="$(readlink "/proc/${gluetun_pid}/ns/net")"

# The members' units, by the namespace each unit names.
members=" "
while IFS= read -r unit; do
  grep -qx 'Network=media-gluetun.container' "$(stack_unit_dir)/${unit}.container" && members+="${unit} "
done < <(stack_services)

stale=()
orphans=()
mapfile -t running < <(pm ps -q --filter name='^media-')
while IFS=$'\t' read -r name mode pid; do
  [[ "${mode}" == container:* ]] || continue
  have="$(readlink "/proc/${pid}/ns/net" 2>/dev/null || true)"
  [[ "${have}" == "${want}" ]] && continue
  if [[ "${members}" != *" ${name} "* ]]; then
    echo "${name}: not in gluetun's current namespace, and no unit runs it"
    orphans+=("${name}")
    continue
  fi
  echo "${name}: not in gluetun's current namespace"
  stale+=("${name}")
done < <((( ${#running[@]} )) && pm inspect -f '{{.Name}}{{"\t"}}{{.HostConfig.NetworkMode}}{{"\t"}}{{.State.Pid}}' "${running[@]}")

# A unit systemd stopped restarting, its start limit spent while gluetun was
# down, stays failed with gluetun back. One stopped by hand is inactive, and
# left so.
for unit in ${members}; do
  [[ "$(pm_ctl is-failed "${unit}.service" 2>/dev/null)" == failed ]] || continue
  echo "${unit}: its unit failed, with gluetun running"
  pm_ctl reset-failed "${unit}.service"
  stale+=("${unit}")
done

# One whose start waited for gluetun while it could not come up is inactive
# too, and the journal's last word on its start is dependency.
for unit in ${members}; do
  [[ "$(pm_ctl is-active media-gluetun.service 2>/dev/null)" == active ]] || break
  [[ "$(pm_ctl is-active "${unit}.service" 2>/dev/null)" == inactive ]] || continue
  [[ "$(journalctl -b -q -n 1 -o cat --output-fields=JOB_RESULT _PID=1 UNIT="${unit}.service" 2>/dev/null)" == dependency ]] || continue
  echo "${unit}: its start ended while gluetun was down"
  stale+=("${unit}")
done

if (( ${#stale[@]} > 0 )); then
  echo "Restarting: ${stale[*]}"
  stack_restart "${stale[@]}"
fi
if (( ${#orphans[@]} > 0 )); then
  echo "Left with no network, as no unit runs them to restart: ${orphans[*]}. Remove them: podman rm -f ${orphans[*]}" >&2
  exit 1
fi
