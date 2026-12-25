#!/usr/bin/env bash
# qui's one account. Its setup page makes it for whoever opens the page first
# (internal/api/handlers/auth.go at v1.40.0), so the stack makes it before qui
# first serves anyone: QUI_USER, with QUI_PASSWORD, by qui's own create-user
# on a one-off that publishes nothing, which reads the password from its
# standard input when that is not a terminal (cmd/qui/main.go). An account
# that exists is left alone, its password with it, whatever .env holds.
#
# With the qui profile off it does nothing. Make's up, restart and update run
# it before any unit starts, and so does the stack step. Root: the stack is
# root's Podman.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

profile_on qui || exit 0
# Podman would refuse to create qui, or the one-off, without it.
if [[ ! -f /etc/selfhost-media/qui_session_secret ]]; then
  echo "/etc/selfhost-media/qui_session_secret, qui's session secret, is missing: make reload writes it from .env." >&2
  exit 1
fi
if [[ -z "${QUI_USER:-}" || -z "${QUI_PASSWORD:-}" ]]; then
  echo "qui's account needs QUI_USER and QUI_PASSWORD in .env: ./scripts/setup.sh --only env generates the password." >&2
  exit 1
fi

# The published port from this host, which never crosses the forward chain.
state="$(curl -s -m 10 "http://${VM_MEDIA_HOST}:7476/api/auth/check-setup" 2>/dev/null)" || state=""
[[ "${state}" == *'"setupRequired":false'* ]] && exit 0

# Not serving, or serving its setup page, which stops before the one-off
# writes the account. Its unit starts it again, in the up that follows.
if [[ -e "$(stack_unit_dir)/media-qui.container" ]]; then
  stack_down qui >/dev/null 2>&1 || true
fi
if ! out="$(STACK_RUN_AS=media-qui-account stack_run -i -- qui \
              create-user --config-dir /etc/qui/config.toml --username "${QUI_USER}" 2>&1 <<<"${QUI_PASSWORD}")"; then
  echo "qui's account was not made:" >&2
  printf '%s\n' "${out}" | sed 's/^/  /' >&2
  exit 1
fi
case "${out}" in
  *"created successfully"*) echo "made qui's account, ${QUI_USER}" ;;
  *"already exists"*) ;;
  *) echo "qui's create-user said neither that it made the account nor that one exists:" >&2
     printf '%s\n' "${out}" | sed 's/^/  /' >&2
     exit 1 ;;
esac
