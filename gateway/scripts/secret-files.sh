#!/usr/bin/env bash
# Writes the secrets a container reads from files rather than from its
# environment, which container inspect hands to whatever reads Podman's API
# through a proxy: Vector and Dozzle (the estate's docs/secrets.md). They are
# Authentik's, its Postgres's, Traefik's, ntfy's, the DDNS updater's and the
# standby sync's. From .env, which stays their source: a directory per
# consumer, owned by root and readable by that container's own group alone,
# bound whole at /run/secrets, since a file bind would pin the inode a rename
# replaces. Each file is rewritten by a rename, and only when it differs, so a
# run that changes nothing prints nothing. Authentik's image runs as 1000, which
# on Raspberry Pi OS is also the first login account's group, the account that
# holds .env. Rotating one is docs/secrets.md.
#
#   secret-files.sh              every directory
#   secret-files.sh DIRECTORY    that one alone, such as sync
#
# Run by host-prep.sh and by everything else that starts one of them: the stack
# step, make up, render, restart and update, the restore, the reinstall's
# backup and, for its own directory, each standby sync. Without its directory
# the container is not created at all, since Podman refuses a bind whose source
# is missing, and makes no empty one in its place. On a file older than .env, all
# but Postgres start on the value .env used to hold.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"

secret_root=/etc/selfhost-gateway/secrets
install -d -o root -g root -m 0755 "${secret_root}"
export SECRETS_ONLY="${1:-}"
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
          ("ntfy", 2586, [("estate", "NTFY_PASSWORD"), ("reader", "NTFY_READER_PASSWORD")]),
          ("ddns", 2587, [("api_token", "CF_DDNS_API_TOKEN")]),
          ("sync", 2588, [("origin_password", "ADGUARD_PASSWORD"), ("replica1_password", "STANDBY_ADGUARD_PASSWORD")])]
only = os.environ["SECRETS_ONLY"]
if only and only not in [row[0] for row in layout]:
    sys.exit("secret-files.sh writes no %s: name one of %s" % (only, ", ".join(row[0] for row in layout)))
# Empty while recovery mail, the DDNS updater or the standby sync is off, and
# written empty then, since Authentik reads a missing file as an error and an
# empty one as no password (parse_uri in authentik/lib/config.py at 2026.11.1).
optional = {"CF_EMAIL_SEND_TOKEN", "CF_DDNS_API_TOKEN", "ADGUARD_PASSWORD", "STANDBY_ADGUARD_PASSWORD"}
for folder, gid, files in layout:
    if only and folder != only:
        continue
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
