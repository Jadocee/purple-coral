#!/usr/bin/env bash
# The admin dashboard's Hardware group: the Pi's temperature over the last day
# and its firmware's account of throttling, written as one file that Homepage
# serves itself and its customapi widgets read
# (config/templates/homepage/services.yaml.tmpl). Run every two minutes by
# gateway-hardware-summary.timer (scripts/schedule.sh).
#
# The Pi tile above the groups shows the temperature now, which Homepage reads
# itself from /sys/class/thermal. Homepage keeps no history and cannot ask the
# firmware, so this does. At each run it samples the hottest thermal zone, the
# one ../tools/host-health.sh holds to HEALTH_TEMP_C, and keeps a day of
# samples in STATE, of which the tile shows the highest and the lowest, each
# with its time. Then vcgencmd get_throttled, whose low bits are the firmware's
# states now and whose high bits are the same states since boot. A spike
# between two runs escapes the samples but not the firmware, whose flags keep
# any limit it reached. The samples are in /run, so a reboot starts them
# afresh, as it does the flags.
#
#   hardware-summary.sh          write the summary from the sensors as they are
#                                now
#   hardware-summary.sh --seed   write a placeholder where there is no summary
#                                yet. Homepage serves only the files its public
#                                directory held when it started, and answers
#                                404 for one written later, so host-prep.sh
#                                makes sure the file is there first
#
# The file is replaced by a rename, never rewritten in place, so Homepage
# serves either the old summary or the new one, never half of one. A sensor or
# a firmware that cannot be read shows as not read, and the rest is written
# all the same: the dashboard is a view, and heat and throttling are
# gateway-health.timer's to raise.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"

MODE=summary
case "${1:-}" in
  "") ;;
  --seed) MODE=seed ;;
  *) echo "Usage: $0 [--seed]" >&2; exit 1 ;;
esac

VOLUME=gw_dashboard_hardware
OUT="$(volume_path "${VOLUME}" 2>/dev/null)" ||
  { echo "Volume ${VOLUME} does not exist: run scripts/host-prep.sh first." >&2; exit 1; }
FILE="${OUT}/hardware.json"
STATE=/run/gateway-hardware/samples
# Homepage reads the directory as nobody.
chmod 0755 "${OUT}"

SUMMARY_PY="$(cat <<'PY'
import datetime, glob, json, math, os, sys

mode, path = sys.argv[1], sys.argv[2]
now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
DASH = "\u2013"
DAY = 86400
# get_throttled's states, each a bit now and the same bit 16 places up since
# boot, in the order and words of Raspberry Pi's vcgencmd documentation.
FLAGS = (("undervoltage", 0), ("capped", 1), ("throttled", 2), ("soft_limit", 3))
doc = {"generated": now.isoformat().replace("+00:00", "Z")}

if mode == "seed":
    doc.update(dict.fromkeys(("high", "low", "alert") + tuple(k for k, _ in FLAGS), DASH))
else:
    state, limit, reported = sys.argv[3:6]
    stamp = int(now.timestamp())
    hottest = None
    for zone in glob.glob("/sys/class/thermal/thermal_zone*/temp"):
        try:
            reading = int(open(zone).read().strip())
        except (OSError, ValueError):
            continue
        hottest = reading if hottest is None else max(hottest, reading)
    samples = []
    try:
        for line in open(state):
            fields = line.split()
            if len(fields) == 2 and fields[0].isdigit() and fields[1].lstrip("-").isdigit():
                samples.append((int(fields[0]), int(fields[1])))
    except OSError:
        pass
    if hottest is not None:
        samples.append((stamp, hottest))
    # A clock set back at boot, before NTP, would date a sample in the future.
    samples = [s for s in samples if stamp - DAY < s[0] <= stamp]
    tmp = state + ".tmp"
    with open(tmp, "w") as f:
        f.writelines("%d %d\n" % s for s in samples)
    os.replace(tmp, state)

    # Rounded half up to a tenth, as Homepage's Pi tile rounds the same
    # reading, where Python's own rounding would take half to even.
    def at(sample):
        when = datetime.datetime.fromtimestamp(sample[0])
        text = "%.1f\u00b0C at %s" % (math.floor(sample[1] / 100 + 0.5) / 10, when.strftime("%H:%M"))
        return text if when.date() == datetime.datetime.fromtimestamp(stamp).date() else text + " yesterday"

    # Of samples equally high, or equally low, the latest.
    doc["high"] = at(max(samples, key=lambda s: (s[1], s[0]))) if samples else "Not read"
    doc["low"] = at(min(samples, key=lambda s: (s[1], -s[0]))) if samples else "Not read"
    doc["alert"] = "%s\u00b0C" % limit if limit else DASH
    try:
        flags = int(reported.split("=", 1)[1], 16) if reported.startswith("throttled=") else None
    except ValueError:
        flags = None
    for key, bit in FLAGS:
        if flags is None:
            doc[key] = "Not read"
        else:
            doc[key] = "Now" if (flags >> bit) & 1 else "Since boot" if (flags >> (bit + 16)) & 1 else "No"

tmp = os.path.join(os.path.dirname(path), ".hardware.json.tmp")
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=False, indent=1)
    f.write("\n")
os.chmod(tmp, 0o644)
os.replace(tmp, path)
PY
)"

if [[ "${MODE}" == seed ]]; then
  [[ -s "${FILE}" ]] || python3 -I -c "${SUMMARY_PY}" seed "${FILE}"
  exit 0
fi

install -d -m 0700 "${STATE%/*}"
# HEALTH_TEMP_C as tools/host-health.sh reads it, whose alert this shows.
limit="${HEALTH_TEMP_C:-80}"
[[ "${limit}" =~ ^[0-9]{1,3}$ ]] || limit=""
# Bounded, as everything a timer runs here is, and fed no terminal.
reported=""
if command -v vcgencmd >/dev/null; then
  reported="$(timeout 10 vcgencmd get_throttled </dev/null 2>/dev/null)" || reported=""
fi
python3 -I -c "${SUMMARY_PY}" summary "${FILE}" "${STATE}" "${limit}" "${reported}"
