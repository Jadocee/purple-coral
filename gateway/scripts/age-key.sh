#!/usr/bin/env bash
# Settles BACKUP_AGE_RECIPIENT, the public half of the age key pair the
# backups are encrypted to, before anything needs it. Each VM takes this Pi's,
# and the personal VM's validate step refuses to go on without one
# (../docs/decisions.md, The Pi's setup settles the backups' key pair).
#
#   make age-key
#   ./scripts/age-key.sh [--check]
#
# While .env holds a recipient the backups take, it asks nothing. Otherwise it
# asks, on a terminal, for the public half of a pair the operator has, or
# makes a pair with age-keygen, which the packages step builds beside age.
# Enter alone leaves .env as it was.
#
# The private half of a pair made here reaches this script through a pipe and
# stays in its memory: no argument, environment or log holds it, and no file,
# unless a Pi short of memory swaps this script's out to its disk. It is shown
# once, on the terminal's alternate screen, which the scrollback leaves out, and
# overwritten there before the operator gives it back from where it was stored.
# Only then does the public half go in .env, so a run stopped sooner leaves .env
# as it was, and nothing encrypted to the pair it made.
#
# --check asks nothing and changes nothing. It exits 0 while .env holds such a
# recipient, and 1, saying why, while it does not. setup.sh's agekey step and
# vm-install.sh ask it first.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() { sed -n '2,/^[^#]/p' "${ROOT}/scripts/${0##*/}" | sed '$d' | sed 's/^# \?//'; }

check=0
case "${1:-}" in
  "") ;;
  --check) check=1 ;;
  -h|--help) usage; exit 0 ;;
  *) echo "Unknown argument: $1" >&2; usage >&2; exit 1 ;;
esac
[[ -f .env ]] || { echo "No .env here: ./scripts/setup.sh --only env makes it." >&2; exit 1; }

KEYGEN=/usr/local/bin/age-keygen
say() { printf '%s\n' "$*" | fmt -w 80; }
env_value() { sed -n "s/^$1=//p" .env | tail -n 1; }
# Whether the backups take RECIPIENT, printing why not when they do not. It
# travels on standard input, since what is given may be a private key.
takes() { printf '%s\n' "$1" | python3 -I ../tools/age_recipient.py; }
ends() { printf '%s...%s' "${1:0:16}" "${1: -8}"; }
unchanged() { echo ".env is as it was. make age-key asks again."; exit 0; }

current="$(env_value BACKUP_AGE_RECIPIENT)"
why="is empty, so the backups leave .env out and the personal VM's install stops at its validate step"
if [[ -n "${current}" ]] && why="$(takes "${current}")"; then
  echo "BACKUP_AGE_RECIPIENT is set, to $(ends "${current}"), so there is nothing to ask. To replace the pair, empty it in .env and run make age-key again."
  exit 0
fi
if (( check )); then
  echo "BACKUP_AGE_RECIPIENT ${why}. make age-key settles it."
  exit 1
fi
if [[ ! -t 0 || ! -t 1 ]]; then
  say "BACKUP_AGE_RECIPIENT ${why}. This asks for one on a terminal, which this is not, so nothing was changed. Run make age-key from a terminal." >&2
  exit 1
fi

# --- the terminal, put back as it was however this ends ------------------------
# A name the caller's shell exports stays exported here, and would hand its
# value, the private half in turn, to every command this runs.
unset key line more REPLY
modes="$(stty -g)" key="" shown=0 recipient=""
# The key stands first on its screen, so its cells are overwritten in place at
# any width before the clear: a terminal with no alternate screen, or one that
# keeps what a clear removes, then keeps blanks.
wipe() { printf '\e[H%*s\e[H\e[2J' "${#key}" ''; }
leave() {
  if (( shown )); then
    shown=0
    wipe
    printf '\e[?1049l'
  fi
  stty "${modes}"
}
forget() {
  leave
  key=""
  say "The pair is gone from this Pi, and .env is as it was. If you stored its private key, delete it, as it opens nothing. make age-key makes another."
  exit "$1"
}
stopped() { (( ! shown )) || forget "$1"; echo; exit "$1"; }
trap leave EXIT
trap 'stopped 129' HUP
trap 'stopped 130' INT
trap 'stopped 131' QUIT
trap 'stopped 143' TERM

# What is typed or pasted without showing, in REPLY without its blanks. A paste
# can hold the line breaks of the terminal it was copied from, so whatever
# follows a line at once belongs to it, and so does the end of such a paste,
# which the terminal holds back until Enter while it waits for whole lines.
unseen() {
  local more=""
  stty -echo
  printf '%s' "$1"
  IFS= read -r REPLY || REPLY=""
  stty -icanon
  while IFS= read -r -t 0.3 more; do REPLY+="${more}"; done
  stty icanon
  if [[ -n "${more}" ]]; then
    REPLY+="${more}"
    IFS= read -r more
    REPLY+="${more}"
  fi
  (( shown )) || stty "${modes}"
  echo
  REPLY="${REPLY//[[:space:]]/}"
}

# --- a pair the operator has ------------------------------------------------------
give() {
  local why
  say "The public half is what age-keygen printed after 'public key:', age1pq1 and 1952 more letters and digits."
  while :; do
    unseen "Paste it here, where it does not show, or press Enter to leave .env as it is: "
    [[ -n "${REPLY}" ]] || unchanged
    REPLY="${REPLY##*[Kk]ey:}"
    if why="$(takes "${REPLY}")"; then
      recipient="${REPLY}"
      return 0
    fi
    say "That ${why}."
  done
}

# --- a pair made here -------------------------------------------------------------
make_pair() {
  local line cols=0
  if [[ ! -x "${KEYGEN}" ]]; then
    say "There is no ${KEYGEN} yet, so nothing was changed. make packages builds it beside age, in a few minutes. Then run make age-key again." >&2
    exit 1
  fi
  if [[ "${TERM:-dumb}" == dumb ]]; then
    say "This terminal cannot take a key off its screen again, as TERM is ${TERM:-not set}, so none is shown on it and nothing was changed. Run make age-key from another terminal, or age-keygen on a machine of your own and give its public half here." >&2
    exit 1
  fi
  cat <<'KEEP'

The private half opens the .env in every backup made from now on, this Pi's and
the VMs', and every copy kept out of the house. Nobody can make it again, so if
you lose it, all of those stay shut for good. Keep it in two places, neither of
them this Pi or a VM: your password manager, and paper or a USB stick kept
outside the house.

It is shown once, on the next screen, and taken off it before you are asked to
give it back. Whatever records or shares this session would keep it too, so go
on only if nothing does.
KEEP
  [[ -z "${TMUX:-}" ]] ||
    say "This terminal is tmux's, which keeps what you copy with its own mouse or copy mode here on the Pi. If you copy the key that way, run tmux delete-buffer once it is stored."
  read -r -p "Show it now? [y/N] " line || line=n
  [[ "${line,,}" == y* ]] || unchanged

  # No core file of this script may hold the key.
  ulimit -c 0
  while IFS= read -r line; do
    case "${line}" in
      "# public key: "*) recipient="${line##* }" ;;
      AGE-SECRET-KEY-PQ-1*) key="${line}" ;;
    esac
  done < <("${KEYGEN}" 2>/dev/null)
  if [[ -z "${key}" ]] || ! takes "${recipient}" >/dev/null; then
    echo "age-keygen made no post-quantum pair, so nothing was changed. make packages builds it at its pin." >&2
    exit 1
  fi

  # Ctrl-Z would leave the key on the screen, so it is not heard, and an Enter
  # pressed too soon is dropped.
  stty -echo susp undef
  while IFS= read -r -t 0.1 _; do :; done
  shown=1
  printf '\e[?1049h\e[H\e[2J%s\n\n' "${key}"
  cat <<'SHOWN'
That is the private key that opens the backups, shown this once. Store the
whole line now, then press Enter to take it off the screen.
SHOWN
  cols="$(stty size)" && cols="${cols#* }"
  (( ! cols || cols >= ${#key} )) ||
    echo "It takes $(( (${#key} + cols - 1) / cols )) lines on this screen. Store them all, as one."
  IFS= read -r _ || forget 1
  wipe
  cat <<'BACK'
Give it back from where you stored it. Paste the whole key, or type its last 8
characters. Neither shows. Enter alone gives up, and .env stays as it was.

BACK
  while :; do
    unseen "The key, or its end: "
    [[ -n "${REPLY}" ]] || forget 0
    # A longer end is a copy short of its beginning, as one line of a key the
    # screen wrapped is, so only the two asked for pass.
    REPLY="${REPLY^^}"
    [[ "${REPLY}" != "${key}" && "${REPLY}" != "${key: -8}" ]] || break
    echo "That is neither the key nor its last 8 characters."
    if (( ${#REPLY} > 8 )) && [[ "${key}" == *"${REPLY}"* ]]; then
      say "It is ${#REPLY} of the key's ${#key} characters, so what you stored may be a part of it. Give back the whole, or press Enter alone to give this pair up: make age-key makes another."
    fi
  done
  leave
}

# --- the question -------------------------------------------------------------------
if [[ -z "${current}" ]]; then
  cat <<'EMPTY'
BACKUP_AGE_RECIPIENT in .env is empty. It is the public half of the key pair
the backups are encrypted to, and each VM takes this Pi's. While it is empty:

  - every backup leaves .env out, and so the passwords and tokens it holds
  - no backup is copied out of the house
  - the personal VM's install stops at its validate step, which requires it
EMPTY
else
  say "BACKUP_AGE_RECIPIENT in .env ${why}."
  echo
  say "make validate refuses it, here and on each VM, which takes this Pi's, but nothing replaces it unless you do so here. Whatever is encrypted to it already opens with its own private key alone, so keep that key as well as a new one."
  [[ "${current}" != AGE-SECRET-KEY-* ]] ||
    say "This Pi's disk has held that private key, so make a new pair rather than give the public half of the same one."
fi
cat <<'MENU'

  1) make a pair here, its private half shown once and kept nowhere on this Pi
  2) give the public half of a pair you have
  0) leave it for now
MENU
while :; do
  read -r -p "Which? [0] " answer || answer=0
  case "${answer:-0}" in
    0) unchanged ;;
    1) make_pair; break ;;
    2) give; break ;;
    *) echo "  A number from 0 to 2." ;;
  esac
done

if ! env_put .env BACKUP_AGE_RECIPIENT "${recipient}"; then
  [[ -z "${key}" ]] || forget 1
  echo "BACKUP_AGE_RECIPIENT could not be written, so .env is as it was." >&2
  exit 1
fi
key=""
say "BACKUP_AGE_RECIPIENT in .env is now $(ends "${recipient}"). Each backup made from now on carries .env, encrypted to it, and each VM takes it as make proxmox-vm installs it. A VM installed already takes it from make vm-env (docs/01-install.md, The backups' key pair)."
[[ -z "$(env_value BACKUP_OFFBOX_REMOTE)" ]] ||
  say "BACKUP_OFFBOX_REMOTE is set as well, so the rest of make setup, or make reload, installs the copy out of the house."
