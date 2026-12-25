#!/usr/bin/env bash
# Jellyfin's pinned plugins, besides single sign-on's (jellyfin-sso.sh):
#   Intro Skipper. Finds each episode's intro, recap, preview and credits by
#                   their audio and black frames, and records them as Jellyfin's
#                   own media segments, which its clients then offer to skip
#
#   sudo ./scripts/jellyfin-plugins.sh           install and converge
#   sudo ./scripts/jellyfin-plugins.sh --check   report drift, change nothing
#
# JELLYFIN_INTRO_SKIPPER=false removes it instead. Jellyfin restarts once when
# anything changed. With JELLYFIN_API_KEY set, Jellyfin's own account of the
# plugin is read back: loaded, at the pinned version, and enabled. Anything
# else in Jellyfin's plugins directory, any other plugin among it, fails a
# converge and --check alike, and is left where it is.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=converge
case "${1:-}" in
  --check) mode=check ;;
  '') ;;
  *) echo "usage: $0 [--check]" >&2; exit 2 ;;
esac

# Root even for --check: the plugins live under CONFIG_ROOT, which is 0750.
require_root
load_env "${ROOT}/.env"

# The pin. A new release is a decision: read its changelog, then move the
# version and both hashes together: the archive's, and its assemblies' as
# plugin_assemblies in scripts/lib.sh takes it, which a converge prints when
# it differs. Each build targets one Jellyfin release, INTRO_SKIPPER_ABI, and
# Jellyfin refuses a build for a newer release than its own: validate.sh
# compares it with the Jellyfin image, and check-tags.sh reports only builds
# the pinned Jellyfin can load. Take the target from the assemblies the build
# references as well as its manifest's targetAbi, and keep the later: the
# archive carries no meta.json, and Jellyfin writes its own version as the
# targetAbi of the one it makes, so only those references stop the build
# loading on an older release. 12.0.6.0's manifest said 12.0.0.0 while it
# referenced Jellyfin 12.2.0.0's assemblies. 12.0.8.0's names 12.4.0.0, and
# it references Jellyfin 12.4.0.0's (AGENTS.md section 8).
INTRO_SKIPPER_VERSION=12.0.8.0
INTRO_SKIPPER_SHA256=a898f2e451a5421e02d09efb9c11d7fe3226ea122605260a3c57811ce01963ff
INTRO_SKIPPER_ASSEMBLIES=02e82eadd2c555963db25b0b977da0b055a40c64d8665a4778738795567b0ccc
INTRO_SKIPPER_ABI=12.4.0.0
INTRO_SKIPPER_GUID=c83d86bb-a1e0-4c35-a113-e2101cf4ee6b
INTRO_SKIPPER_URL="https://github.com/intro-skipper/intro-skipper/releases/download/12.0/v${INTRO_SKIPPER_VERSION}/intro-skipper-v${INTRO_SKIPPER_VERSION}.zip"

wanted="${JELLYFIN_INTRO_SKIPPER:-true}"
if [[ "${wanted}" != true && "${wanted}" != false ]]; then
  echo "JELLYFIN_INTRO_SKIPPER must be true or false" >&2
  exit 2
fi
plugins="${CONFIG_ROOT}/jellyfin/data/plugins"
fail=0 restart=0

if [[ "$(pm inspect -f '{{.State.Running}}' media-jellyfin 2>/dev/null)" != true ]]; then
  echo "FAIL  media-jellyfin is not running: make up" >&2
  exit 1
fi

# --- the plugin files -----------------------------------------------------------
if [[ "${wanted}" == true ]]; then
  installed=0
  jellyfin_plugin "${mode}" "${plugins}" "Intro Skipper" "${INTRO_SKIPPER_VERSION}" \
    "${INTRO_SKIPPER_SHA256}" "${INTRO_SKIPPER_URL}" IntroSkipper.dll "${INTRO_SKIPPER_ASSEMBLIES}" || installed=$?
  case "${installed}" in
    0) ;;
    10) restart=1 ;;
    *) fail=1 ;;
  esac
  # Its audio analysis fingerprints with Chromaprint, which Jellyfin's own
  # FFmpeg carries. Without it, every analysis fails at once.
  # The exec can fail with the container counted as running, a paused one
  # say, so its exit is checked before its output is read.
  rc=0
  muxers="$(timeout -k 5 30 podman exec media-jellyfin /usr/lib/jellyfin-ffmpeg/ffmpeg -hide_banner -muxers \
             </dev/null 2>&1)" || rc=$?
  if (( rc != 0 )); then
    echo "FAIL  Jellyfin's FFmpeg could not be asked for its muxers (exit ${rc}${muxers:+: $(tail -n 1 <<<"${muxers}")})"
    fail=1
  elif grep -qw chromaprint <<<"${muxers}"; then
    echo "OK    Jellyfin's FFmpeg has Chromaprint, which Intro Skipper's audio analysis needs"
  else
    echo "FAIL  Jellyfin's FFmpeg lacks Chromaprint, so Intro Skipper's analysis would fail at once"
    fail=1
  fi
else
  mapfile -t present < <(find "${plugins}" -mindepth 1 -maxdepth 1 -type d -name 'Intro Skipper_*' 2>/dev/null)
  if (( ${#present[@]} == 0 )); then
    echo "OK    Intro Skipper is not installed, as JELLYFIN_INTRO_SKIPPER=false declares"
  elif [[ "${mode}" == check ]]; then
    echo "FAIL  Intro Skipper is installed, and JELLYFIN_INTRO_SKIPPER=false: make plugins"
    fail=1
  # As Jellyfin's account, from the plugins directory's parent, as
  # jellyfin_plugin removes a version: that account owns the tree, so the
  # removal can reach nothing it could not already remove.
  elif (cd -- "${plugins%/*}" && setpriv --reuid="${PUID}" --regid="${PGID}" --clear-groups -- \
          find "${plugins##*/}" -mindepth 1 -maxdepth 1 -type d -name 'Intro Skipper_*' -exec rm -rf {} +); then
    echo "SET   removed Intro Skipper, as JELLYFIN_INTRO_SKIPPER=false declares"
    restart=1
  else
    echo "FAIL  Intro Skipper could not be removed from ${plugins} as Jellyfin's account. Nothing else was tried"
    fail=1
  fi
fi

# --- the rest of the plugins directory -------------------------------------------
# Jellyfin takes every directory in it for a plugin and loads every assembly
# in one, at any depth (PluginManager.cs, DiscoverPlugins and TryGetPluginDlls),
# so it may hold only the pins in force, each held to its assemblies: Intro
# Skipper's above, and the SSO plugin's in jellyfin-sso.sh, whose version is
# read from there, while single sign-on is configured. Beside them Jellyfin
# keeps its marker, .jellyfin-plugin, and the plugins' settings in
# configurations, which it would take for a plugin too, given an assembly.
# Anything else is named and left where it is: an administrator's plugin is
# theirs to remove, and a planted one is evidence. Jellyfin's account owns the
# tree, so it is opened from CONFIG_ROOT down by descriptor, and nothing in it
# is followed or opened but a directory.
sso=false
[[ -z "${JELLYFIN_SSO_CLIENT_SECRET:-}" ]] || sso=true
python3 -I - "${CONFIG_ROOT}" "${wanted}" "${INTRO_SKIPPER_VERSION}" "${sso}" "${ROOT}/scripts/jellyfin-sso.sh" \
  <<'PY' || fail=1
import os, re, stat, sys
root, wanted, version, sso, script = sys.argv[1:]
flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_DIRECTORY
pinned, found = {"Intro Skipper_" + version} if wanted == "true" else set(), []
if sso == "true":
    pin = re.search(r"(?m)^SSO_VERSION=(\S+)$", open(script).read())
    if not pin:
        print("FAIL  SSO_VERSION could not be read from %s, so Jellyfin's plugins directory was not judged" % script)
        sys.exit(1)
    pinned.add("SSO Authentication_" + pin.group(1))

def shown(text):
    return text if text.isprintable() else ascii(text)

def kind(name, fd):
    mode = os.lstat(name, dir_fd=fd).st_mode
    if stat.S_ISLNK(mode):
        return "a link to " + shown(os.readlink(name, dir_fd=fd))
    return {stat.S_IFDIR: "a directory", stat.S_IFREG: "a file", stat.S_IFIFO: "a named pipe",
            stat.S_IFSOCK: "a socket"}.get(stat.S_IFMT(mode), "a device")

# Below the top, in configurations, only an assembly or a link counts. An
# Intro Skipper directory while JELLYFIN_INTRO_SKIPPER=false is judged above.
def allowed(top, name, what):
    if top:
        return not what.startswith("a link") and not name.lower().endswith(".dll")
    if what == "a directory":
        return name in pinned or name == "configurations" or wanted != "true" and name.startswith("Intro Skipper_")
    return name == ".jellyfin-plugin" and what == "a file"

here, fd = root.rstrip("/"), os.open(root, os.O_RDONLY | os.O_DIRECTORY)
for part in ("jellyfin", "data", "plugins"):
    try:
        what = kind(part, fd)
        below = os.open(part, flags, dir_fd=fd) if what == "a directory" else None
    except OSError as exc:
        what, below = exc.strerror, None
    if below is None:
        print("FAIL  %s/%s is not a directory to read (%s): nothing in Jellyfin's plugins directory was judged"
              % (here, part, what))
        sys.exit(1)
    os.close(fd)
    fd, here = below, here + "/" + part
todo = [(fd, "")]
while todo:
    fd, top = todo.pop()
    try:
        names = sorted(os.listdir(fd))
    except OSError as exc:
        names = []
        found.append("%s, which could not be listed (%s)" % (top or ".", exc.strerror))
    for name in names:
        path = top + shown(name)
        try:
            what = kind(name, fd)
            if not allowed(top, name, what):
                found.append("%s, %s" % (path, what))
            if what == "a directory" and (top or name == "configurations"):
                todo.append((os.open(name, flags, dir_fd=fd), path + "/"))
        except OSError as exc:
            found.append("%s, which could not be read (%s)" % (path, exc.strerror))
    os.close(fd)
for entry in sorted(found):
    print("FAIL  Jellyfin's plugins directory holds %s" % entry)
if found:
    print("      only %s and configurations, with no assembly or link in it, belong in %s. Nothing was removed"
          " (docs/05-operations.md)" % (", ".join(sorted(pinned) + [".jellyfin-plugin"]), here))
    sys.exit(1)
print("OK    beside the pinned plugins, Jellyfin's plugins directory holds only what Jellyfin keeps there itself")
PY

if (( restart )); then
  echo "      restarting Jellyfin to load the change"
  stack_restart jellyfin >/dev/null
  jellyfin_wait_healthy
fi

# --- what Jellyfin has made of it ------------------------------------------------
# Only once the files are right: until it restarts, Jellyfin goes on running
# whatever it loaded at its last start.
(( fail == 0 )) || exit 1
if [[ -z "${JELLYFIN_API_KEY:-}" ]]; then
  echo "skip  JELLYFIN_API_KEY is empty, so Jellyfin's own account of its plugins was not read"
  exit "${fail}"
fi
api_out="$(API="http://${VM_MEDIA_HOST}:8096" KEY="${JELLYFIN_API_KEY}" WANTED="${wanted}" \
  GUID="${INTRO_SKIPPER_GUID}" VERSION="${INTRO_SKIPPER_VERSION}" ABI="${INTRO_SKIPPER_ABI}" python3 - <<'PY'
import json, os, sys, time, urllib.error, urllib.request

env = os.environ
said = False

# Jellyfin answers 503 for a while after it starts, even once /health passes,
# and this runs straight after restarting it.
def call(path):
    global said
    deadline = time.monotonic() + 120
    while True:
        request = urllib.request.Request(env["API"] + path,
                                         headers={"Authorization": 'MediaBrowser Token="%s"' % env["KEY"]})
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                return json.loads(response.read())
        except urllib.error.HTTPError as exc:
            if exc.code != 503 or time.monotonic() > deadline:
                raise
        except (urllib.error.URLError, ConnectionError):
            if time.monotonic() > deadline:
                raise
        if not said:
            print("      Jellyfin is not answering yet. Waiting up to two minutes for its API", file=sys.stderr)
            said = True
        time.sleep(5)

guid = env["GUID"].replace("-", "").lower()
try:
    found = [p for p in call("/Plugins") if str(p.get("Id", "")).replace("-", "").lower() == guid]
except urllib.error.HTTPError as exc:
    print("FAIL  Jellyfin answered HTTP %d to /Plugins%s"
          % (exc.code, ". JELLYFIN_API_KEY is refused: make jellyfin makes another" if exc.code == 401 else ""))
    sys.exit()
except (urllib.error.URLError, OSError, ValueError) as exc:
    print("FAIL  Jellyfin's API could not be used: %s" % exc)
    sys.exit()

if env["WANTED"] == "false":
    print("FAIL  Jellyfin still lists Intro Skipper %s" % found[0].get("Version") if found
          else "OK    Jellyfin lists no Intro Skipper")
    sys.exit()
if not found:
    print("FAIL  Jellyfin does not list Intro Skipper. Its log says why: sudo ../tools/stack.sh . logs jellyfin")
    sys.exit()
status, version = found[0].get("Status"), found[0].get("Version")
if status == "Active" and version == env["VERSION"]:
    print("OK    Jellyfin runs Intro Skipper %s" % version)
elif status == "Restart":
    print("FAIL  Intro Skipper waits for Jellyfin to restart, after a change in its dashboard:"
          " sudo ../tools/stack.sh . restart jellyfin")
elif status == "Disabled":
    print("FAIL  Intro Skipper is disabled in Jellyfin's dashboard: enable it under Dashboard > Plugins,"
          " or set JELLYFIN_INTRO_SKIPPER=false")
elif status in ("NotSupported", "Malfunctioned"):
    print("FAIL  Jellyfin could not load Intro Skipper %s (%s): this build needs Jellyfin %s, or a later"
          " release in the same line" % (version, status, env["ABI"]))
else:
    print("FAIL  Jellyfin lists Intro Skipper %s as %s, where %s and Active were expected"
          % (version, status, env["VERSION"]))
PY
)"
printf '%s\n' "${api_out}"
[[ "${api_out}" != *FAIL* ]] || fail=1
exit "${fail}"
