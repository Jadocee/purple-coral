#!/bin/sh
# ntfy's start (stacks/observability.yaml): its two accounts' passwords, from
# the files scripts/secret-files.sh writes from .env, hashed with bcrypt by
# ntfy itself, then ntfy's server with the hashes alone. Each start hashes
# again, with a new salt, and ntfy replaces a provisioned account's hash with
# the one it is given (maybeProvisionUsers in user/manager.go at v2.39.0), so a password changed in
# .env holds from the next start and the old one is refused.
#
# The hashes reach ntfy in its own environment, set here, which Podman's
# inspect never shows. The passwords reach `ntfy user hash` on its standard
# input, by printf, a shell builtin, and never as an argument.
set -eu

hash() {
  password="$(cat "/run/secrets/$1")"
  [ -n "${password}" ] || { echo "start.sh: /run/secrets/$1 is empty" >&2; exit 1; }
  printf '%s\n%s\n' "${password}" "${password}" | ntfy user hash 2>/dev/null
}

estate="$(hash estate)"
reader="$(hash reader)"
for h in "${estate}" "${reader}"; do
  case "${h}" in
    '$2a$'*|'$2b$'*|'$2y$'*) ;;
    *) echo "start.sh: ntfy did not hash both passwords" >&2; exit 1 ;;
  esac
done

NTFY_AUTH_USERS="estate:${estate}:user,reader:${reader}:user"
export NTFY_AUTH_USERS
exec ntfy serve --config /etc/ntfy/server.yml
