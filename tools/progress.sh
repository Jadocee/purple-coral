#!/usr/bin/env bash
# The progress bar each host's scripts/setup.sh draws: sourced by it, or by
# setup-vm.sh for a VM's, never run. The gateway's vm-install.sh sources it as
# well, for progress_keep_sudo alone. Each step's heading carries the run's
# progress, the step's number among those the run selected, a bar of the steps
# already done, the time since the run began and the step's name, with what it
# does on the line below. The run ends with the bar again, full when every step
# passed, short by each step the run went on without, or where it stopped. The
# bar line fits 80 columns, so the bars of a run line up one above the other.
#
# It prints whole lines and nothing else. No cursor moves and no scrolling
# region is set, so each step's own output, its prompts and the terminal's
# scrollback stay as they were, and a run killed part-way leaves the terminal
# as it found it. On a terminal the bar is block characters where the locale
# is UTF-8, and the heading bold unless NO_COLOR is set. Anywhere else, a log
# or a pipe, it is ASCII with no escape sequence.
#
# While the run lasts, sudo's login is kept fresh, so a step that outlasts
# sudo's grace of 15 minutes leaves the next step waiting at no prompt.
#
#   progress_start TOTAL        before the first step
#   progress_step NAME [TEXT]   as each step begins
#   progress_miss               the step failed, and the run goes on without it
#   progress_end TEXT           the run ends with this step done
#   progress_fail TEXT          the run ends with this step not done

PROGRESS_TOTAL=0
PROGRESS_STEP=0
PROGRESS_MISSED=0
PROGRESS_SINCE=0
PROGRESS_BOLD=""
PROGRESS_PLAIN=""
PROGRESS_FULL="#"
PROGRESS_EMPTY="."

# Each minute, sudo -n -v renews a login sudo or sudo-rs already holds. It
# asks for nothing: with none held, it fails quietly and the next sudo asks as
# before. It stops within a minute of the run that started it.
progress_keep_sudo() {
  [[ ${EUID} -ne 0 ]] && command -v sudo >/dev/null || return 0
  (
    while sleep 60; do
      kill -0 "$$" 2>/dev/null || exit 0
      sudo -n -v
    done
  ) </dev/null >/dev/null 2>&1 &
}

progress_start() {
  progress_keep_sudo
  PROGRESS_TOTAL="$1" PROGRESS_STEP=0 PROGRESS_MISSED=0 PROGRESS_SINCE="${SECONDS}"
  PROGRESS_BOLD="" PROGRESS_PLAIN="" PROGRESS_FULL="#" PROGRESS_EMPTY="."
  [[ -t 1 && "${TERM:-dumb}" != dumb ]] || return 0
  if [[ -z "${NO_COLOR:-}" ]]; then
    PROGRESS_BOLD=$'\033[1m' PROGRESS_PLAIN=$'\033[0m'
  fi
  case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *[Uu][Tt][Ff]-8* | *[Uu][Tt][Ff]8*) PROGRESS_FULL="█" PROGRESS_EMPTY="░" ;;
  esac
  return 0
}

# One heading, with $1 of the run's steps behind it, less those it went on
# without:
#   ==> [ 3/14] ███░░░░░░░░░░░░░░░░░  14%  0:41  validate
progress_line() {
  local finished=$(( $1 - PROGRESS_MISSED )) text="$2" width=20 filled=0 pct=0 bar="" i t
  if (( PROGRESS_TOTAL > 0 )); then
    filled=$(( finished * width / PROGRESS_TOTAL ))
    pct=$(( finished * 100 / PROGRESS_TOTAL ))
  fi
  for (( i = 0; i < width; i++ )); do
    if (( i < filled )); then bar+="${PROGRESS_FULL}"; else bar+="${PROGRESS_EMPTY}"; fi
  done
  t=$(( SECONDS - PROGRESS_SINCE ))
  printf '\n%s==> [%*d/%d] %s %3d%%  %d:%02d  %s%s\n' "${PROGRESS_BOLD}" \
    "${#PROGRESS_TOTAL}" "${PROGRESS_STEP}" "${PROGRESS_TOTAL}" "${bar}" "${pct}" \
    $(( t / 60 )) $(( t % 60 )) "${text}" "${PROGRESS_PLAIN}"
}

progress_step() {
  PROGRESS_STEP=$(( PROGRESS_STEP + 1 ))
  progress_line $(( PROGRESS_STEP - 1 )) "$1"
  [[ -z "${2:-}" ]] || printf '    %s\n' "$2"
}

progress_miss() { PROGRESS_MISSED=$(( PROGRESS_MISSED + 1 )); }

progress_end() { progress_line "${PROGRESS_STEP}" "$1"; }

progress_fail() { progress_line $(( PROGRESS_STEP - 1 )) "$1"; }
