#!/usr/bin/env bash
# Jellyfin's transcoding on the NVIDIA card passed through to this VM
# (docs/01-proxmox.md, section 3), reached through the NVIDIA Container Toolkit
# and compose.gpu-nvidia.yaml:
#   the card   - seen inside media-jellyfin, and every codec JELLYFIN_HW_DECODE
#                and JELLYFIN_HW_ENCODE name proven on it by Jellyfin's own
#                ffmpeg, as Jellyfin's account. With hevc-10bit, HDR tone
#                mapping too. VC-1 alone is taken on trust: FFmpeg cannot make
#                a sample of it
#   Jellyfin   - hardware acceleration set to NVENC, with exactly those codecs,
#                and trickplay's images decoded on the card from key frames
#                alone (docs/decisions.md, Trickplay on the card)
#
#   ./scripts/jellyfin-transcode.sh           prove, then converge
#   ./scripts/jellyfin-transcode.sh --check   prove and compare, change nothing
#
# Nothing is set until the card has done all of it. A codec Jellyfin is told
# the card decodes, and it cannot, fails every stream in that codec instead of
# falling back to the CPU. Without compose.gpu-nvidia.yaml in COMPOSE_FILE this
# does nothing and says so. With JELLYFIN_API_KEY empty it proves the card and
# leaves Jellyfin as it is. Root: the stack is root's Podman.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=converge
case "${1:-}" in
  --check) mode=check ;;
  '') ;;
  *) echo "usage: $0 [--check]" >&2; exit 2 ;;
esac
require_root
load_env "${ROOT}/.env"

say() { printf '%-5s %s\n' "$1" "$2"; }

if [[ "${COMPOSE_FILE:-}" != *compose.gpu-nvidia.yaml* ]]; then
  # One that was here before the card went would fail every transcode.
  API="http://${VM_MEDIA_HOST}:8096" KEY="${JELLYFIN_API_KEY:-}" MODE="${mode}" python3 -I - <<'PY'
import json, os, sys, urllib.request
if not os.environ["KEY"]:
    sys.exit(print("skip  COMPOSE_FILE names no NVIDIA card, so Jellyfin's transcoding is left as it is"))
def call(body=None):
    request = urllib.request.Request(os.environ["API"] + "/System/Configuration/encoding",
                                     None if body is None else json.dumps(body).encode(),
                                     {"Authorization": 'MediaBrowser Token="%s"' % os.environ["KEY"],
                                      "Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=30) as answer:
        return answer.read()
try:
    have = json.loads(call())
    if str(have.get("HardwareAccelerationType")).lower() != "nvenc":
        print("OK    COMPOSE_FILE names no NVIDIA card, and Jellyfin asks for none")
    elif os.environ["MODE"] == "check":
        sys.exit("FAIL  Jellyfin transcodes on an NVIDIA card COMPOSE_FILE does not name, so every transcode fails:"
                 " make transcode")
    else:
        call(dict(have, HardwareAccelerationType="none"))
        print("SET   Jellyfin transcodes on the CPU, as COMPOSE_FILE names no NVIDIA card")
except (OSError, ValueError) as err:
    sys.exit("FAIL  Jellyfin's transcoding could not be read or set: %s" % err)
PY
  exit
fi
for var in JELLYFIN_HW_DECODE JELLYFIN_HW_ENCODE; do
  [[ -v "${var}" ]] || { say FAIL "${var} is missing from .env: .env.example has a GTX 1070 Ti's list" >&2; exit 1; }
done
if [[ "$(pm inspect -f '{{.State.Running}}' media-jellyfin 2>/dev/null)" != true ]]; then
  say FAIL "media-jellyfin is not running: make up" >&2
  exit 1
fi

decode="${JELLYFIN_HW_DECODE//,/ }"
encode="${JELLYFIN_HW_ENCODE//,/ }"

# Run inside the container, as Jellyfin's transcodes run. A decode passes only
# if its frames reach scale_cuda in GPU memory: ffmpeg falls back to the CPU
# when NVDEC refuses a stream, and scale_cuda cannot take the frames it makes.
# AV1 names FFmpeg's own decoder, as Jellyfin does: the default, dav1d, never
# uses the card. The last test is Jellyfin's HDR path whole: NVDEC, tone
# mapping in CUDA, NVENC. DONE is the proof it ran to the end.
PROBE_SH="$(cat <<'SH'
set -u
ff=/usr/lib/jellyfin-ffmpeg/ffmpeg
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
clip="-f lavfi -i testsrc2=size=320x240:rate=25:duration=1"
x265="-x265-params log-level=none"
why() {
  [ "${1:-}" = 124 ] && { echo "it took over a minute"; return; }
  first="$(grep -v '^Svt\[' "${work}/err" | grep -m 1 . | sed 's/ @ 0x[0-9a-f]*\]/]/g' | cut -c1-160)"
  case "${first}" in
    *"Impossible to convert between the formats"*) echo "the card refused it, and FFmpeg decoded it on the CPU instead" ;;
    '') echo "it failed without a message" ;;
    *) echo "${first}" ;;
  esac
}

if ! command -v nvidia-smi >/dev/null 2>&1; then
  echo "NOGPU=nvidia-smi is not in the container, so the toolkit did not give it the card"
  exit 0
fi
if ! gpu="$(nvidia-smi --query-gpu=name,driver_version,compute_cap --format=csv,noheader 2>&1)"; then
  echo "NOGPU=$(printf '%s\n' "${gpu}" | head -n 1)"
  exit 0
fi
echo "GPU=$(printf '%s\n' "${gpu}" | head -n 1)"

for codec in ${ENCODE}; do
  if timeout 60 "${ff}" -hide_banner -v error ${clip} -c:v "${codec}_nvenc" -f null - 2>"${work}/err"; then
    echo "ENCODE_OK=${codec}"
  else
    echo "ENCODE_FAIL=${codec} $(why "$?")"
  fi
done

for codec in ${DECODE}; do
  dec=""
  case "${codec}" in
    h264)            make="-c:v libx264 -pix_fmt yuv420p" file=h264.mkv ;;
    hevc)            make="-c:v libx265 -pix_fmt yuv420p ${x265}" file=hevc.mkv ;;
    hevc-10bit)      make="-c:v libx265 -pix_fmt yuv420p10le -profile:v main10 ${x265}" file=hevc10.mkv ;;
    hevc-rext)       make="-c:v libx265 -pix_fmt yuv444p10le -profile:v main444-10 ${x265}" file=rext.mkv ;;
    hevc-rext-12bit) make="-c:v libx265 -pix_fmt yuv444p12le -profile:v main444-12 ${x265}" file=rext12.mkv ;;
    mpeg2video)      make="-c:v mpeg2video -pix_fmt yuv420p" file=mpeg2.ts ;;
    mpeg4)           make="-c:v mpeg4 -pix_fmt yuv420p" file=mpeg4.avi ;;
    vp8)             make="-c:v libvpx -pix_fmt yuv420p" file=vp8.webm ;;
    vp9)             make="-c:v libvpx-vp9 -pix_fmt yuv420p" file=vp9.webm ;;
    vp9-10bit)       make="-c:v libvpx-vp9 -pix_fmt yuv420p10le -profile:v 2" file=vp910.webm ;;
    av1)             make="-c:v libsvtav1 -pix_fmt yuv420p" file=av1.mkv dec="-c:v av1" ;;
    vc1)             echo "DECODE_UNTESTED=vc1 FFmpeg has no VC-1 encoder to make a sample with"; continue ;;
    *)               echo "UNKNOWN=${codec}"; continue ;;
  esac
  if ! timeout 60 "${ff}" -hide_banner -v error ${clip} ${make} "${work}/${file}" 2>"${work}/err"; then
    echo "DECODE_UNTESTED=${codec} no sample could be made: $(why)"
    continue
  fi
  if timeout 60 "${ff}" -hide_banner -v error -hwaccel cuda -hwaccel_output_format cuda ${dec} -i "${work}/${file}" \
       -vf scale_cuda=160:120 -f null - 2>"${work}/err"; then
    echo "DECODE_OK=${codec}"
  else
    echo "DECODE_FAIL=${codec} $(why "$?")"
  fi
done

case " ${DECODE} " in
  *" hevc-10bit "*)
    if timeout 60 "${ff}" -hide_banner -v error ${clip} -c:v libx265 -pix_fmt yuv420p10le -profile:v main10 ${x265} \
         -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc "${work}/hdr.mkv" 2>"${work}/err" &&
       timeout 60 "${ff}" -hide_banner -v error -hwaccel cuda -hwaccel_output_format cuda -i "${work}/hdr.mkv" \
         -vf "tonemap_cuda=format=nv12:p=bt709:t=bt709:m=bt709:tonemap=bt2390:peak=100:desat=0" \
         -c:v h264_nvenc -f null - 2>"${work}/err"; then
      echo "TONEMAP_OK="
    else
      echo "TONEMAP_FAIL=$(why "$?")"
    fi ;;
  *) echo "TONEMAP_OFF=" ;;
esac
echo "DONE="
SH
)"

rc=0
# In the foreground, as Ctrl-C would not reach the probe otherwise.
probe="$(timeout --foreground -k 10 900 podman exec -u "${PUID}:${PGID}" -e DECODE="${decode}" -e ENCODE="${encode}" \
          media-jellyfin sh -c "${PROBE_SH}" </dev/null 2>&1)" || rc=$?
gpu="$(sed -n 's/^GPU=//p' <<<"${probe}")"
if [[ -z "${gpu}" ]]; then
  why="$(sed -n 's/^NOGPU=//p' <<<"${probe}")"
  why="${why:-$(tail -n 1 <<<"${probe}")}"
  (( rc == 124 || rc == 137 )) && why="${why:-it did not answer within fifteen minutes}"
  say FAIL "media-jellyfin cannot use an NVIDIA card: ${why:-the probe printed nothing (exit ${rc})} (docs/01-proxmox.md, section 3)"
  exit 1
fi
if ! grep -qx 'DONE=' <<<"${probe}"; then
  say FAIL "the card's tests stopped part-way (exit ${rc}, last: $(tail -n 1 <<<"${probe}")), so Jellyfin was left as it was"
  exit 1
fi
say OK "the card is ${gpu%%,*}, on driver $(cut -d, -f2 <<<"${gpu}" | tr -d ' ')"
failed=0 untried=0
while IFS= read -r line; do
  rest="${line#*=}"
  case "${line}" in
    ENCODE_OK=*)       say OK "NVENC encodes ${rest}" ;;
    ENCODE_FAIL=*)     say FAIL "NVENC cannot encode ${rest%% *}: ${rest#* }"; failed=1 ;;
    DECODE_OK=*)       say OK "NVDEC decodes ${rest} into GPU memory" ;;
    DECODE_FAIL=*)     say FAIL "NVDEC cannot decode ${rest%% *}: ${rest#* }"; failed=1 ;;
    DECODE_UNTESTED=vc1\ *) say note "${rest%% *} decoding is taken on trust: ${rest#* }" ;;
    DECODE_UNTESTED=*) say FAIL "NVDEC was not tried on ${rest%% *}: ${rest#* }"; failed=1 untried=1 ;;
    UNKNOWN=*)         say FAIL "JELLYFIN_HW_DECODE names ${rest}, which is not a codec this knows"; failed=1 ;;
    TONEMAP_OK=*)      say OK "HDR10 is decoded, tone-mapped and encoded on the card" ;;
    TONEMAP_FAIL=*)    say FAIL "HDR tone mapping on the card failed: ${rest}"; failed=1 ;;
    TONEMAP_OFF=*)     say note "HDR is not tone-mapped: that needs hevc-10bit in JELLYFIN_HW_DECODE" ;;
  esac
done <<<"${probe}"
if (( failed )); then
  if (( untried )); then
    say FAIL "Jellyfin was left as it was: run make transcode again, or take out of JELLYFIN_HW_DECODE or JELLYFIN_HW_ENCODE what the card cannot do or FFmpeg cannot make a sample of"
  else
    say FAIL "Jellyfin was left as it was: take what the card cannot do out of JELLYFIN_HW_DECODE or JELLYFIN_HW_ENCODE"
  fi
  exit 1
fi
if [[ -z "${JELLYFIN_API_KEY:-}" ]]; then
  say skip "Jellyfin's transcoding is not set: JELLYFIN_API_KEY is empty: make jellyfin makes it, then make transcode"
  exit 0
fi

api_out="$(API="http://${VM_MEDIA_HOST}:8096" KEY="${JELLYFIN_API_KEY}" MODE="${mode}" \
  DECODE="${decode}" ENCODE="${encode}" python3 - <<'PY'
import json, os, sys, time, urllib.error, urllib.request

env = os.environ
decode, encode = env["DECODE"].split(), env["ENCODE"].split()
said = False

# Jellyfin answers 503 for a while after it starts, even once /health passes,
# and this runs straight after the steps that start or restart it.
def call(method, path, body=None):
    global said
    deadline = time.monotonic() + 120
    while True:
        request = urllib.request.Request(
            env["API"] + path, method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={"Authorization": 'MediaBrowser Token="%s"' % env["KEY"],
                     "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                raw = response.read()
            return json.loads(raw) if raw.strip() else None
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

# What .env declares, in Jellyfin's own names. The 10-bit and range-extension
# switches widen a codec Jellyfin already decodes on the card.
want = {
    "HardwareAccelerationType": "nvenc",
    "HardwareDecodingCodecs": sorted(c for c in decode
                                     if c in ("h264", "hevc", "mpeg2video", "mpeg4", "vc1", "vp8", "vp9", "av1")),
    "EnableDecodingColorDepth10Hevc": "hevc-10bit" in decode,
    "EnableDecodingColorDepth10Vp9": "vp9-10bit" in decode,
    "EnableDecodingColorDepth10HevcRext": "hevc-rext" in decode,
    "EnableDecodingColorDepth12HevcRext": "hevc-rext-12bit" in decode,
    "EnableEnhancedNvdecDecoder": True,
    "EnableHardwareEncoding": True,
    "AllowHevcEncoding": "hevc" in encode,
    "AllowAv1Encoding": "av1" in encode,
    "EnableTonemapping": "hevc-10bit" in decode,
}
# Trickplay's scrubbing previews, for a library with them on.
trickplay = {"EnableHwAcceleration": True, "EnableKeyFrameOnlyExtraction": True}
norm = lambda v: sorted(v) if isinstance(v, list) else v
differs = lambda have: sorted(k for k, v in want.items() if norm(have.get(k)) != v)
trick_differs = lambda server: sorted(k for k, v in trickplay.items()
                                      if (server.get("TrickplayOptions") or {}).get(k) is not v)
try:
    have = call("GET", "/System/Configuration/encoding") or {}
    wrong = differs(have)
    encoding_ok = True
    if not wrong:
        print("OK    Jellyfin transcodes on the card: decoding %s, encoding %s%s"
              % (", ".join(decode) or "nothing", ", ".join(encode),
                 ", tone mapping HDR" if want["EnableTonemapping"] else ""))
    elif env["MODE"] == "check":
        print("FAIL  Jellyfin's transcoding differs from .env in: %s. Make transcode" % ", ".join(wrong))
    else:
        have.update(want)
        call("POST", "/System/Configuration/encoding", have)
        kept = differs(call("GET", "/System/Configuration/encoding") or {})
        if kept:
            print("FAIL  Jellyfin did not keep: %s" % ", ".join(kept))
            encoding_ok = False
        else:
            print("SET   Jellyfin's transcoding to NVENC (%s)" % ", ".join(wrong))
    server = call("GET", "/System/Configuration") or {}
    wrong = trick_differs(server)
    if not wrong:
        print("OK    Jellyfin's trickplay decodes on the card, from key frames alone")
    elif env["MODE"] == "check":
        print("FAIL  Jellyfin's trickplay differs in: %s. Make transcode" % ", ".join(wrong))
    elif encoding_ok:
        server["TrickplayOptions"] = {**(server.get("TrickplayOptions") or {}), **trickplay}
        call("POST", "/System/Configuration", server)
        kept = trick_differs(call("GET", "/System/Configuration") or {})
        if kept:
            print("FAIL  Jellyfin did not keep trickplay's %s" % ", ".join(kept))
        else:
            print("SET   Jellyfin's trickplay to decode on the card, from key frames alone (%s)" % ", ".join(wrong))
except urllib.error.HTTPError as exc:
    hint = {401: ". JELLYFIN_API_KEY is refused: make jellyfin makes another",
            503: ". Jellyfin is still starting: run this again once make ps shows it healthy"}
    print("FAIL  Jellyfin answered HTTP %d to %s%s" % (exc.code, exc.url.replace(env["API"], ""), hint.get(exc.code, "")))
except (urllib.error.URLError, OSError, ValueError) as exc:
    print("FAIL  Jellyfin's API could not be used: %s" % exc)
PY
)"
printf '%s\n' "${api_out}"
[[ "${api_out}" != *FAIL* ]]
