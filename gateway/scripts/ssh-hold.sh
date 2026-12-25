# shellcheck shell=bash
# The account's ssh held to one host's post-quantum host key, ML-DSA-44 with
# Ed25519, and no other: the Proxmox host's for scripts/proxmox-ssh.sh and
# each LAN VM's for scripts/vm-install.sh (docs/03-security.md). Sourced, as
# lib.sh is. hold_pq takes a key the caller had from a source ssh already
# trusts, and then:
# - adds it to known_hosts where it is missing, hashed where ssh hashes,
# - writes ~/.ssh/config.d/selfhost-<name>.conf naming it alone for the host,
#   included by the first line of ~/.ssh/config, ahead of the account's own,
# - proves both by a fresh login, or puts the file back as it was.
# The key reaches known_hosts before the file names it alone: ssh takes a host
# it knows by other kinds of key alone to have changed its key.

PQ_ALG=ssh-mldsa44-ed25519
# A host that hangs or loses its power ends the session within two minutes,
# where TCP alone would wait two hours.
# shellcheck disable=SC2034  # read by the scripts that source this file
SSH_ALIVE=(-o ServerAliveInterval=15 -o ServerAliveCountMax=8)

pq_client() { grep -qx "${PQ_ALG}" < <(ssh -Q HostKeyAlgorithms 2>/dev/null); }

# A setting as ssh takes it for a host, after every file it reads.
ssh_conf() {
  local c
  c="$(ssh -G "$1" 2>/dev/null)" || return 0
  awk -v k="$2" '$1 == k && !n { print $2; n = 1 }' <<<"${c}"
}

# A fresh login on the host's post-quantum key alone, never by a password.
fresh_login() {
  ssh -n -o ConnectTimeout=10 -o StrictHostKeyChecking=yes -o PasswordAuthentication=no \
    -o KbdInteractiveAuthentication=no -o ControlMaster=no -o ControlPath=none "$1" true
}

# hold_pq NAME HOST USER KEY WHAT WAY_IN WRITER
#   NAME     the hold's file, ~/.ssh/config.d/selfhost-NAME.conf
#   HOST     the host as ssh is given it
#   USER     the account the fresh login proves
#   KEY      the host's key, its type and base64
#   WHAT     the host in words, such as "the media VM"
#   WAY_IN   the sentence that says where it is reached when ssh is not
#   WRITER   the script and the make target that wrote the hold
hold_pq() {
  local name="$1" host="$2" user="$3" key="$4" what="$5" way_in="$6" writer="$7"
  local hold="${HOME}/.ssh/config.d/selfhost-${name}.conf" config="${HOME}/.ssh/config"
  local include="Include config.d/selfhost-${name}.conf"
  local tmpd fp kh sname port alias known added=0 real tmp had=0 held=0 out
  tmpd="$(mktemp -d)" || return 1
  printf '%s\n' "${key}" >"${tmpd}/key.pub"
  fp="$(ssh-keygen -l -f "${tmpd}/key.pub" 2>/dev/null | awk '{ print $2 }')" || fp=""
  if [[ -z "${fp}" || "${key%% *}" != "${PQ_ALG}" ]]; then
    echo "ssh-keygen cannot read ${host}'s post-quantum host key, so nothing here was changed." >&2
    rm -rf "${tmpd:?}"; return 1
  fi

  # known_hosts as ssh names the host in it: by HostKeyAlias, or by its name,
  # bracketed with the port where that is not 22.
  kh="$(ssh_conf "${host}" userknownhostsfile)"
  sname="$(ssh_conf "${host}" hostname)"
  port="$(ssh_conf "${host}" port)"
  alias="$(ssh_conf "${host}" hostkeyalias)"
  if [[ -z "${kh}" || -z "${sname}" ]]; then
    echo "ssh -G could not read this account's settings for ${host}, so nothing here was changed." >&2
    rm -rf "${tmpd:?}"; return 1
  fi
  if [[ -n "${alias}" && "${alias}" != none ]]; then
    sname="${alias}"
  elif [[ -n "${port}" && "${port}" != 22 ]]; then
    sname="[${sname}]:${port}"
  fi
  known="$(ssh-keygen -F "${sname}" -f "${kh}" 2>/dev/null | awk -v a="${PQ_ALG}" '$2 == a { print $2, $3 }')" || known=""
  if ! grep -qxF -- "${key}" <<<"${known}"; then
    if [[ -n "${known}" ]]; then
      echo "${kh} holds another post-quantum host key for ${sname}, which the host no longer offers, so nothing here was changed." >&2
      echo "Compare ${what}'s keys at its console with those it offers, then ssh-keygen -R '${sname}' and run this again." >&2
      rm -rf "${tmpd:?}"; return 1
    fi
    printf '%s %s\n' "${sname}" "${key}" >"${tmpd}/known_hosts"
    if [[ "$(ssh_conf "${host}" hashknownhosts)" == yes ]] && ! ssh-keygen -q -H -f "${tmpd}/known_hosts" >/dev/null 2>&1; then
      echo "ssh-keygen could not hash the host's line for ${kh}, so nothing here was changed." >&2
      rm -rf "${tmpd:?}"; return 1
    fi
    if ! { mkdir -p "${kh%/*}" && { [[ ! -s "${kh}" || -z "$(tail -c 1 "${kh}")" ]] || printf '\n' >>"${kh}"; } &&
      cat "${tmpd}/known_hosts" >>"${kh}"; }; then
      echo "${kh} could not be written, so this account's ssh still takes ${host}'s Ed25519 key." >&2
      rm -rf "${tmpd:?}"; return 1
    fi
    added=1
  fi

  # The include goes first, as ssh keeps the first value it reads for each
  # setting. The included file's Host ends with the file, so the lines after it
  # apply as they did. A link is followed, and the file keeps its mode.
  mkdir -p "${HOME}/.ssh"
  real="$(readlink -f "${config}")"
  if ! grep -qxF -- "${include}" "${real}" 2>/dev/null; then
    if ! tmp="$(mktemp "${real}.XXXXXX")"; then
      echo "Nothing can be written beside ${real}, so this account's ssh still takes ${host}'s Ed25519 key." >&2
      rm -rf "${tmpd:?}"; return 1
    fi
    if ! { { printf '%s\n' "${include}"; if [[ -e "${real}" ]]; then cat "${real}"; fi; } >"${tmp}" &&
      { [[ ! -e "${real}" ]] || chmod --reference="${real}" "${tmp}"; } && mv -f "${tmp}" "${real}"; }; then
      rm -f "${tmp:?}"
      echo "${real} could not be written, so this account's ssh still takes ${host}'s Ed25519 key." >&2
      rm -rf "${tmpd:?}"; return 1
    fi
  fi

  printf '# Written by %s.\n# ssh takes %s'"'"'s post-quantum host key and no other, so a host that\n# offers Ed25519 alone is refused.\nHost %s\n    HostKeyAlgorithms %s\n' \
    "${writer}" "${what}" "${host}" "${PQ_ALG}" >"${tmpd}/hold"
  if [[ -f "${hold}" ]]; then had=1; cp -p "${hold}" "${tmpd}/hold.before"; fi
  if ! cmp -s "${tmpd}/hold" "${hold}"; then
    if ! { mkdir -p "${hold%/*}" && cp "${tmpd}/hold" "${hold}.new" && mv -f "${hold}.new" "${hold}"; }; then
      echo "${hold} could not be written, so this account's ssh still takes ${host}'s Ed25519 key." >&2
      rm -rf "${tmpd:?}"; return 1
    fi
    held=1
  fi
  if [[ "$(ssh_conf "${host}" hostkeyalgorithms)" != "${PQ_ALG}" ]]; then
    echo "ssh still takes other host keys from ${host}: a line it reads before ${hold} sets HostKeyAlgorithms for the host." >&2
    hold_back "${hold}" "${held}" "${had}" "${tmpd}"
    rm -rf "${tmpd:?}"; return 1
  fi
  if ! out="$(fresh_login "${user}@${host}" 2>&1)"; then
    echo "A fresh login to ${user}@${host} on its post-quantum host key alone failed. ssh said:" >&2
    printf '%s\n' "${out}" | sed 's/^/  /' >&2
    hold_back "${hold}" "${held}" "${had}" "${tmpd}"
    echo "${way_in}" >&2
    rm -rf "${tmpd:?}"; return 1
  fi
  rm -rf "${tmpd:?}"
  if (( held || added )); then
    echo "This account's ssh now takes ${host}'s post-quantum host key alone, ${fp}, as ${hold} says."
    echo "The first line of ${config} includes that file, and a fresh login on the key passed."
  else
    echo "This account's ssh takes ${host}'s post-quantum host key alone, ${fp}, and a fresh login on it passed."
  fi
}

# The hold as it was before hold_pq wrote it, or none.
hold_back() {
  local hold="$1" held="$2" had="$3" tmpd="$4"
  (( held )) || return 0
  if (( had )); then
    cp -p "${tmpd}/hold.before" "${hold}"
  else
    rm -f "${hold:?}"
  fi
  echo "${hold} is as it was." >&2
}
