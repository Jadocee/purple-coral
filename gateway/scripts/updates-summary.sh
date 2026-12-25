#!/usr/bin/env bash
# The admin dashboard's Updates group: which pins have a newer release at least
# three days old, in this checkout and in the VMs' checkouts beside it, written
# as one file that Homepage serves itself and its customapi widgets read
# (config/templates/homepage/services.yaml.tmpl). Run every six hours by
# gateway-updates-summary.timer (scripts/schedule.sh).
#
# Each directory's own check-tags.sh decides, as check-tags.sh --json
# --min-age 3, so each keeps its own holds. A release counts from its
# registry's date: one younger than three days is left off the dashboard until
# it is that old, which a release withdrawn or replaced in its first days never
# is, and one that cannot be dated is listed as not checked, never as an update.
# make check-tags still shows every release at once. Of the one document each
# prints, this reads min_age_days, which must be the three asked for, and each
# pin's name, status (update, waiting, current, held, rebuilt or unverified),
# pin, candidate and major. A pin rebuilt under its tag, its tag naming another
# image than its digest, is no release: it is counted in one row of its own,
# for the weekly digest refresh to take, and in no figure.
#
# Each check runs as the user who owns its checkout, the code being theirs, with
# no supplementary group, so none that reaches the stack, and none of this
# environment: what it reads from the registries is parsed with no more than
# that user's rights, and root alone writes what it reports.
#
#   updates-summary.sh          write the summary from the registries as they are now
#   updates-summary.sh --seed   write a placeholder where there is no summary
#                               yet. Homepage serves only the files its public
#                               directory held when it started, and answers
#                               404 for one written later, so host-prep.sh
#                               makes sure the file is there first
#
# A VM whose address .env leaves empty is not set up yet (docs/08-proxmox.md
# §13): its directory is not checked and its pins are in no figure, so the
# totals are this Pi's and the VMs' it fronts.
#
# The Host packages tile: each of Debian's floors in ../tools/host-packages.txt
# that the archive has a newer build of, on both architectures the hosts run,
# from the estate's own python3 tools/estate.py floors --json, as the
# checkout's owner too. Its indexes are kept in /var/cache/gateway-floors,
# that user's, and asked again only whether they changed, so the main suite's
# 10 MB each is fetched again at a point release alone. A floor listed there
# is one tools/estate.py floors --write raises, and make reload on each host
# then installs. Once Debian's stable release is no longer the hosts', the
# tile's first row names it.
#
# Renovate's tiles, while .env names its VM: its weekly run and what it
# proposes, from the VM's scripts/status.sh, read over SSH as renovate-status
# with RENOVATE_STATUS_KEY, trusting no host key but RENOVATE_HOST_KEY. That
# account runs status.sh and nothing else, whatever is asked of it. Its
# answer is the VM's, read as untrusted: only the fields known here, of the
# types expected, cut to a tile's width, and a VM that does not answer shows
# as not reached, with why (docs/04-services.md, "Renovate on the
# dashboard"). A checkout that is missing, or
# whose check fails, shows as not checked, with why, and the rest are written
# all the same. The file is replaced by a rename,
# never rewritten in place, so Homepage serves either the old summary or the
# new one, never half of one.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root

MODE=summary
case "${1:-}" in
  "") ;;
  --seed) MODE=seed ;;
  *) echo "Usage: $0 [--seed]" >&2; exit 1 ;;
esac

MIN_AGE=3
VOLUME=gw_dashboard_updates
OUT="$(volume_path "${VOLUME}" 2>/dev/null)" ||
  { echo "Volume ${VOLUME} does not exist: run scripts/host-prep.sh first." >&2; exit 1; }
FILE="${OUT}/updates.json"
# Homepage reads the directory as nobody.
chmod 0755 "${OUT}"

SUMMARY_PY="$(cat <<'PY'
import datetime, json, os, re, sys

mode, path, min_age = sys.argv[1], sys.argv[2], int(sys.argv[3])
now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
DASH = "\u2013"
HOSTS = ("gateway", "media", "apps", "personal")
# Rows a tile shows, five to a row at 1280 pixels: past it, the last says how
# many more make check-tags lists.
ROWS, WIDTH = 6, 30


def iso(t):
    return t.isoformat().replace("+00:00", "Z")


def shown(pin, cand):
    """The candidate without a suffix it shares with the pin, such as
    -slim-rootless or -alpine, which the update leaves as it is."""
    same = 0
    while same < min(len(pin), len(cand)) and pin[-1 - same] == cand[-1 - same]:
        same += 1
    tail = cand[len(cand) - same:]
    cut = tail.find("-")
    if cut >= 0 and len(tail) - cut > 1 and not any(c.isdigit() for c in tail[cut:]):
        return cand[:len(cand) - len(tail) + cut]
    return cand


def row(name, label, mark=""):
    """A row cut with its label to one line of a tile, keeping its mark."""
    room = WIDTH - len(label) - len(mark)
    if len(name) > room:
        name = name[:max(room - 1, 4)].rstrip() + "\u2026"
    return {"name": name + mark, "label": label}


def read(host, work):
    """The pins one check reported, or why there are none, short for its tile
    and in full for the journal."""
    def text(suffix):
        try:
            return open(os.path.join(work, host + suffix), encoding="utf-8", errors="replace").read().strip()
        except OSError:
            return ""
    if text(".why"):
        return None, text(".why"), text(".why")
    rc, out = text(".rc"), text(".json")
    if rc == "124":
        return None, "timed out", "check-tags.sh ran past ten minutes"
    try:
        doc = json.loads(out)
        pins = doc["pins"]
        if not isinstance(pins, list):
            raise ValueError
    except (ValueError, KeyError, TypeError):
        err = (text(".err").splitlines() or ["exit status " + (rc or "unknown")])[-1]
        return None, "check failed", "check-tags.sh failed: " + err[:200]
    if doc.get("min_age_days") != min_age:
        return None, "no --min-age option", "its check-tags.sh reports min_age_days %r" % doc.get("min_age_days")
    return [p for p in pins if isinstance(p, dict)], "", ""


RENOVATE_FIELDS = ("renovate_state", "renovate_ended", "renovate_next", "renovate_open", "renovate_awaiting")


def newer(name, floor, build):
    """A floor the archive has passed, its build cut, at a separator, to what
    differs from the floor where the tile has no room for all of it."""
    label = build.split(":", 1)[-1]
    if len(name) + len(label) > WIDTH:
        base = floor.split(":", 1)[-1]
        same = 0
        while same < min(len(base), len(label)) and base[same] == label[same]:
            same += 1
        cut = max(label.rfind(c, 0, same) for c in "-+~.")
        if cut > 0:
            label = "\u2026" + label[cut:]
    return row(name, label)


def floors(work):
    """The Host packages tile's rows, and whether the check ran."""
    def text(suffix):
        try:
            return open(os.path.join(work, "floors" + suffix), encoding="utf-8", errors="replace").read().strip()
        except OSError:
            return ""
    if text(".why"):
        return [row("Not checked", text(".why"))], False
    rc = text(".rc")
    try:
        doc = json.loads(text(".json"))
        if not isinstance(doc, dict) or doc.get("version") != 1:
            raise ValueError
    except ValueError:
        err = (text(".err").splitlines() or ["exit status " + (rc or "unknown")])[-1]
        print("floors: not checked, %s" % ("estate.py ran past ten minutes" if rc == "124" else err[:200]),
              file=sys.stderr)
        return [row("Not checked", "timed out" if rc == "124" else "check failed")], False
    if doc.get("error"):
        print("floors: %s" % str(doc["error"])[:200], file=sys.stderr)
        return [row("Not checked", "archive not read")], False
    rows = [row(str(a.get("package") or "?"), "above the archive") for a in doc.get("above") or []
            if isinstance(a, dict)]
    rows += [newer(str(b.get("package") or "?"), str(b.get("floor") or ""), str(b.get("archive") or "?"))
             for b in doc.get("behind") or [] if isinstance(b, dict)]
    count = doc.get("floors") if isinstance(doc.get("floors"), int) else 0
    rows = rows or [row("At Debian's newest", "%d floors" % count)]
    stable, release = doc.get("stable"), str(doc.get("release") or "")
    if isinstance(stable, dict) and release and stable.get("codename") not in (None, release):
        rows.insert(0, row("Debian %s" % str(stable.get("version") or "?").split(".")[0], "now stable"))
    if len(rows) > ROWS:
        rows = rows[:ROWS - 1] + [row("and %d more" % (len(rows) - ROWS + 1), "estate.py floors")]
    return rows, True


def when(raw):
    """A time the VM gave, in this host's zone, short for a tile. A dash for
    none or for anything that is not one."""
    try:
        t = datetime.datetime.fromisoformat(str(raw).replace("Z", "+00:00"))
        if t.tzinfo is None:
            raise ValueError
    except ValueError:
        return DASH
    return t.astimezone().strftime("%a %d %b, %H:%M")


def renovate(work):
    """Renovate's two tiles, from the VM's answer or why there is none."""
    def text(suffix):
        try:
            return open(os.path.join(work, "renovate" + suffix), encoding="utf-8", errors="replace").read().strip()
        except OSError:
            return ""
    blank = {k: DASH for k in RENOVATE_FIELDS}
    rc = text(".rc")
    if rc != "0":
        err = (text(".err").splitlines() or ["exit status " + (rc or "unknown")])[-1]
        low = " ".join(text(".err").lower().split())
        if rc == "124":
            why = "timed out"
        elif "host key verification failed" in low or "identification has changed" in low:
            why = "host key differs"
        elif "permission denied" in low:
            why = "refused the key"
        else:
            why = "not reached"
        print("renovate: %s, %s" % (why, err[:200]), file=sys.stderr)
        return dict(blank, renovate_state=why.capitalize()), [row("Not read", why)]
    try:
        doc = json.loads(text(".json"))
        if not isinstance(doc, dict) or doc.get("version") != 1:
            raise ValueError
        run, props = doc.get("run") or {}, doc.get("proposals") or {}
        if not isinstance(run, dict) or not isinstance(props, dict):
            raise ValueError
    except ValueError:
        print("renovate: its answer is not status.sh's document, version 1", file=sys.stderr)
        return dict(blank, renovate_state="Unreadable"), [row("Not read", "its answer")]
    state = run.get("state") if run.get("state") in ("never", "running", "succeeded", "failed") else "unknown"
    count = lambda v: "{:,}".format(v) if isinstance(v, int) and not isinstance(v, bool) and 0 <= v < 10 ** 6 else DASH
    fields = {"renovate_state": state.capitalize(), "renovate_ended": when(run.get("ended") or run.get("started")),
              "renovate_next": when(doc.get("next")), "renovate_open": count(props.get("open")),
              "renovate_awaiting": count(props.get("awaiting"))}
    if props.get("error"):
        error = str(props["error"])
        print("renovate: its last refresh failed: %s" % error[:200], file=sys.stderr)
        code = re.match(r"GitHub answered (\d{3})", error)
        why = ("GitHub said %s" % code.group(1)) if code else "no token" if "TOKEN is empty" in error else "on the VM"
        return fields, [row("Not refreshed", why)]
    rows = []
    for p in props.get("pulls") or []:
        if isinstance(p, dict) and isinstance(p.get("number"), int):
            # Its Conventional Commits type and Renovate's verb say nothing a
            # tile has room for: "build(deps): move traefik to v3.7.20" is
            # shown as "traefik to v3.7.20".
            title = " ".join(str(p.get("title") or "untitled").split())
            title = re.sub(r"^[a-z]+(\([^)]*\))?!?:\s*(move\s+)?", "", title) or title
            rows.append(row(title, "#%d" % p["number"]))
    if len(rows) > ROWS:
        rows = rows[:ROWS - 1] + [row("and %d more" % (len(rows) - ROWS + 1), "on GitHub")]
    return fields, rows or [row("Nothing proposed", "refreshed " + when(props.get("refreshed")))]


if mode == "seed":
    doc = {"generated": iso(now), "available": DASH, "major": DASH, "unchecked": DASH}
    doc.update({h: [{"name": "Not checked yet", "label": ""}] for h in HOSTS})
    doc.update({k: DASH for k in RENOVATE_FIELDS}, renovate=[{"name": "Not read yet", "label": ""}])
    doc["floors"] = [{"name": "Not checked yet", "label": ""}]
else:
    work, fronted, watched = sys.argv[4], set(sys.argv[5].split()), sys.argv[6] == "1"
    doc = {"generated": iso(now)}
    available = major = unchecked = waiting = 0
    for host in HOSTS:
        if host not in fronted:
            doc[host] = [row("No VM yet", "not set")]
            continue
        pins, why, detail = read(host, work)
        if pins is None:
            unchecked += 1
            doc[host] = [row("Not checked", why)]
            print("%s: not checked, %s" % (host, detail), file=sys.stderr)
            continue
        rows, later, rebuilt = [], [], 0
        for p in pins:
            name, status = str(p.get("name") or "unnamed"), p.get("status")
            if status == "update":
                available += 1
                major += bool(p.get("major"))
                label = shown(str(p.get("pin") or ""), str(p.get("candidate") or "?"))
                rows.append(row(name, label, " (major)" if p.get("major") else ""))
            elif status == "unverified":
                unchecked += 1
                later.append(row(name, "not checked"))
            elif status == "waiting":
                waiting += 1
            elif status == "rebuilt":
                rebuilt += 1
        if rebuilt:
            later.append(row("Rebuilt under their tags" if rebuilt > 1 else "Rebuilt under its tag",
                             "%d pin%s" % (rebuilt, "s" if rebuilt > 1 else "")))
        rows += later
        if len(rows) > ROWS:
            rows = rows[:ROWS - 1] + [row("and %d more" % (len(rows) - ROWS + 1), "make check-tags")]
        doc[host] = rows or [row("Up to date", "%d pins" % len(pins))]
    doc["floors"], checked = floors(work)
    unchecked += not checked
    doc.update({"available": "{:,}".format(available), "major": "{:,}".format(major),
                "unchecked": "{:,}".format(unchecked)})
    fields, rows = renovate(work) if watched else ({k: DASH for k in RENOVATE_FIELDS}, [row("No VM yet", "not set")])
    doc.update(fields, renovate=rows)
    print("%d update(s), %d of them major. Not shown: %d newer release(s) under %d days. Not checked: %d"
          % (available, major, waiting, min_age, unchecked))

tmp = os.path.join(os.path.dirname(path), ".updates.json.tmp")
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=False, indent=1)
    f.write("\n")
os.chmod(tmp, 0o644)
os.replace(tmp, path)
PY
)"

if [[ "${MODE}" == seed ]]; then
  [[ -s "${FILE}" ]] || python3 -I -c "${SUMMARY_PY}" seed "${FILE}" "${MIN_AGE}"
  exit 0
fi

command -v setpriv >/dev/null ||
  { echo "setpriv is required, from util-linux: apt install util-linux" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# One check, as the checkout's owner. Bounded, as everything a timer runs here
# is, and fed no terminal. The redirections are opened here, as root, so the
# check writes nowhere of its own choosing.
check() {
  local host="$1" repo="$2" owner rc
  if [[ ! -x "${repo}/scripts/check-tags.sh" ]]; then
    echo "no checkout" >"${work}/${host}.why"
    return 0
  fi
  owner="$(stat -c '%u:%g' "${repo}")"
  timeout 600 setpriv --reuid="${owner%:*}" --regid="${owner#*:}" --clear-groups --no-new-privs \
    env -i PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 HOME=/nonexistent \
    "${repo}/scripts/check-tags.sh" --json --min-age "${MIN_AGE}" \
    </dev/null >"${work}/${host}.json" 2>"${work}/${host}.err" && rc=0 || rc=$?
  echo "${rc}" >"${work}/${host}.rc"
}

# The VMs' directories where make validate looks for them: beside this one, or
# where MEDIA_REPO, APPS_REPO and PERSONAL_REPO say, which schedule.sh carries
# into the unit from .env. Each only while .env gives its VM an address, read
# here as that one value: nothing else in .env reaches this script or the
# checks. Those it runs run at once.
fronted="gateway"
check gateway "${ROOT}" &
for vm in media apps personal; do
  [[ -n "$(env_value "VM_${vm^^}_HOST")" ]] || continue
  fronted+=" ${vm}"
  repo_var="${vm^^}_REPO"
  check "${vm}" "${!repo_var:-${ROOT}/../${vm}}" &
done

# Debian's floors, from the estate's tool beside this directory, as the owner
# of the clone it is in, in a cache of that user's.
floors() {
  local tool="${ROOT}/../tools/estate.py" cache=/var/cache/gateway-floors owner rc
  if [[ ! -f "${tool}" ]]; then
    echo "no tools/estate.py" >"${work}/floors.why"
    return 0
  fi
  owner="$(stat -c '%u:%g' "${ROOT}/..")"
  install -d -m 0700 -o "${owner%:*}" -g "${owner#*:}" "${cache}"
  timeout 600 setpriv --reuid="${owner%:*}" --regid="${owner#*:}" --clear-groups --no-new-privs \
    env -i PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 HOME=/nonexistent \
    python3 -I "${tool}" floors --json --cache "${cache}" \
    </dev/null >"${work}/floors.json" 2>"${work}/floors.err" && rc=0 || rc=$?
  echo "${rc}" >"${work}/floors.rc"
}
floors &

# Renovate's VM, while .env names it, its host key and this Pi's key, all
# three: the key written for ssh alone, at 600, gone with the run.
watched=0
renovate_host="$(env_value VM_RENOVATE_HOST)"
renovate_hostkey="$(env_value RENOVATE_HOST_KEY)"
renovate_key="$(env_value RENOVATE_STATUS_KEY)"
if [[ -n "${renovate_host}" && -n "${renovate_hostkey}" && -n "${renovate_key}" ]]; then
  watched=1
  ( umask 077; printf '%s' "${renovate_key}" | base64 -d >"${work}/renovate.key" ) 2>/dev/null || true
  printf '%s %s\n' "${renovate_host}" "${renovate_hostkey}" >"${work}/renovate.known_hosts"
  # -F /dev/null: no ssh_config of root's or the system's decides any of it.
  # The host signs with the one key trusted, post-quantum where it is.
  timeout 60 ssh -F /dev/null -n -T -i "${work}/renovate.key" -o IdentitiesOnly=yes -o BatchMode=yes \
    -o ConnectTimeout=15 -o StrictHostKeyChecking=yes -o UserKnownHostsFile="${work}/renovate.known_hosts" \
    -o GlobalKnownHostsFile=/dev/null -o HostKeyAlgorithms="${renovate_hostkey%% *}" -o ClearAllForwardings=yes \
    -o ForwardAgent=no -o ForwardX11=no -o PermitLocalCommand=no -o ControlPath=none -o LogLevel=ERROR \
    "renovate-status@${renovate_host}" 2>"${work}/renovate.err" </dev/null |
    head -c 65536 >"${work}/renovate.json" && rc="${PIPESTATUS[0]}" || rc="${PIPESTATUS[0]}"
  echo "${rc}" >"${work}/renovate.rc"
fi
wait

python3 -I -c "${SUMMARY_PY}" summary "${FILE}" "${MIN_AGE}" "${work}" "${fronted}" "${watched}"
