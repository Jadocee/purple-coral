#!/usr/bin/env bash
# Inbox Zero, an install of its own (docs/02-install.md, section 7). Nothing
# of it is generated, built, started or required while its profile is off.
# This turns it on once the Google project is made, and off again, its data
# kept.
#
#   scripts/inbox.sh              turn it on: ask for each value .env lacks,
#                                 add the profile inbox, then make reload
#   scripts/inbox.sh --from FILE  take INBOX_ZERO_ values from FILE first,
#                                 such as the one make inbox-google writes
#   scripts/inbox.sh --off        turn it off: its containers stop and go, and
#                                 its database and its values in .env stay
#   scripts/inbox.sh --status     say whether it is on, and what .env lacks
#
# Each value is asked for on the terminal, a secret without echo, and reaches
# .env through the environment, never an argument (lib.sh, env_put).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=on
from=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --off) mode=off ;;
    --status) mode=status ;;
    --from) from="${2:?--from needs a file}"; shift ;;
    *) echo "usage: scripts/inbox.sh [--from FILE | --off | --status]" >&2; exit 2 ;;
  esac
  shift
done
load_env .env

# Each value Inbox Zero needs from the household, in the order asked:
# key | secret | what it is
VALUES=(
  "INBOX_ZERO_ALLOWED_EMAILS|no|the addresses that may make an account, comma-separated: each partner's as their Authentik account holds it"
  "INBOX_ZERO_GOOGLE_CLIENT_ID|no|the OAuth client's ID, ending in .apps.googleusercontent.com"
  "INBOX_ZERO_GOOGLE_CLIENT_SECRET|yes|the OAuth client's secret"
  "INBOX_ZERO_PUBSUB_TOPIC|no|the topic, projects/<project>/topics/<topic>"
  "INBOX_ZERO_PUBSUB_SUBSCRIPTION|no|the pull subscription, projects/<project>/subscriptions/<name>"
  "INBOX_ZERO_PUBSUB_KEY|yes|the relay's service account key, its JSON file base64-encoded on one line"
  "INBOX_ZERO_LLM_PROVIDER|no|the model's provider: ollama, the media VM's on its card, or anthropic, openai, google, openrouter or groq"
  "INBOX_ZERO_LLM_API_KEY|yes|the provider's API key"
)

# Why a value will not do, or nothing when it will. Ollama, the media VM's,
# needs no key.
#   judge KEY VALUE
judge() {
  JUDGE_VALUE="$2" JUDGE_PROVIDER="${INBOX_ZERO_LLM_PROVIDER:-}" python3 -I - "$1" <<'JUDGE'
import base64, binascii, json, os, re, sys
key, v = sys.argv[1], os.environ["JUDGE_VALUE"]
project = r"[a-z][a-z0-9-]{4,28}[a-z0-9]"
why = ""
if key == "INBOX_ZERO_LLM_API_KEY" and os.environ["JUDGE_PROVIDER"] == "ollama":
    pass
elif not v:
    why = "it is empty"
elif key == "INBOX_ZERO_ALLOWED_EMAILS":
    bad = [e for e in (x.strip() for x in v.split(",")) if not re.fullmatch(r"[^@\s,]+@[^@\s,]+\.[A-Za-z]{2,}", e)]
    why = ("%s is not an email address" % bad[0]) if bad else ""
elif key == "INBOX_ZERO_GOOGLE_CLIENT_ID" and not v.endswith(".apps.googleusercontent.com"):
    why = "an OAuth client's ID ends in .apps.googleusercontent.com"
elif key == "INBOX_ZERO_PUBSUB_TOPIC" and not re.fullmatch(rf"projects/{project}/topics/[A-Za-z][\w.~+%-]{{2,254}}", v):
    why = "it is not projects/<project>/topics/<topic>"
elif key == "INBOX_ZERO_PUBSUB_SUBSCRIPTION" and not re.fullmatch(rf"projects/{project}/subscriptions/[A-Za-z][\w.~+%-]{{2,254}}", v):
    why = "it is not projects/<project>/subscriptions/<name>"
elif key == "INBOX_ZERO_PUBSUB_KEY":
    try:
        k = json.loads(base64.b64decode(v, validate=True))
    except (binascii.Error, ValueError):
        k = None
    if not isinstance(k, dict) or k.get("type") != "service_account" or "PRIVATE KEY" not in str(k.get("private_key", "")):
        why = "it is not a service account's JSON key, base64-encoded on one line (base64 -w0 key.json)"
    elif k.get("token_uri", "https://oauth2.googleapis.com/token") != "https://oauth2.googleapis.com/token":
        why = "its token_uri is not Google's"
elif key == "INBOX_ZERO_LLM_PROVIDER" and v not in ("ollama", "anthropic", "openai", "google", "openrouter", "groq"):
    why = "it is not ollama, anthropic, openai, google, openrouter or groq"
print(why)
JUDGE
}

missing() {
  local entry key
  for entry in "${VALUES[@]}"; do
    key="${entry%%|*}"
    [[ -n "$(judge "${key}" "${!key:-}")" ]] && printf '%s\n' "${key}"
  done
  return 0
}

if [[ "${mode}" == status ]]; then
  if profile_on inbox; then echo "Inbox Zero is on (COMPOSE_PROFILES holds inbox)."; else echo "Inbox Zero is off."; fi
  lacking="$(missing)"
  if [[ -n "${lacking}" ]]; then
    echo ".env lacks, or holds a value that will not do, for: ${lacking//$'\n'/ }"
  else
    echo ".env holds every value it needs from you."
  fi
  exit 0
fi

if [[ "${mode}" == off ]]; then
  if ! profile_on inbox; then
    echo "Inbox Zero is off already."
    exit 0
  fi
  env_put .env COMPOSE_PROFILES "$(profiles_with -inbox)"
  echo "Turned the profile inbox off in .env. Its database in ${CONFIG_ROOT}/inbox-zero-db and its values"
  echo "in .env stay, so make inbox turns it on again as it was. Removing its containers now."
  setup_reload
  echo
  echo "Then on the Pi: take inbox out of PERSONAL_PROFILES in the gateway's .env and make reload there."
  echo "Each of you may revoke its access at myaccount.google.com, under third-party connections."
  exit "${reloaded}"
fi

# On: values from --from first, then each one still lacking, asked for.
if [[ -n "${from}" ]]; then
  [[ -r "${from}" ]] || { echo "Cannot read ${from}." >&2; exit 1; }
  taken=0
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ "${line}" =~ ^(INBOX_ZERO_[A-Z_]+)=(.*)$ ]] || continue
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    why="$(judge "${key}" "${value}")"
    if [[ -n "${why}" && " ${VALUES[*]} " == *" ${key}|"* ]]; then
      echo "${from} gives ${key}, and ${why}." >&2
      exit 1
    fi
    env_put .env "${key}" "${value}"
    export "${key}=${value}"
    taken=$((taken + 1))
  done < "${from}"
  echo "Took ${taken} value(s) from ${from}. Remove it once Inbox Zero runs: it may hold a key."
fi

lacking="$(missing)"
if [[ -n "${lacking}" && ! -t 0 ]]; then
  echo "No terminal to ask on, and .env lacks: ${lacking//$'\n'/ }." >&2
  echo "Give them with --from FILE, as KEY=VALUE lines, or run this on a terminal." >&2
  exit 1
fi
if [[ -n "${lacking}" ]]; then
  echo "Inbox Zero needs these from your Google project and your model's provider"
  echo "(docs/02-install.md, section 7). Each is written to .env as it is given."
fi
for entry in "${VALUES[@]}"; do
  IFS='|' read -r key secret what <<<"${entry}"
  grep -qx "${key}" <<<"${lacking}" || continue
  while :; do
    if [[ "${secret}" == yes ]]; then
      read -r -s -p "${key}, ${what}: " value || { echo; exit 1; }
      echo
    else
      default=""
      [[ "${key}" == INBOX_ZERO_LLM_PROVIDER ]] && default=ollama
      read -r -p "${key}, ${what}${default:+ [${default}]}: " value || { echo; exit 1; }
      value="${value:-${default}}"
    fi
    why="$(judge "${key}" "${value}")"
    [[ -z "${why}" ]] && break
    echo "  Not that: ${why}. Again."
  done
  env_put .env "${key}" "${value}"
  export "${key}=${value}"
done
# Ollama's one model is the media VM's inbox-zero, which the stack names.
if [[ -z "${INBOX_ZERO_LLM_MODEL:-}" && "${INBOX_ZERO_LLM_PROVIDER:-}" != ollama && -t 0 ]]; then
  read -r -p "INBOX_ZERO_LLM_MODEL, a model's name, or Enter for Inbox Zero's default for the provider: " model || true
  [[ -n "${model:-}" ]] && env_put .env INBOX_ZERO_LLM_MODEL "${model}"
fi

if ! profile_on inbox; then
  env_put .env COMPOSE_PROFILES "$(profiles_with +inbox)"
  echo "Added the profile inbox to COMPOSE_PROFILES in .env."
fi
echo "Installing: its secrets are generated, its image built for your domain, and its containers started."
setup_reload
echo
echo "Then on the Pi: add inbox to PERSONAL_PROFILES in the gateway's .env and make reload there, so"
echo "Uptime Kuma watches it. Each of you then signs in through Authentik at https://inbox.${DOMAIN}"
echo "and connects Gmail there (docs/02-install.md, section 7, step 6)."
if [[ "${INBOX_ZERO_LLM_PROVIDER:-}" == ollama ]]; then
  echo "Its model is the media VM's: ollama in COMPOSE_PROFILES there and in MEDIA_PROFILES on the Pi,"
  echo "each with make reload, the media VM first (its docs/03-services.md)."
fi
exit "${reloaded}"
