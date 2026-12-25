#!/usr/bin/env bash
# The card passed through to the VM (docs/01-proxmox.md, section 3), made
# ready for Jellyfin, Tdarr, Dispatcharr and Ollama: setup's gpu step, after
# storage and before the host step. Run as root.
#
#   scripts/gpu.sh            apply
#   scripts/gpu.sh --check    report, as smoke.sh does
#
# GPU in .env names the card's maker: nvidia, intel, amd or none. Empty, the
# step takes the maker of the card it finds, writes it there, and puts the
# maker's file in COMPOSE_FILE once the card is proven: compose.gpu-nvidia.yaml
# for NVIDIA, compose.gpu-intel.yaml for Intel's or AMD's render node.
#
#   nvidia  Debian's own driver, the 550 branch trixie carries, which still
#           supports Pascal, from its non-free component: built by DKMS for
#           each kernel and loaded at once, as the VM's first boot kept
#           nouveau off the card. Its Vulkan driver and its EGL library
#           beside it, which Ollama runs on, as it sets CUDA aside below the
#           570 branch on Pascal (docs/decisions.md, Ollama on the card
#           through Vulkan). NVIDIA's container toolkit at
#           ../tools/host-packages.txt's pin, whose nvidia-cdi-refresh writes
#           the card's spec for Podman at each boot.
#   intel   the GPU firmware Debian's non-free-firmware carries, for low-power
#   amd     encoding, and the render node, /dev/dri/renderD128.
#
# With Secure Boot on, the kernel loads no module it cannot verify, so DKMS's
# key is queued for the firmware, with a one-time password printed for the
# VM's console. gateway/scripts/proxmox-vm.sh --gpu makes the VM with Secure
# Boot off (docs/decisions.md).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
ENV_FILE="${ROOT}/.env"
load_env "${ENV_FILE}"

mode=apply
case "${1:-}" in
  "") ;;
  --check) mode=check ;;
  *) echo "usage: scripts/gpu.sh [--check]" >&2; exit 2 ;;
esac
[[ "${mode}" == check ]] || require_root

SYS=/sys
TOOLS="$(cd "${ROOT}/.." && pwd)/tools"
# shellcheck source=../tools/apt-lock.sh
source "${TOOLS}/apt-lock.sh"
RELEASE=trixie
SB_VAR="${SYS}/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
MODULES=/proc/modules
DKMS_KEY=/var/lib/dkms/mok.pub
NVIDIA_PACKAGES=(nvidia-kernel-dkms nvidia-smi libcuda1 libnvcuvid1 libnvidia-encode1 nvidia-vulkan-icd libegl-nvidia0 nvidia-persistenced)
TOOLKIT=nvidia-container-toolkit-base
CDI_SPEC=/var/run/cdi/nvidia.yaml
RENDER=/dev/dri/renderD128
BACKUPS=/var/backups/selfhost-apt
export DEBIAN_FRONTEND=noninteractive

ok() { printf 'OK    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; }
note() { printf 'note  %s\n' "$1"; }
die() { printf '%s\n' "$*" >&2; exit 1; }

# The makers of the display cards on the VM's bus, one each. QEMU's own
# display is none of these three.
makers() {
  local d
  for d in "${SYS}"/bus/pci/devices/*; do
    [[ "$(cat "${d}/class" 2>/dev/null)" == 0x03* ]] || continue
    case "$(cat "${d}/vendor" 2>/dev/null)" in
      0x10de) echo nvidia ;;
      0x8086) echo intel ;;
      0x1002) echo amd ;;
    esac
  done | sort -u
}
file_for() {
  case "$1" in
    nvidia) echo compose.gpu-nvidia.yaml ;;
    intel | amd) echo compose.gpu-intel.yaml ;;
  esac
}
# COMPOSE_FILE with no GPU file but the one named, if any.
compose_with() {
  local f out=()
  IFS=: read -ra parts <<<"${COMPOSE_FILE:-compose.yaml}"
  for f in "${parts[@]}"; do
    [[ -z "${f}" || "${f}" == compose.gpu-*.yaml ]] || out+=("${f}")
  done
  [[ -z "$1" ]] || out+=("$1")
  local IFS=:
  echo "${out[*]}"
}
set_env() {
  python3 -I - "${TOOLS}" "${ENV_FILE}" "$1" "$2" <<'PY'
import sys
tools, path, key, value = sys.argv[1:]
sys.path.insert(0, tools)
from envfile import load, save
save(path, load(path)[0], [(key, value)])
PY
  export "$1=$2"
  echo "Set $1=$2 in .env."
}
# Installed, held or not: the status's second letter.
installed() { local st; st="$(dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null)"; [[ "${st:1:1}" == i ]]; }
module_loaded() { grep -qE '^nvidia(_current)? ' "${MODULES}"; }
sb_on() { [[ "$(od -An -t u1 "${SB_VAR}" 2>/dev/null | awk '{print $NF}')" == 1 ]]; }

found="$(makers)"
want="${GPU:-}"
case "${want}" in
  "" | nvidia | intel | amd | none) ;;
  *) die "GPU is '${want}' in .env: nvidia, intel, amd, none, or empty for the card found." ;;
esac

# --- check -------------------------------------------------------------------
if [[ "${mode}" == check ]]; then
  if [[ -z "${want}" ]]; then
    if [[ -n "${found}" ]]; then
      bad "a card by $(paste -sd ' ' <<<"${found}") is here, and GPU is empty, so nothing transcodes on it: make gpu"
    else
      note "no card is passed through, so Jellyfin transcodes on the CPU (docs/01-proxmox.md, section 3)"
    fi
    exit 0
  fi
  if [[ "${want}" == none ]]; then
    [[ -z "${found}" ]] || note "GPU=none, and a card by $(paste -sd ' ' <<<"${found}") is here, unused"
    [[ "$(compose_with "")" == "${COMPOSE_FILE:-compose.yaml}" ]] ||
      bad "GPU=none, and COMPOSE_FILE names a GPU file: make gpu takes it out"
    exit 0
  fi
  grep -qx "${want}" <<<"${found}" ||
    { bad "GPU=${want}, and no ${want} card is on the VM's bus: gateway/scripts/proxmox-vm.sh --gpu, or the VM's Hardware"; exit 0; }
  [[ ":${COMPOSE_FILE:-}:" == *":$(file_for "${want}"):"* ]] ||
    bad "GPU=${want}, and COMPOSE_FILE does not name $(file_for "${want}"): make gpu adds it"
  if [[ "${want}" == nvidia ]]; then
    if smi="$(nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null)" && [[ -n "${smi}" ]]; then
      ok "nvidia-smi names the card: ${smi}"
    else
      bad "nvidia-smi cannot reach the card: make gpu says why"
    fi
    if systemctl is-active --quiet nvidia-persistenced.service 2>/dev/null; then
      ok "nvidia-persistenced keeps the card set up between transcodes"
    else
      bad "nvidia-persistenced is not running, so the driver sets the card up again for each transcode: make gpu"
    fi
    if [[ -s "${CDI_SPEC}" ]] && grep -qx 'nvidia.com/gpu=all' < <(nvidia-ctk cdi list 2>/dev/null); then
      ok "${CDI_SPEC} gives Podman the card, nvidia.com/gpu=all"
    else
      bad "${CDI_SPEC} gives Podman no nvidia.com/gpu=all, so Jellyfin's unit cannot start: make gpu"
    fi
    systemctl is-enabled --quiet nvidia-cdi-refresh.service 2>/dev/null ||
      bad "nvidia-cdi-refresh.service is not enabled, so no boot writes the card's spec: make gpu"
    # The toolkit puts a library in the spec only while the package that
    # brings it is installed (internal/discover/graphics.go at v1.20.3), and
    # Ollama's Vulkan reaches the card through this one.
    if grep -q '/libEGL_nvidia\.so' "${CDI_SPEC}" 2>/dev/null; then
      ok "${CDI_SPEC} gives containers the EGL library of NVIDIA's Vulkan driver, which Ollama runs on"
    else
      bad "${CDI_SPEC} gives containers no EGL library of NVIDIA's, so Ollama would answer on the CPU: make gpu, then make ollama"
    fi
  else
    if [[ -c "${RENDER}" ]]; then
      ok "${RENDER}, the ${want} card's render node"
    else
      bad "${RENDER} is missing, so the ${want} card serves no container: make gpu"
    fi
  fi
  exit 0
fi

# --- apply -------------------------------------------------------------------
if [[ -z "${want}" ]]; then
  case "$(grep -c . <<<"${found}")" in
    0)
      echo "No card is passed through, so Jellyfin transcodes on the CPU. gateway/scripts/proxmox-vm.sh --gpu"
      echo "gives a new VM one, and docs/01-proxmox.md section 3 an existing one."
      [[ "$(compose_with "")" == "${COMPOSE_FILE:-compose.yaml}" ]] || set_env COMPOSE_FILE "$(compose_with "")"
      exit 0 ;;
    1) set_env GPU "${found}"; want="${found}" ;;
    *) die "Cards by $(paste -sd ' ' <<<"${found}") are here: name the one to use in GPU in .env." ;;
  esac
fi
if [[ "${want}" == none ]]; then
  echo "GPU=none: Jellyfin transcodes on the CPU."
  [[ "$(compose_with "")" == "${COMPOSE_FILE:-compose.yaml}" ]] || set_env COMPOSE_FILE "$(compose_with "")"
  exit 0
fi
grep -qx "${want}" <<<"${found}" ||
  die "GPU=${want}, and no ${want} card is on the VM's bus: pass it through with gateway/scripts/proxmox-vm.sh --gpu, or the VM's Hardware, Add, PCI Device."

# Debian's components each maker's packages come from, added to the sources
# that already carry main for the release, as docs/01-proxmox.md once had
# them added by hand. Debian's cloud image, which the VM runs, names the
# archive through a mirror list that apt reads by mirror+file, one URI a
# line. Each file is kept first in BACKUPS. Prints the files changed.
add_components() {
  python3 -I - "${RELEASE}" "${BACKUPS}" "$@" <<'PY'
import glob, os, re, shutil, sys, time
release, backups, want = sys.argv[1], sys.argv[2], sys.argv[3:]
suites = {release, release + "-updates", release + "-security"}
debian = re.compile(r"^https?://[^ ]*/debian(-security)?/?$")
stamp = time.strftime("%Y%m%d%H%M%S")

def is_debian(uri):
    if debian.match(uri):
        return True
    m = re.match(r"^mirror\+file:(?://)?(/\S+)$", uri)
    if not m:
        return False
    try:
        with open(m.group(1)) as f:
            listed = [line.split()[0] for line in f if line.strip() and not line.lstrip().startswith("#")]
    except OSError:
        return False
    return bool(listed) and all(debian.match(u) for u in listed)

def keep(path):
    os.makedirs(backups, mode=0o755, exist_ok=True)
    shutil.copy2(path, os.path.join(backups, "%s.%s" % (os.path.basename(path), stamp)))

for path in sorted(glob.glob("/etc/apt/sources.list.d/*.sources")):
    with open(path) as f:
        text = f.read()
    out, changed = [], False
    for stanza in re.split(r"\n\s*\n", text):
        fields = dict(re.findall(r"^([A-Za-z-]+):[ \t]*(.*)$", stanza, re.M))
        comps = fields.get("Components", "").split()
        if (fields.get("Enabled", "yes").lower() not in ("no", "false")
                and "main" in comps and suites & set(fields.get("Suites", "").split())
                and any(is_debian(u) for u in fields.get("URIs", "").split())):
            add = [c for c in want if c not in comps]
            if add:
                stanza = re.sub(r"^(Components:[ \t]*.*?)[ \t]*$", lambda m: m.group(1) + " " + " ".join(add),
                                stanza, count=1, flags=re.M)
                changed = True
        out.append(stanza)
    if changed:
        keep(path)
        with open(path, "w") as f:
            f.write("\n\n".join(out))
        print(path)

for path in ["/etc/apt/sources.list"] + sorted(glob.glob("/etc/apt/sources.list.d/*.list")):
    if not os.path.isfile(path):
        continue
    with open(path) as f:
        lines = f.read().split("\n")
    changed = False
    for n, line in enumerate(lines):
        m = re.match(r"^(deb(?:-src)?\s+(?:\[[^]]*\]\s+)?(\S+)\s+(\S+))\s+(.*?)\s*$", line)
        if not m or m.group(3) not in suites or not is_debian(m.group(2)):
            continue
        comps = m.group(4).split()
        add = [c for c in want if c not in comps]
        if "main" in comps and add:
            lines[n] = "%s %s" % (m.group(1), " ".join(comps + add))
            changed = True
    if changed:
        keep(path)
        with open(path, "w") as f:
            f.write("\n".join(lines))
        print(path)
PY
}
updated=0
apt_update() {
  (( updated )) && return 0
  wait_for_apt || exit 1
  echo "Fetching apt's package lists"
  # A source that is away for a moment does not matter here, though the daily
  # run counts it (tools/host-baseline.sh).
  apt-get update -q -o APT::Update::Error-Mode=persistent >/dev/null || die "apt-get update failed, as it says above."
  updated=1
}
apt_install() {
  wait_for_apt || exit 1
  apt-get install -y -q --no-install-recommends -o DPkg::Lock::Timeout=60 "$@"
}
install_missing() {
  local p missing=()
  for p in "$@"; do installed "${p}" || missing+=("${p}"); done
  (( ${#missing[@]} )) || return 0
  apt_update
  echo "Installing ${missing[*]}"
  apt_install "${missing[@]}"
}
sources_for() {
  local changed
  changed="$(add_components "$@")"
  [[ -z "${changed}" ]] && return 0
  echo "Added $* to the release's sources in ${changed//$'\n'/, }. The originals are in ${BACKUPS}."
  updated=0
}

if [[ "${want}" == intel || "${want}" == amd ]]; then
  sources_for non-free-firmware
  firmware="firmware-intel-graphics"
  [[ "${want}" == amd ]] && firmware="firmware-amd-graphics"
  install_missing "${firmware}"
  [[ -c "${RENDER}" ]] ||
    die "${RENDER} is missing, as the card's driver takes its firmware at boot: reboot the VM, then run make gpu again."
  echo "The ${want} card's render node is ${RENDER}."
else
  sources_for contrib non-free non-free-firmware
  # The running kernel's headers as well as the newest's, where apt still
  # offers them, so that DKMS builds the module this boot can load.
  need=(linux-headers-amd64 "${NVIDIA_PACKAGES[@]}")
  headers="linux-headers-$(uname -r)"
  if ! installed "${headers}"; then
    apt_update
    apt-cache show "${headers}" >/dev/null 2>&1 && need+=("${headers}")
  fi
  since="${EPOCHSECONDS}"
  install_missing "${need[@]}" || {
    # Where DKMS leaves the log of a build that failed.
    for log in /var/lib/dkms/nvidia-current/*/build/make.log; do
      (( $(stat -c %Y "${log}" 2>/dev/null || echo 0) < since )) ||
        die "apt-get could not install NVIDIA's driver: DKMS could not build its module, and ${log} says why."
    done
    die "apt-get could not install NVIDIA's driver, as it says above."
  }

  if sb_on; then
    install_missing mokutil
    [[ -s "${DKMS_KEY}" ]] || die "Secure Boot is on, and DKMS made no key to sign the module with: ${DKMS_KEY} is missing."
    if ! grep -q 'is already enrolled' < <(mokutil --test-key "${DKMS_KEY}" 2>&1); then
      mokutil --revoke-import >/dev/null 2>&1 || true
      # Every reader takes all its input, so no pipe is cut short under pipefail.
      pw="$(head -c 512 /dev/urandom | tr -dc 'abcdefghjkmnpqrstuvwxyz23456789' | cut -c1-12)"
      (( ${#pw} == 12 )) || die "/dev/urandom gave too few characters for the one-time password."
      printf '%s\n%s\n' "${pw}" "${pw}" | mokutil --import "${DKMS_KEY}" >/dev/null ||
        die "mokutil could not queue ${DKMS_KEY} for the firmware."
      cat >&2 <<MOK
Secure Boot is on, and the firmware does not yet trust DKMS's key, which
signs NVIDIA's module. It is queued. Open the VM's Console in Proxmox, then
reboot the VM from there. At the blue MOK management screen: Enroll MOK,
Continue, Yes, then this one-time password, and Reboot:

  ${pw}

Then run make gpu again. A VM made by gateway/scripts/proxmox-vm.sh --gpu has
Secure Boot off and needs none of this (docs/decisions.md).
MOK
      exit 1
    fi
  fi

  if ! module_loaded; then
    grep -q '^nouveau ' "${MODULES}" &&
      die "nouveau holds the card, and the driver's package keeps it off from the next boot: reboot the VM, then run make gpu again."
    modprobe nvidia 2>/dev/null || {
      echo "The kernel did not load NVIDIA's module. What DKMS built, and for which kernels:" >&2
      dkms status 2>&1 | sed 's/^/  /' >&2
      echo "A module built for another kernel than $(uname -r) loads once the VM boots it: reboot, then run make gpu again." >&2
      exit 1
    }
  fi
  card="$(nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null)" ||
    die "nvidia-smi cannot reach the card, with the module loaded: dmesg | grep -i nvrm says why."
  echo "nvidia-smi names the card: ${card}"
  # Its package starts it before DKMS has built the module, when it cannot
  # reach the card, so a first install leaves it stopped until a reboot.
  if ! systemctl is-active --quiet nvidia-persistenced.service; then
    systemctl restart nvidia-persistenced.service ||
      die "nvidia-persistenced could not start, with the card answering: journalctl -u nvidia-persistenced says why."
    echo "nvidia-persistenced keeps the card set up between transcodes."
  fi

  "${TOOLS}/host-packages.sh" "${ROOT}" --sources
  pin="$("${TOOLS}/host-packages.sh" "${ROOT}" --pin "${TOOLKIT}")"
  if [[ "$(dpkg-query -W -f='${Version}' "${TOOLKIT}" 2>/dev/null)" != "${pin}" ]] || ! installed "${TOOLKIT}"; then
    apt-cache show "${TOOLKIT}=${pin}" >/dev/null 2>&1 || { updated=0; apt_update; }
    echo "Installing ${TOOLKIT} ${pin}, ../tools/host-packages.txt's pin"
    apt_install --allow-change-held-packages "${TOOLKIT}=${pin}" ||
      die "apt-get could not install ${TOOLKIT} ${pin}, as it says above."
  fi
  apt-mark hold "${TOOLKIT}" >/dev/null

  systemctl enable --quiet nvidia-cdi-refresh.service nvidia-cdi-refresh.path
  systemctl restart nvidia-cdi-refresh.service ||
    die "nvidia-cdi-refresh could not write the card's spec: journalctl -u nvidia-cdi-refresh says why."
  grep -qx 'nvidia.com/gpu=all' < <(nvidia-ctk cdi list 2>/dev/null) ||
    die "${CDI_SPEC} gives Podman no nvidia.com/gpu=all: journalctl -u nvidia-cdi-refresh says why."
  echo "${CDI_SPEC} gives Podman the card, and nvidia-cdi-refresh writes it again at each boot and driver upgrade."
fi

target="$(compose_with "$(file_for "${want}")")"
[[ "${target}" == "${COMPOSE_FILE:-}" ]] || set_env COMPOSE_FILE "${target}"
