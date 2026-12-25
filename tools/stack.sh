#!/usr/bin/env bash
# A host's stacks under Podman, for its Makefile and setup.sh: the units
# tools/quadlet.py renders from compose.yaml and .env, run by systemd.
#
#   tools/stack.sh <dir> install            render the units and put them in place
#   tools/stack.sh <dir> up [service...]    the units brought up to date, then the
#                                           target started, or only the services
#                                           named and those they depend on, every
#                                           running unit of them that changed, or
#                                           started before Podman's settings, a
#                                           secret file it binds or a render it
#                                           reads did, or whose container has
#                                           another AppArmor label than
#                                           Podman's, restarted, and each
#                                           waited for until it is healthy, as
#                                           docker compose up -d --wait did, what
#                                           it still waits for said every
#                                           30 seconds. A unit that restarts
#                                           twice is given up, with those that
#                                           wait for it, and the rest waited
#                                           for until nothing comes up for
#                                           10 minutes or an hour passes. Each
#                                           that is not up is then named, with
#                                           the last lines of what it has
#                                           logged. A service whose new image
#                                           is not here and cannot be pulled
#                                           stays as it is, or out where it is
#                                           new, and so does each container
#                                           STACK_WITHOUT names, in this run and
#                                           each after it that does not set it. One
#                                           that STACK_KEEP names keeps the unit it
#                                           has. It exits 3 where any is not up or
#                                           not moved, and all else is
#   tools/stack.sh <dir> moving             each container in place that the next
#                                           up gives another image, a line each,
#                                           changing nothing
#   tools/stack.sh <dir> check              name what an up would change: each unit
#                                           not in place, not as the stacks and
#                                           .env give it, or no longer theirs, each
#                                           environment that differs, by its name
#                                           alone, and each running unit up would
#                                           restart. It changes nothing, and exits
#                                           1 where there is any
#   tools/stack.sh <dir> settled            in a boot's first half hour, waits
#                                           until every service is up or has had
#                                           its time, 15 minutes at most. Always 0
#   tools/stack.sh <dir> down [service...]  stop the target, or the services named
#   tools/stack.sh <dir> restart [service...]
#   tools/stack.sh <dir> ps                 each unit's state and its container's
#   tools/stack.sh <dir> logs [service [journalctl options]]
#                                           every container's log followed, or one
#                                           service's from every container its unit
#                                           has run, the last 100 lines unless the
#                                           options say otherwise
#   tools/stack.sh <dir> exec [-u user] <service> <command...>
#   tools/stack.sh <dir> run <service> [command...]
#                                           the service once, as docker compose
#                                           run --rm ran it, removed when it ends
#   tools/stack.sh <dir> pull [profile...]  every image the enabled services pull, or
#                                           those of the profiles named
#   tools/stack.sh <dir> prune              removes the images earlier pins named
#   tools/stack.sh <dir> podman <args...>   podman itself, as the stacks run it:
#                                           root's, or the service account's
#
# A service is named as the stacks name it, traefik, or as its container is,
# gw-traefik. <dir> is a host's directory, whose scripts/lib.sh says how its
# stacks run: as root, or rootless as its service account (tools/podman.sh).
# Root runs everything here, and sudo is asked for when the caller is not.
set -euo pipefail

TOOLS="$(cd "$(dirname "$0")" && pwd)"
usage() { sed -n '2,/^# A service is named/p' "${TOOLS}/stack.sh" | sed '$d' | sed 's/^# \{0,1\}//' >&2; exit 2; }
[[ $# -ge 2 ]] || usage
ROOT="$(cd "$1" 2>/dev/null && pwd)" || { echo "No such directory: $1" >&2; exit 2; }
cmd="$2"
shift 2
if [[ $EUID -ne 0 ]]; then
  exec sudo "${TOOLS}/stack.sh" "${ROOT}" "${cmd}" "$@"
fi
# shellcheck source=/dev/null
source "${ROOT}/scripts/lib.sh"
cd "${ROOT}"

# One install at a time, up's among them: a render made before a slow pull would
# else take the place of the units a later run has put there. tools/podman.sh's
# pm closes the file in what it runs, so nothing Podman leaves running holds the
# lock. up lets it go once its starts are queued, as its wait can last an hour.
if [[ "${cmd}" == @(install|up) ]]; then
  exec 9>"/run/selfhost-${STACK_PROJECT}.lock"
  flock -n 9 || { echo "Another up or install of ${STACK_PROJECT}'s runs, so this one waits for it." >&2; flock 9; }
fi

# The render's folder, with every environment file in it, goes on each way out:
# Ctrl-C while up waits minutes for a pull among them.
STACK_SCRATCH=""
trap '[[ -z "${STACK_SCRATCH}" ]] || rm -rf -- "${STACK_SCRATCH}"' EXIT

case "${cmd}" in
  install)
    stack_install || exit 1
    echo "${STACK_PROJECT}'s units are in $(stack_unit_dir)."
    ;;
  up)
    # shellcheck disable=SC2034  # read by stack_install
    STACK_ASKED=("$@")
    stack_install || exit 1
    # One named that was left out just now has no unit to start or wait for.
    want=() here=()
    for s in "$@"; do
      if u="$(stack_container "${s}" 2>/dev/null)"; then
        here+=("${u}")
      else
        for h in "${STACK_HELD[@]}"; do [[ "${h}" != "${s}" && "${h#*-}" != "${s}" ]] || u="${h}"; done
        [[ -n "${u}" ]] || { stack_container "${s}" || exit 1; }
      fi
      want+=("${u}")
    done
    # A one-shot that has run, config-render, runs again first, as each up of
    # Compose's ran it: its unit stays active once it has finished, and a
    # start alone would leave its output as it was. Those the services named
    # want, or every one.
    again=()
    while IFS= read -r u; do
      grep -qx 'Type=oneshot' "$(stack_unit_dir)/${u}.container" || continue
      if (( $# )); then
        asked=0
        for w in "${here[@]}"; do
          grep -qx "Wants=${u}.service" "$(stack_unit_dir)/${w}.container" && asked=1
        done
        [[ " ${want[*]} " == *" ${u} "* ]] && asked=1
        (( asked )) || continue
      fi
      [[ "$(pm_ctl is-active "${u}.service" 2>/dev/null)" == active ]] && again+=("${u}")
    done < <(stack_services)
    if (( ${#again[@]} )) && ! stack_restart "${again[@]}"; then
      for u in "${again[@]}"; do
        [[ "$(pm_ctl is-active "${u}.service" 2>/dev/null)" == active ]] || stack_tell "${u}" "failed when it ran again"
      done
      exit 1
    fi
    restart=()
    while IFS= read -r u; do
      [[ -n "${u}" ]] || continue
      (( $# == 0 )) || [[ " ${want[*]} ${STACK_CHANGED[*]} " == *" ${u} "* ]] || continue
      [[ " ${restart[*]} ${again[*]} " == *" ${u} "* ]] && continue
      # A start queued for a unit that is still starting joins that start,
      # and would leave the container of its old definition running.
      case "$(pm_ctl is-active "${u}.service" 2>/dev/null)" in active | activating) restart+=("${u}") ;; esac
    done < <(printf '%s\n' "${STACK_CHANGED[@]}"; stack_stale)
    # The starts and restarts are queued, and stack_wait waits for them,
    # saying what it waits for: systemctl's own wait never ends while a unit
    # that never turns healthy is restarted, and on a first start it takes
    # minutes of health checks.
    # shellcheck disable=SC2034  # read by tools/podman.sh's waits
    STACK_SINCE=${SECONDS}
    (( $# && ${#here[@]} == 0 )) || stack_queue start "${here[@]}"
    if (( ${#restart[@]} )); then
      echo "Restarting what changed: ${restart[*]}"
      stack_queue restart "${restart[@]}"
    fi
    exec 9>&-
    rc=0
    (( $# && ${#here[@]} == 0 )) || stack_wait 3600 "${here[@]}" || rc=3
    held=() barred=() kept=()
    for u in "${STACK_HELD[@]}"; do
      (( $# == 0 )) || [[ " ${want[*]} " == *" ${u} "* ]] || continue
      if [[ " ${STACK_BARRED[*]} " == *" ${u} "* ]]; then
        barred+=("${u}")
      elif [[ " ${STACK_KEPT[*]} " == *" ${u} "* ]]; then
        kept+=("${u}")
      else
        held+=("${u}")
      fi
    done
    if (( ${#barred[@]} )); then
      echo "Not started, or left as it was, as what comes before its start failed above: ${barred[*]}. make up tries that again." >&2
      rc=3
    fi
    if (( ${#kept[@]} )); then
      echo "Left on the image it has, as what comes before its move failed above: ${kept[*]}. make up tries that again." >&2
      rc=3
    fi
    if (( ${#held[@]} )); then
      echo "Not started, or left as it was, for want of its image: ${held[*]}. The next up tries each pull again, and make build builds one made here." >&2
      rc=3
    fi
    # With no unit in place there is no stack for the caller to go on with.
    (( rc == 0 || $# || $(stack_services | wc -l) )) || rc=1
    exit "${rc}"
    ;;
  check)
    # shellcheck source=in-force.sh
    source "${TOOLS}/in-force.sh"
    rendered="$(mktemp -d)"
    trap 'rm -rf "${rendered:?}"' EXIT
    stack_render "${rendered}" >/dev/null
    units="$(stack_unit_dir)" rc=0
    for f in "${rendered}"/*.container; do
      u="$(basename "${f}" .container)"
      same_file "${f}" "${units}/${u}.container" || rc=1
      env="${STACK_ENV_DIR}/${u}.env"
      [[ -e "${rendered}/env/${u}.env" || -e "${env}" ]] || continue
      cmp -s "${rendered}/env/${u}.env" "${env}" || { echo "${env} is not as .env gives it."; rc=1; }
    done
    for f in "${units}"/*.container; do
      [[ ! -e "${f}" || -e "${rendered}/${f##*/}" ]] || { echo "${f} is of a service the stacks no longer run."; rc=1; }
    done
    while IFS= read -r u; do
      echo "${u} would restart, as something it runs from has changed since it started."
      rc=1
    done < <(stack_stale)
    ((rc)) || echo "every unit, its environment and what it runs are as .env and this checkout give them"
    exit "${rc}"
    ;;
  moving) stack_moving ;;
  down) stack_down "$@" ;;
  restart) stack_restart "$@" ;;
  ps) stack_ps ;;
  logs)
    if (( $# == 0 )); then
      matches=()
      while IFS= read -r c; do matches+=("CONTAINER_NAME=${c}"); done < <(stack_services)
      (( ${#matches[@]} )) || { echo "No unit of ${STACK_PROJECT}'s is installed." >&2; exit 1; }
      exec journalctl -f -n 100 -o short-iso "${matches[@]}"
    fi
    svc="$1"
    shift
    (( $# )) || set -- -n 100
    exec journalctl -o short-iso "CONTAINER_NAME=$(stack_container "${svc}")" "$@"
    ;;
  exec)
    flags=(-i)
    [[ -t 0 && -t 1 ]] && flags=(-it)
    if [[ "${1:-}" == -u ]]; then
      flags+=(-u "${2:?-u needs a user}")
      shift 2
    fi
    [[ $# -ge 2 ]] || usage
    svc="$1"
    shift
    pm exec "${flags[@]}" "$(stack_container "${svc}")" "$@"
    ;;
  run)
    [[ $# -ge 1 ]] || usage
    svc="$1"
    shift
    stack_run "${svc}" "$@"
    ;;
  pull) stack_pull "$@" ;;
  prune) stack_prune ;;
  settled)
    up_for="$(cut -d. -f1 /proc/uptime)"
    (( up_for > 1800 )) || stack_wait 900 >/dev/null 2>&1 || true
    ;;
  podman)
    [[ $# -ge 1 ]] || usage
    pm "$@"
    ;;
  *) usage ;;
esac
