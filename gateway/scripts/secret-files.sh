#!/usr/bin/env bash
# Writes the secrets Authentik, its Postgres, Traefik and ntfy read from files
# rather than from their environment, which container inspect hands to whatever
# reads Podman's API through a proxy: Traefik's provider, Vector and Dozzle,
# and so Traefik, which faces the internet (the estate's docs/secrets.md). From
# .env, which stays their source: a directory per consumer, owned by root and
# readable by that container's own group alone, bound whole at /run/secrets,
# since a file bind would pin the inode a rename replaces. Each file is
# rewritten by a rename, and only when it differs, so a run that changes
# nothing prints nothing. Authentik's image runs as 1000, which on Raspberry Pi
# OS is also the first login account's group, the account that holds .env.
# Rotating one is docs/secrets.md.
#
# Run by host-prep.sh and by everything else that starts one of the five: the
# stack step, make up, render, restart and update, the restore, and the
# reinstall's backup. Without its directory the container is not created at
# all, since Podman refuses a bind whose source is missing, and makes no empty
# one in its place. On a file older than .env, Authentik, Traefik and ntfy
# start on the value .env used to hold.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"

secret_root=/etc/selfhost-gateway/secrets
install -d -o root -g root -m 0755 "${secret_root}"
# From the environment load_env exported, which only root can read in /proc,
# never an argument, which every local user can.
STACK_TOOLS="${STACK_TOOLS}" python3 -I -B - "${secret_root}" <<'SECRETS'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from secretfile import put
root = sys.argv[1]
# directory, its group, and each file in it with the .env key it holds.
layout = [("authentik", 1000, [("secret_key", "AUTHENTIK_SECRET_KEY"), ("pg_pass", "PG_PASS"),
                               ("email_token", "CF_EMAIL_SEND_TOKEN")]),
          ("postgres", 70, [("pg_pass", "PG_PASS")]),
          ("traefik", 0, [("cf_dns_api_token", "CF_DNS_API_TOKEN")]),
          ("ntfy", 2586, [("estate", "NTFY_PASSWORD"), ("reader", "NTFY_READER_PASSWORD")])]
# Empty while recovery mail is off, and written empty then, since Authentik
# reads a missing file as an error and an empty one as no password
# (parse_uri in authentik/lib/config.py at 2026.11.1).
optional = {"CF_EMAIL_SEND_TOKEN"}
for folder, gid, files in layout:
    path = os.path.join(root, folder)
    os.makedirs(path, exist_ok=True)
    os.chown(path, 0, gid)
    os.chmod(path, 0o750 if gid else 0o700)
    for name, key in files:
        value = os.environ.get(key, "")
        if not value and key not in optional:
            sys.exit("%s is empty in .env, so %s/%s cannot be written" % (key, path, name))
        put(os.path.join(path, name), value.encode(), 0o440 if gid else 0o400, gid)
SECRETS
