#!/usr/bin/env bash
# Aurral, ready without a first visit, and joined to the rest of the stack:
#
#   onboarding   until it is done, Aurral's onboarding makes the account of
#                whoever completes it first, an administrator, and its folder
#                browser answers anyone (backend/middleware/guards.ts and
#                routes/filesystem.ts at v3.5.2). So the stack completes it
#                before Aurral first serves anyone, on a one-off that
#                publishes no port: the account AURRAL_ADMIN_USER, with
#                AURRAL_ADMIN_PASSWORD, the library at /data/media/aurral,
#                Lidarr's root read in place, and no sign-in skipped for the
#                local network. The password reaches Aurral in a request body
#                from inside the one-off, by its standard input. A database
#                whose onboarding is done is left alone, its account with it,
#                whatever .env holds.
#   the rest     through Aurral's API, by its administrator key,
#                AURRAL_API_KEY: qBittorrent with QBITTORRENT_USER's login
#                and the aurral category, Prowlarr by its key, SABnzbd with
#                the usenet profile and slskd with the soulseek profile, each
#                by its key, and the Lidarr plugin with the music profile,
#                each as a source Aurral downloads from. yt-dlp's source off,
#                so Aurral fetches nothing from YouTube. aurral.org's
#                accounts off, so nothing reaches Aurral through aurral.org's
#                relay, past the gateway. Each is tested through Aurral, as
#                its own Test buttons do.
#
#   sudo ./scripts/aurral.sh --onboard   onboarding: make up, restart and
#                                        update run it before any unit
#                                        starts, as does the stack step
#   sudo ./scripts/aurral.sh             the rest: make aurral, and the
#                                        aurral step
#   sudo ./scripts/aurral.sh --check     the rest compared, nothing changed:
#                                        make smoke
#
# With the aurral profile off it does nothing. Each request goes straight to
# the published port, past any proxy the environment names. Root: the stack
# is root's Podman.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

mode=converge
case "${1:-}" in
  "") ;;
  --onboard) mode=onboard ;;
  --check) mode=check ;;
  *) echo "usage: scripts/aurral.sh [--onboard|--check]" >&2; exit 2 ;;
esac

if ! profile_on aurral; then
  [[ "${mode}" != converge ]] || echo "skip  Aurral is not configured (the aurral profile is off)"
  exit 0
fi

if [[ "${mode}" == onboard ]]; then
  if [[ -z "${AURRAL_ADMIN_USER:-}" || -z "${AURRAL_ADMIN_PASSWORD:-}" ]]; then
    echo "Aurral's account needs AURRAL_ADMIN_USER and AURRAL_ADMIN_PASSWORD in .env: ./scripts/setup.sh --only env generates the password." >&2
    exit 1
  fi
  # Where onboarding stands in the database Aurral's unit would start it on,
  # read by the image's own node (node:sqlite) in a container with no
  # network, as Aurral's user: "absent" without one. Aurral's database keeps
  # a write-ahead log, which a reader needs to share, so the folder is
  # mounted writable and the database opened read-only.
  image="$(stack_image aurral)"
  # The image could not be had, or the profile was turned on by hand with no
  # make reload since, whose host step makes the folder.
  if ! pm image exists "${image}" || [[ ! -d "${CONFIG_ROOT}/aurral" ]]; then
    echo "Aurral is not on this host yet, as its image ${image} or ${CONFIG_ROOT}/aurral is missing: make reload builds the one, makes the other and onboards Aurral before it serves" >&2
    exit 1
  fi
  # shellcheck disable=SC2016  # JavaScript, not the shell's
  state="$(pm run --rm --quiet --pull never --network none --user "${PUID}:${PGID}" --entrypoint node \
    --mount "type=bind,src=${CONFIG_ROOT}/aurral,dst=/config" "${image}" -e '
      const path = "/config/aurral.db";
      try { require("node:fs").statSync(path); } catch (e) { if (e.code === "ENOENT") { console.log("absent"); process.exit(0); } throw e; }
      const { DatabaseSync } = require("node:sqlite");
      const db = new DatabaseSync(path, { readOnly: true, timeout: 5000 });
      let row = null;
      try { row = db.prepare("SELECT value FROM settings WHERE key = ?").get("onboardingComplete"); } catch (e) { if (!/no such table/.test(e.message)) throw e; }
      console.log(row && row.value === "true" ? "done" : "open");' 2>&1)" || {
    echo "where onboarding stands in ${CONFIG_ROOT}/aurral/aurral.db could not be read, so Aurral is left as it is:" >&2
    printf '%s\n' "${state}" | sed 's/^/  /' >&2
    exit 1
  }
  case "${state}" in
    done) exit 0 ;;
    absent|open) ;;
    *) echo "where onboarding stands in ${CONFIG_ROOT}/aurral/aurral.db read as '${state}', so Aurral is left as it is" >&2
       exit 1 ;;
  esac

  # Not started again after a failure: it has no account yet, so its first
  # visitor could claim it. The up that follows takes its unit out instead.
  trap 'pm rm -f media-aurral-onboard >/dev/null 2>&1 || true' EXIT
  # Podman ends an exec at Ctrl-C with 1, which would read as not healthy yet.
  trap 'exit 130' INT
  echo "      onboarding Aurral on a one-off that publishes nothing"
  if [[ -e "$(stack_unit_dir)/media-aurral.container" ]]; then
    out="$(stack_down aurral 2>&1)" || { printf '%s\n' "${out}" >&2; exit 1; }
  fi
  out="$(STACK_RUN_AS=media-aurral-onboard stack_run -d -- aurral 2>&1)" || { printf '%s\n' "${out}" >&2; exit 1; }
  live='fetch("http://127.0.0.1:3001/api/health/live").then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))'
  for _ in $(seq 1 90); do
    pm exec media-aurral-onboard node -e "${live}" >/dev/null 2>&1 && break
    sleep 2
  done
  if ! pm exec media-aurral-onboard node -e "${live}" >/dev/null 2>&1; then
    echo "FAIL  the one-off Aurral did not answer /api/health/live within three minutes. Its last lines:" >&2
    pm logs --tail 20 media-aurral-onboard 2>&1 | sed 's/^/      /' >&2
    exit 1
  fi
  # The account's name and password, on the one-off's standard input.
  # shellcheck disable=SC2016  # JavaScript, not the shell's
  if ! out="$(ACCOUNT="${AURRAL_ADMIN_USER}" PASSWORD="${AURRAL_ADMIN_PASSWORD}" python3 -I -c '
import json, os
print(json.dumps({"user": os.environ["ACCOUNT"], "password": os.environ["PASSWORD"]}))' |
      pm exec -i media-aurral-onboard node --input-type=module -e '
        import { readFileSync } from "node:fs";
        const input = JSON.parse(readFileSync(0, "utf8"));
        const base = "http://127.0.0.1:3001/api";
        const boot = await (await fetch(`${base}/health/bootstrap`)).json();
        if (!boot.onboardingRequired) { console.log("already done"); process.exit(0); }
        const response = await fetch(`${base}/onboarding/complete`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            authUser: input.user,
            authPassword: input.password,
            security: { localNetworkBypass: { enabled: false } },
            downloadFolderPath: "/data/media/aurral",
            existingMusic: { path: "/data/media/music", mode: "read-in-place" },
          }),
        });
        if (!response.ok) {
          const body = await response.json().catch(() => ({}));
          console.log(`HTTP ${response.status}: ${body.message || body.error || "no reason given"}`);
          process.exit(1);
        }
        console.log("done");' 2>&1)"; then
    echo "FAIL  Aurral refused its onboarding: ${out}" >&2
    exit 1
  fi
  case "${out}" in
    done) echo "SET   Aurral's onboarding, with the account ${AURRAL_ADMIN_USER}" ;;
    "already done") ;;
    *) echo "FAIL  Aurral's onboarding answered: ${out}" >&2; exit 1 ;;
  esac
  pm stop media-aurral-onboard >/dev/null
  for _ in $(seq 1 30); do
    pm container exists media-aurral-onboard || break
    sleep 1
  done
  # Started by its unit, which the stack step installs after this on a first
  # install, and waits for its health then.
  if [[ -e "$(stack_unit_dir)/media-aurral.container" ]]; then
    out="$(stack_up aurral 2>&1)" || { printf '%s\n' "${out}" >&2; exit 1; }
  fi
  trap - EXIT INT
  exit 0
fi

profiles=",$(tr -d ' ' <<<"${COMPOSE_PROFILES:-}"),"
on() { [[ "${profiles}" == *",$1,"* ]] && echo 1 || echo 0; }
MODE="${mode}" API="http://${VM_MEDIA_HOST:?VM_MEDIA_HOST must be set in .env}:3001/api" \
  KEY="${AURRAL_API_KEY:-}" MUSIC="$(on music)" USENET="$(on usenet)" SOULSEEK="$(on soulseek)" \
  QBT_USER="${QBITTORRENT_USER:-}" QBT_PASSWORD="${QBITTORRENT_PASSWORD:-}" \
  PROWLARR_KEY="${PROWLARR_API_KEY:-}" SABNZBD_KEY="${SABNZBD_API_KEY:-}" \
  SLSKD_KEY="${AURRAL_SLSKD_API_KEY:-}" LIDARR_KEY="${LIDARR_API_KEY:-}" python3 -I - <<'PY'
import json, os, sys, urllib.error, urllib.request

env = os.environ
CHECK = env["MODE"] == "check"
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))
failed = False


class Stop(Exception):
    """A failure that ends the run, with what to do about it."""


def say(tag, text):
    global failed
    failed = failed or tag == "FAIL"
    print("%-5s %s" % (tag, text), flush=True)


def call(method, path, body=None):
    request = urllib.request.Request(env["API"] + path, method=method,
                                     headers={"X-Api-Key": env["KEY"], "Accept": "application/json"},
                                     data=None if body is None else json.dumps(body).encode())
    if body is not None:
        request.add_header("Content-Type", "application/json")
    with OPENER.open(request, timeout=90) as response:
        raw = response.read()
        return json.loads(raw) if raw.strip() else None


def reason(exc):
    try:
        body = json.loads(exc.read() or b"{}")
    except ValueError:
        body = {}
    return body.get("message") or body.get("error") or "HTTP %d" % exc.code


def tested(path, body=None):
    """None where Aurral's test passes, else why not."""
    try:
        answer = call("POST", path, body if body is not None else {}) or {}
    except urllib.error.HTTPError as exc:
        return reason(exc)
    if answer.get("warning"):
        return answer.get("message") or "a warning, unnamed"
    return None


# What each source should hold. A secret is compared as well as the rest:
# Aurral answers its administrator with each as stored.
SOURCES = [
    ("qbittorrent", "qBittorrent", True, {
        "enabled": True, "url": "http://qbittorrent:8080", "username": env["QBT_USER"],
        "password": env["QBT_PASSWORD"], "category": "aurral"}, ["QBT_USER", "QBT_PASSWORD"]),
    ("prowlarr", "Prowlarr", True, {
        "enabled": True, "url": "http://prowlarr:9696", "apiKey": env["PROWLARR_KEY"]}, ["PROWLARR_KEY"]),
    ("sabnzbd", "SABnzbd", env["USENET"] == "1", {
        "enabled": True, "url": "http://sabnzbd:8085", "apiKey": env["SABNZBD_KEY"], "category": "aurral"},
     ["SABNZBD_KEY"]),
    ("slskd", "slskd", env["SOULSEEK"] == "1", {
        "enabled": True, "url": "http://slskd:5030", "apiKey": env["SLSKD_KEY"], "mode": "external"},
     ["SLSKD_KEY"]),
]
NAMES = {"QBT_USER": "QBITTORRENT_USER", "QBT_PASSWORD": "QBITTORRENT_PASSWORD", "PROWLARR_KEY": "PROWLARR_API_KEY",
         "SABNZBD_KEY": "SABNZBD_API_KEY", "SLSKD_KEY": "AURRAL_SLSKD_API_KEY"}
TESTS = {"qbittorrent": "/settings/download-clients/qbittorrent/test", "prowlarr": "/settings/prowlarr/test",
         "sabnzbd": "/settings/sabnzbd/test", "slskd": "/settings/slskd/test"}


def converge():
    if len(env["KEY"]) < 32:
        raise Stop("AURRAL_API_KEY is empty or shorter than Aurral takes, 32 characters:"
                   " ./scripts/setup.sh --only env generates it, and make up gives it Aurral")
    try:
        settings = call("GET", "/settings") or {}
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403):
            raise Stop("Aurral refused AURRAL_API_KEY (%s): make up gives Aurral the key .env holds" % reason(exc))
        raise
    held = settings.get("integrations") or {}
    patch, wrong, untested = {}, [], set()
    for key, label, wanted, want, needs in SOURCES:
        have = held.get(key) or {}
        if not wanted:
            if have.get("enabled"):
                patch[key] = {"enabled": False}
                wrong.append("%s off, its profile being off" % label)
            continue
        missing = [NAMES[n] for n in needs if not env[n]]
        if missing:
            say("FAIL", "%s is not given Aurral, as .env leaves %s empty" % (label, " and ".join(missing)))
            untested.add(key)
            continue
        diff = sorted(k for k, v in want.items() if have.get(k) != v)
        if diff:
            patch[key] = want
            wrong.append("%s's %s" % (label, ", ".join(diff)))
    if (held.get("ytdlp") or {}).get("enabled") is not False:
        patch["ytdlp"] = {"enabled": False}
        wrong.append("yt-dlp's source off")
    security = settings.get("security") or {}
    sec_patch = {}
    if security.get("aurralAccounts") is not False:
        sec_patch["aurralAccounts"] = False
    if (security.get("localNetworkBypass") or {}).get("enabled") is not False:
        sec_patch["localNetworkBypass"] = {"enabled": False}
    if sec_patch:
        wrong.append("aurral.org's accounts and the local network bypass off")
    if wrong and CHECK:
        say("FAIL", "Aurral differs from what the stack gives it: %s: make aurral" % "; ".join(wrong))
    elif wrong:
        body = {}
        if patch:
            body["integrations"] = patch
        if sec_patch:
            body["security"] = sec_patch
        call("POST", "/settings", body)
        say("SET", "Aurral's %s" % "; ".join(wrong))
    else:
        say("OK", "Aurral's sources and security match what the stack gives it")
    for key, label, wanted, want, _ in SOURCES:
        if not wanted or key in untested or key in patch and CHECK:
            continue
        if key == "slskd":
            slskd_tested()
            continue
        why = tested(TESTS[key], want if key == "qbittorrent" else None)
        if why:
            say("FAIL", "Aurral's test of %s: %s" % (label, why))
        else:
            say("OK", "Aurral reaches %s" % label)
    plugin()


def slskd_tested():
    """slskd's test, which warns of two things. A key that may not read slskd's
    download folder fails, as Aurral then cannot find an album it fetched. slskd
    not logged in to Soulseek is slskd's own state, as at its first start, and
    a note: Aurral's Soulseek downloads wait for it."""
    try:
        answer = call("POST", TESTS["slskd"], {}) or {}
    except urllib.error.HTTPError as exc:
        say("FAIL", "Aurral's test of slskd: %s" % reason(exc))
        return
    if answer.get("downloadPathDenied"):
        say("FAIL", "slskd does not name its download folder to Aurral, so Aurral cannot find an album it fetched:"
            " the aurral key in config/templates/slskd/slskd.yml.tmpl needs the administrator role, then make up")
    elif answer.get("warning") and answer.get("soulseekConnected") is False:
        say("note", "Aurral reaches slskd, which is not logged in to Soulseek, so Aurral's Soulseek downloads wait"
            " for it: %s" % (answer.get("message") or "no reason given"))
    elif answer.get("warning"):
        say("FAIL", "Aurral's test of slskd: %s" % (answer.get("message") or "a warning, unnamed"))
    else:
        say("OK", "Aurral reaches slskd")


def plugin():
    """The Lidarr plugin, from its read-only folder, on with the music profile."""
    listed = {p.get("id"): p for p in (call("GET", "/plugins") or {}).get("plugins") or []}
    lidarr = listed.get("lidarr")
    if lidarr is None or not lidarr.get("manifest"):
        say("FAIL", "Aurral has no Lidarr plugin at /config/plugins/lidarr%s: is config/static/aurral/plugins/lidarr"
            " mounted?" % (" (%s)" % lidarr.get("error") if lidarr and lidarr.get("error") else ""))
        return
    if env["MUSIC"] != "1":
        if lidarr.get("enabled"):
            if CHECK:
                say("FAIL", "Aurral's Lidarr plugin is on, the music profile off: make aurral")
            else:
                call("PUT", "/plugins/lidarr", {"enabled": False})
                say("SET", "Aurral's Lidarr plugin off, as the music profile is")
        return
    if not env["LIDARR_KEY"]:
        say("FAIL", "Aurral's Lidarr plugin is not configured, as .env leaves LIDARR_API_KEY empty: make firstrun")
        return
    want = {"url": "http://lidarr:8686", "apiKey": env["LIDARR_KEY"], "rootFolder": "/data/media/music"}
    have = lidarr.get("settings") or {}
    diff = sorted(k for k, v in want.items() if have.get(k) != v)
    if not lidarr.get("enabled"):
        diff.append("on")
    if diff and CHECK:
        say("FAIL", "Aurral's Lidarr plugin differs: %s: make aurral" % ", ".join(diff))
        return
    if diff:
        call("PUT", "/plugins/lidarr", {"enabled": True, "settings": want})
        say("SET", "Aurral's Lidarr plugin: %s" % ", ".join(diff))
    else:
        say("OK", "Aurral's Lidarr plugin is on, with Lidarr's URL, key and root folder")
    why = tested("/plugins/lidarr/test")
    if why:
        say("FAIL", "Aurral's test of its Lidarr plugin: %s" % why)
    else:
        say("OK", "Aurral reaches Lidarr through its plugin")


try:
    converge()
except Stop as exc:
    say("FAIL", str(exc))
except urllib.error.HTTPError as exc:
    say("FAIL", "Aurral answered %s to %s" % (reason(exc), exc.url.replace(env["API"], "")))
except (urllib.error.URLError, OSError, ValueError) as exc:
    say("FAIL", "Aurral's API could not be used at %s: %s" % (env["API"], exc))
sys.exit(1 if failed else 0)
PY
