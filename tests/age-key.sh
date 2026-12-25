#!/usr/bin/env bash
# gateway/scripts/age-key.sh, make age-key and the gateway setup's agekey
# step, run as an account of the Pi's in a Debian 13 container, off a terminal
# and then on tmux's, with the age and age-keygen in DIR: a recipient kept,
# given and refused, and a key pair made. The private half is read off the
# screen as the operator reads it. It opens what age encrypts to the recipient
# .env then holds, and no file, process, screen or scrollback keeps it, on a
# terminal with no alternate screen among them. A run stopped at any point
# leaves .env and the terminal as they were. Each case states what it expects,
# and the run exits 1 if any does not hold. Run it when age-key.sh or that
# step changes.
#
#   tests/age-key.sh DIR    needs Podman, or Docker, and Debian's archive over
#                           HTTP. tests/age.sh runs it last, on the two
#                           commands it builds
#
# The container runs on the host's network so that a proxy the caller's
# environment names is reachable.
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"

if [[ "${1:-}" != --inside ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  [[ $# -eq 1 && -x "$1/age" && -x "$1/age-keygen" ]] ||
    { echo "usage: $0 DIR, a directory that holds age and age-keygen" >&2; exit 2; }
  built="$(cd "$1" && pwd)"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  "${engine}" run --rm --network host -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY \
    -e http_proxy -e https_proxy -e no_proxy -v "${ROOT}:/tree:ro" \
    -v "${built}/age:/usr/local/bin/age:ro" -v "${built}/age-keygen:/built/age-keygen:ro" "${IMAGE}" \
    bash /tree/tests/age-key.sh --inside
  exit $?
fi

# --- inside the container, as root -------------------------------------------
passed=0
failed=0
section() { printf '\n== %s\n' "$1"; }
expect() {
  local what="$1"
  shift
  if "$@"; then
    passed=$((passed + 1)); printf 'PASS  %s\n' "${what}"
  else
    failed=$((failed + 1)); printf 'FAIL  %s\n' "${what}"
    sed 's/^/      | /' <<<"${out:-}"
  fi
}
has() { grep -qF -- "$2" <<<"$1"; }
lacks() { ! grep -qF -- "$2" <<<"$1"; }
# A text in words, whichever lines it was wrapped on.
says() { has "$(tr -s ' \n' ' ' <<<"$1")" "$2"; }

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null 2>&1 || { echo "apt-get update failed: is Debian's archive reachable?"; exit 2; }
apt-get install -y -qq --no-install-recommends make procps python3 tmux >/dev/null 2>&1 ||
  { echo "apt-get could not install make, procps, Python and tmux"; exit 2; }

# The Pi's checkout, its account's own, and that account on a terminal: tmux
# keeps a screen and a scrollback as the operator's terminal does.
G=/opt/selfhost/gateway
KEYGEN=/usr/local/bin/age-keygen
useradd -m -s /bin/bash op
install -d -o op -g op /opt/selfhost
cp -a /tree/gateway /tree/tools /opt/selfhost/
chown -R op:op /opt/selfhost
install -m 0755 /built/age-keygen "${KEYGEN}"
printf 'PS1="[exit \\$?]"\nHISTFILE=~/.bash_history\n' >/home/op/rc
# The script between two readings of the terminal's modes.
cat >/usr/local/bin/between <<'BETWEEN'
#!/bin/bash
stty -g >/tmp/modes.before
"$@"
rc=$?
stty -g >/tmp/modes.after
exit "${rc}"
BETWEEN
chmod 0755 /usr/local/bin/between

# Each terminal has a tmux server of its own, as one still ending refuses a new
# session.
server=0
tm() { runuser -u op -- tmux -L "t${server}" -f /dev/null "$@"; }
# A new terminal of COLUMNS by ROWS, op's shell in the Pi's directory.
terminal() {
  tm kill-server 2>/dev/null
  server=$((server + 1))
  tm new-session -d -s t -x "$1" -y "$2" -c "${G}" "bash --rcfile /home/op/rc -i"
  sees '[exit 0]' || { echo "no terminal came up"; exit 2; }
}
pane() { tm capture-pane -p -J -t t 2>/dev/null; }
scrollback() { tm capture-pane -p -J -S - -t t; }
sees() {
  local n
  for ((n = 0; n < 100; n++)); do
    out="$(pane)"
    says "${out}" "$1" && return 0
    sleep 0.1
  done
  return 1
}
enter() { [[ -z "$1" ]] || tm send-keys -t t -l -- "$1"; tm send-keys -t t Enter; }
# As a terminal pastes, each line's end a carriage return, and the operator's
# Enter a while after it.
paste_in() { printf '%s' "$1" | tm load-buffer -; tm paste-buffer -d -t t; sleep 1; tm send-keys -t t Enter; }
# The shell's prompt back, saying EXIT, with TEXT on the screen above it.
ended() {
  local n
  for ((n = 0; n < 100; n++)); do
    out="$(pane)"
    [[ "$(sed '/^ *$/d' <<<"${out}" | tail -n 1)" == "[exit $1]" ]] && { says "${out}" "$2"; return; }
    sleep 0.1
  done
  return 1
}

# .env as the fixture has it, with RECIPIENT, and what holds it to that.
fresh() {
  install -o op -g op -m 0600 /tree/tests/fixtures/gateway.env "${G}/.env"
  sed -i "s|^BACKUP_AGE_RECIPIENT=.*|BACKUP_AGE_RECIPIENT=${1:-}|" "${G}/.env"
  before="$(state)"
}
state() { stat -c '%a %U:%G' "${G}/.env"; sha256sum <"${G}/.env"; find "${G}" -maxdepth 1 -name '.env*' | sort; }
same() { [[ "$(state)" == "${before}" ]]; }
kept() { ended "$1" "$2" && same; }
recipient() { sed -n 's/^BACKUP_AGE_RECIPIENT=//p' "${G}/.env"; }
# .env holds RECIPIENT, or any of age-keygen's, and is otherwise as it was.
written() {
  [[ "$(recipient)" == "${1:-age1pq1}"* && "$(stat -c '%a %U:%G' "${G}/.env")" == "600 op:op" ]] &&
    diff <(grep -v '^BACKUP_AGE_RECIPIENT=' /tree/tests/fixtures/gateway.env) <(grep -v '^BACKUP_AGE_RECIPIENT=' "${G}/.env") >/dev/null
}
modes_back() { cmp -s /tmp/modes.before /tmp/modes.after; }
off() { out="$(cd "${G}" && runuser -u op -- "$@" </dev/null 2>&1)"; rc=$?; }
ran() { [[ "${rc}" == "$1" ]] && says "${out}" "$2"; }

# Every file that holds WHAT, and every process with it in its arguments or
# its environment. grep reads WHAT from a pipe, so it is not one of them.
holders() {
  local d top=(/dev/shm)
  for d in /*; do [[ "${d}" =~ ^/(dev|proc|sys|tree|built)$ ]] || top+=("${d}"); done
  grep -rlaF -f <(printf '%s\n' "$1") "${top[@]}" 2>/dev/null
  grep -laF -f <(printf '%s\n' "$1") /proc/[0-9]*/{cmdline,environ} 2>/dev/null
}
nowhere() { out="$(holders "$1")"; [[ -z "${out}" ]]; }
# The key as the screen shows it, and what it opens.
shown_key() { pane | grep -o 'AGE-SECRET-KEY-PQ-1[0-9A-Z]*'; }
opens() {
  [[ "$(echo estate | age -r "$(recipient)" | age -d -i <(printf '%s\n' "${key}") 2>&1)" == estate ]]
}
off_screen() { out="$(scrollback)"; lacks "${out}" "${key:0:30}" && lacks "${out}" "${key: -20}"; }
# To the point where the key shows, from a fresh .env, on a fresh terminal.
key=""
show() {
  fresh "${3:-}"
  terminal "$1" "$2"
  enter 'between ./scripts/age-key.sh'
  sees 'Which? [0]' && enter 1 && sees 'Show it now? [y/N]' && enter y && sees 'press Enter to take it off the screen.' &&
    key="$(shown_key)" && [[ "${#key}" == 77 ]]
}

x25519=age1ej70ugnd64m254rfzmexnlz52epe4smf2n65fn0h6j2ltg05f49qfk9g0d
private=AGE-SECRET-KEY-PQ-1QQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQQ
given="$("${KEYGEN}" 2>/dev/null | sed -n 's/^# public key: //p')"
[[ "${given}" == age1pq1* ]] || { echo "age-keygen in DIR makes no post-quantum pair"; exit 2; }

section "1. off a terminal"
fresh
off ./scripts/age-key.sh --check
expect "--check while it is empty: exit 1, with what that means" \
  ran 1 "BACKUP_AGE_RECIPIENT is empty, so the backups leave .env out and the personal VM's install stops at its validate step. make age-key settles it."
off ./scripts/age-key.sh
expect "the script: exit 1, naming make age-key" ran 1 "so nothing was changed. Run make age-key from a terminal."
off ./scripts/setup.sh --only agekey
expect "the setup's step says the same and goes on" ran 0 "skipped: not on a terminal. BACKUP_AGE_RECIPIENT is empty"
off ./scripts/setup.sh --only agekey --dry-run
expect "... and a dry run what it would ask" ran 0 "would ask for BACKUP_AGE_RECIPIENT on a terminal"
expect ".env as it was after all four" same
fresh "${x25519}"
off ./scripts/setup.sh --only agekey
expect "an X25519 recipient: the step says why it is refused, and goes on" ran 0 "BACKUP_AGE_RECIPIENT is an X25519 recipient"
expect "... .env as it was" same
fresh "${given}"
off ./scripts/setup.sh --only agekey
expect "a recipient the backups take: nothing to ask" ran 0 "BACKUP_AGE_RECIPIENT is set, to ${given:0:16}...${given: -8}, so there is nothing to ask. To replace the pair, empty it in .env and run make age-key again."
off ./scripts/age-key.sh --check
expect "... --check exits 0" ran 0 "nothing to ask"
expect "... .env as it was" same
fresh "${given}"$'\r'
off ./scripts/age-key.sh --check
expect "... but not with a carriage return after it, which age refuses" ran 1 "a character is wrong or missing. make age-key settles it."
off ./scripts/setup.sh --list
expect "the step comes before every step that reads the recipient" \
  test "$(awk '$1 ~ /^(agekey|preflight|validate|schedule|vms)$/ {print $1}' <<<"${out}" | paste -sd ' ')" = "agekey preflight validate schedule vms"

section "2. on a terminal, left or given"
fresh
terminal 80 24
enter './scripts/setup.sh --only agekey'
expect "the setup's step asks" sees 'Which? [0]'
enter 7
expect "... again after a number it does not offer" sees 'A number from 0 to 2.'
enter ''
expect "... and Enter leaves .env as it was, the setup going on" kept 0 ".env is as it was. make age-key asks again."
terminal 80 24
enter 'between ./scripts/age-key.sh'
sees 'Which? [0]' && enter 2
sees 'Paste it here'
paste_in "${x25519}"
expect "an X25519 recipient given: refused, saying why" sees 'That is an X25519 recipient'
paste_in "${private}"
expect "a private key given: refused" sees 'That is a private key'
expect "... and not shown" lacks "${out}" "${private:0:30}"
enter ''
expect "Enter leaves .env as it was" kept 0 ".env is as it was. make age-key asks again."
expect "... and the terminal" modes_back
terminal 80 24
enter 'make age-key'
sees 'Which? [0]' && enter 2
sees 'Paste it here'
paste_in "Public key: ${given:0:900}"$'\n'"${given:900:900}"$'\n'"${given:1800}"
expect "a recipient given, its label and two line breaks with it: taken" ended 0 "BACKUP_AGE_RECIPIENT in .env is now ${given:0:16}...${given: -8}."
expect "... at the first time of asking" lacks "${out}" "That "
expect "... and written, .env otherwise as it was" written "${given}"
fresh "${x25519}"
terminal 80 24
enter './scripts/age-key.sh'
expect "an X25519 recipient in .env is explained" sees 'keep that key as well as a new one'
sees 'Which? [0]' && enter 0
expect "... and kept when nothing replaces it" kept 0 ".env is as it was."
fresh "${private}"
terminal 80 24
enter './scripts/age-key.sh'
expect "a private key in .env is told to be replaced by a new pair" sees 'has held that private key'
sees 'Which? [0]' && enter ''
expect "... and shown nowhere" lacks "$(scrollback)" "${private:0:30}"

section "3. a pair made"
fresh
terminal 80 24
enter 'between ./scripts/age-key.sh'
sees 'Which? [0]' && enter 1
expect "it says what losing the private half means before showing it" sees 'if you lose it, all of those stay shut for good'
enter ''
expect "Enter shows none and leaves .env as it was" kept 0 ".env is as it was. make age-key asks again."
expect "the private half on the screen, whole" show 80 24
expect "... on a screen of its own" lacks "${out}" "Which?"
expect "... in no file and no process's arguments or environment" nowhere "${key}"
printf 'x%s\n' "${key}" >/var/tmp/planted
K="${key}" sleep 30 &
out="$(holders "${key}")"
expect "... which this search would find" test "${out}" = "/var/tmp/planted"$'\n'"/proc/$!/environ"
kill $!
rm -f /var/tmp/planted
tm send-keys -t t C-z
enter ''
expect "Ctrl-Z not heard, Enter takes it off" sees 'The key, or its end:'
expect "... the screen and the scrollback" off_screen
enter "${key:60:12}"
expect "12 characters that are not its end: refused" sees 'That is neither the key nor its last 8 characters.'
expect "... as a part of the key, by its length" sees "It is 12 of the key's 77 characters"
enter "${key:60}"
expect "the second of the two lines it takes in 60 columns: refused" sees "It is 17 of the key's 77 characters"
enter "${key#AGE-SECRET-KEY-PQ-}"
expect "the key without its beginning: refused" sees "It is 59 of the key's 77 characters"
expect "... .env as it was" same
enter "${key: -7}"
sleep 1
expect "its last 7: refused" same
enter "$(printf '%s' "${key: -8}" | tr '[:upper:]' '[:lower:]')"
expect "its last 8, in lower case: taken" ended 0 "Each backup made from now on carries .env, encrypted to it"
expect "... the recipient written, .env otherwise as it was" written
expect "... which the private half opens" opens
expect "... and the terminal as it was" modes_back
expect "... with no private half on it or in its scrollback" off_screen
enter 'exit'
sleep 1
expect "... nor in any file, op's history among them, or process" nowhere "${key}"
first="$(recipient)"
expect "an X25519 recipient replaced by a pair made here" show 80 24 "${x25519}"
enter ''
sees 'The key, or its end:' && paste_in "${key:0:40}"$'\n'"${key:40}"
expect "... the whole private half pasted back, a line break with it: taken" ended 0 "Each backup made from now on carries .env"
expect "... and written" written
expect "... a new pair, not the last" test "$(recipient)" != "${first}"
expect "... which the private half opens" opens
fresh
terminal 40 30
tm set -gw alternate-screen off
enter './scripts/age-key.sh'
sees 'Which? [0]' && enter 1 && sees 'Show it now?' && enter y && sees 'off the screen.'
key="$(shown_key)"
expect "40 columns and no alternate screen: shown whole" test "${#key}" = 77
expect "... with the lines it takes there" sees 'It takes 2 lines on this screen. Store them all, as one.'
enter ''
sees 'The key, or its end:'
expect "... the screen kept in the scrollback" has "$(scrollback)" "That is the private key"
expect "... without the private half" off_screen
enter "${key: -8}"
expect "... and taken" ended 0 "make proxmox-vm installs it"
expect "... with no private half in the scrollback" off_screen
# Each command the script runs is found on op's PATH, where stand-ins for the
# three it runs while it holds the key say which of them was handed it.
mkdir /spy
for c in stty cat fmt python3; do
  printf '#!/bin/bash\n! grep -qa AGE-SECRET-KEY-PQ-1 "/proc/$$/environ" || echo %s >>/tmp/handed\nexec /usr/bin/%s "$@"\n' "${c}" "${c}" >"/spy/${c}"
done
chmod 0755 /spy /spy/*
fresh
terminal 80 24
enter 'export key=x line=x more=x REPLY=x; PATH=/spy:$PATH K=AGE-SECRET-KEY-PQ-1 stty -g; PATH=/spy:$PATH TMUX= ./scripts/age-key.sh'
expect "with no tmux around it, nothing said of tmux" sees 'Which? [0]'
enter 1 && sees 'Show it now?'
expect "..." lacks "${out}" "tmux"
enter y && sees 'off the screen.' && key="$(shown_key)"
enter ''
sees 'The key, or its end:' && enter "${key}"
expect "a shell that exports the script's own names: the pair taken" ended 0 "Each backup made from now on carries .env"
out="$(cat /tmp/handed 2>&1)"
expect "... and the private half handed to no command, which the stand-ins would tell" test "${out}" = stty

section "4. a run that stops"
fresh
terminal 80 24
enter 'between ./scripts/age-key.sh'
sees 'Which? [0]' && tm send-keys -t t C-c
expect "Ctrl-C at the menu: .env as it was" kept 130 "Which? [0]"
terminal 80 24
enter 'between ./scripts/age-key.sh'
sees 'Which? [0]' && enter 2 && sees 'Paste it here' && tm send-keys -t t C-c
expect "Ctrl-C at the hidden prompt: .env as it was" kept 130 "Paste it here"
expect "... and the terminal shows what is typed again" modes_back
for signal in C-c C-\\; do
  show 80 24
  tm send-keys -t t "${signal}"
  [[ "${signal}" == C-c ]] && status=130 || status=131
  expect "${signal} while the private half shows: .env as it was" kept "${status}" "delete it, as it opens nothing."
  expect "... the terminal too" modes_back
  expect "... and the private half off it" off_screen
done
show 80 24
enter ''
sees 'The key, or its end:' && tm send-keys -t t C-c
expect "Ctrl-C before it is given back: .env as it was" kept 130 "delete it, as it opens nothing."
expect "... the terminal too" modes_back
show 80 24
enter ''
sees 'The key, or its end:' && enter ''
expect "Enter in its place: .env as it was" kept 0 "The pair is gone from this Pi, and .env is as it was."
show 80 24
tm kill-session -t t
sleep 1
out="$(pgrep -af scripts/age-key.sh)"
expect "the terminal closed while the private half shows: the run ends" test -z "${out}"
expect "... .env as it was" same
expect "... and no file or process holds it" nowhere "${key}"
show 80 24
enter ''
sees 'The key, or its end:'
chown root:root "${G}"
enter "${key: -8}"
expect ".env that cannot be written: said, with the pair opening nothing" kept 1 "delete it, as it opens nothing."
chown op:op "${G}"
show 80 24
tm send-keys -t t C-c
sees 'delete it, as it opens nothing.'
terminal 80 24
enter './scripts/setup.sh --only agekey'
sees 'Which? [0]' && tm send-keys -t t C-c
expect "Ctrl-C in the setup's step stops the setup there, saying what resumes it" kept 130 "./scripts/setup.sh --only agekey"
terminal 80 24
enter 'TERM=dumb ./scripts/age-key.sh'
sees 'Which? [0]' && enter 1
expect "a terminal that cannot clear its screen: none shown" kept 1 "This terminal cannot take a key off its screen again, as TERM is dumb"
mv "${KEYGEN}" /root/
terminal 80 24
enter './scripts/age-key.sh'
sees 'Which? [0]' && enter 1
expect "no age-keygen yet: make packages named" kept 1 "make packages builds it beside age"
tm kill-server 2>/dev/null

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
(( failed == 0 ))
