#!/usr/bin/env bash
# The install order, and the only place it exists. Run as the operator, not
# as root: the steps that need root escalate one by one, so .env stays the
# operator's. The stack is root's Podman, run by systemd (../tools/stack.sh).
#
#   ./scripts/setup.sh                 every step, in order
#   ./scripts/setup.sh --list          the steps
#   ./scripts/setup.sh --from STEP     resume after fixing something
#   ./scripts/setup.sh --only STEP     run one step
#   ./scripts/setup.sh --dry-run       print what would run
#   ./scripts/setup.sh --reload        apply a changed .env to the running stack
#
# Exits 0 with every step done, 1 where a step stopped the run, 2 for an
# option or a step it does not know, and 3 where it went on past one of the
# late steps below, which its last lines name with what tries each again.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/progress.sh
source "${ROOT}/../tools/progress.sh" ||
  { echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2; exit 1; }

# sso comes before plugins: the plugins step fails anything in Jellyfin's
# plugins directory but the pins, and the sso step is what replaces the SSO
# plugin's previous version once its pin moves.
STEPS=(packages preflight env vpn validate storage gpu host firewall seed stack jellyfin firstrun downloads seeding aurral audiobooks sso plugins dashboard transcode ollama schedule backup)
declare -A WHAT=(
  [packages]="Podman and Debian's other packages at their floors (root)"
  [preflight]="the tools, and that .env describes this host"
  [env]="generate every empty secret in .env, or adopt the one an app already holds, and derive each sign-in secret from SSO_SEED"
  [vpn]="with Mullvad, a key registered as one of the account's devices where .env holds none, and the relays .env picks checked"
  [validate]="scripts/validate.sh --install: .env and what it makes, printing only what fails"
  [storage]="partition a blank library disk, or take one labelled media, and mount it for DATA_ROOT and BACKUP_DEST (root)"
  [gpu]="the passed-through card's driver, NVIDIA's container toolkit or the firmware, then GPU and COMPOSE_FILE in .env (root)"
  [host]="the account, the trees, Podman's settings and socket, the networks, the secret files and the OS baseline (root)"
  [firewall]="table inet media, with a 120-second revert unless kept (root)"
  [seed]="qBittorrent's account, key and static port, Jellyfin's known proxy, and SABnzbd's port and keys (root)"
  [stack]="pull and build the images, onboard Aurral and make Audiobookshelf's, autobrr's, Homarr's and qui's accounts before they serve, start everything COMPOSE_PROFILES enables, Janitorr once its keys exist, and make AUTOBRR_API_KEY (root)"
  [jellyfin]="Jellyfin's first run: its wizard, administrator and libraries, JELLYFIN_API_KEY, and Janitorr's account (root)"
  [firstrun]="Seerr's setup, Jellystat's and Dispatcharr's first accounts and Tdarr's libraries, the keys Seerr, Bazarr and Jellystat make, and Janitorr's start (root)"
  [downloads]="the download side's wiring from config/static/downloads/downloads.yaml: logins, categories, root folders, clients, Prowlarr's apps and indexers, SABnzbd, and slskd's state"
  [seeding]="qBittorrent's share limit from .env: by default, stop each torrent as it completes"
  [aurral]="Aurral's download sources, its security and its Lidarr plugin, with the aurral profile on (root)"
  [audiobooks]="Audiobookshelf's sign-in through Authentik, its covers kept apart from the books and its Books library, with the audiobooks profile on (root)"
  [sso]="Jellyfin's sign-in through Authentik, once JELLYFIN_SSO_CLIENT_SECRET is in .env (root)"
  [plugins]="Jellyfin's pinned plugins: Intro Skipper, and no other in its plugins directory (root)"
  [dashboard]="Homarr's groups, permissions, boards and integrations from config/static/homarr/dashboard.yaml, with the homarr profile on (root)"
  [transcode]="prove the NVIDIA card inside Jellyfin, then set Jellyfin to transcode on it (root)"
  [ollama]="with the ollama profile on, pull the pinned model for Inbox Zero, make inbox-zero of it and prove it answers on the card (root)"
  [schedule]="the heal, backup, drill and smoke timers, and the off-box push once configured (root)"
  [backup]="the first archive, which make smoke and its daily timer look for (root)"
)
RELOAD_STEPS=(packages env vpn validate storage gpu host firewall seed stack jellyfin firstrun downloads seeding aurral audiobooks sso plugins dashboard transcode ollama schedule)
# The late steps. The stack serves without each of them, and most rest on
# something outside the VM: Authentik, GitHub, an indexer, a registry. So one
# that fails is named and passed over, and never costs the VM its timers or
# its first archive. jellyfin is not one: it completes the wizard that would
# hand Jellyfin to whoever opened it first, and makes the key most of these
# read.
LATE=(firstrun downloads seeding aurral audiobooks sso plugins dashboard transcode ollama)

mode=all from="" only="" dry=false
while (( $# )); do
  case "$1" in
    --list) for s in "${STEPS[@]}"; do printf '  %-10s %s\n' "${s}" "${WHAT[${s}]}"; done; exit 0 ;;
    --from) from="${2:?--from needs a step}"; shift ;;
    --only) only="${2:?--only needs a step}"; shift ;;
    --dry-run) dry=true ;;
    --reload) mode=reload ;;
    *) echo "unknown option: $1 (see --list)" >&2; exit 2 ;;
  esac
  shift
done

if [[ $EUID -eq 0 ]]; then
  echo "Run this as the operator, not with sudo: .env must stay yours, and the" >&2
  echo "steps that need root ask for it themselves." >&2
  exit 1
fi

as_root() { sudo "$@"; }

# --- steps ------------------------------------------------------------------
# First: every later step runs something this installs. A changed pin moves
# at the next make reload (../tools/host-packages.txt).
step_packages() {
  local tool
  tool="$(cd "${ROOT}/.." && pwd)/tools/host-packages.sh"
  if [[ ! -x "${tool}" ]]; then
    echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2
    return 1
  fi
  as_root "${tool}" "${ROOT}"
}

step_preflight() {
  local missing=()
  for tool in podman nft python3 curl sudo ip; do
    command -v "${tool}" >/dev/null || missing+=("${tool}")
  done
  if (( ${#missing[@]} )); then
    echo "Missing: ${missing[*]}. The packages step installs them: ./scripts/setup.sh --only packages" >&2
    return 1
  fi
  if [[ ! -f .env ]]; then
    cp .env.example .env
    chmod 600 .env
    echo "Created .env from .env.example. Fill it in, then run this again." >&2
    return 1
  fi
  load_env .env
  # A file that agrees with itself can still describe another network.
  # Matched in the shell, not by ip into grep -q: under pipefail, grep leaving
  # at its first match can cost ip a SIGPIPE, which would refuse a sound host.
  if [[ "$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null)" != *" ${VM_MEDIA_HOST}/"* ]]; then
    echo "${LAN_IF} does not hold ${VM_MEDIA_HOST} on this host:" >&2
    ip -4 -br addr >&2
    echo "Every port binds to VM_MEDIA_HOST and the firewall filters LAN_IF, so both must be this VM's." >&2
    return 1
  fi
  [[ -c /dev/net/tun ]] || { echo "/dev/net/tun is missing. gluetun needs it." >&2; return 1; }
  echo "Preflight passed: $(podman --version), ${LAN_IF} holds ${VM_MEDIA_HOST}."
}

# A secret bound to state an app has already written is never replaced: the
# consumers were configured with the old one. An *arr's key is adopted from
# its config.xml instead. Anything else stops, naming the way out.
step_env() {
  load_env .env
  local changed=0
  gen() {
    python3 - "$1" <<'GEN'
import secrets, string, sys
kind = sys.argv[1]
alnum = string.ascii_letters + string.digits
if kind == "hex":
    print(secrets.token_hex(16))
elif kind == "hex32":
    print(secrets.token_hex(32))
elif kind == "qbt":
    print("qbt_" + "".join(secrets.choice(alnum) for _ in range(28)))
elif kind == "tdarr":
    print("tapi_" + secrets.token_hex(16))
elif kind == "user":
    print(secrets.choice(string.ascii_lowercase) +
          "".join(secrets.choice(string.ascii_lowercase + string.digits) for _ in range(11)))
else:
    print("".join(secrets.choice(alnum) for _ in range(int(kind))))
GEN
  }
  put() {
    local key="$1" value="$2"
    # In the environment, which /proc shows only to this account and root. As
    # an argument, every local account could read it while python ran.
    PUT_VALUE="${value}" python3 - .env "${key}" <<'PUT'
import os, sys
path, key = sys.argv[1:]
value = os.environ["PUT_VALUE"]
lines = open(path).read().splitlines()
for i, line in enumerate(lines):
    if line.startswith(key + "="):
        lines[i] = f"{key}={value}"
        break
else:
    lines.append(f"{key}={value}")
open(path, "w").write("\n".join(lines) + "\n")
PUT
    # load_env exported the empty value, and the model a later step reads in
    # this process, validate.sh's, takes its environment over .env, as
    # Compose did.
    export "${key}=${value}"
    changed=1
  }
  # Whether an app has left state at the path, asked as root and answered in
  # words: sudo exits 1 when it cannot authenticate, as test does for a
  # missing path, so no answer stops the step.
  state() {
    local answer
    answer="$(as_root sh -c "if $1; then echo yes; else echo no; fi" sh "$2")" || true
    case "${answer}" in
      yes|no) echo "${answer}" ;;
      *) echo "sudo failed, so whether $2 holds state is unknown. Nothing was generated over it." >&2
         return 1 ;;
    esac
  }
  # A file below CONFIG_ROOT, as root reads it. An app's account owns all
  # below its folder, so it could put a link or a FIFO there: the file is read
  # as ../tools/nofollow.py reads a container's.
  held_file() {
    as_root python3 -I -B - "${ROOT}/../tools" "${CONFIG_ROOT}" "$1" <<'HELD'
import sys
tools, root, rel = sys.argv[1:4]
sys.path.insert(0, tools)
import nofollow
try:
    data = nofollow.read(root, *rel.split("/"))
except OSError as exc:
    sys.exit("%s/%s could not be read: %s. Nothing was adopted from it." % (root, rel, exc.strerror))
sys.stdout.buffer.write(data)
HELD
  }

  local app key file existing held
  for pair in sonarr:SONARR_API_KEY radarr:RADARR_API_KEY prowlarr:PROWLARR_API_KEY \
              lidarr:LIDARR_API_KEY bookshelf:BOOKSHELF_API_KEY; do
    app="${pair%%:*}" key="${pair#*:}"
    [[ -z "${!key:-}" ]] || continue
    file="${CONFIG_ROOT}/${app}/config.xml"
    held="$(state '[ -e "$1" ]' "${file}")" || return 1
    if [[ "${held}" == yes ]]; then
      existing="$(held_file "${app}/config.xml" | python3 -I -c 'import re,sys; m=re.search(r"<ApiKey>([0-9a-f]{32})</ApiKey>", sys.stdin.read()); print(m.group(1) if m else "")')" || return 1
      if [[ -z "${existing}" ]]; then
        echo "${file} exists and holds no API key this can adopt. Set ${key} by hand." >&2
        return 1
      fi
      put "${key}" "${existing}"
      echo "adopted ${key} from ${file}"
    else
      put "${key}" "$(gen hex)"
      echo "generated ${key}"
    fi
  done

  # The *arrs store qBittorrent's password, so one its configuration holds is
  # never replaced. Its API key is stored nowhere but there, and every consumer
  # reads it from .env: the configuration's is adopted, or a new one made,
  # which the seed step then writes into it.
  file="${CONFIG_ROOT}/qbittorrent/qBittorrent/qBittorrent.conf"
  if [[ -z "${QBITTORRENT_PASSWORD:-}" ]]; then
    held="$(state '[ -e "$1" ]' "${file}")" || return 1
    if [[ "${held}" == yes ]]; then
      echo "qBittorrent already has a configuration, and .env lacks its password." >&2
      echo "Put the account you use into .env and run this again, then, with qBittorrent stopped," >&2
      echo "sudo ./scripts/seed.sh --converge. Every *arr that stores the password needs it too." >&2
      return 1
    fi
    put QBITTORRENT_PASSWORD "$(gen 24)"
    echo "generated QBITTORRENT_PASSWORD"
  fi
  if [[ -z "${QBITTORRENT_API_KEY:-}" ]]; then
    held="$(state '[ -e "$1" ]' "${file}")" || return 1
    existing=""
    if [[ "${held}" == yes ]]; then
      # Where qBittorrent reads it, as seed.sh does: [WebUI]'s APIKey, or in a
      # file 5.3.0 has not yet moved, [Preferences]' WebUI\APIKey if present.
      existing="$(held_file qbittorrent/qBittorrent/qBittorrent.conf | python3 -I -c '
import re, sys
section, keys = None, {}
for line in sys.stdin.read().splitlines():
    if line.startswith("[") and line.endswith("]"):
        section = line[1:-1]
    elif "=" in line:
        name, value = line.split("=", 1)
        keys[(section, name)] = value
version = keys.get(("Meta", "MigrationVersion"), "0")
moved = version.isdigit() and int(version) >= 11
key = keys.get(("WebUI", "APIKey"), "") if moved else keys.get(("Preferences", "WebUI\\APIKey"), keys.get(("WebUI", "APIKey"), ""))
print(key if re.fullmatch(r"qbt_[A-Za-z0-9]{28}", key) else "")')" || return 1
    fi
    if [[ -n "${existing}" ]]; then
      put QBITTORRENT_API_KEY "${existing}"
      echo "adopted QBITTORRENT_API_KEY from ${file}"
    else
      put QBITTORRENT_API_KEY "$(gen qbt)"
      echo "generated QBITTORRENT_API_KEY"
    fi
  fi

  # Postgres takes its password once, at initdb. A new one would not open the
  # database the old one created.
  for pair in jellystat-db:JELLYSTAT_DB_PASSWORD dispatcharr-db:DISPATCHARR_DB_PASSWORD; do
    app="${pair%%:*}" key="${pair#*:}"
    [[ -z "${!key:-}" ]] || continue
    held="$(state '[ -n "$(ls -A "$1" 2>/dev/null)" ]' "${CONFIG_ROOT}/${app}")" || return 1
    if [[ "${held}" == yes ]]; then
      echo "${CONFIG_ROOT}/${app} holds a database, and ${key} is empty." >&2
      echo "Restore the old .env's value, or remove that directory to start the database afresh." >&2
      return 1
    fi
    put "${key}" "$(gen 32)"
    echo "generated ${key}"
  done
  # Homarr encrypts its integration secrets with this key. A new one would not
  # open the ones its database holds.
  if [[ -z "${HOMARR_SECRET_ENCRYPTION_KEY:-}" ]]; then
    held="$(state '[ -e "$1" ]' "${CONFIG_ROOT}/homarr/db/db.sqlite")" || return 1
    if [[ "${held}" == yes ]]; then
      echo "${CONFIG_ROOT}/homarr/db holds Homarr's database, and HOMARR_SECRET_ENCRYPTION_KEY is empty." >&2
      echo "Restore the old .env's value, or set a new one (openssl rand -hex 32) and run make dashboard," >&2
      echo "which writes every secret Homarr keeps again." >&2
      return 1
    fi
    put HOMARR_SECRET_ENCRYPTION_KEY "$(gen hex32)"
    echo "generated HOMARR_SECRET_ENCRYPTION_KEY"
  fi
  # qui encrypts what it stores with a key taken from this. A new one would
  # not open qBittorrent's API key in its database.
  if [[ -z "${QUI_SESSION_SECRET:-}" ]]; then
    held="$(state '[ -e "$1" ]' "${CONFIG_ROOT}/qui/qui.db")" || return 1
    if [[ "${held}" == yes ]]; then
      echo "${CONFIG_ROOT}/qui holds qui's database, and QUI_SESSION_SECRET is empty." >&2
      echo "Restore the old .env's value, or set a new one (openssl rand -hex 32) and give qui" >&2
      echo "qBittorrent's API key again, in Settings, Instances." >&2
      return 1
    fi
    put QUI_SESSION_SECRET "$(gen hex32)"
    echo "generated QUI_SESSION_SECRET"
  fi
  [[ -n "${JELLYSTAT_JWT_SECRET:-}" ]] || { put JELLYSTAT_JWT_SECRET "$(gen 48)"; echo "generated JELLYSTAT_JWT_SECRET"; }
  # Only the first password of qui's account: qui-account.sh leaves one that
  # exists alone.
  [[ -n "${QUI_PASSWORD:-}" ]] || { put QUI_PASSWORD "$(gen 24)"; echo "generated QUI_PASSWORD"; }
  # The same for autobrr's account (autobrr-account.sh), whose name is admin.
  [[ -n "${AUTOBRR_USER:-}" ]] || { put AUTOBRR_USER admin; echo "set AUTOBRR_USER to admin"; }
  [[ -n "${AUTOBRR_PASSWORD:-}" ]] || { put AUTOBRR_PASSWORD "$(gen 24)"; echo "generated AUTOBRR_PASSWORD"; }
  # Only the first login downloads.sh gives Prowlarr and each *arr that has
  # none: one that exists is left alone. Its name is admin.
  [[ -n "${ARR_USER:-}" ]] || { put ARR_USER admin; echo "set ARR_USER to admin"; }
  [[ -n "${ARR_PASSWORD:-}" ]] || { put ARR_PASSWORD "$(gen 24)"; echo "generated ARR_PASSWORD"; }
  # Dispatcharr's cache keeps nothing across a restart, so a new password
  # costs nothing.
  [[ -n "${DISPATCHARR_REDIS_PASSWORD:-}" ]] || { put DISPATCHARR_REDIS_PASSWORD "$(gen 32)"; echo "generated DISPATCHARR_REDIS_PASSWORD"; }
  # Only the first passwords of Jellystat's and Dispatcharr's accounts, which
  # firstrun.sh makes: one that exists is left alone. Janitorr's is given
  # again by the jellyfin step wherever Jellyfin refuses it, and travels in
  # Janitorr's YAML, so it is letters and digits.
  [[ -n "${JELLYSTAT_USER:-}" ]] || { put JELLYSTAT_USER admin; echo "set JELLYSTAT_USER to admin"; }
  [[ -n "${JELLYSTAT_PASSWORD:-}" ]] || { put JELLYSTAT_PASSWORD "$(gen 24)"; echo "generated JELLYSTAT_PASSWORD"; }
  [[ -n "${DISPATCHARR_USER:-}" ]] || { put DISPATCHARR_USER admin; echo "set DISPATCHARR_USER to admin"; }
  [[ -n "${DISPATCHARR_PASSWORD:-}" ]] || { put DISPATCHARR_PASSWORD "$(gen 24)"; echo "generated DISPATCHARR_PASSWORD"; }
  [[ -n "${JANITORR_JELLYFIN_USER:-}" ]] || { put JANITORR_JELLYFIN_USER janitorr; echo "set JANITORR_JELLYFIN_USER to janitorr"; }
  [[ -n "${JANITORR_JELLYFIN_PASSWORD:-}" ]] || { put JANITORR_JELLYFIN_PASSWORD "$(gen 32)"; echo "generated JANITORR_JELLYFIN_PASSWORD"; }
  # Seeded into Tdarr's configuration once. A later one is simply a new key.
  [[ -n "${TDARR_API_KEY:-}" ]] || { put TDARR_API_KEY "$(gen tdarr)"; echo "generated TDARR_API_KEY"; }
  # Tdarr's admin password, seeded as the server first starts, and given by
  # the firstrun step to an admin whose password is still the key.
  [[ -n "${TDARR_ADMIN_PASSWORD:-}" ]] || { put TDARR_ADMIN_PASSWORD "$(gen 24)"; echo "generated TDARR_ADMIN_PASSWORD"; }
  # SABnzbd's keys, which seed.sh writes into sabnzbd.ini before its first
  # start. Once the file exists, they are adopted from it.
  file="${CONFIG_ROOT}/sabnzbd/sabnzbd.ini"
  for pair in api_key:SABNZBD_API_KEY nzb_key:SABNZBD_NZB_KEY; do
    app="${pair%%:*}" key="${pair#*:}"
    [[ -z "${!key:-}" ]] || continue
    held="$(state '[ -e "$1" ]' "${file}")" || return 1
    if [[ "${held}" == yes ]]; then
      existing="$(held_file sabnzbd/sabnzbd.ini | python3 -I -c '
import re, sys
m = re.search(r"^%s = ([0-9a-f]{32})[ \t]*$" % sys.argv[1], sys.stdin.read(), re.M)
print(m.group(1) if m else "")' "${app}")" || return 1
      if [[ -z "${existing}" ]]; then
        echo "${file} exists and holds no ${app} this can adopt. Set ${key} by hand." >&2
        return 1
      fi
      put "${key}" "${existing}"
      echo "adopted ${key} from ${file}"
    else
      put "${key}" "$(gen hex)"
      echo "generated ${key}"
    fi
  done
  # soularr's key for slskd, rendered into both configurations. A new one
  # reaches both at their next start.
  [[ -n "${SLSKD_API_KEY:-}" ]] || { put SLSKD_API_KEY "$(gen hex)"; echo "generated SLSKD_API_KEY"; }
  # Aurral's: its key for slskd, rendered into slskd's configuration as
  # soularr's is, its administrator key, which scripts/aurral.sh configures
  # it with, and the password of the account that script makes before
  # Aurral first serves. That account's password is only the first: one
  # that exists is left alone. Its client ID too, the gateway's fixed
  # aurral, which a .env from before Aurral lacks while the seed below
  # derives its secret, and validate.sh refuses the one without the other.
  [[ -n "${AURRAL_SLSKD_API_KEY:-}" ]] || { put AURRAL_SLSKD_API_KEY "$(gen hex)"; echo "generated AURRAL_SLSKD_API_KEY"; }
  [[ -n "${AURRAL_API_KEY:-}" ]] || { put AURRAL_API_KEY "$(gen hex32)"; echo "generated AURRAL_API_KEY"; }
  [[ -n "${AURRAL_ADMIN_USER:-}" ]] || { put AURRAL_ADMIN_USER admin; echo "set AURRAL_ADMIN_USER to admin"; }
  [[ -n "${AURRAL_ADMIN_PASSWORD:-}" ]] || { put AURRAL_ADMIN_PASSWORD "$(gen 24)"; echo "generated AURRAL_ADMIN_PASSWORD"; }
  [[ -n "${AURRAL_SSO_CLIENT_ID:-}" ]] || { put AURRAL_SSO_CLIENT_ID aurral; echo "set AURRAL_SSO_CLIENT_ID to aurral"; }
  # Audiobookshelf's root account, which scripts/audiobookshelf.sh makes
  # before Audiobookshelf first serves anyone and signs in as on every run,
  # and its client ID, the gateway's fixed audiobookshelf, for the same
  # reason as Aurral's.
  [[ -n "${AUDIOBOOKSHELF_ADMIN_USER:-}" ]] || { put AUDIOBOOKSHELF_ADMIN_USER admin; echo "set AUDIOBOOKSHELF_ADMIN_USER to admin"; }
  [[ -n "${AUDIOBOOKSHELF_ADMIN_PASSWORD:-}" ]] || { put AUDIOBOOKSHELF_ADMIN_PASSWORD "$(gen 24)"; echo "generated AUDIOBOOKSHELF_ADMIN_PASSWORD"; }
  [[ -n "${AUDIOBOOKSHELF_SSO_CLIENT_ID:-}" ]] || { put AUDIOBOOKSHELF_SSO_CLIENT_ID audiobookshelf; echo "set AUDIOBOOKSHELF_SSO_CLIENT_ID to audiobookshelf"; }
  # qui's client ID, for the same reason.
  [[ -n "${QUI_SSO_CLIENT_ID:-}" ]] || { put QUI_SSO_CLIENT_ID qui; echo "set QUI_SSO_CLIENT_ID to qui"; }
  # Soulseek makes an account at its first login, with whatever password
  # that login gives, and slskd sends it to Soulseek's server unencrypted,
  # so it is one used nowhere else. A new pair is simply a new account.
  [[ -n "${SLSKD_SOULSEEK_USERNAME:-}" ]] || { put SLSKD_SOULSEEK_USERNAME "$(gen user)"; echo "generated SLSKD_SOULSEEK_USERNAME"; }
  [[ -n "${SLSKD_SOULSEEK_PASSWORD:-}" ]] || { put SLSKD_SOULSEEK_PASSWORD "$(gen 24)"; echo "generated SLSKD_SOULSEEK_PASSWORD"; }
  # Seerr and Bazarr make their keys as they first start, and the firstrun
  # step adopts each from its settings: one made here would be neither's.

  # Each sign-in secret, derived from SSO_SEED as the gateway derives its own
  # copy from MEDIA_SSO_SEED, where .env holds none (../tools/sso-secret.py).
  # Without the seed, each stays as it is: Jellyfin, qui, Aurral and
  # Audiobookshelf keep their own logins while theirs is empty, and Homarr
  # has none.
  local keys rc=0 value
  keys="$(python3 -I ../tools/sso-secret.py vm .env media)" || rc=$?
  if (( rc == 3 )) && [[ -t 0 ]]; then
    echo "Jellyfin, Homarr, qui, Aurral and Audiobookshelf sign in through Authentik by clients of the gateway's, and both sides"
    echo "derive each secret from one seed: MEDIA_SSO_SEED in the gateway's .env, which its make vm-env"
    echo "carries here through make env-import (docs/02-install.md, section 3). Or paste it now, or press"
    echo "Enter to leave them on their own logins for now."
    while :; do
      read -r -s -p "SSO_SEED: " value || { echo; return 1; }
      echo
      [[ -z "${value}" || "${value}" =~ ^[A-Za-z0-9._~-]{32,}$ ]] && break
      echo "  Not that: it is 32 or more of A-Z a-z 0-9 . _ ~ -, as the gateway makes it. Again."
    done
    if [[ -n "${value}" ]]; then
      put SSO_SEED "${value}"
      rc=0
      keys="$(python3 -I ../tools/sso-secret.py vm .env media)" || rc=$?
    fi
  fi
  case "${rc}" in
    0) ;;
    3) echo "SSO_SEED is empty, so no sign-in secret is derived: each app keeps its own login (docs/02-install.md)." ;;
    *) return 1 ;;
  esac
  if [[ -n "${keys}" ]]; then
    while IFS= read -r value; do echo "derived ${value} from SSO_SEED"; done <<<"${keys}"
    load_env .env
    changed=1
  fi

  chmod 600 .env
  (( changed )) || echo "Every secret is already set."
}

# mullvad.sh writes .env, and the steps after read this process's
# environment over it, as validate.sh does.
step_vpn() { ./scripts/mullvad.sh; load_env .env; }
# Janitorr's keys may still be empty here: the steps after this make them.
step_validate() { FIRSTRUN_AHEAD=1 ./scripts/validate.sh --install; }
step_storage() { as_root ./scripts/storage.sh; }
step_gpu() { as_root ./scripts/gpu.sh; }
step_host() { as_root ./scripts/host-prep.sh; }
step_firewall() {
  if [[ "${mode}" == reload ]] && as_root ./scripts/firewall.sh --check; then
    return 0
  fi
  as_root ./scripts/firewall.sh
}
# The same at a reload: a file that exists is only compared, and one an app
# has not written yet is seeded, since the stack step then starts the app.
# A profile turned on since the last run, usenet's SABnzbd among them, needs
# its file before that first start.
step_seed() { as_root ./scripts/seed.sh; }
step_stack() {
  # Resumed with --from, no earlier step has read .env into this process.
  load_env .env
  local stack="${ROOT}/../tools/stack.sh"
  as_root "${stack}" "${ROOT}" pull
  # The images made here over upstream's (images/): pulled from the estate's
  # registry where CI published them for exactly these files and this
  # .env's DOMAIN, else built here (tools/images.sh). The pull above passes
  # over them. Every time, not once: a tag names the upstream release, not
  # the icons it was built with, and a pull or a build that nothing changed
  # takes seconds.
  as_root "${ROOT}/../tools/images.sh" "${ROOT}"
  # Homarr and Aurral offer their onboarding, and Audiobookshelf its root
  # account, to whoever claims it first on a database without their account,
  # so each is done before its unit starts it (homarr.sh, aurral.sh,
  # audiobookshelf.sh).
  as_root ./scripts/homarr.sh --bootstrap
  as_root ./scripts/qui-account.sh
  as_root ./scripts/autobrr-account.sh
  as_root ./scripts/aurral.sh --onboard
  as_root ./scripts/audiobookshelf.sh --init
  # Dispatcharr's Postgres starts only once its directory exists, which this
  # makes, the all-in-one image's database carried into it first
  # (scripts/dispatcharr-db.sh).
  as_root ./scripts/dispatcharr-db.sh
  # The units, rendered from the stacks and .env: those of services
  # COMPOSE_PROFILES no longer enables stopped and removed, the rest started,
  # each restarted whose unit or environment changed, or that started before
  # Podman's settings last did, or a secret file host-prep.sh writes for it
  # to read as it starts: gluetun's WireGuard key, qui's session secret, the
  # Dozzle agent's pair. gluetun's members restart with it. Each is waited
  # for until it is healthy (tools/stack.sh). Janitorr's configuration
  # cannot be rendered without each key it reads, so while one is missing
  # it is left out here, and the firstrun step starts it once they exist.
  local profiles="${COMPOSE_PROFILES:-}" waits
  waits="$(janitorr_waits)"
  if [[ -n "${waits}" ]]; then
    profiles="$(tr -d ' ' <<<",${profiles}," | sed 's/,janitorr,/,/g; s/^,//; s/,$//')"
    echo "Janitorr waits for $(paste -sd ' ' <<<"${waits}"), which the jellyfin and firstrun steps make: firstrun starts it."
  fi
  as_root env COMPOSE_PROFILES="${profiles}" "${stack}" "${ROOT}" up
  # autobrr makes its keys only once it serves, as its account: before
  # seeding and dashboard, which read autobrr with this one.
  as_root ./scripts/autobrr-account.sh --key
}
# Before downloads, which connects Jellyfin to each *arr by the key this
# makes, and sso, which configures the plugin with it.
step_jellyfin() { as_root ./scripts/jellyfin-setup.sh; }
# After jellyfin, whose administrator Seerr's setup signs in as and whose key
# Jellystat's is made with, and before downloads and dashboard, which read
# the keys this makes.
step_firstrun() { as_root ./scripts/firstrun.sh; }
step_downloads() { ./scripts/downloads.sh; }
step_seeding() { ./scripts/qbittorrent-seeding.sh; }
# After downloads, which makes the category Aurral files its torrents and
# Usenet downloads under, and firstrun, which makes Lidarr's key.
step_aurral() { as_root ./scripts/aurral.sh; }
step_audiobooks() { as_root ./scripts/audiobookshelf.sh; }
step_plugins() { as_root ./scripts/jellyfin-plugins.sh; }
step_sso() { as_root ./scripts/jellyfin-sso.sh; }
step_dashboard() { as_root ./scripts/homarr.sh; }
step_transcode() { as_root ./scripts/jellyfin-transcode.sh; }
step_ollama() { as_root ./scripts/ollama.sh; }
step_schedule() { as_root ./scripts/schedule.sh; }
# smoke.sh fails while BACKUP_DEST holds no archive from the last 27 hours,
# and the timer's first is tonight's. Not a reload step: a running stack has
# one.
step_backup() { as_root ./scripts/backup.sh; }

# --- run --------------------------------------------------------------------
if [[ "${mode}" == reload ]]; then
  run=("${RELOAD_STEPS[@]}")
else
  run=("${STEPS[@]}")
fi
# Each name is looked for in a here-string, not piped from printf: grep -q
# leaving at its first match can cost printf a SIGPIPE, and under pipefail a
# step that exists would then read as unknown, now and then.
steps="$(printf '%s\n' "${run[@]}")"
if [[ -n "${only}" ]]; then
  grep -qxF -- "${only}" <<<"${steps}" || { echo "No step '${only}' (see --list)." >&2; exit 2; }
  run=("${only}")
elif [[ -n "${from}" ]]; then
  grep -qxF -- "${from}" <<<"${steps}" || { echo "No step '${from}' (see --list)." >&2; exit 2; }
  while [[ "${run[0]}" != "${from}" ]]; do run=("${run[@]:1}"); done
fi

# What tries a late step again. While firstrun's keys are missing, downloads
# and dashboard pass without what reads them.
tries_again() {
  case "$1" in
    firstrun) echo "make firstrun, then make downloads and make dashboard, which read the keys it makes" ;;
    *) echo "make $1" ;;
  esac
}
is_late() { [[ " ${LATE[*]} " == *" $1 "* ]]; }
# The status of a command Ctrl-C or the session's end stopped. Under sudo
# only the command gets the signal, so the shell that ran it sees this alone.
interrupted() { [[ "$1" =~ ^(129|130|131|143)$ ]]; }

# The late steps this run went on without, a line for each with what tries it
# again.
missed=()
print_missed() {
  local m
  for m in "${missed[@]}"; do printf '  %-10s  %s\n' "${m}" "$(tries_again "${m}")"; done
}
# With FROM_PI=1 the Pi's make proxmox-vm runs this. It is what to run again
# after a failure, it runs the smoke test next itself, and it reads those
# lines from this file, for its own end.
LEFT=.setup-left
# The step's own status is not the run's, where 3 is a run that went on.
step_failed() {
  local rc=$? again="./scripts/setup.sh --from ${s}"
  [[ "${mode}" != reload ]] || again+=" --reload"
  [[ "${FROM_PI:-}" != 1 ]] || again="make proxmox-vm VM=media, on the Pi"
  progress_fail "stopped at ${s}"
  echo "Step '${s}' failed. Fix it, then: ${again}" >&2
  if (( ${#missed[@]} )); then
    echo "Before it, the run went on without these, and this tries each again:" >&2
    print_missed >&2
  fi
  interrupted "${rc}" || exit 1
}
${dry} || rm -f "${LEFT}"
progress_start "${#run[@]}"
for s in "${run[@]}"; do
  progress_step "${s}" "${WHAT[${s}]}"
  ${dry} && continue
  trap step_failed EXIT
  # Called bare: as a condition, set -e would be off for the whole step, and
  # a command failing part-way through it would pass unnoticed. A late step
  # is called bare as well, in a shell of its own, which is all it ends.
  if [[ -n "${only}" ]] || ! is_late "${s}"; then
    "step_${s}"
  else
    set +e
    (set -e; "step_${s}")
    rc=$?
    set -e
    ! interrupted "${rc}" || exit "${rc}"
    if (( rc )); then
      missed+=("${s}")
      progress_miss
      echo "Step '${s}' failed, as it says above, and the run goes on without it." >&2
    fi
  fi
  trap - EXIT
done
if (( ${#missed[@]} )); then
  [[ "${FROM_PI:-}" != 1 ]] || print_missed >"${LEFT}"
  progress_end "done, but for ${#missed[@]} of its steps"
  echo "The rest is in place, the timers too. Each step that failed says why above, and" >&2
  echo "sudo make smoke fails until it passes. What tries it again:" >&2
  print_missed >&2
  exit 3
fi
progress_end "done"
[[ -n "${only}" || "${FROM_PI:-}" == 1 ]] || ${dry} || echo "Next: sudo make smoke proves the result, and its daily timer runs it from now on."
