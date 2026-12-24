#!/usr/bin/env bash
# Runs scripts/proxmox-host.sh on the Proxmox host from the Pi's checkout,
# whose .env names the host and holds ALERT_URL (docs/08-proxmox.md §6):
#
#   make proxmox-host [CHECK=1] [ARGS='<proxmox-host.sh's options>']
#   scripts/proxmox-ssh.sh [<proxmox-host.sh's options>]
#
# The script travels to root over SSH, on stdin, with ALERT_URL ahead of it,
# so neither machine's process list shows the URL. Each argument is split at
# its spaces into the script's options. After a run, the ssh of the account
# that ran this takes the host's post-quantum host key, ML-DSA-44 with
# Ed25519, and no other:
# - the key the run printed, over a session known_hosts already vouched for,
#   added to known_hosts where it is missing, hashed where ssh hashes,
# - ~/.ssh/config.d/selfhost-proxmox.conf naming it alone for the host,
#   included by the first line of ~/.ssh/config, ahead of the account's own,
# - a fresh login, proving the hold and the host's new policy both, or the
#   file put back as it was.
# The key reaches known_hosts before the file names it alone: ssh takes a host
# it knows by other kinds of key alone to have changed its key. With --check,
# the host compares alone, and this side notes whether the account is held.
set -euo pipefail
umask 077

[[ "${HOME:-}" == /* ]] || { echo "HOME names no directory, so this account's ssh files cannot be found." >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
PQ_ALG=ssh-mldsa44-ed25519
HOLD="${HOME}/.ssh/config.d/selfhost-proxmox.conf"
CONFIG="${HOME}/.ssh/config"
INCLUDE="Include config.d/selfhost-proxmox.conf"

[[ -f .env ]] || { echo "Missing ${ROOT}/.env: copy .env.example" >&2; exit 1; }
env_value() { sed -n "s/^${1}=//p" .env | tail -n 1; }
host="$(env_value PROXMOX_HOST)"
[[ -n "${host}" ]] || { echo "PROXMOX_HOST is empty in .env: set it to the host's address (docs/08-proxmox.md §1)." >&2; exit 1; }
[[ "${host}" =~ ^[A-Za-z0-9][A-Za-z0-9.:-]*$ ]] ||
  { echo "PROXMOX_HOST in .env is no address ssh can take: ${host}" >&2; exit 1; }
alert="$(env_value ALERT_URL)"

opts=()
for arg in "$@"; do
  read -ra words <<<"${arg}"
  opts+=("${words[@]}")
done
check=0
for o in "${opts[@]}"; do
  if [[ "${o}" == --check ]]; then check=1; fi
done

work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT

pq_client() { grep -qx "${PQ_ALG}" < <(ssh -Q HostKeyAlgorithms 2>/dev/null); }

# A setting as ssh takes it for the host, after every file it reads.
ssh_conf() {
  local c
  c="$(ssh -G "${host}" 2>/dev/null)" || return 0
  awk -v k="$1" '$1 == k && !n { print $2; n = 1 }' <<<"${c}"
}

if [[ -z "${alert}" ]]; then
  echo "ALERT_URL is empty in .env, so the run sends the host none. make ntfy points it at the Pi's ntfy (docs/08-proxmox.md §9)."
fi
remote="bash -s --"
if (( ${#opts[@]} )); then remote+="$(printf ' %q' "${opts[@]}")"; fi
set +e
{ printf 'ALERT_URL=%q\n' "${alert}"; cat scripts/proxmox-host.sh; } |
  ssh -o ConnectTimeout=10 root@"${host}" "${remote}" | tee "${work}/run"
status=("${PIPESTATUS[@]}")
set -e
rc="${status[1]}"
if (( rc == 255 )); then
  echo "ssh could not run the script on root@${host}, as it says above. A host asleep in its quiet hours answers again after make wake (docs/08-proxmox.md §14)." >&2
  if [[ -f "${HOLD}" ]]; then
    echo "While ${HOLD} names the host, this account refuses it unless it offers its post-quantum host key, which a reinstalled host lacks (docs/failure-modes.md)." >&2
  fi
  exit "${rc}"
fi

if (( check )); then
  (( rc <= 1 )) || exit "${rc}"
  if ! pq_client; then
    echo "NOTE  this machine's OpenSSH cannot check a post-quantum host key: make packages brings it to 10.6 or later"
  elif [[ "$(ssh_conf hostkeyalgorithms)" == "${PQ_ALG}" ]]; then
    echo "OK    this account's ssh takes ${host}'s post-quantum host key alone"
  else
    echo "NOTE  this account's ssh takes ${host}'s Ed25519 host key too: make proxmox-host has it take the post-quantum one alone"
  fi
  exit "${rc}"
fi
(( rc == 0 )) || exit "${rc}"

if ! pq_client; then
  echo "This machine's $(ssh -V 2>&1 | cut -d' ' -f1 | tr -d ,) cannot check a post-quantum host key, so its ssh still takes ${host}'s Ed25519 one." >&2
  echo "make packages brings OpenSSH here to 10.6 or later. Then run this again." >&2
  exit 1
fi
key="$(awk -v a="${PQ_ALG}" '/known_hosts file takes them/ { k = 1; next } k && $1 == a && !n { print $1, $2; n = 1 }' "${work}/run")"
[[ -n "${key}" ]] || { echo "The run printed no post-quantum host key, so this account's ssh still takes ${host}'s Ed25519 one." >&2; exit 1; }
printf '%s\n' "${key}" >"${work}/key.pub"
fp="$(ssh-keygen -l -f "${work}/key.pub" 2>/dev/null | awk '{ print $2 }')" || fp=""
[[ -n "${fp}" ]] || { echo "ssh-keygen cannot read the post-quantum host key the run printed, so nothing here was changed." >&2; exit 1; }

# known_hosts as ssh names the host in it: by HostKeyAlias, or by its name,
# bracketed with the port where that is not 22.
kh="$(ssh_conf userknownhostsfile)"
name="$(ssh_conf hostname)"
port="$(ssh_conf port)"
alias="$(ssh_conf hostkeyalias)"
[[ -n "${kh}" && -n "${name}" ]] ||
  { echo "ssh -G could not read this account's settings for ${host}, so nothing here was changed." >&2; exit 1; }
if [[ -n "${alias}" && "${alias}" != none ]]; then
  name="${alias}"
elif [[ -n "${port}" && "${port}" != 22 ]]; then
  name="[${name}]:${port}"
fi
known="$(ssh-keygen -F "${name}" -f "${kh}" 2>/dev/null | awk -v a="${PQ_ALG}" '$2 == a { print $2, $3 }')" || known=""
added=0
if ! grep -qxF -- "${key}" <<<"${known}"; then
  if [[ -n "${known}" ]]; then
    echo "${kh} holds another post-quantum host key for ${name}, which the host no longer offers, so nothing here was changed." >&2
    echo "Compare the host's keys at its console or its web UI's Shell with those the run printed, then ssh-keygen -R '${name}' and run this again." >&2
    exit 1
  fi
  printf '%s %s\n' "${name}" "${key}" >"${work}/known_hosts"
  if [[ "$(ssh_conf hashknownhosts)" == yes ]] && ! ssh-keygen -q -H -f "${work}/known_hosts" >/dev/null 2>&1; then
    echo "ssh-keygen could not hash the host's line for ${kh}, so nothing here was changed." >&2
    exit 1
  fi
  mkdir -p "${kh%/*}"
  if [[ -s "${kh}" && -n "$(tail -c 1 "${kh}")" ]]; then printf '\n' >>"${kh}"; fi
  cat "${work}/known_hosts" >>"${kh}"
  added=1
fi

# The include goes first, as ssh keeps the first value it reads for each
# setting. The included file's Host ends with the file, so the lines after it
# apply as they did. A link is followed, and the file keeps its mode.
mkdir -p "${HOME}/.ssh"
real="$(readlink -f "${CONFIG}")"
if ! grep -qxF -- "${INCLUDE}" "${real}" 2>/dev/null; then
  tmp="$(mktemp "${real}.XXXXXX")" ||
    { echo "Nothing can be written beside ${real}, so this account's ssh still takes ${host}'s Ed25519 key." >&2; exit 1; }
  { printf '%s\n' "${INCLUDE}"; if [[ -e "${real}" ]]; then cat "${real}"; fi; } >"${tmp}"
  if [[ -e "${real}" ]]; then chmod --reference="${real}" "${tmp}"; fi
  mv -f "${tmp}" "${real}"
fi

hold_text() {
  cat <<EOF
# Written by gateway/scripts/proxmox-ssh.sh, which make proxmox-host runs
# (docs/08-proxmox.md §6). ssh takes the Proxmox host's post-quantum host key
# and no other, so a host that offers Ed25519 alone is refused.
Host ${host}
    HostKeyAlgorithms ${PQ_ALG}
EOF
}
had=0
if [[ -f "${HOLD}" ]]; then had=1; cp -p "${HOLD}" "${work}/hold.before"; fi
held=0
if [[ "$(hold_text)" != "$(cat "${HOLD}" 2>/dev/null)" ]]; then
  mkdir -p "${HOLD%/*}"
  hold_text >"${HOLD}.new"
  mv -f "${HOLD}.new" "${HOLD}"
  held=1
fi
take_back() {
  if (( held == 0 )); then
    return 0
  elif (( had )); then
    cp -p "${work}/hold.before" "${HOLD}"
  else
    rm -f "${HOLD:?}"
  fi
  echo "${HOLD} is as it was." >&2
}

if [[ "$(ssh_conf hostkeyalgorithms)" != "${PQ_ALG}" ]]; then
  echo "ssh still takes other host keys from ${host}: a line it reads before ${HOLD} sets HostKeyAlgorithms for the host." >&2
  take_back
  exit 1
fi
if ! out="$(ssh -n -o ConnectTimeout=10 -o StrictHostKeyChecking=yes -o PasswordAuthentication=no \
              -o KbdInteractiveAuthentication=no root@"${host}" true 2>&1)"; then
  echo "A fresh login to root@${host} on its post-quantum host key alone failed. ssh said:" >&2
  printf '%s\n' "${out}" | sed 's/^/  /' >&2
  take_back
  echo "The host's console and its web UI's Shell stay the way in (docs/08-proxmox.md §6)." >&2
  exit 1
fi
if (( held || added )); then
  echo "This account's ssh now takes ${host}'s post-quantum host key alone, ${fp}, as ${HOLD} says."
  echo "The first line of ${CONFIG} includes that file, and a fresh login on the key passed."
else
  echo "This account's ssh takes ${host}'s post-quantum host key alone, ${fp}, and a fresh login on it passed."
fi
