#!/usr/bin/env bash
# The model Inbox Zero on the personal VM reads mail with (docs/03-services.md),
# served by media-ollama on the NVIDIA card, with the ollama profile on:
#   the model  the one pinned below, or OLLAMA_MODEL, pulled from ollama.com
#              where this VM lacks it, through a server of its own on
#              media_direct, as media-ollama's network has no way out, and
#              refused unless its manifest is the digest pinned beside it
#   the alias  inbox-zero, the name Inbox Zero asks for: that model with the
#              context pinned below, or OLLAMA_NUM_CTX tokens of it
#   the card   one short answer from inbox-zero, held whole in the card's
#              memory, then unloaded, so the card is Jellyfin's alone until
#              a mail comes
#
#   ./scripts/ollama.sh           pull where lacking, make the alias, prove it
#   ./scripts/ollama.sh --check   prove it, change nothing
#
# Root: the stack is root's Podman.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=converge
case "${1:-}" in
  --check) mode=check ;;
  '') ;;
  *) echo "usage: $0 [--check]" >&2; exit 2 ;;
esac
require_root
load_env "${ROOT}/.env"

say() { printf '%-5s %s\n' "$1" "$2"; }
die() { say FAIL "$1" >&2; exit 1; }

# Qwen3 4B Instruct 2507 at Q4_K_M: 2.5 GB, tool calls and no thinking, and
# with 16384 tokens of context 5.1 GiB of the 1070 Ti's 8 (docs/decisions.md,
# Ollama on the card through Vulkan). The digest is its manifest's at
# ollama.com, which ollama list shortens to 0edcdef34593.
PIN_MODEL=qwen3:4b-instruct-2507-q4_K_M
PIN_DIGEST=0edcdef34593eac1aa2be9c7d06c432dcf81945adca5eca2f27662c18f168ba0
PIN_CTX=16384

ALIAS=inbox-zero
API="http://${VM_MEDIA_HOST:?VM_MEDIA_HOST must be set in .env}:11434/api"

if ! profile_on ollama; then
  say skip "the ollama profile is off, so no model is pulled or proven"
  exit 0
fi
[[ "${COMPOSE_FILE:-}" == *compose.gpu-nvidia.yaml* ]] ||
  die "the ollama profile is on, and COMPOSE_FILE names no NVIDIA card: make gpu adds it once the card is passed through, or take ollama out of COMPOSE_PROFILES"
if [[ -n "${OLLAMA_MODEL:-}" && -z "${OLLAMA_MODEL_DIGEST:-}" ]] || [[ -z "${OLLAMA_MODEL:-}" && -n "${OLLAMA_MODEL_DIGEST:-}" ]]; then
  die "OLLAMA_MODEL and OLLAMA_MODEL_DIGEST are set together or not at all: empty, both are this script's"
fi
OLLAMA_MODEL="${OLLAMA_MODEL:-${PIN_MODEL}}"
OLLAMA_MODEL_DIGEST="${OLLAMA_MODEL_DIGEST:-${PIN_DIGEST}}"
OLLAMA_NUM_CTX="${OLLAMA_NUM_CTX:-${PIN_CTX}}"
[[ "${OLLAMA_MODEL}" =~ ^[a-z0-9][a-z0-9._/-]*:[A-Za-z0-9][A-Za-z0-9._-]*$ && "${OLLAMA_NUM_CTX}" =~ ^[0-9]+$ ]] ||
  die "OLLAMA_MODEL or OLLAMA_NUM_CTX is not as make validate holds them: a model and its tag, and a number of tokens"
[[ "$(pm inspect -f '{{.State.Running}}' media-ollama 2>/dev/null)" == true ]] ||
  die "media-ollama is not running: make up"
# What Vulkan reaches the card through. The gpu step brings it to the VM, and
# the card's spec gives it to a container as that is made, so one made before
# the spec held it is made again here.
egl=/usr/lib/x86_64-linux-gnu/nvidia/current/libEGL_nvidia.so.0
if [[ "${mode}" == converge ]] && ! pm exec media-ollama test -e "${egl}" &&
    grep -q '/libEGL_nvidia\.so' /var/run/cdi/nvidia.yaml 2>/dev/null; then
  say again "media-ollama, made before the card's spec held the EGL library of NVIDIA's driver"
  "${ROOT}/../tools/stack.sh" "${ROOT}" restart ollama
fi
pm exec media-ollama test -e "${egl}" ||
  die "media-ollama lacks the EGL library of NVIDIA's driver, so it would answer on the CPU: make gpu, then make ollama"

# One call to the server, its answer on stdout. A model's first load reads
# 2.5 GB from disk and hands it to the card, so a generate may take a minute.
api() {
  local path="$1" body="${2:-}" max="${3:-30}"
  if [[ -n "${body}" ]]; then
    curl -sS --noproxy '*' -m "${max}" -H 'Content-Type: application/json' --data-binary @- "${API}/${path}" <<<"${body}"
  else
    curl -sS --noproxy '*' -m "${max}" "${API}/${path}"
  fi
}

# A field of a JSON answer, or of the entry in its models list named $3.
#   field JSON KEY [NAME]
field() {
  JSON="$1" python3 - "$2" "${3:-}" <<'PY'
import json, os, sys
key, name = sys.argv[1], sys.argv[2]
try:
    doc = json.loads(os.environ["JSON"])
except ValueError:
    sys.exit(0)
if name:
    doc = next((m for m in doc.get("models") or [] if m.get("name") in (name, name + ":latest")), {})
value = doc
for part in key.split("."):
    value = value.get(part) if isinstance(value, dict) else None
print("" if value is None else value)
PY
}

digest_now() {
  local tags
  tags="$(api tags)" || die "media-ollama did not answer at ${API}/tags: sudo ../tools/stack.sh . logs ollama"
  field "${tags}" digest "${OLLAMA_MODEL}"
}

# The pull, by a second server on media_direct over the same directory, gone
# once it ends. media-ollama reads each model from disk as it is asked for
# one, so it lists the pulled model at once. OLLAMA_NOPRUNE keeps what a pull
# that failed brought, which a server otherwise clears as it starts an hour on.
pull() {
  local image rc=0
  image="$(pm inspect -f '{{.ImageName}}' media-ollama)"
  pm container rm -f media-ollama-pull >/dev/null 2>&1 || true
  say pull "${OLLAMA_MODEL} from ollama.com, through a server on media_direct"
  pm run --rm --quiet --pull never --name media-ollama-pull --network media_direct \
    --user "${PUID}:${PGID}" --read-only --tmpfs /tmp --cap-drop ALL \
    --security-opt no-new-privileges:true --pids-limit 2048 \
    -e HOME=/ollama -e OLLAMA_MODELS=/ollama/models -e OLLAMA_HOST=127.0.0.1:11434 -e OLLAMA_NO_CLOUD=1 \
    -e OLLAMA_NOPRUNE=1 -e MODEL="${OLLAMA_MODEL}" -v "${CONFIG_ROOT}/ollama:/ollama" \
    -v "${ROOT}/config/static/ollama/pull.sh:/pull.sh:ro" --entrypoint /bin/bash "${image}" /pull.sh || rc=$?
  # Ctrl-C ends the run this is a step of, where a failure would not.
  (( rc != 130 )) || exit 130
  (( rc == 0 )) || die "the pull of ${OLLAMA_MODEL} failed, as above: ollama.com and its registry are reached from media_direct. make ollama tries again"
}

digest="$(digest_now)"
if [[ "${digest}" != "${OLLAMA_MODEL_DIGEST}" ]]; then
  if [[ "${mode}" == check && -z "${digest}" ]]; then
    die "${OLLAMA_MODEL} is not on this VM: make ollama pulls it"
  elif [[ "${mode}" == check ]]; then
    die "${OLLAMA_MODEL} is at ${digest:0:12} on this VM, not ${OLLAMA_MODEL_DIGEST:0:12}, the digest pinned: make ollama pulls it"
  fi
  pull
  digest="$(digest_now)"
  [[ "${digest}" == "${OLLAMA_MODEL_DIGEST}" ]] ||
    die "${OLLAMA_MODEL} at ollama.com is ${digest:0:12} now, not ${OLLAMA_MODEL_DIGEST:0:12}, the digest pinned: ${ALIAS} keeps the model it had. Pin the new digest only once its model card says what changed"
fi
say OK "${OLLAMA_MODEL} at ${OLLAMA_MODEL_DIGEST:0:12}, the digest pinned"

# The alias, made again each run: Ollama writes one manifest over blobs it
# holds already, in milliseconds, and the model or context it names follows
# .env from the next run.
shown="$(api show "{\"model\":\"${ALIAS}\"}")" || shown=""
parent="$(field "${shown}" details.parent_model)"
params="$(field "${shown}" parameters)"
ctx="$(awk '$1 == "num_ctx" {print $2}' <<<"${params}")"
# What else it says to the model is the model's own, but the context: a prompt
# or a template put into it would answer the household's mail.
changed=""
if [[ -n "${parent}" ]]; then
  changed="$(printf '%s\n%s\n' "$(api show "{\"model\":\"${OLLAMA_MODEL}\"}" | tr -d '\n')" "$(tr -d '\n' <<<"${shown}")" | python3 -I -c '
import json, sys
def kept(line):
    doc = json.loads(line)
    lines = (doc.get("parameters") or "").splitlines()
    return dict({k: doc.get(k) or "" for k in ("system", "template", "messages")},
                parameters=sorted(l.split() for l in lines if l.split()[:1] != ["num_ctx"]))
model, alias = (kept(line) for line in sys.stdin)
print(" ".join(k for k in model if model[k] != alias[k]))')" || changed="unknown settings"
fi
if [[ "${parent}" != "${OLLAMA_MODEL}" || "${ctx}" != "${OLLAMA_NUM_CTX}" || -n "${changed}" ]]; then
  [[ "${mode}" != check || -z "${changed}" ]] ||
    die "${ALIAS} differs from ${OLLAMA_MODEL} in its ${changed}: make ollama makes it again"
  [[ "${mode}" == check ]] &&
    die "${ALIAS} is ${parent:-absent}${ctx:+ with ${ctx} tokens}, not ${OLLAMA_MODEL} with ${OLLAMA_NUM_CTX}: make ollama makes it"
  made="$(api create "{\"model\":\"${ALIAS}\",\"from\":\"${OLLAMA_MODEL}\",\"parameters\":{\"num_ctx\":${OLLAMA_NUM_CTX}},\"stream\":false}" 120)" ||
    die "media-ollama could not be asked to make ${ALIAS}"
  [[ "$(field "${made}" status)" == success ]] || die "media-ollama refused to make ${ALIAS}: ${made:0:200}"
  say made "${ALIAS}, ${OLLAMA_MODEL} with ${OLLAMA_NUM_CTX} tokens of context"
else
  say OK "${ALIAS} is ${OLLAMA_MODEL} with ${OLLAMA_NUM_CTX} tokens of context"
fi

# Loaded already, it is answering a mail, and stays as Inbox Zero left it.
loaded="$(field "$(api ps)" name "${ALIAS}")"
answer="$(api generate "{\"model\":\"${ALIAS}\",\"prompt\":\"Reply with the one word: ready\",\"stream\":false,\"keep_alive\":\"1m\",\"options\":{\"num_predict\":8}}" 300)" ||
  die "media-ollama did not answer ${ALIAS} within five minutes: sudo ../tools/stack.sh . logs ollama"
[[ -n "$(field "${answer}" response)" ]] ||
  die "${ALIAS} gave no answer: $(field "${answer}" error) (sudo ../tools/stack.sh . logs ollama)"
ps="$(api ps)"
size="$(field "${ps}" size "${ALIAS}")"
vram="$(field "${ps}" size_vram "${ALIAS}")"
memory="$(pm stats --no-stream --format '{{.MemUsage}}' media-ollama 2>/dev/null | cut -d/ -f1 | xargs)" || memory=""
[[ -n "${loaded}" ]] || api generate "{\"model\":\"${ALIAS}\",\"keep_alive\":0}" >/dev/null || true
gib() { awk -v b="$1" 'BEGIN { printf "%.1f", b / 1073741824 }'; }
[[ "${size}" =~ ^[0-9]+$ && "${vram}" =~ ^[0-9]+$ ]] || die "media-ollama's list of loaded models did not name ${ALIAS} after it answered"
(( vram >= size )) ||
  die "${ALIAS} answered with $(gib "${vram}") of its $(gib "${size}") GiB on the card, the rest on the CPU: nvidia-smi names what else holds the card's memory, and sudo ../tools/stack.sh . logs ollama whether Vulkan found the card"
held="${ALIAS} answered on the card: $(gib "${size}") GiB of its memory"
[[ -z "${memory}" ]] || held+=", and ${memory} of the VM's"
say OK "${held}"
