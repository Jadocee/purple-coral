# shellcheck shell=bash
# Podman for every host's scripts, sourced by each directory's lib.sh after
# it sets these:
#   STACK_PROJECT   the Compose project's name, which names the target
#   STACK_ROOTLESS  1 where the stacks run under the service account, else 0
#   STACK_ACCOUNT   the name a rootless host's setup gives that account
#   STACK_UID       its UID, or, left unset, .env's PUID, read when asked
#   STACK_ENV_DIR   where each service's environment file is kept
#   STACK_NETNS_NFT a rootless host's table inside Podman's network
#                   namespace, which each unit with a network applies
#   STACK_RENDERED  1 where a one-shot of the stacks renders configuration
#                   into directories under one named rendered, which units
#                   bind read-only and read as they start
#   STACK_STATIC    1 where units bind files read-only from the directory's
#                   own config/static and read them as they start, and no
#                   other step follows them
# and ROOT, the directory's own path. Sourced, never executed.

STACK_TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

stack_uid() {
  local uid="${STACK_UID:-${PUID:-}}"
  # sudo leaves the caller's environment behind, so stack.sh and images.sh,
  # run through it, read PUID from .env themselves (observed: setup's stack
  # step and every make target that runs stack.sh stopped here).
  if [[ -z "${uid}" && -r "${ROOT:-}/.env" ]]; then
    uid="$(sed -n -E "s/^PUID=['\"]?([0-9]+)['\"]?[[:space:]]*(#.*)?$/\1/p" "${ROOT}/.env" | tail -n 1)"
  fi
  [[ "${uid}" =~ ^[0-9]+$ ]] || { echo "STACK_UID, or PUID in .env, must name the account's UID." >&2; return 1; }
  getent passwd "${uid}" >/dev/null ||
    { echo "No account has UID ${uid} yet: setup's host step makes it." >&2; return 1; }
  echo "${uid}"
}

# The account's name, as runuser and sudo take it.
stack_account() {
  local uid
  uid="$(stack_uid)" || return 1
  getent passwd "${uid}" | cut -d: -f1
}

# A command as the service account, in its own session: from root by
# runuser, which asks nothing of sudoers, and from the operator by sudo. It
# starts in /, which the account can read, whatever directory called it.
as_account() {
  local uid home name
  uid="$(stack_uid)" || return 1
  home="$(getent passwd "${uid}" | cut -d: -f6)"
  name="$(getent passwd "${uid}" | cut -d: -f1)"
  local as=(sudo -u "${name}" --)
  [[ $EUID -eq 0 ]] && as=(runuser -u "${name}" --)
  (cd / && "${as[@]}" env HOME="${home}" XDG_RUNTIME_DIR="/run/user/${uid}" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${uid}/bus" "$@")
}

# podman as the host runs its stacks: as root, or as the service account,
# whoever calls it. This and pm_ctl say return $?, since a bare return run
# from a trap gives the status the trap began with, not the command's.
pm() {
  local uid
  local -a run=(podman)
  # Where a caller bounds it, as stack_fetch bounds a pull.
  [[ -z "${PM_LIMIT:-}" ]] || run=(timeout --foreground "${PM_LIMIT}" podman)
  # 9 is the lock tools/stack.sh holds, which nothing Podman leaves may keep.
  [[ "${STACK_ROOTLESS:-0}" == 1 ]] || { "${run[@]}" "$@" 9>&-; return $?; }
  uid="$(stack_uid)" || return 1
  if [[ "$(id -u)" == "${uid}" ]]; then "${run[@]}" "$@" 9>&-; else as_account "${run[@]}" "$@" 9>&-; fi
}

# systemctl for the stacks' units: the system's, or the account's manager.
pm_ctl() {
  [[ "${STACK_ROOTLESS:-0}" == 1 ]] || { systemctl "$@"; return $?; }
  local uid
  uid="$(stack_uid)" || return 1
  if [[ "$(id -u)" == "${uid}" ]]; then systemctl --user "$@"; else as_account systemctl --user "$@"; fi
}

# A unit's properties, one line, in the order asked: systemctl show prints
# them in its own, a service's ahead of a unit's.
stack_unit_show() {
  local unit="$1" p vals=()
  shift
  for p in "$@"; do vals+=("$(pm_ctl show -p "${p}" --value "${unit}" 2>/dev/null)"); done
  printf '%s\n' "${vals[*]}"
}

# Where Quadlet reads the units: a directory of the project's own.
stack_unit_dir() {
  if [[ "${STACK_ROOTLESS:-0}" == 1 ]]; then
    printf '/etc/containers/systemd/users/%s\n' "$(stack_uid)"
  else
    printf '/etc/containers/systemd/%s\n' "${STACK_PROJECT:?}"
  fi
}

# The target's own unit: a plain systemd unit, which Quadlet does not read.
stack_target_dir() {
  if [[ "${STACK_ROOTLESS:-0}" == 1 ]]; then
    printf '%s/.config/systemd/user\n' "$(getent passwd "$(stack_uid)" | cut -d: -f6)"
  else
    printf '/etc/systemd/system\n'
  fi
}

# The units the stacks render to, from the .env beside them: into $1.
stack_render() {
  local out="$1"
  shift
  local args=(units "${ROOT}" "${out}" --env-dir "${STACK_ENV_DIR:?}")
  [[ "${STACK_ROOTLESS:-0}" == 1 ]] && args+=(--rootless)
  [[ -n "${STACK_NETNS_NFT:-}" ]] && args+=(--egress "${STACK_NETNS_NFT}")
  python3 "${STACK_TOOLS}/quadlet.py" "${args[@]}" "$@"
}

# The units the stacks render to, read by Quadlet's own generator where
# Podman is installed, as the stack step's daemon-reload reads them. One line
# for validate.sh: OK, NOTE or FAIL, then what was found. A Podman older than
# the hosts hold (tools/host-packages.txt), as Ubuntu 24.04's 4.9.3 is, has a
# generator that refuses keys theirs reads, so its reading proves nothing
# either way, and tests/sandbox.sh check reads them with the hosts' own.
stack_check_units() {
  local out n gen flags=(--dryrun) dry have floor
  out="$(mktemp -d)"
  if ! dry="$(stack_render "${out}" 2>&1)"; then
    echo "FAIL the stacks do not render to units: ${dry}"
    rm -rf "${out:?}"
    return 0
  fi
  n="$(find "${out}" -maxdepth 1 -name '*.container' | wc -l)"
  gen=/usr/lib/systemd/system-generators/podman-system-generator
  if [[ "${STACK_ROOTLESS:-0}" == 1 ]]; then
    gen=/usr/lib/systemd/user-generators/podman-user-generator
    flags=(--user --dryrun)
  fi
  have="$(podman --version 2>/dev/null | awk '{print $3}')"
  floor="$(awk '$2 == "podman" { sub(/^>=/, "", $3); sub(/[+~-].*/, "", $3); print $3; exit }' \
    "${STACK_TOOLS}/host-packages.txt" 2>/dev/null)"
  if [[ ! -x "${gen}" ]]; then
    echo "NOTE the stacks render to ${n} units, which Quadlet did NOT read: Podman is not installed here"
  elif [[ -n "${have}" && -n "${floor}" && "$(printf '%s\n' "${floor}" "${have}" | sort -V | head -n 1)" != "${floor}" ]]; then
    echo "NOTE the stacks render to ${n} units, which Quadlet did NOT read: Podman here is ${have}, older than the ${floor} the hosts hold, whose generator reads keys this one refuses (tests/sandbox.sh check reads them with theirs)"
  elif dry="$(QUADLET_UNIT_DIRS="${out}" "${gen}" "${flags[@]}" 2>&1)" &&
       ! grep -qiE 'error|warning|unsupported' <<<"${dry}"; then
    echo "OK the stacks render to ${n} units, and Quadlet's generator reads every one"
  else
    echo "FAIL Quadlet's generator refuses the units the stacks render to: $(grep -iE 'error|warning|unsupported' <<<"${dry}" | head -n 3 | tr '\n' ' ')"
  fi
  rm -rf "${out:?}"
}

# The rendered units in place, those of services no longer enabled stopped
# and removed, the environment files the account's or root's alone, then a
# reload. STACK_CHANGED holds each unit whose file or environment changed, for
# a caller to restart, and STACK_HELD each stack_hold left out or as it was.
# Root.
stack_install() {
  local rendered units env_dir target owner
  STACK_CHANGED=()
  rendered="$(mktemp -d)"
  # shellcheck disable=SC2034  # what tools/stack.sh removes on each way out
  STACK_SCRATCH="${rendered}"
  stack_render "${rendered}" "$@" >/dev/null || { rm -rf "${rendered:?}"; return 1; }
  units="$(stack_unit_dir)"
  target="$(stack_target_dir)"
  env_dir="${STACK_ENV_DIR:?}"
  owner=root
  if [[ "${STACK_ROOTLESS:-0}" == 1 ]]; then
    owner="$(stack_account)" || { rm -rf "${rendered:?}"; return 1; }
  fi
  (( ${#STACK_ASKED[@]} == 0 )) || stack_narrow "${rendered}" "${STACK_ASKED[@]}" || { rm -rf "${rendered:?}"; return 1; }
  install -d -m 0755 "${units}" "${target}"
  install -d -m 0700 -o "${owner}" "${env_dir}"
  stack_hold "${rendered}" "${units}"
  stack_copy "${rendered}"
  local f name
  for f in "${units}"/*.container; do
    [[ -e "${f}" && ${#STACK_ASKED[@]} -eq 0 ]] || continue
    name="$(basename "${f}" .container)"
    [[ -e "${rendered}/${name}.container" || " ${STACK_HELD[*]} " == *" ${name} "* ]] && continue
    pm_ctl stop "${name}.service" >/dev/null 2>&1 || true
    rm -f -- "${f}" "${env_dir:?}/${name}.env"
    echo "Removed ${name}, which the stacks no longer run." >&2
  done
  for f in "${rendered}"/*.container; do
    [[ -e "${f}" ]] || continue
    name="$(basename "${f}" .container)"
    if ! cmp -s "${f}" "${units}/${name}.container"; then
      install -m 0644 "${f}" "${units}/${name}.container"
      STACK_CHANGED+=("${name}")
    fi
    if [[ -e "${rendered}/env/${name}.env" ]]; then
      if ! cmp -s "${rendered}/env/${name}.env" "${env_dir}/${name}.env"; then
        install -m 0600 -o "${owner}" "${rendered}/env/${name}.env" "${env_dir}/${name}.env"
        [[ " ${STACK_CHANGED[*]} " == *" ${name} "* ]] || STACK_CHANGED+=("${name}")
      fi
    elif [[ -e "${env_dir}/${name}.env" ]]; then
      rm -f -- "${env_dir:?}/${name}.env"
      [[ " ${STACK_CHANGED[*]} " == *" ${name} "* ]] || STACK_CHANGED+=("${name}")
    fi
  done
  install -m 0644 -o "${owner}" "${rendered}/${STACK_PROJECT}.target" "${target}/${STACK_PROJECT}.target"
  [[ "${owner}" != root ]] && chown -R "${owner}:" "$(dirname "$(dirname "${target}")")"
  rm -rf "${rendered:?}"
  if [[ "${STACK_ROOTLESS:-0}" == 1 ]]; then
    systemctl daemon-reload
  fi
  pm_ctl daemon-reload
  pm_ctl enable "${STACK_PROJECT}.target" >/dev/null 2>&1
  return 0
}

# The render in $1 cut down to the services named and all they wait for, so
# that up SERVICE pulls, puts in place and restarts those alone: it neither
# takes another's change without a restart nor puts back one left out.
declare -ga STACK_ASKED=()
stack_narrow() {
  local rendered="$1" s f need i
  local -a keep=()
  shift
  for s in "$@"; do
    f="${rendered}/${s}.container"
    [[ -e "${f}" ]] || f="$(grep -lxF "Description=${STACK_PROJECT} ${s}" "${rendered}"/*.container | head -n1)" || true
    [[ -n "${f}" ]] || { echo "${STACK_PROJECT} has no service ${s}, or COMPOSE_PROFILES leaves it off." >&2; return 1; }
    keep+=("$(basename "${f}" .container)")
  done
  for (( i = 0; i < ${#keep[@]}; i++ )); do
    while IFS= read -r need; do
      [[ " ${keep[*]} " == *" ${need} "* || ! -e "${rendered}/${need}.container" ]] || keep+=("${need}")
    done < <(sed -nE 's/^(Wants|Requires)=(.*)\.service$/\2/p' "${rendered}/${keep[i]}.container")
  done
  for f in "${rendered}"/*.container; do
    s="$(basename "${f}" .container)"
    [[ " ${keep[*]} " == *" ${s} "* ]] || rm -f -- "${f}" "${rendered}/env/${s}.env"
  done
}

# Rootless Podman cannot shift the owners of an image's files. So the first
# container it makes of one under a keep-id copies every file, holding the
# store's lock, and each other start waits for that with its own limit running.
# With the store on a disk as slow as the host's HDD three of the apps VM's
# four passed their 300 seconds, and a copy cut off there began again. So each
# copy is made here, before any unit starts: for every container in the render
# $1 whose image has none yet, by the store's own records. stack_run has one
# made too.
#
# overlayfs flushes each file it copies, which is most of that time, and does
# not on a mount told volatile, as Podman mounts every --rm container's. The
# option reaches this one command and no container. Podman records the copy as
# whole before its files are on the disk, and would trust it after a power cut,
# so each is flushed at once. Its next command removes a copy that was cut
# short (containers/storage 1.57). One that fails is left to its unit's start.
stack_copy() {
  local store name image keep why scratch="${STACK_PROJECT}-copy"
  [[ "${STACK_ROOTLESS:-0}" == 1 ]] || return 0
  store="$(getent passwd "$(stack_uid)" | cut -d: -f6)/.local/share/containers/storage"
  while IFS=$'\t' read -r name image keep; do
    echo "${name}: copying its image's files for the user it runs as, once for each image. A hard disk can take minutes over it."
    if why="$(PM_LIMIT="${STACK_PULL_LIMIT}" pm --storage-opt overlay.mountopt=nodev,volatile create --replace --name "${scratch}" \
        --pull=never --network=none --image-volume=ignore --userns="${keep}" "${image}" /none 2>&1 >/dev/null </dev/null)"; then
      sync -f "${store}" || true
      pm rm "${scratch}" >/dev/null 2>&1 </dev/null || true
    else
      (( $? != 124 )) || why="it had not ended in $(( STACK_PULL_LIMIT / 60 )) minutes"
      why="${why##*$'\n'}"
      echo "${name}: that failed, so its own start tries it: ${why#Error: }" >&2
    fi
  done < <(python3 -I - "${store}" "$1"/*.container <<'PY_UNCOPIED'
import json, os, re, sys


def records(kind):
    try:
        with open("%s/overlay-%s/%s.json" % (sys.argv[1], kind, kind), encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return []


def own(ids):
    """The container's ID that is the account itself outside it."""
    return next((i["container_id"] for i in ids or () if i["host_id"] == 0), None)


layers = {l["id"]: [own(l.get("uidmap")), own(l.get("gidmap"))] for l in records("layers")
          if not (l.get("flags") or {}).get("incomplete")}
images = {name: i for i in records("images") for name in i.get("names") or ()}
told = []
for path in filter(os.path.exists, sys.argv[2:]):
    with open(path, encoding="utf-8") as f:
        unit = dict(line.rstrip("\n").split("=", 1) for line in f if line.startswith(("Image=", "UserNS=keep-id:uid=")))
    # Podman names an image pulled by its digest without the pin's tag.
    image = images.get(re.sub(r":[^:/@]+@", "@", unit.get("Image", "")))
    if not image or "UserNS" not in unit:
        continue
    user = [int(n) for n in re.findall(r"=(\d+)", unit["UserNS"])]
    if (image["id"], user) in told or user in [layers.get(l) for l in image.get("mapped-layers") or ()]:
        continue
    told.append((image["id"], user))
    print(os.path.basename(path)[:-len(".container")], unit["Image"], unit["UserNS"], sep="\t")
PY_UNCOPIED
  )
}

# The unit $2 out of those in $1, so that neither the target nor the next boot
# starts it.
stack_out() {
  pm_ctl stop "$2.service" >/dev/null 2>&1 || true
  rm -f -- "${1:?}/$2.container" "${STACK_ENV_DIR:?}/$2.env"
}

# Takes out of the render in $1 each unit that is not to take the place of the
# one in $2, and says so. First, each that differs from it and names an image
# that is not here and cannot be pulled: a service in place keeps the unit it
# has, and so runs on, and a new one is left out, as its start could only
# fail. Next, each container STACK_WITHOUT names, as its caller could not do
# what comes before that one's start, such as making the account its first
# visitor could claim: one that runs stays as it is, and one that does not is
# left out. Next, each that STACK_KEEP names, as its caller will not have it
# move yet: it keeps the unit it has, running or not. Last, each that requires
# one left out, as those in gluetun's network namespace require gluetun: left
# out with it, or as it was where the unit it has does not. STACK_HELD names
# them all, STACK_BARRED those that STACK_WITHOUT kept out and STACK_KEPT
# those that STACK_KEEP kept as they are.
stack_hold() {
  local rendered="$1" units="$2" f name image how needs more=1
  STACK_HELD=() STACK_BARRED=() STACK_KEPT=()
  # The list holds until a caller gives another, empty once each is made:
  # an up without one, by hand, reads it.
  local list="${STACK_ENV_DIR%/*}/without"
  if [[ -v STACK_WITHOUT ]]; then
    printf '%s\n' "${STACK_WITHOUT}" >"${list}"
  else
    local STACK_WITHOUT=""
    [[ ! -f "${list}" ]] || STACK_WITHOUT="$(<"${list}")"
  fi
  for f in "${rendered}"/*.container; do
    [[ -e "${f}" ]] || continue
    name="$(basename "${f}" .container)"
    if [[ " ${STACK_WITHOUT:-} " == *" ${name} "* ]]; then
      STACK_HELD+=("${name}")
      STACK_BARRED+=("${name}")
      if [[ "$(pm_ctl is-active "${name}.service" 2>/dev/null)" == @(active|activating) ]]; then
        echo "${name} stays as it is, as what comes before its start failed" >&2
      else
        stack_out "${units}" "${name}"
        echo "${name} is left out, as what comes before its start failed" >&2
      fi
      continue
    fi
    cmp -s "${f}" "${units}/${name}.container" && continue
    if [[ " ${STACK_KEEP:-} " == *" ${name} "* && -e "${units}/${name}.container" ]]; then
      STACK_HELD+=("${name}")
      STACK_KEPT+=("${name}")
      continue
    fi
    image="$(sed -n 's/^Image=//p' "${f}")"
    if grep -qx 'Pull=never' "${f}"; then
      pm image exists "${image}" && continue
    else
      stack_fetch "${image}" && continue
    fi
    STACK_HELD+=("${name}")
    if [[ -e "${units}/${name}.container" ]]; then
      echo "${name} stays as it is, as its new image is not here: ${image}" >&2
    else
      echo "${name} is left out, as its image is not here: ${image}" >&2
    fi
  done
  while (( more )); do
    more=0
    for f in "${rendered}"/*.container; do
      name="$(basename "${f}" .container)"
      [[ -e "${f}" && " ${STACK_HELD[*]} " != *" ${name} "* ]] || continue
      while IFS='=' read -r how needs; do
        needs="${needs%.service}"
        [[ " ${STACK_HELD[*]} " == *" ${needs} "* && ! -e "${units}/${needs}.container" ]] || continue
        # One that only waits on it starts without it, as at a boot. One in
        # place whose unit does not name it runs on instead.
        if [[ "${how}" == Wants ]]; then
          [[ -e "${units}/${name}.container" ]] || continue
          ! grep -qE "^(Requires|Wants)=${needs}[.]service$" "${units}/${name}.container" || continue
        fi
        STACK_HELD+=("${name}")
        [[ " ${STACK_BARRED[*]} " != *" ${needs} "* ]] || STACK_BARRED+=("${name}")
        more=1
        if [[ -e "${units}/${name}.container" ]] && ! grep -qxF "Requires=${needs}.service" "${units}/${name}.container"; then
          echo "${name} stays as it is, as its new unit needs ${needs}, which is left out" >&2
        else
          stack_out "${units}" "${name}"
          echo "${name} is left out with ${needs}, which it needs" >&2
        fi
        break
      done < <(grep -E '^(Requires|Wants)=.*\.service$' "${f}")
    done
  done
  for name in "${STACK_HELD[@]}"; do rm -f -- "${rendered:?}/${name}.container" "${rendered:?}/env/${name}.env"; done
}

# Each container in place that the stacks now give another image, one a line:
# what the next up moves, for a caller with something to do before a new
# release first runs, as an archive of what it may migrate. Nothing is changed.
stack_moving() {
  local rendered units f name
  rendered="$(mktemp -d)"
  stack_render "${rendered}" >/dev/null || { rm -rf "${rendered:?}"; return 1; }
  units="$(stack_unit_dir)"
  for f in "${rendered}"/*.container; do
    name="$(basename "${f}")"
    [[ -e "${f}" && -e "${units}/${name}" ]] || continue
    [[ "$(sed -n 's/^Image=//p' "${f}")" == "$(sed -n 's/^Image=//p' "${units}/${name}")" ]] ||
      printf '%s\n' "${name%.container}"
  done
  rm -rf "${rendered:?}"
}

# The units in place, each named for its container (tools/quadlet.py).
stack_services() {
  local f
  for f in "$(stack_unit_dir)"/*.container; do
    [[ -e "${f}" ]] && basename "${f}" .container
  done
}

# A service's unit and container, from its name in the stacks, unbound, or
# its container's, sb-unbound: each unit's Description names the project
# and the service.
stack_container() {
  local svc="${1:?a service}" dir f
  dir="$(stack_unit_dir)"
  if [[ -e "${dir}/${svc}.container" ]]; then
    printf '%s\n' "${svc}"
    return
  fi
  f="$(grep -lxF "Description=${STACK_PROJECT} ${svc}" "${dir}"/*.container 2>/dev/null | head -n1)"
  [[ -n "${f}" ]] || { echo "No service ${svc} is installed for ${STACK_PROJECT} (setup's stack step installs them)." >&2; return 1; }
  basename "${f}" .container
}

# systemctl's verb for the services named, by their units.
stack_units() {
  local verb="$1" s c units=()
  shift
  for s in "$@"; do
    c="$(stack_container "${s}")" || return 1
    units+=("${c}.service")
  done
  pm_ctl "${verb}" "${units[@]}"
}

# Start the whole target, or the services named, each as its unit waits.
stack_up() {
  if (( $# )); then stack_units start "$@"; else pm_ctl start "${STACK_PROJECT}.target"; fi
}

# Every service of the stack, or those named, stopped, and waited for until each
# has. A stop of the target alone returns while they are still stopping, and
# fails where none is installed, as after a purge.
stack_down() {
  local c units=()
  (( $# == 0 )) || { stack_units stop "$@"; return; }
  while IFS= read -r c; do units+=("${c}.service"); done < <(stack_services)
  [[ ! -e "$(stack_target_dir)/${STACK_PROJECT}.target" ]] || units+=("${STACK_PROJECT}.target")
  (( ${#units[@]} == 0 )) || pm_ctl stop "${units[@]}"
}

stack_restart() {
  if (( $# )); then stack_units restart "$@"; else pm_ctl restart "${STACK_PROJECT}.target"; fi
}

# A start or restart, $1, of the target or of the services named, queued and
# not waited for, as stack.sh up waits itself (stack_wait).
stack_queue() {
  local verb="$1" s c units=()
  shift
  (( $# )) || { pm_ctl "${verb}" --no-block "${STACK_PROJECT}.target"; return; }
  for s in "$@"; do
    c="$(stack_container "${s}")" || return 1
    units+=("${c}.service")
  done
  pm_ctl "${verb}" --no-block "${units[@]}"
}

# Each service's unit state and its container's, one line each.
stack_ps() {
  local s
  while IFS= read -r s; do
    printf '%-28s %-12s %s\n' "${s}" "$(pm_ctl is-active "${s}.service" 2>/dev/null)" \
      "$(pm ps -a --filter "name=^${s}\$" --format '{{.Status}}' 2>/dev/null | head -1)"
  done < <(stack_services)
}

# Podman's settings file for the stacks: root's drop-in, or the account's.
stack_conf() {
  if [[ "${STACK_ROOTLESS:-0}" == 1 ]]; then
    printf '%s/.config/containers/containers.conf\n' "$(getent passwd "$(stack_uid)" | cut -d: -f6)"
  else
    printf '/etc/containers/containers.conf.d/50-selfhost.conf\n'
  fi
}

# Each running unit whose container runs an image its name no longer gives,
# one built here again, or started before Podman's settings last changed,
# and so still resolves through the servers it started with, or before a
# file it binds read-only from /etc/selfhost-*/ last did: a secret the host
# step writes, which the container reads as it starts. With STACK_RENDERED,
# a render it binds read-only from a directory named rendered counts too:
# the one-shot writes it at each up, keeping a file whose content has not
# changed, so its time is that of its last change. With STACK_STATIC, so
# does a file it binds read-only from the directory's own config/static,
# which a git pull writes only when its content changes. No unit names those
# files' contents, so no change to one shows in its unit. Nor does its
# container's AppArmor label, so one stack_apparmor_wrong names counts, once a
# container made now would be labelled right.
stack_stale() {
  local since s started image ran src newest static="" mislabelled=""
  since="$(stat -c %Y "$(stack_conf)" 2>/dev/null)" || since=0
  # The units name a bind's source below the directory's real path
  # (tools/quadlet.py).
  if [[ "${STACK_STATIC:-0}" == 1 ]]; then
    static="$(cd "${ROOT}/config/static" 2>/dev/null && pwd -P)/" || static=""
  fi
  if [[ -r "${STACK_APPARMOR}" && -z "$(stack_apparmor_key)" ]] && command -v apparmor_parser >/dev/null &&
    ! grep -q '^crun ' "${STACK_APPARMOR}"; then
    mislabelled="$(stack_apparmor_wrong | cut -f1)" || mislabelled=""
  fi
  while IFS= read -r s; do
    # Named though its unit is still starting, as one is whose container
    # hangs under two profiles.
    if grep -qxF -- "${s}" <<<"${mislabelled}"; then
      printf '%s\n' "${s}"
      continue
    fi
    [[ "$(pm_ctl is-active "${s}.service" 2>/dev/null)" == active ]] || continue
    ran="$(pm inspect -f '{{.Image}}' "${s}" 2>/dev/null)" || continue
    image="$(sed -n 's/^Image=//p' "$(stack_unit_dir)/${s}.container")"
    if [[ -n "${image}" && "$(pm image inspect -f '{{.Id}}' "${image}" 2>/dev/null)" != "${ran}" ]]; then
      printf '%s\n' "${s}"
      continue
    fi
    started="$(pm inspect -f '{{.State.StartedAt.Unix}}' "${s}" 2>/dev/null)" || continue
    [[ "${started}" =~ ^[0-9]+$ ]] || continue
    # Its unit or its environment file is written only when it changes, so one
    # newer than its container was put in place by a run that did not restart it.
    newest="$(stat -c %Y "$(stack_unit_dir)/${s}.container" "${STACK_ENV_DIR:?}/${s}.env" 2>/dev/null | sort -n | tail -n1)" || true
    if (( started < since || started < ${newest:-0} )); then
      printf '%s\n' "${s}"
      continue
    fi
    # A secret is a file bound alone, or one in a directory bound whole, as
    # secret-files.sh writes the gateway's: the newest file there counts.
    while IFS= read -r src; do
      newest=0
      if [[ -f "${src}" ]]; then
        newest="$(stat -c %Y "${src}")"
      elif [[ -d "${src}" ]]; then
        newest="$(find "${src}" -type f -printf '%T@\n' 2>/dev/null | sort -n | tail -n1)" || newest=0
        newest="${newest%.*}"
      fi
      if (( ${newest:-0} > started )); then
        printf '%s\n' "${s}"
        break
      fi
    done < <(awk -F'[=:]' -v rendered="${STACK_RENDERED:-0}" -v static="${static}" '$1 == "Volume" &&
               $NF ~ /(^|,)ro(,|$)/ && ($2 ~ /^\/etc\/selfhost-/ ||
               (rendered == 1 && $2 ~ /\/rendered\/[^\/]+\/?$/) || (static != "" && index($2, static) == 1)) {print $2}' \
               "$(stack_unit_dir)/${s}.container")
  done < <(stack_services)
  return 0
}

# The command that reads one unit's own journal, where Podman says why its
# container did not start, which the container's log never holds. The
# account's manager writes of its units under a field of its own.
stack_unit_journal() {
  if [[ "${STACK_ROOTLESS:-0}" == 1 ]]; then
    printf 'sudo journalctl _SYSTEMD_USER_UNIT=%s.service + USER_UNIT=%s.service\n' "$1" "$1"
  else
    printf 'sudo journalctl -u %s.service\n' "$1"
  fi
}

# What says why a unit is not up: its container's log, where the service
# says why it is not healthy, and its unit's journal, where Podman says why
# its container did not start.
stack_why() {
  printf "sudo journalctl CONTAINER_NAME=%s -n 100 shows its log, and %s its unit's" "$1" "$(stack_unit_journal "$1")"
}

# What a look at a unit that is not up keeps, as the container that failed is
# gone, and a new one in its place, by the time the failure is told. In
# STACK_SEEN, the threads it runs in the control group $2, each by its
# process's pid and its own name, as AppArmor's lines in the kernel's log name
# them. In STACK_HEALTH, the health of each unit given whose container's last
# checks hold a failure.
declare -gA STACK_SEEN=() STACK_HEALTH=()
stack_note() {
  local s="$1" group="$2" procs pid task name
  for procs in "/sys/fs/cgroup${group}"/libpod-payload-*/cgroup.procs; do
    while read -r pid; do
      for task in "/proc/${pid}"/task/*/comm; do
        if IFS= read -r name 2>/dev/null <"${task}"; then STACK_SEEN["${s} ${pid} ${name}"]=1; fi
      done
    done 2>/dev/null <"${procs}" || true
  done
  return 0
}
stack_note_health() {
  local s health
  while read -r s health; do
    [[ ! "${health}" =~ \"ExitCode\":-?[1-9] ]] || STACK_HEALTH["${s}"]="${health}"
  done < <(PM_LIMIT=20 pm container inspect -f '{{.Name}} {{json .State.Health}}' "$@" 2>/dev/null)
}

# What became of a unit, $2 after its name, with the commands that show its
# logs, then why, for a transcript that is read without them: the last lines
# of its container's log and of its unit's journal since the wait began, or
# since its container started where that was before, its failed health check
# and what AppArmor refused it, no secret among them (tools/stack-why.py).
stack_tell() {
  local s="$1" uid=0 since started
  echo "${s} $2: $(stack_why "${s}")." >&2
  if [[ "${STACK_ROOTLESS:-0}" == 1 ]]; then uid="$(stack_uid)" || return 0; fi
  since=$(( EPOCHSECONDS - SECONDS + ${STACK_SINCE:-0} ))
  started="$(pm container inspect -f '{{.State.StartedAt.Unix}}' "${s}" 2>/dev/null)" || started=""
  if [[ "${started}" =~ ^[0-9]+$ ]] && (( started < since )); then since="${started}"; fi
  { printf '%s\n' "${STACK_HEALTH[${s}]:-}"; (( ${#STACK_SEEN[@]} == 0 )) || printf '%s\n' "${!STACK_SEEN[@]}"; } |
    timeout -k 5 120 python3 -I "${STACK_TOOLS}/stack-why.py" "${s}" "${since}" "${uid}" "${STACK_ENV_DIR:?}" "${ROOT}/.env" >&2 || true
}

# One look at the units given. STACK_LEFT holds each not yet up and healthy
# as its name and, in brackets, its unit's state while that is not active,
# else its container's, which is its health, just started or that there is
# none, with how often systemd has restarted it since the wait began, those it
# has restarted first. A unit with a job still queued is not up, whatever its
# state: a restart queued finds it active until the job runs. Nor is one
# without a health check until its container has run for STACK_SETTLE seconds,
# as it is active between any two failures. That is longer than the 30 that
# Decluttarr sleeps before it exits on keys that were all refused. STACK_IDLE
# holds the name of each left that has not started. STACK_LOOPING holds each
# restarted twice, or five times where it has no health check, as often as
# systemd allows in ten seconds. STACK_FAILED holds each systemd has given up
# restarting, and STACK_TRIED each other that was restarted, is unhealthy or
# has been starting for a minute. A oneshot's unit stays active, as exited,
# once its container has finished and gone. One the operator masked is not
# waited for, as nothing starts it.
STACK_SETTLE=45
declare -gA STACK_BASE=() STACK_NEEDS=() STACK_CHECKED=()
stack_poll() {
  local s line id="" a="" r="" j="" g="" t="" e="" l="" n age state
  local -A active=() restarts=() job=() group=() begun=() entered=() load=() health=()
  local -a restarted=() rest=() running=() up=()
  STACK_LOOPING=() STACK_FAILED=() STACK_TRIED=() STACK_IDLE=()
  # One block a unit, a service's properties ahead of a unit's, so each is
  # read whole. Job is there only while one is queued.
  while IFS= read -r line; do
    case "${line}" in
      Id=*) id="${line#Id=}" ;;
      ActiveState=*) a="${line#*=}" ;;
      SubState=exited) a=exited ;;
      LoadState=*) l="${line#*=}" ;;
      NRestarts=*) r="${line#*=}" ;;
      Job=*) j="${line#*=}" ;;
      ControlGroup=*) g="${line#*=}" ;;
      InactiveExitTimestamp=*) t="${line#*=@}" ;;
      ActiveEnterTimestamp=*) e="${line#*=@}" ;;
      "")
        if [[ -n "${id}" ]]; then
          active[${id%.service}]="${a}"
          restarts[${id%.service}]="${r}"
          job[${id%.service}]="${j}"
          group[${id%.service}]="${g}"
          begun[${id%.service}]="${t}"
          entered[${id%.service}]="${e}"
          load[${id%.service}]="${l}"
        fi
        id="" a="" r="" j="" g="" t="" e="" l="" ;;
    esac
  done < <(pm_ctl show --timestamp=unix -p Id -p ActiveState -p SubState -p LoadState -p NRestarts -p Job \
             -p ControlGroup -p InactiveExitTimestamp -p ActiveEnterTimestamp "${@/%/.service}" 2>/dev/null; echo)
  for s in "$@"; do [[ "${active[${s}]:-}" != active ]] || up+=("${s}"); done
  # Podman answers nothing while it holds its store for a long copy, and
  # stack_progress still has its line to say.
  (( ${#up[@]} == 0 )) || while read -r s state; do health[${s}]="${state}"; done < <(
    PM_LIMIT=20 pm container inspect -f '{{.Name}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${up[@]}" 2>/dev/null ||
      (( $? != 124 )) || printf '%s Podman is busy\n' "${up[@]}")
  for s in "$@"; do
    r="${restarts[${s}]:-0}"
    [[ "${r}" =~ ^[0-9]+$ ]] || r=0
    # NRestarts counts systemd's own restarts of the unit, and goes back to
    # 0 at a start asked for, which then counts from there.
    if [[ -z "${STACK_BASE[${s}]:-}" ]] || (( r < STACK_BASE[${s}] )); then STACK_BASE[${s}]="${r}"; fi
    n=$(( r - STACK_BASE[${s}] ))
    # How long ago its last start began. That may have pulled its image, so
    # its container has run only since the unit turned active.
    t="${begun[${s}]:-0}"
    [[ "${t}" =~ ^[0-9]+$ ]] || t=0
    age=$(( EPOCHSECONDS - t ))
    a="${active[${s}]:-unknown}"
    [[ -z "${job[${s}]:-}" || "${a}" == activating || "${a}" == deactivating ]] || a=queued
    case "${a}" in
      exited) continue ;;
      active)
        state="${health[${s}]:-no container}"
        [[ "${state}" == healthy ]] && continue
        if [[ "${state}" == none ]]; then
          e="${entered[${s}]}"
          [[ "${e}" =~ ^[0-9]+$ ]] || e=0
          (( EPOCHSECONDS >= e && EPOCHSECONDS - e < STACK_SETTLE )) || continue
          state="just started"
        fi ;;
      failed) STACK_FAILED+=("${s}"); continue ;;
      inactive) [[ "${load[${s}]:-}" != masked ]] || continue; state="${a}" ;;
      *) state="${a}" ;;
    esac
    if [[ -n "${group[${s}]:-}" ]]; then
      stack_note "${s}" "${group[${s}]}"
      running+=("${s}")
    fi
    [[ "${a}" != queued && "${a}" != inactive ]] || STACK_IDLE+=("${s}")
    if (( n >= 5 || (n >= 2 && ${STACK_CHECKED[${s}]:-0}) )); then
      STACK_LOOPING+=("${s}")
    elif [[ "${state}" == unhealthy ]] || { [[ "${a}" != queued && "${a}" != inactive ]] && (( n > 0 || age >= 60 )); }; then
      STACK_TRIED+=("${s}")
    fi
    if (( n == 0 )); then
      rest+=("${s} (${state})")
      continue
    fi
    if (( n == 1 )); then state+=", restarted once"; else state+=", restarted ${n} times"; fi
    restarted+=("${s} (${state})")
  done
  STACK_LEFT=("${restarted[@]}" "${rest[@]}")
  (( ${#running[@]} == 0 )) || stack_note_health "${running[@]}"
}

# Minutes and seconds since STACK_SINCE, the start of stack.sh up.
stack_clock() {
  local t=$(( SECONDS - ${STACK_SINCE:-0} ))
  printf '%d:%02d' $(( t / 60 )) $(( t % 60 ))
}

# Every STACK_EVERY seconds of a wait, one line of what stack_poll last
# found it still waits for: the first six, then how many more, so that a
# first start's minutes of health checks never look like a hang. $1 is how
# many units it waits for.
STACK_EVERY=30
stack_progress() {
  local total="$1" shown
  (( SECONDS - ${STACK_SINCE:-0} >= ${STACK_NEXT:-${STACK_EVERY}} )) || return 0
  STACK_NEXT=$(( (SECONDS - ${STACK_SINCE:-0}) / STACK_EVERY * STACK_EVERY + STACK_EVERY ))
  (( ${#STACK_LEFT[@]} )) || return 0
  shown="$(printf '%s, ' "${STACK_LEFT[@]:0:6}")"
  shown="${shown%, }"
  (( ${#STACK_LEFT[@]} <= 6 )) || shown+=" and $(( ${#STACK_LEFT[@]} - 6 )) more"
  echo "$(stack_clock)  waiting on ${#STACK_LEFT[@]} of ${total}: ${shown}"
  STACK_SAID=1
}

# What each installed unit waits for, in STACK_NEEDS, and whether it has a
# health check, in STACK_CHECKED, as its file says.
stack_read_units() {
  local s need
  STACK_NEEDS=() STACK_CHECKED=()
  while read -r s need; do
    if [[ -n "${need}" ]]; then STACK_NEEDS[${s}]+=" ${need}"; else STACK_CHECKED[${s}]=1; fi
  done < <(awk -F= '
    FNR == 1 { unit = FILENAME; sub(/.*\//, "", unit); sub(/\.container$/, "", unit) }
    $1 == "HealthCmd" { print unit }
    ($1 == "Wants" || $1 == "Requires") && sub(/\.service$/, "", $2) { print unit, $2 }
  ' "$(stack_unit_dir)"/*.container 2>/dev/null)
}

# Whether any unit left may still come up: each but those that keep failing,
# those systemd has given up, and those not started that wait for one of them.
stack_may_come() {
  local s need lost=" ${STACK_LOOPING[*]} ${STACK_FAILED[*]} " more=1
  while (( more )); do
    more=0
    for s in "${STACK_IDLE[@]}"; do
      [[ "${lost}" != *" ${s} "* ]] || continue
      for need in ${STACK_NEEDS[${s}]:-}; do
        [[ "${lost}" == *" ${need} "* ]] || continue
        lost+="${s} "
        more=1
        break
      done
    done
  done
  for s in "${STACK_LEFT[@]}"; do [[ "${lost}" == *" ${s%% *} "* ]] || return 0; done
  return 1
}

# Every unit up and every container with a healthcheck healthy, as docker
# compose up --wait waited, the units given and those they depend on, or every
# one, then those that are not are named. What it still waits for is said as
# stack_progress says it, and once anything has been, that every one is up. A
# unit that systemd has restarted twice is given up, with those that wait for
# it: a start that never turns healthy is retried for good, and each retry
# queues again the starts of the units that wait for it, so that a systemctl
# start of them all would never return (observed, systemd 257). So is one
# systemd has given up restarting. The rest are waited for all the same, so
# one broken service costs only itself. The wait also ends once no unit has
# come up for STACK_STALL seconds, which is longer than any one unit's start
# may take. $1 seconds, 3600 unless given, bound the whole. Each unit given
# up, and each other that has had time to come up, is then named with the
# lines that say why (stack_tell).
STACK_STALL=600
stack_wait() {
  local limit="${1:-3600}" deadline moved fewest s i
  local -a units
  shift || true
  stack_read_units
  if (( $# )); then
    # One given stays queued for one it depends on that keeps failing, or
    # starts without it, and says neither in its own log.
    units=("$@")
    for (( i = 0; i < ${#units[@]}; i++ )); do
      for s in ${STACK_NEEDS[${units[i]}]:-}; do
        [[ " ${units[*]} " == *" ${s} "* || ! -e "$(stack_unit_dir)/${s}.container" ]] || units+=("${s}")
      done
    done
  else
    mapfile -t units < <(stack_services)
  fi
  deadline=$(( SECONDS + limit ))
  moved=${SECONDS}
  fewest=$(( ${#units[@]} + 1 ))
  STACK_BASE=() STACK_SEEN=() STACK_HEALTH=()
  while :; do
    stack_poll "${units[@]}"
    if (( ${#STACK_LEFT[@]} < fewest )); then
      fewest=${#STACK_LEFT[@]}
      moved=${SECONDS}
    fi
    (( ${#STACK_LEFT[@]} && SECONDS < deadline && SECONDS - moved < STACK_STALL )) || break
    stack_may_come || break
    stack_progress "${#units[@]}"
    sleep 5
  done
  if (( ${#STACK_LEFT[@]} )); then
    (( SECONDS - moved < STACK_STALL )) || echo "No unit has come up in the last $(( STACK_STALL / 60 )) minutes." >&2
    s="$(printf '%s, ' "${STACK_LEFT[@]}")"
    echo "Not up and healthy after $(stack_clock): ${s%, }" >&2
  fi
  for s in "${STACK_LOOPING[@]}"; do
    stack_tell "${s}" "keeps failing to start, and each unit that waits for it waits with it"
  done
  for s in "${STACK_FAILED[@]}"; do stack_tell "${s}" "failed, and systemd has stopped restarting it"; done
  for s in "${STACK_TRIED[@]}"; do stack_tell "${s}" "is not up yet"; done
  if (( ${#STACK_LEFT[@]} + ${#STACK_FAILED[@]} )); then
    s=""
    (( ${#STACK_LEFT[@]} == 0 )) || s=" systemd goes on starting what is not: make ps shows where each stands."
    echo "All else is up.${s}" >&2
    return 1
  fi
  [[ "${STACK_SAID:-0}" != 1 ]] || echo "$(stack_clock)  all ${#units[@]} up and healthy"
  return 0
}

# An image pulled where it is not here. Each pin names its digest, so an image
# already here is the one wanted, and a reload during an internet outage still
# runs (Podman 5.4.2's pull has no --policy). A registry that refuses one for
# its limit on pulls is asked for no other in the same run: it would refuse
# those too, each after two minutes of Podman's own tries.
STACK_REFUSED=()
# Each image that could not be pulled, asked for once in a run, so that the
# services that share one stay on one release. No pull ends by itself where the
# registry takes the request and answers nothing.
declare -gA STACK_MISSED=()
STACK_PULL_LIMIT=7200
stack_fetch() {
  local image="$1" registry="${1%%/*}" why
  [[ -z "${STACK_MISSED[${image}]:-}" ]] || return 1
  pm image exists "${image}" && return 0
  STACK_MISSED["${image}"]=1
  if [[ " ${STACK_REFUSED[*]} " == *" ${registry} "* ]]; then
    echo "could not pull ${image}: ${registry} refuses or does not answer, as above" >&2
    return 1
  fi
  echo "Pulling ${image%%@*}"
  why="$(PM_LIMIT="${STACK_PULL_LIMIT}" pm pull -q "${image}" 2>&1 >/dev/null </dev/null)" && { unset "STACK_MISSED[${image}]"; return 0; }
  (( $? != 124 )) || why="nothing came of it in $(( STACK_PULL_LIMIT / 60 )) minutes"
  why="${why##*$'\n'}"
  echo "could not pull ${image}: ${why#Error: }" >&2
  # An address that drops each packet costs as long, and says i/o timeout.
  ! stack_unanswered "${why}" || STACK_REFUSED+=("${registry}")
  return 1
}

# Whether what Podman said of a pull means that its registry would answer the
# next no better: its limit on pulls, an address that drops each packet, or
# nothing at all until the pull's time was up.
stack_unanswered() {
  case "${1,,}" in *toomanyrequests* | *"too many requests"* | *"i/o timeout"* | *"nothing came of it"*) return 0 ;; esac
  return 1
}

# Every image the enabled services pull, at its pin: those COMPOSE_PROFILES
# enables, or those of the profiles named, which replace it, as Compose's
# --profile did. One that cannot be pulled is named, and the rest are pulled
# all the same.
stack_pull() {
  local images image p failed=0 profiles=()
  for p in "$@"; do profiles+=(--profile "${p}"); done
  images="$(python3 "${STACK_TOOLS}/quadlet.py" config "${ROOT}" "${profiles[@]}" --images --pulled)" || return 1
  while IFS= read -r image; do
    [[ -z "${image}" ]] || stack_fetch "${image}" || failed=1
  done <<<"${images}"
  return "${failed}"
}

# The images an earlier pin named, which carry a digest and so never dangle:
# each of a name the stacks use, whatever its profile, that is not the image
# they name now. One a container uses stays, and so does any other name's.
stack_prune() {
  local names old id gone=0
  names="$(python3 "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --profile '*' --images)" && [[ -n "${names}" ]] ||
    { echo "The stacks name no image, so none was removed." >&2; return 1; }
  old="$(pm image ls --format json | python3 -I -c '
import json, sys
def name(ref):
    ref = ref.split("@")[0]
    head, _, last = ref.rpartition("/")
    return (head + "/" if head else "") + last.split(":")[0]
def digest(ref):
    return name(ref) + "@" + ref.split("@")[1] if "@" in ref else ref
wanted = sys.argv[2].split()
now, names = {digest(ref) for ref in wanted}, {name(ref) for ref in wanted}
keep, others = set(), {}
for image in json.load(sys.stdin):
    refs = [r for key in ("Names", "RepoTags", "RepoDigests") for r in image.get(key) or []]
    if any(ref in now or digest(ref) in now for ref in refs):
        keep.add(image["Id"])
    elif refs and all(name(ref) in names or ref.startswith(sys.argv[1] + "/") for ref in refs):
        others[image["Id"]] = 1
print("\n".join(i for i in others if i not in keep))
' "${IMAGE_REGISTRY:-ghcr.io/jadocee/purple-coral}" "${names}")" || return 1
  for id in ${old}; do
    ! pm image rm "${id}" >/dev/null 2>&1 || (( ++gone ))
  done
  pm image prune -f >/dev/null || return 1
  echo "${gone} images no pin names any more removed, and every dangling one."
}

# The address a service fixes on a network, by the network's own name, as
# the stacks give it, every profile on: nothing when it fixes none.
stack_fixed_address() {
  python3 "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --profile '*' --format json |
    python3 -I -c '
import json, sys
model = json.load(sys.stdin)
svc, net = sys.argv[1], sys.argv[2]
key = next((k for k, n in (model.get("networks") or {}).items() if n.get("name") == net), None)
spec = ((model["services"].get(svc) or {}).get("networks") or {}).get(key) or {}
print(spec.get("ipv4_address") or "")' "${1:?a service}" "${2:?a network}"
}

# The image a service runs, as its unit names it: one built here under
# localhost/, where Podman keeps an image it has no registry for.
stack_image() {
  python3 "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --profile '*' --format json |
    python3 -I -c '
import json, sys
model = json.load(sys.stdin)
svc = model["services"][sys.argv[1]]
built = {s.get("image") for s in model["services"].values() if s.get("build")}
print(("localhost/" if svc.get("build") or svc.get("image") in built else "") + svc["image"])' "${1:?a service}"
}

# One service run once, as docker compose run --rm ran it: its settings, its
# environment from a file only the runner reads, no published port, and the
# command given in place of the service's own, removed when it ends. podman
# run's own options may come first, up to a --: -i to hand it standard input,
# -d to leave it running in the background, as docker compose up -d started a
# service whose profile was off, -e KEY=VALUE for a value over the service's,
# never a secret, which ps shows. STACK_RUN_AS names the container.
#
#   stack_run SERVICE [ARG...]
#   stack_run -i -e KEY=VALUE -- SERVICE [ARG...]
# In a shell of its own, whose end removes the file of secrets however the run
# ends, a stopped timer's included.
stack_run() (
  local envf one image work args=() extra=() opts=() run=(--rm)
  if [[ "${1:-}" == -* ]]; then
    while (( $# )) && [[ "$1" != -- ]]; do opts+=("$1"); shift; done
    (( $# )) || { echo "stack_run: options end with --, then the service" >&2; return 2; }
    shift
  fi
  local svc="${1:?a service}"
  shift
  envf="$(mktemp)"
  trap 'rm -f -- "${envf}"' EXIT
  python3 "${STACK_TOOLS}/quadlet.py" env "${ROOT}" "${svc}" > "${envf}" || return 1
  [[ "${STACK_ROOTLESS:-0}" == 1 && "$(id -u)" != "$(stack_uid)" ]] && chown "$(stack_uid)" "${envf}"
  [[ "${STACK_ROOTLESS:-0}" == 1 || "$(id -u)" != 0 ]] && extra+=(--rootless)
  [[ -n "${STACK_RUN_AS:-}" ]] && extra+=(--name "${STACK_RUN_AS}")
  (( $# )) && extra+=(--no-command)
  mapfile -d '' -t args < <(python3 "${STACK_TOOLS}/quadlet.py" run-args "${ROOT}" "${svc}" --env-file "${envf}" "${extra[@]}")
  (( ${#args[@]} )) || return 1
  # Its image's files copied as up copies a unit's. podman run would do it
  # without a word and with a flush for each file, which took eleven minutes
  # for openNutrition's 42,000 on a disk as slow as the host's HDD.
  for one in "${args[@]}"; do
    [[ "${one}" == keep-id:uid=* ]] || continue
    image="$(stack_image "${svc}")"
    [[ "${image}" == localhost/* ]] || stack_fetch "${image}" || return 125
    work="$(mktemp -d)"
    printf 'Image=%s\nUserNS=%s\n' "${image}" "${one}" >"${work}/${svc}.container"
    stack_copy "${work}"
    rm -rf -- "${work:?}"
  done >&2
  pm run "${run[@]}" "${opts[@]}" "${args[@]}" "$@"
)

# The ranges of subordinate IDs a rootless account maps its containers' users
# onto: 65536 of each, after any range already given, so no two accounts
# share one. Root.
stack_subids() {
  local account="$1" file next
  for file in /etc/subuid /etc/subgid; do
    touch "${file}"
    grep -q "^${account}:" "${file}" && continue
    next="$(awk -F: 'BEGIN {n = 100000} {e = $2 + $3; if (e > n) n = e} END {print n}' "${file}")"
    if [[ "${file}" == /etc/subuid ]]; then
      usermod --add-subuids "${next}-$((next + 65535))" "${account}"
    else
      usermod --add-subgids "${next}-$((next + 65535))" "${account}"
    fi
  done
}

# The VM's UID:GID for a container's, under rootless Podman with no keep-id:
# the container's root is the account itself, and any other ID n is the
# account's subordinate ID n - 1 above the first of its range
# (user_namespaces(7)). Takes uid:gid as the container sees them.
stack_mapped_id() {
  local want="${1:?uid:gid}" uid gid name sub_u sub_g
  uid="${want%%:*}" gid="${want##*:}"
  name="$(stack_account)" || return 1
  sub_u="$(awk -F: -v a="${name}" -v u="$(stack_uid)" '$1 == a || $1 == u {print $2; exit}' /etc/subuid)"
  sub_g="$(awk -F: -v a="${name}" -v u="$(stack_uid)" '$1 == a || $1 == u {print $2; exit}' /etc/subgid)"
  [[ -n "${sub_u}" && -n "${sub_g}" ]] || { echo "${name} has no subordinate IDs: setup's host step gives it them." >&2; return 1; }
  if (( uid == 0 )); then uid="$(stack_uid)"; else uid=$(( sub_u + uid - 1 )); fi
  if (( gid == 0 )); then gid="$(id -g "${name}")"; else gid=$(( sub_g + gid - 1 )); fi
  echo "${uid}:${gid}"
}

# The files and directories the enabled services mount from this checkout,
# one a line, which a rootless account's Podman mounts itself and so must be
# able to reach.
stack_checkout_binds() {
  python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --format json | REPO="$(cd "${ROOT}/.." && pwd)" python3 -I -c '
import json, os, sys
repo = os.environ["REPO"] + "/"
m = json.load(sys.stdin)
print("\n".join(sorted({v["source"] for s in m["services"].values() for v in s.get("volumes") or []
                         if v.get("type") == "bind" and v["source"].startswith(repo)})))'
}

# Each of those the account cannot read, one a line. Root.
stack_unreadable_binds() {
  local f name
  name="$(stack_account)" || return 1
  while IFS= read -r f; do
    [[ -n "${f}" ]] || continue
    runuser -u "${name}" -- test -r "${f}" || printf '%s\n' "${f}"
  done < <(stack_checkout_binds)
}

# The metric of a network's default route: 100 and the network's place by
# name among the names given, the host's declared networks. A container on
# two networks that are not internal leaves by the lower. netavark gives each
# 100 unless told, and the network set up last then wins (observed), where
# Docker took the first by name, which the firewall rules were written for:
# ranked by name, each container leaves as it did.
stack_route_metric() {
  local name="$1" n=0 other
  shift
  while IFS= read -r other; do
    n=$((n + 1))
    [[ "${other}" == "${name}" ]] && { echo $((100 + n)); return 0; }
  done < <(printf '%s\n' "$@" | LC_ALL=C sort)
  echo "${name} is not among the networks given" >&2
  return 1
}

# How a network the stacks' Podman holds differs from its declaration, one
# line each, nothing when it does not, and "absent" when there is none. Takes
# its name, its subnet, the range it hands addresses out of (empty for all of
# it), internal (true or false), its bridge's interface name, dns (true for a
# name service of its own) and the metric of its default route, when given.
#
# Its gateway is the subnet's first address, always. Podman picks that for a
# network that is not internal and gives an internal one none unless told,
# and its Docker API then reports that gateway as the string <nil>. Dozzle
# v11.6.6, its agent too, reads that API with Docker's Go client, which parses
# every gateway as an address: one <nil> and it lists no container at all and
# stops at start (observed at v11.5.0, and this release's moby client, v0.6.4,
# still takes the gateway as netip.Addr). Docker gave every network a gateway.
stack_network_drift() {
  local name="$1" subnet="$2" range="$3" internal="$4" bridge="$5" dns="$6" metric="${7:-}"
  pm network exists "${name}" 2>/dev/null || { echo absent; return 0; }
  pm network inspect "${name}" | SUBNET="${subnet}" RANGE="${range}" INTERNAL="${internal}" \
    BRIDGE="${bridge}" DNS="${dns}" METRIC="${metric}" python3 -I -c '
import ipaddress, json, os, sys
n, w, out = json.load(sys.stdin)[0], os.environ, []
if n.get("network_interface") != w["BRIDGE"]:
    out.append("it is on bridge %r, not %r: the firewall names each bridge it lets through" % (n.get("network_interface"), w["BRIDGE"]))
subs = n.get("subnets") or [{}]
if subs[0].get("subnet") != w["SUBNET"]:
    out.append("its subnet is %s, not %s" % (subs[0].get("subnet"), w["SUBNET"]))
lease = subs[0].get("lease_range") or {}
want = ()
if w["RANGE"]:
    r = ipaddress.ip_network(w["RANGE"])
    want = (str(r.network_address + 1), str(r.broadcast_address))
if (tuple(lease[k] for k in ("start_ip", "end_ip")) if lease else ()) != want:
    out.append("it hands out %s, not %s" % ("-".join(lease.values()) or "all of its subnet", w["RANGE"] or "all of it"))
gateway = str(next(ipaddress.ip_network(w["SUBNET"]).hosts()))
if subs[0].get("gateway") != gateway:
    out.append(("its gateway is %s, not %s" % (subs[0]["gateway"], gateway)) if subs[0].get("gateway") else
               "it has no gateway, so Podman reports its gateway as <nil> and Dozzle lists no container")
if bool(n.get("internal")) != (w["INTERNAL"] == "true"):
    out.append("internal is %s, not %s" % (str(bool(n.get("internal"))).lower(), w["INTERNAL"]))
if bool(n.get("dns_enabled")) != (w["DNS"] == "true"):
    out.append("its name service is %s, not %s" % ("on" if n.get("dns_enabled") else "off", "on" if w["DNS"] == "true" else "off"))
have = (n.get("options") or {}).get("metric")
if w["METRIC"] and have != w["METRIC"]:
    out.append("the metric of its default route is %s, not %s, so a container on another network too may leave by the wrong one" % (have or "the default, 100", w["METRIC"]))
print("\n".join(out))'
}

# A declared network, made in the stacks' Podman as given, or one that exists
# held to it: Podman changes none of these on a network that has been made.
# Takes what stack_network_drift does. Root.
stack_network() {
  local name="$1" subnet="$2" range="$3" internal="$4" bridge="$5" dns="$6" metric="${7:-}" wrong args gateway
  wrong="$(stack_network_drift "$@")" || return 1
  if [[ "${wrong}" != absent ]]; then
    [[ -z "${wrong}" ]] && return 0
    echo "Network ${name} is not the one scripts/lib.sh declares:" >&2
    printf '  %s\n' "${wrong}" >&2
    echo "Podman changes none of these on a network that exists. Recreate it:" >&2
    echo "  make down && ../tools/stack.sh . podman network rm ${name} && sudo ./scripts/host-prep.sh" >&2
    return 1
  fi
  gateway="$(python3 -I -c 'import ipaddress, sys; print(next(ipaddress.ip_network(sys.argv[1]).hosts()))' "${subnet}")" ||
    { echo "Network ${name}: ${subnet} is not a subnet with its host bits clear." >&2; return 1; }
  args=(network create --driver bridge --subnet "${subnet}" --gateway "${gateway}" --interface-name "${bridge}")
  [[ -n "${range}" ]] && args+=(--ip-range "${range}")
  [[ "${internal}" == true ]] && args+=(--internal)
  [[ "${dns}" == true ]] || args+=(--disable-dns)
  [[ -n "${metric}" ]] && args+=(-o "metric=${metric}")
  pm "${args[@]}" "${name}" >/dev/null || return 1
  echo "Created network ${name} on ${bridge}, ${subnet}$([[ -n "${range}" ]] && echo ", handing out ${range}")$([[ "${internal}" == true ]] && echo ", internal")."
}

# A named volume, made in the stacks' Podman if missing. Root. With OWNER,
# UID:GID, it is made that owner's for good. Podman otherwise gives an empty
# volume the owner and mode of the directory an image mounts it on, at every
# start until it holds a file (libpod/container_internal_common.go,
# fixVolumePermissionsUnlocked, at v5.4.2), which a process that is root
# with no capability to override permissions then cannot write. An empty
# volume made without OWNER is made again with it, as it holds nothing.
stack_volume() {
  local name="$1" owner="${2:-}" args=(volume create)
  if pm volume exists "${name}"; then
    [[ -n "${owner}" ]] || return 0
    [[ "$(pm volume inspect --format '{{ index .Options "o" }}' "${name}")" == "uid=${owner%%:*},gid=${owner#*:}" ]] &&
      return 0
    [[ -z "$(ls -A "$(pm volume inspect --format '{{ .Mountpoint }}' "${name}")")" ]] || return 0
    pm volume rm "${name}" >/dev/null ||
      { echo "Volume ${name} is empty and not ${owner}'s: stop what uses it, then run this again." >&2; return 1; }
  fi
  [[ -n "${owner}" ]] && args+=(--opt "o=uid=${owner%%:*},gid=${owner#*:}")
  pm "${args[@]}" "${name}" >/dev/null || return 1
  echo "Created volume ${name}$([[ -n "${owner}" ]] && echo ", ${owner}'s")."
}

# A rootless host's account: made if missing, with a home for its images and
# containers, its own ID ranges, a session that lasts without a login, and
# Podman's settings for it, the resolvers in DNS_SERVERS and logs to journald.
# Root. Takes the name it is made with, its home, and its UID and GID where
# the estate fixes them: an account that already has that UID is the one
# used, whatever its name.
stack_account_prepare() {
  local account="$1" home="$2" uid="${3:-}" gid="${4:-}" args=() have
  if [[ -n "${uid}" ]] && have="$(getent passwd "${uid}" | cut -d: -f1)" && [[ -n "${have}" ]]; then
    account="${have}"
  elif getent passwd "${account}" >/dev/null; then
    if [[ -n "${uid}" ]]; then
      echo "${account} is UID $(id -u "${account}") on this host, and the estate gives it ${uid}, which its" >&2
      echo "firewall and its files are kept by. Make it ${uid} (usermod -u, groupmod -g), then run this again." >&2
      return 1
    fi
  else
    if [[ -n "${uid}" ]]; then
      getent group "${gid}" >/dev/null || groupadd --gid "${gid}" "${account}"
      args=(--uid "${uid}" --gid "${gid}")
      (( uid < 1000 )) && args+=(--system)
    else
      args=(--system --user-group)
    fi
    useradd "${args[@]}" --home-dir "${home}" --create-home --shell /usr/sbin/nologin "${account}"
    echo "Created ${account} ($(id -u "${account}")), the account the stacks run as: no login, a home for its containers."
  fi
  have="$(getent passwd "${account}" | cut -d: -f6)"
  if [[ "${have}" != "${home}" ]]; then
    usermod --home "${home}" --move-home "${account}" 2>/dev/null || usermod --home "${home}" "${account}"
    echo "${account}'s home is ${home} now, where its images and containers are kept."
  fi
  install -d -m 0750 -o "${account}" -g "$(id -gn "${account}")" "${home}"
  stack_subids "${account}"
  loginctl enable-linger "${account}"
  # A rootless unit waits for the system's network-online.target, up to 90
  # seconds each time (podman-user-wait-network-online.service), and Debian
  # reaches it only when some unit asks for it. On a netinst VM nothing did,
  # and the whole stack sat queued behind that wait (observed). So the
  # system asks for it at every boot, and now.
  systemctl add-wants multi-user.target network-online.target >/dev/null
  systemctl start network-online.target
  local u
  u="$(id -u "${account}")"
  systemctl start "user@${u}.service"
  local _
  for _ in $(seq 30); do
    [[ -S "/run/user/${u}/bus" ]] && break
    sleep 1
  done
  [[ -S "/run/user/${u}/bus" ]] || { echo "${account}'s session did not start (user@${u}.service)." >&2; return 1; }
  local conf="${home}/.config/containers/containers.conf" candidate
  candidate="$(mktemp)"
  stack_containers_conf > "${candidate}"
  if ! cmp -s "${candidate}" "${conf}" 2>/dev/null; then
    install -D -m 0644 -o "${account}" -g "$(id -gn "${account}")" "${candidate}" "${conf}"
    echo "Podman's settings for ${account}: ${conf}."
  fi
  rm -f -- "${candidate}"
  chown -R "${account}:" "${home}/.config"
  stack_conf_refuse_undone "${conf}" "${home}/.config/containers/containers.conf.d" ""
}

# Podman's settings as the estate gives them: the containers' resolvers,
# logs to journald, no event for each health check run and netavark's rules
# as nftables, beside the estate's (docs/decisions.md).
# The resolvers are DNS_SERVERS, or STACK_DNS_SERVERS where a host fixes its
# own, with STACK_DNS_OPTIONS' resolver options, each a comma-separated list.
# And in each container's own network namespace, any account may bind a port
# below 1024, as Docker allowed and the stacks were written for: Podman leaves
# 1024, and a web server an image runs as an account of its own could not
# bind 80. ping_group_range is Podman's own, which a list here replaces:
# Docker's wider range is refused in a rootless namespace. A container on
# the host's network is given neither, and the host keeps its own (observed
# on Podman 5.4.2). Nor does a container take the proxy variables of
# whoever runs podman, as Podman's default copies them and Docker never did:
# a Dozzle run from a shell with HTTPS_PROXY set dialled that proxy for its
# agent, not the agent (observed).
stack_containers_conf() {
  local servers options
  toml_list() {
    local out="" x
    local -a items
    IFS=, read -r -a items <<< "$1"
    for x in "${items[@]}"; do
      x="${x// /}"
      [[ -n "${x}" ]] && out+="${out:+, }\"${x}\""
    done
    printf '%s' "${out}"
  }
  servers="$(toml_list "${STACK_DNS_SERVERS:-${DNS_SERVERS:-}}")"
  options="$(toml_list "${STACK_DNS_OPTIONS:-}")"
  printf '# Written by the host step (tools/podman.sh). Edit .env, not this file.\n'
  printf '[containers]\n'
  [[ -n "${servers}" ]] && printf 'dns_servers = [%s]\n' "${servers}"
  [[ -n "${options}" ]] && printf 'dns_options = [%s]\n' "${options}"
  printf 'default_sysctls = ["net.ipv4.ping_group_range=0 0", "net.ipv4.ip_unprivileged_port_start=0"]\n'
  printf 'log_driver = "journald"\n'
  printf 'http_proxy = false\n'
  printf '\n[engine]\nhealthcheck_events = false\n'
  printf '\n[network]\nfirewall_driver = "nftables"\n'
}

# A rootful host's Podman settings, where every root podman reads them, and
# Podman's AppArmor profile left the only one its containers run under. Root.
stack_host_prepare() {
  local conf=/etc/containers/containers.conf.d/50-selfhost.conf candidate
  candidate="$(mktemp)"
  stack_containers_conf > "${candidate}"
  if ! cmp -s "${candidate}" "${conf}" 2>/dev/null; then
    install -D -m 0644 "${candidate}" "${conf}"
    echo "Podman's settings: ${conf}."
  fi
  rm -f -- "${candidate}"
  stack_conf_refuse_undone "${conf}" "${conf%/*}" "${conf##*/}" || return 1
  stack_apparmor_prepare
}

# The profiles the kernel holds, a name and its mode a line, there only while
# AppArmor is on. Then Debian's profile for crun, and the link that turns it
# off, as aa-disable makes one. This link's target is relative, where
# aa-disable's is not, so that a purge takes away the estate's alone.
STACK_APPARMOR=/sys/kernel/security/apparmor/profiles
STACK_CRUN_PROFILE=/etc/apparmor.d/crun
STACK_CRUN_OFF=/etc/apparmor.d/disable/crun

# Turns off Debian's profile for crun, which confines nothing and only names
# it. crun takes any name for confinement, and under no-new-privileges then
# stacks a container's profile on that name rather than giving it alone. Under
# the pair a container's processes may not signal one another, and a program
# started from a path that one of the host's profiles names runs under that
# profile too (docs/decisions.md, "Root's containers under Podman's AppArmor
# profile alone"). The link holds through a boot and the package's reloads. A
# running container keeps its label until it is made again (stack_stale). Root.
stack_apparmor_prepare() {
  local why
  [[ -r "${STACK_APPARMOR}" && -f "${STACK_CRUN_PROFILE}" ]] && command -v apparmor_parser >/dev/null || return 0
  if ! grep -Eq '^[[:space:]]*profile[[:space:]]+crun[[:space:]].*flags=\(([^)]*[ ,])?unconfined[ ,)]' "${STACK_CRUN_PROFILE}"; then
    if [[ -e "${STACK_CRUN_OFF}" ]] && ! grep -q '^crun ' "${STACK_APPARMOR}"; then
      echo "note: ${STACK_CRUN_PROFILE} confines crun now, and ${STACK_CRUN_OFF} keeps it off."
      return 0
    fi
    echo "note: ${STACK_CRUN_PROFILE} confines crun, so it is left as it is. While it is loaded, containers run"
    echo "      under it as well as Podman's own profile, and make smoke fails (the estate's docs/decisions.md)."
    return 0
  fi
  if [[ -e "${STACK_CRUN_OFF}" ]]; then
    grep -q '^crun ' "${STACK_APPARMOR}" || return 0
  else
    install -d -m 0755 "${STACK_CRUN_OFF%/*}" && ln -sfn ../crun "${STACK_CRUN_OFF}" || return 1
  fi
  if grep -q '^crun ' "${STACK_APPARMOR}"; then
    why="$(apparmor_parser -R "${STACK_CRUN_PROFILE}" 2>&1)" ||
      { echo "apparmor_parser could not take ${STACK_CRUN_PROFILE} out of the kernel: ${why}" >&2; return 1; }
  fi
  echo "Turned off AppArmor's empty profile for crun, which would stand beside Podman's own on each container: ${STACK_CRUN_OFF}. The stack step makes again each container that has both."
}

# Puts back what stack_apparmor_prepare turned off, for a purge, and says so.
# Where the parser fails, the next boot loads the profile. Root.
stack_apparmor_undo() {
  local why
  [[ "$(readlink "${STACK_CRUN_OFF}" 2>/dev/null)" == ../crun ]] || return 0
  rm -f -- "${STACK_CRUN_OFF}" || return 1
  if [[ -r "${STACK_APPARMOR}" && -f "${STACK_CRUN_PROFILE}" ]] && command -v apparmor_parser >/dev/null; then
    why="$(apparmor_parser -r "${STACK_CRUN_PROFILE}" 2>&1)" ||
      { echo "AppArmor's profile for crun is back from the next boot. It did not load now: ${why}"; return 0; }
  fi
  echo "AppArmor's profile for crun is back, as Debian ships it"
}

# The containers.conf whose apparmor_profile, empty or "unconfined", keeps
# Podman from giving root's containers a profile, where the last one read that
# has the key says so.
stack_apparmor_key() {
  local last
  last="$(grep -HsE '^[[:space:]]*apparmor_profile[[:space:]]*=' /etc/containers/containers.conf \
    /etc/containers/containers.conf.d/*.conf | tail -n 1)" || true
  [[ ! "${last}" =~ =[[:space:]]*[\"\'](unconfined)?[\"\'] ]] || printf '%s\n' "${last%%:*}"
}

# Each running container of root's with a process whose AppArmor label is not
# the profile Podman gave the container and that alone, as the container's name
# and the label, where AppArmor is on. Every process in its cgroup is read, as
# a program can take another label as it starts. One that crun has yet to start
# still has crun's label, so a process counts only if it keeps its label for a
# second. A container run without a profile on purpose is passed over, which
# none of the stack's is (tools/quadlet.py). It fails where Podman does not
# answer. Root.
stack_apparmor_wrong() {
  local name profile cgroup pid label now entry services
  local -a ids pids wrong=()
  local -A told=()
  [[ "${STACK_ROOTLESS:-0}" != 1 && -r "${STACK_APPARMOR}" ]] || return 0
  entry="$(podman ps -q 2>/dev/null)" || return 1
  [[ -n "${entry}" ]] || return 0
  mapfile -t ids <<<"${entry}"
  entry="$(podman inspect --format '{{.Name}}{{"\t"}}{{if .HostConfig.Privileged}}unconfined{{else}}{{or .AppArmorProfile "unconfined"}}{{end}}{{"\t"}}{{.State.CgroupPath}}' "${ids[@]}" 2>/dev/null)" ||
    [[ -n "${entry}" ]] || return 1
  services="$(stack_services)"
  while IFS=$'\t' read -r name profile cgroup; do
    [[ -n "${cgroup}" ]] || continue
    [[ "${profile}" != unconfined ]] || grep -qxF -- "${name}" <<<"${services}" || continue
    mapfile -t pids < <(find "/sys/fs/cgroup${cgroup}" -name cgroup.procs -exec cat {} + 2>/dev/null)
    for pid in "${pids[@]}"; do
      { read -r label <"/proc/${pid}/attr/apparmor/current"; } 2>/dev/null || continue
      [[ "${label}" == "${profile} (enforce)" ]] || wrong+=("${pid}"$'\t'"${name}"$'\t'"${label}")
    done
  done <<<"${entry}"
  (( ${#wrong[@]} )) || return 0
  sleep 1
  for entry in "${wrong[@]}"; do
    IFS=$'\t' read -r pid name label <<<"${entry}"
    [[ -z "${told[${name}]:-}" ]] || continue
    { read -r now <"/proc/${pid}/attr/apparmor/current"; } 2>/dev/null && [[ "${now}" == "${label}" ]] || continue
    told[${name}]=1
    printf '%s\t%s\n' "${name}" "${label}"
  done
}

# Podman reads each .conf in a containers.conf.d in byte order, after the
# file beside it, and a later one wins key by key: one sorting after the
# estate's could undo the firewall driver, the containers' resolvers, their
# sysctls, the journal for logs, the health checks kept out of it or the
# proxy kept out, and nothing would say so, as Docker's daemon.json once
# refused a key that contradicted the design. The host step refuses each such
# key, naming its file. One that sets a key to the estate's own value, or sets
# a key the estate leaves alone, is left be. Rootful, the drop-ins after
# 50-selfhost.conf. Rootless, every drop-in of the account's, read after its
# containers.conf.
#   stack_conf_refuse_undone <the estate's file> <drop-in directory> <the estate's name there, or "">
stack_conf_refuse_undone() {
  local undone
  undone="$(python3 -I - "$1" "$2" "$3" <<'PY'
import os, sys, tomllib
own_path, drop_ins, own_name = sys.argv[1:4]
with open(own_path, "rb") as f:
    own = tomllib.load(f)
try:
    names = sorted(n for n in os.listdir(os.fsencode(drop_ins)) if n.endswith(b".conf"))
except FileNotFoundError:
    names = []
for name in names:
    if own_name and name <= os.fsencode(own_name):
        continue
    path = os.path.join(os.fsencode(drop_ins), name).decode(errors="replace")
    try:
        with open(path, "rb") as f:
            later = tomllib.load(f)
    except (OSError, tomllib.TOMLDecodeError) as e:
        print(f"{path}: cannot be read as TOML ({e}), and Podman would refuse it too")
        continue
    for table, keys in own.items():
        for key, value in keys.items():
            got = (later.get(table) or {}).get(key)
            if got is not None and got != value:
                print(f"{path}: [{table}] {key} = {got!r}, where the estate's is {value!r}")
PY
)" || return 1
  [[ -z "${undone}" ]] && return 0
  echo "Podman reads these after the estate's settings, ${1}, and they undo what the stacks rest on:" >&2
  printf '%s\n' "${undone}" | sed 's/^/  /' >&2
  echo "Take those keys out, or the files, then run this step again (the estate's docs/podman.md)." >&2
  return 1
}
