#!/usr/bin/env bash
# Each host's checkout as its install leaves it before the validate step, its
# .env written by the programs that write it there: the Pi's and the standby's
# setup.sh, the Pi's make vm-env into each VM's make env-import and each VM's
# setup.sh. The operator answers what an install requires and presses Enter at
# the rest, so every other value is as .env.example ships it, often empty. The
# fixtures set nearly every value, so a rule that an install's .env trips
# passes on them, and tests/validate.sh checks these in runs of their own.
#
#   tests/install-env.sh DIR        makes DIR from what git tracks here and any
#                                   new file it does not ignore
#   tests/install-env.sh DIR TREE   from TREE, a scratch copy of the tree
#
# DIR/<host>/<host>/.env is that host's, which tests/sandbox.sh fresh --install
# gives its box. DIR/gateway is the Pi before it has a Proxmox host, and
# DIR/gateway-vms the same Pi once make proxmox-vm has given it the VMs.
# DIR/media-profiles is a media VM whose Pi names every profile it has, which
# asks its install for nothing more. Needs python3, make and openssl, and
# changes nothing but DIR.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
(($# == 1 || $# == 2)) || { echo "usage: $0 DIR [TREE]" >&2; exit 2; }
mkdir -- "$1" || exit 2
OUT="$(cd "$1" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "${scratch:?}"' EXIT
if (($# == 2)); then
  TREE="$(cd "$2" && pwd)"
else
  TREE="${scratch}/tree"
  mkdir "${TREE}"
  (cd "${ROOT}" && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf -) |
    tar -xf - -C "${TREE}"
fi

# --- the hosts ----------------------------------------------------------------
# The Pi clones the whole estate. Every other host's checkout is sparse: the
# files at the root, tools/ and its own directory.
checkout() {
  mkdir "${OUT}/$1"
  if [[ "$1" == gateway ]]; then
    cp -a "${TREE}/." "${OUT}/$1/"
  else
    find "${TREE}" -maxdepth 1 -type f -exec cp -p -t "${OUT}/$1" {} +
    cp -a "${TREE}/tools" "${TREE}/${1%%-*}" "${OUT}/$1/"
  fi
  rm -f "${OUT:?}/${1:?}"/*/.env
}

# KEY=VALUE for each KEY of a fixture's: what the operator types, or an account
# gives. An empty one would make another install than the one meant.
given() {
  local fixture="$1" key
  shift
  for key; do
    grep "^${key}=." "${TREE}/tests/fixtures/${fixture}.env" ||
      { echo "tests/fixtures/${fixture}.env gives no ${key}." >&2; return 1; }
  done
}

# KEY=VALUE lines written into the .env of the directory named, as
# gateway/scripts/vm-install.sh writes the operator's answers.
put() {
  (cd "${OUT}/$1" && python3 -I -c '
import sys
sys.path.insert(0, "../tools")
from envfile import load, save
save(".env", load(".env")[0], [line.rstrip("\n").split("=", 1) for line in sys.stdin])')
}

# What the steps ask of the host: root, volumes an earlier install left, the
# LAN's interface and the time zone.
mkdir "${scratch}/bin" "${scratch}/home"
lan="$(given gateway LAN_IF PI_LAN_IP LAN_SUBNET ROUTER_IP TZ)"
cat >"${scratch}/bin/sudo" <<'SUDO'
#!/bin/sh
while case "${1:-}" in -*) true ;; *) false ;; esac; do shift; done
[ $# -eq 0 ] || exec "$@"
SUDO
cat >"${scratch}/bin/podman" <<'PODMAN'
#!/bin/sh
[ "$*" = "volume ls -q" ] || { echo "tests/install-env.sh answers no podman $*" >&2; exit 1; }
PODMAN
cat >"${scratch}/bin/ip" <<IP
#!/bin/sh
${lan}
case "\$*" in
  "-4 route show default") echo "default via \${ROUTER_IP} dev \${LAN_IF}" ;;
  "-4 -o addr show dev \${LAN_IF} scope global") echo "2: \${LAN_IF} inet \${PI_LAN_IP}/\${LAN_SUBNET#*/} scope global \${LAN_IF}" ;;
  *) echo "tests/install-env.sh answers no ip \$*" >&2; exit 1 ;;
esac
IP
cat >"${scratch}/bin/timedatectl" <<TIMEDATECTL
#!/bin/sh
${lan}
echo "\${TZ}"
TIMEDATECTL
chmod 755 "${scratch}/bin/"*

# Runs a command on a terminal. A line left open is a question, answered with
# the value of the variable it opens with, else with Enter. A question asked
# again has refused its answer.
cat >"${scratch}/answer.py" <<'ANSWER'
import os, pty, re, select, signal, sys, time

answers = dict(line.split("=", 1) for line in os.environ.pop("ANSWERS").splitlines())
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
line, asked, wrong, deadline = "", set(), "", time.monotonic() + 120
while True:
    if select.select([fd], [], [], 0.3)[0]:
        try:
            data = os.read(fd, 65536).decode(errors="replace")
        except OSError:
            data = ""
        if not data:
            break
        sys.stdout.write(data.replace("\r", ""))
        sys.stdout.flush()
        line = (line + data).split("\n")[-1]
    elif re.search(r"[]:?] $", line) and line not in asked:
        asked.add(line)
        os.write(fd, answers.get(re.match(r" *([A-Z0-9_]*)", line).group(1), "").encode() + b"\r")
        line = ""
    elif line in asked or time.monotonic() > deadline:
        wrong = "asked again: " + line if line in asked else "no end after two minutes, at: " + line
        os.kill(pid, signal.SIGKILL)
        break
status = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
if wrong:
    sys.exit("\ntests/install-env.sh: " + wrong)
sys.exit(1 if status else 0)
ANSWER
ANSWERS="$(given gateway DOMAIN ACME_EMAIL CF_DNS_API_TOKEN WG_HOST)"

# A command in a host's directory as the operator, whom a VM's setup.sh
# requires to be an ordinary account, in an environment and home of its own.
operator() {
  local dir="$1/${1%%-*}" as=()
  shift
  ((EUID)) || as=(unshare --map-user=1000 --map-group=1000)
  (cd "${OUT}/${dir}" && "${as[@]}" env -i PATH="${scratch}/bin:${PATH}" HOME="${scratch}/home" \
    LANG=C.UTF-8 TERM=dumb ANSWERS="${ANSWERS}" "$@")
}

# The steps setup.sh takes before validate, but for packages and preflight,
# which read and change the host and never .env.
before_validate() {
  local dir="${1%%-*}" list step
  list="$(operator "$1" ./scripts/setup.sh --list)"
  for step in $(awk '$1 == "validate" { exit } $1 !~ /^(STEP|packages|preflight)$/ { print $1 }' <<<"${list}"); do
    echo "== $1: ${step}"
    if [[ "${dir} ${step}" == "media vpn" ]]; then
      # Mullvad gives a VM these for the household's account number.
      given media WIREGUARD_PRIVATE_KEY WIREGUARD_ADDRESSES | put "$1/media"
    else
      operator "$1" python3 -I "${scratch}/answer.py" ./scripts/setup.sh --only "${step}"
    fi
  done
}

# --- the installs ---------------------------------------------------------------
checkout gateway
before_validate gateway
while IFS= read -r answer; do
  grep -qxF -- "${answer}" "${OUT}/gateway/gateway/.env" ||
    { echo "The Pi's setup asked no question that took ${answer%%=*}." >&2; exit 1; }
done <<<"${ANSWERS}"

# The standby's setup stops for these, which its operator sets by hand.
checkout standby
before_validate standby
given standby LAN_IF LAN_SUBNET ROUTER_IP PI_LAN_IP ADMIN_SUBNET DOMAIN STANDBY_LAN_IP DNS_VIP | put standby/standby

# What make proxmox-vm writes on the Pi, whose personal VM must be given a
# recipient for its backups. DOZZLE_REMOTE_AGENTS is written only for a VM
# whose profiles name logs, as none does as shipped.
cp -a "${OUT}/gateway" "${OUT}/gateway-vms"
given gateway PROXMOX_HOST VM_MEDIA_HOST VM_APPS_HOST VM_PERSONAL_HOST VM_RENOVATE_HOST \
  RENOVATE_STATUS_KEY RENOVATE_HOST_KEY | put gateway-vms/gateway
grep -q '^BACKUP_AGE_RECIPIENT=.' "${OUT}/gateway-vms/gateway/.env" ||
  given gateway-failover BACKUP_AGE_RECIPIENT | put gateway-vms/gateway

# Then on each VM, the operator's answers with it: SearXNG's contact, which is
# the Pi's own on Enter, and Renovate's token. The Omada devices are asked for
# only while the omada profile is on.
asks="$(grep -oE 'vm_put [a-z]+( [A-Z_]+)+' "${TREE}/gateway/scripts/vm-install.sh" | sort | paste -sd ,)"
[[ "${asks}" == "vm_put apps SEARXNG_CONTACT_URL OMADA_DEVICES,vm_put renovate RENOVATE_TOKEN" ]] ||
  { echo "gateway/scripts/vm-install.sh writes other answers than these: ${asks}" >&2; exit 1; }
profiles="$(bash -c 'ROOT="$1"; source "$1/scripts/lib.sh"; echo "${KNOWN_PROFILES:?}"' _ "${TREE}/media")"
for name in media media-profiles apps personal renovate; do
  vm="${name%%-*}"
  echo "== ${name}: the Pi's values and the operator's"
  checkout "${name}"
  (cd "${OUT}/gateway-vms/gateway" && python3 -I ../tools/vm-env.py export "${vm}") |
    (cd "${OUT}/${name}/${vm}" && make -s env-import)
  case "${name}" in
    media-profiles) echo "COMPOSE_PROFILES=${profiles// /,}" | put media-profiles/media ;;
    apps) sed -n 's/^SECURITY_CONTACT=/SEARXNG_CONTACT_URL=/p' "${OUT}/gateway-vms/gateway/.env" | put apps/apps ;;
    renovate) given renovate RENOVATE_TOKEN | put renovate/renovate ;;
  esac
  before_validate "${name}"
done
