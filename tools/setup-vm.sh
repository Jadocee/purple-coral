# shellcheck shell=bash
# The driver of a VM's scripts/setup.sh: its options, what several steps do
# alike, and the run itself, whose heading for each step progress.sh draws.
# Sourced, never executed, once the caller has sourced its lib.sh. Every step
# is the caller's own function step_<name>, so its file holds the install
# order and names each script the order runs. It sets
#   STEPS          every step's name, in order
#   WHAT           an associative array: what each does, in a line
#   RELOAD_STEPS   those a changed .env or checkout needs again, in order
#   LATE           those the timers and the first archive do not rest on
#   AGAIN          an associative array: what tries a late step again, where
#                  that is not make and its name
# and its last line is setup_run "$@".
#
# A step that fails stops the run, with two exceptions. A late one is named and
# passed over, as is stack where it exits 3, with all up but what it has named.
# So a fault in one app, or in a site that does not answer, never costs the VM
# its timers, nor its first archive but where a database that archive holds is
# down. The run exits 0 with every step done, 1 where a step stopped it, 2 for
# an option or a step it does not know, and 3 where it went on past any, which
# its last lines name with what tries each again.

# shellcheck source=progress.sh
source "$(dirname "${BASH_SOURCE[0]}")/progress.sh"

LATE=()
declare -A AGAIN=()

as_root() { sudo "$@"; }

# --- for the steps ------------------------------------------------------------
# preflight TOOL...: that each tool is here, that .env is, at mode 600, and
# that LAN_IF holds the address .env gives this VM. Loads .env.
preflight() {
  local tool missing=() host="VM_${STACK_PROJECT^^}_HOST"
  for tool in "$@"; do
    command -v "${tool}" >/dev/null || missing+=("${tool}")
  done
  if (( ${#missing[@]} )); then
    echo "Missing: ${missing[*]}. The packages step installs them: ./scripts/setup.sh --only packages" >&2
    return 1
  fi
  if [[ ! -f .env ]]; then
    cp .env.example .env
    chmod 600 .env
    echo "Created .env from .env.example. Fill it in, then run this again." >&2
    return 1
  fi
  chmod 600 .env
  load_env .env
  # A file that agrees with itself can still describe another network.
  # Matched in the shell, not by ip into grep -q: under pipefail, grep leaving
  # at its first match can cost ip a SIGPIPE, which would refuse a sound host.
  if [[ "$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null)" != *" ${!host}/"* ]]; then
    echo "${LAN_IF} does not hold ${!host} on this host:" >&2
    ip -4 -br addr >&2
    echo "The firewall filters LAN_IF, and Proxmox's admits only ${host}, so both must be this VM's." >&2
    return 1
  fi
  echo "Preflight passed: $(podman --version), ${LAN_IF} holds ${!host}."
}

# unless_in_force SCRIPT: runs it as root, but on a reload only where its
# --check finds something to do.
unless_in_force() {
  if [[ "${mode}" == reload ]] && as_root "$1" --check; then
    return 0
  fi
  as_root "$1"
}

# --- for a step that writes .env ----------------------------------------------
# A random value on stdout: hex, 32 digits. hex32, 64. N, that many letters
# and digits.
gen() {
  python3 -I - "$1" <<'GEN'
import secrets, string, sys
kind = sys.argv[1]
if kind == "hex":
    print(secrets.token_hex(16))
elif kind == "hex32":
    print(secrets.token_hex(32))
elif kind.isdigit():
    print("".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(int(kind))))
else:
    sys.exit(f"no generator for {kind!r}")
GEN
}
# KEY VALUE into .env and this process, and the caller's changed set. load_env
# exported the empty value, and the model a later step reads in this process,
# validate.sh's, takes its environment over .env, as Compose did.
put() {
  env_put .env "$1" "$2"
  export "$1=$2"
  # shellcheck disable=SC2034  # the calling step's own
  changed=1
}
# TEST PATH: whether an app has left state at the path, asked as root and
# answered in words, yes or no: sudo exits 1 when it cannot authenticate, as
# test does for a missing path, so no answer stops the step.
#   held="$(state '[ -e "$1" ]' "${file}")" || return 1
state() {
  local answer
  answer="$(as_root sh -c "if $1; then echo yes; else echo no; fi" sh "$2")" || true
  case "${answer}" in
    yes|no) echo "${answer}" ;;
    *) echo "sudo failed, so whether $2 holds state is unknown. Nothing was generated over it." >&2
       return 1 ;;
  esac
}

# --- the run ------------------------------------------------------------------
# With FROM_PI=1 the Pi's make proxmox-vm runs this. It is what to run again
# after a failure, it runs the smoke test next itself, and it reads the steps
# the run went on without from this file, for its own end.
SETUP_LEFT=.setup-left
missed=()

setup_again() {
  if [[ "$1" == stack ]]; then echo "./scripts/setup.sh --only stack"; else echo "${AGAIN[$1]:-make $1}"; fi
}
setup_missed() {
  local m
  for m in "${missed[@]}"; do printf '  %-10s  %s\n' "${m}" "$(setup_again "${m}")"; done
}
# The status of a command Ctrl-C or the session's end stopped. Under sudo
# only the command gets the signal, so the shell that ran it sees this alone.
setup_interrupted() { [[ "$1" =~ ^(129|130|131|143)$ ]]; }
# A command whose failure a step goes on past: its status is the caller's to
# judge, unless it was stopped so, which stops the run as it does elsewhere.
setup_try() {
  local rc=0
  "$@" || rc=$?
  ! setup_interrupted "${rc}" || exit "${rc}"
  return "${rc}"
}

# The step's own status is not the run's, where 3 is a run that went on.
setup_failed() {
  local rc=$? again="./scripts/setup.sh --from ${s}"
  [[ -z "${only}" ]] || again="./scripts/setup.sh --only ${s}"
  [[ "${mode}" != reload ]] || again+=" --reload"
  [[ "${FROM_PI:-}" != 1 ]] || again="make proxmox-vm VM=$(basename "${ROOT}"), on the Pi"
  progress_fail "stopped at ${s}"
  echo "Step '${s}' failed. Fix it, then: ${again}" >&2
  if (( ${#missed[@]} )); then
    echo "Before it, the run went on without these, and this tries each again:" >&2
    setup_missed >&2
  fi
  setup_interrupted "${rc}" || exit 1
}

# mode, only and s are not local: a step may read the first, as
# unless_in_force does, and the EXIT trap runs with this function already
# gone, and reads all three.
setup_run() {
  local from="" dry=false steps rc
  local -a run
  mode=all only=""
  while (( $# )); do
    case "$1" in
      --list) for s in "${STEPS[@]}"; do printf '  %-10s %s\n' "${s}" "${WHAT[${s}]}"; done; exit 0 ;;
      --from) from="${2:?--from needs a step}"; shift ;;
      --only) only="${2:?--only needs a step}"; shift ;;
      --dry-run) dry=true ;;
      --reload) mode=reload ;;
      *) echo "unknown option: $1 (see --list)" >&2; exit 2 ;;
    esac
    shift
  done

  if [[ $EUID -eq 0 ]]; then
    echo "Run this as the operator, not with sudo: .env must stay yours, and the" >&2
    echo "steps that need root ask for it themselves." >&2
    exit 1
  fi

  if [[ "${mode}" == reload ]]; then
    run=("${RELOAD_STEPS[@]}")
  else
    run=("${STEPS[@]}")
  fi
  # Each name is looked for in a here-string, not piped from printf: grep -q
  # leaving at its first match can cost printf a SIGPIPE, and under pipefail a
  # step that exists would then read as unknown, now and then.
  steps="$(printf '%s\n' "${run[@]}")"
  if [[ -n "${only}" ]]; then
    grep -qxF -- "${only}" <<<"${steps}" || { echo "No step '${only}' (see --list)." >&2; exit 2; }
    run=("${only}")
  elif [[ -n "${from}" ]]; then
    grep -qxF -- "${from}" <<<"${steps}" || { echo "No step '${from}' (see --list)." >&2; exit 2; }
    while [[ "${run[0]}" != "${from}" ]]; do run=("${run[@]:1}"); done
  fi

  ${dry} || rm -f "${SETUP_LEFT}"
  progress_start "${#run[@]}"
  for s in "${run[@]}"; do
    progress_step "${s}" "${WHAT[${s}]}"
    ${dry} && continue
    trap setup_failed EXIT
    # Called bare: as a condition, set -e would be off for the whole step, and
    # a command failing part-way through it would pass unnoticed. One the run
    # may go on without is called bare as well, in a shell of its own, which
    # is all it ends.
    if [[ -n "${only}" || " stack ${LATE[*]} " != *" ${s} "* ]]; then
      "step_${s}"
    else
      set +e
      (set -e; "step_${s}")
      rc=$?
      set -e
      if (( rc )); then
        ! setup_interrupted "${rc}" || exit "${rc}"
        [[ "${s}" != stack ]] || (( rc == 3 )) || exit "${rc}"
        missed+=("${s}")
        progress_miss
        if [[ "${s}" == stack ]]; then
          echo "Step 'stack' says above what is not in place, and the run goes on with the rest." >&2
        else
          echo "Step '${s}' failed, as it says above, and the run goes on without it." >&2
        fi
      fi
    fi
    trap - EXIT
  done
  if (( ${#missed[@]} )); then
    [[ "${FROM_PI:-}" != 1 ]] || setup_missed >"${SETUP_LEFT}"
    progress_end "done, but for ${#missed[@]} of its steps"
    echo "The rest is in place, the timers too. Each step that failed says why above, and" >&2
    echo "sudo make smoke fails until it passes. What tries it again:" >&2
    setup_missed >&2
    exit 3
  fi
  progress_end "done"
  [[ -n "${only}" || "${FROM_PI:-}" == 1 ]] || ${dry} ||
    echo "Next: sudo make smoke proves the result, and its daily timer runs it from now on."
}
