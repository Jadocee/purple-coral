#!/usr/bin/env bash
# One pull of MODEL from ollama.com into OLLAMA_MODELS, by a server of its own
# at OLLAMA_HOST, as all the container scripts/ollama.sh starts for it runs.
# It says how much has come each half minute, and exits 0 once the model is
# whole, 130 on Ctrl-C, or 1 with the reason.
#
# Ollama drops what a part brought once the part stalls for 30 s, and starts
# it again for ever (server/download.go at v0.40.25). It keeps what came when
# the request for the pull is closed. So a request that brought something and
# then nothing for 20 s is closed and made again, and so is one that failed
# after some of the model came. Five minutes with nothing new end the pull, as
# do two hours in all, 2.5 GB at 3 Mbit/s. So does a full disk, at once, and
# what came goes, as every app's database is on that disk too.
set -euo pipefail

body="{\"model\":\"${MODEL:?}\"}"
log="$(mktemp)"

# In MB, the most of each layer that was here, and the last layer's own. Those
# under 1 MB, a template or a licence, are held to the time alone. why is the
# last failure since something new came.
declare -A had=()
now=0 total=0 came=0 said=-30 why=""

# The part files Ollama cannot read. One cut short by a kill or a power cut is
# empty, and each pull of its model then fails with EOF.
torn() {
  local part
  for part in "${OLLAMA_MODELS:?}"/blobs/*-partial-*; do
    [[ ! -e "${part}" || "$(<"${part}")" == "{"*"}" ]] || echo "${part}"
  done
}

# Closes the request, and waits while Ollama writes how much of each part came.
hang_up() {
  exec 3>&-
  for _ in {1..10}; do
    sleep 1
    [[ -n "$(torn)" ]] || return 0
  done
}

# One request for the pull, until it ends or has brought nothing for too long.
request() {
  local line layer quiet=300
  { exec 3<>"/dev/tcp/${OLLAMA_HOST%:*}/${OLLAMA_HOST##*:}"; } 2>/dev/null || return 0
  printf 'POST /api/pull HTTP/1.0\r\nContent-Length: %d\r\n\r\n%s' "${#body}" "${body}" >&3
  # By -u, as <&3 would hold the connection a second time, and a signal's trap
  # could not close it.
  while IFS= read -r -t 300 -u 3 line || [[ -n "${line}" ]]; do
    case "${line}" in
      *'"status":"success"'*) exit 0 ;;
      *'"error":"'*) why="${line#*\"error\":\"}" why="${why%\"*}" why="${why//\\\"/\"}"; return 0 ;;
    esac
    [[ "${line}" =~ \"digest\":\"([^\"]+)\",\"total\":([0-9]+)(,\"completed\":([0-9]+))? ]] || continue
    if (( BASH_REMATCH[2] >= 1000000 )); then
      layer="${BASH_REMATCH[1]}" total=$((BASH_REMATCH[2] / 1000000)) now=$((${BASH_REMATCH[4]:-0} / 1000000))
      # A layer's first line says what was here before.
      : "${had[${layer}]:=${now}}"
      if (( now > ${had[${layer}]} )); then
        had[${layer}]="${now}" came=1 last="${SECONDS}" quiet=20 why=""
      fi
      if (( SECONDS - said >= 30 )); then
        said="${SECONDS}"
        echo "pull  ${now} of ${total} MB"
      fi
    fi
    (( SECONDS - last < quiet && SECONDS < 7200 )) || return 0
  done
}

trap 'hang_up; exit 130' INT TERM HUP
torn | while read -r part; do rm -f "${part%-*}"*; done
ollama serve >"${log}" 2>&1 &
server=$!
for _ in {1..30}; do ollama list >/dev/null 2>&1 && break; sleep 1; done

SECONDS=0 last=0
full() { [[ "${why}" == *"no space left on device" ]]; }
while request; hang_up; [[ -d "/proc/${server}" ]] && ! full && (( came && SECONDS - last < 300 && SECONDS < 7200 )); do sleep 2; done
why="${why:-nothing more of it came for five minutes}"
if [[ ! -d "/proc/${server}" ]]; then
  why="its server ended"
  tail -n 3 "${log}" >&2
else
  (( SECONDS < 7200 )) || why="it was not done in two hours"
  grep -aE 'level=(WARN|ERROR)' "${log}" | tail -n 1 >&2 || true
fi
if full; then
  kill "${server}"
  wait "${server}" 2>/dev/null || true
  rm -f "${OLLAMA_MODELS}"/blobs/*-partial*
  why+=", so what came was removed again"
elif (( total )); then
  why+=", with ${now} of ${total} MB here"
fi
echo "${why}" >&2
exit 1
