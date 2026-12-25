#!/usr/bin/env bash
# Converges Uptime Kuma on config/templates/uptime-kuma: its admin account, the
# settings below, the alert channel, exactly the monitors declared there, and
# the status page that lists them for the admin dashboard.
#
# Kuma has no configuration file and deliberately no REST API: its own UI
# drives it over a socket.io connection. So does this, from inside the
# container, with the socket.io client Kuma already ships, logged in as the
# admin account it creates on an empty database with UPTIME_KUMA_PASSWORD.
#
# Monitors this manages carry the tag "declared", whose value is their key in
# the file, so a rename in the UI is renamed back rather than duplicated. A
# monitor without the tag was made by hand and is left alone. A declared one
# paused in the UI stays paused: the file decides what exists, the UI what is
# watched today. The status page is the one at the declared slug: its title,
# which monitors it lists, by group, and its look, the theme, the stylesheet and
# the logo the file names, are the file's. A page at any other slug is left
# alone.
#
#   (none)      converge
#   --check     compare only, and change nothing. What make smoke runs.
#               Exits 1 when Kuma differs, 2 when it could not be read or
#               refused the password
#   --look      say how many of each VM's monitors are up, having each that
#               is not up asked again at once. What make proxmox-vm ends with
#   --expected  print the declared monitors as JSON, without Podman or
#               secrets. What validate.sh reads
#   --push JOB  report JOB's success to its push monitor. The ExecStartPost
#               of each unit scripts/schedule.sh writes
#
# --not-installed "VM..." beside any of the first three names the VMs whose
# install has not finished, which scripts/vm-install.sh asks the Proxmox host,
# as root here cannot. One line for each says so, in place of what its
# monitors found.
#
# Root, but for --expected: the stack is root's Podman.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"
# The weekly reboots' windows render from the values the timer and make
# validate keep (scripts/lib.sh, env_default).
env_default "${ROOT}" WEEKLY_REBOOT
env_default "${ROOT}" ROUTER_REBOOT

KUMA_USER="admin"
READY_TIMEOUT="${READY_TIMEOUT:-300}"

MODE=converge
JOB=""
NOT_INSTALLED=""
while (( $# )); do
  case "$1" in
    --check) MODE=check ;;
    --look) MODE=look ;;
    --expected) MODE=expected ;;
    --push) MODE=push; JOB="${2:?--push needs the job, as its unit is named}"; shift ;;
    --not-installed) NOT_INSTALLED="${2?--not-installed needs the VMs}"; shift ;;
    *) echo "Usage: $0 [--check | --look | --expected | --push JOB] [--not-installed 'VM...']" >&2; exit 1 ;;
  esac
  shift
done
[[ ${MODE} == expected ]] || require_root

# A push token is derived rather than stored, from the password and the job,
# so the unit that reports and the monitor that listens agree without a file
# of tokens. Anyone holding one can mark that job done, and nothing more.
push_token() {
  printf '%s:%s' "${UPTIME_KUMA_PASSWORD:?UPTIME_KUMA_PASSWORD must be set in .env}" "$1" |
    sha256sum | cut -c1-32
}

# The token goes in on stdin: argv is readable by every local user. Bounded,
# because this runs inside the job's own unit, whose start timeout a hung push
# would spend, failing a job that succeeded.
if [[ ${MODE} == push ]]; then
  push_token "${JOB}" | timeout -k 10 30 podman exec -i gw-uptime-kuma node -e '
    const token = require("fs").readFileSync(0, "utf8").trim();
    fetch("http://127.0.0.1:3001/api/push/" + token + "?status=up&msg=OK", { signal: AbortSignal.timeout(10000) })
      .then((r) => r.json())
      .then((body) => process.exit(body.ok ? 0 : 1))
      .catch(() => process.exit(1));' 2>/dev/null
  exit $?
fi

require_pyyaml "$(basename "$0")" || exit 2

# The declared state: each rendered file under the uptime-kuma tree, merged,
# defaults applied, and a VM's monitors whose profile is off there set aside as
# skipped, where validate.sh still compares them.
DECLARED_PY="$(cat <<'PY'
import base64, glob, hashlib, json, os, re, sys, urllib.parse
import yaml

mode, tree, static = sys.argv[1], sys.argv[2], sys.argv[3]
env = os.environ
groups, monitors, unmonitored, defaults, pages, windows = {}, {}, {}, {}, [], {}
for path in sorted(glob.glob(os.path.join(tree, "*.yaml"))):
    doc = yaml.safe_load(open(path)) or {}
    defaults.update(doc.get("defaults") or {})
    groups.update(doc.get("groups") or {})
    unmonitored.update(doc.get("unmonitored") or {})
    if doc.get("status_page") is not None:
        pages.append(doc["status_page"])
    for key, w in (doc.get("maintenance") or {}).items():
        if key in windows:
            sys.exit("maintenance %s is declared twice" % key)
        windows[key] = w
    for key, m in (doc.get("monitors") or {}).items():
        if key in monitors:
            sys.exit("monitor %s is declared twice" % key)
        monitors[key] = m

# Kuma takes a slug of letters and digits joined by single hyphens, and lowers
# its case on the way in, so one declared otherwise would never be found again.
page = None
if len(pages) > 1:
    sys.exit("status_page is declared %d times" % len(pages))
if pages:
    slug, title = str(pages[0].get("slug") or ""), str(pages[0].get("title") or "").strip()
    if not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", slug):
        sys.exit("status_page's slug %r is not lower-case letters and digits joined by single hyphens" % slug)
    if not title:
        sys.exit("status_page has no title")
    # Its look: auto follows each visitor's system, light or dark. The
    # stylesheet is a file beside this one, and Kuma puts it in every
    # visitor's page, so it may name no address: a browser would fetch each,
    # from wherever it points. CSS reads function and at-rule names in any
    # case, and decodes a backslash escape anywhere, so u\72l( is url(: an
    # escape outside a comment is refused outright.
    theme, sheet, css = str(pages[0].get("theme") or "auto"), str(pages[0].get("stylesheet") or ""), ""
    if theme not in ("auto", "light", "dark"):
        sys.exit("status_page's theme %r is not auto, light or dark" % theme)
    if sheet:
        path = os.path.join(tree, sheet)
        if os.path.basename(sheet) != sheet or not sheet.endswith(".css") or not os.path.isfile(path):
            sys.exit("status_page's stylesheet %r is not a .css file beside it" % sheet)
        css = open(path, encoding="utf-8").read()
        bare = re.sub(r"/\*.*?\*/", "", css, flags=re.S)
        if "\\" in bare:
            sys.exit("%s carries a backslash escape, which can spell url( or an address the check cannot read: "
                     "write it out" % sheet)
        asks = re.search(r"(?i)(?:url|src|image|image-set)\(|@import", bare)
        if asks:
            sys.exit("%s names an address with %s: every visitor's browser would fetch it. Draw it with CSS alone"
                     % (sheet, asks.group(0)))
    # Its logo: a PNG in config/static/uptime-kuma, the one form Kuma takes a
    # page's logo in. Kuma keeps it with its data and serves it itself, so the
    # page asks no other address for it. It arrives over Kuma's socket.io,
    # whose messages stop at a megabyte, as base64, a third larger.
    logo, png = str(pages[0].get("logo") or ""), b""
    if logo:
        path = os.path.join(static, logo)
        if os.path.basename(logo) != logo or not logo.endswith(".png") or not os.path.isfile(path):
            sys.exit("status_page's logo %r is not a .png file in config/static/uptime-kuma" % logo)
        png = open(path, "rb").read()
        if not png.startswith(b"\x89PNG\r\n\x1a\n"):
            sys.exit("%s is not a PNG, the one form Kuma takes a page's logo in" % logo)
        if len(png) > 262144:
            sys.exit("%s is %d bytes, more than the 262144 a logo may be here" % (logo, len(png)))
    page = {"slug": slug, "title": title, "theme": theme, "stylesheet": sheet or None, "logo": logo or None}
    if mode == "input":
        page["css"] = css
        if logo:
            page["logoData"] = "data:image/png;base64," + base64.b64encode(png).decode()
            page["logoSha256"] = hashlib.sha256(png).hexdigest()

# Each VM's COMPOSE_PROFILES as this .env records it, by the group its
# monitors are in. A profile is only ever one VM's: read against another's,
# the apps VM's paste would be off for good while MEDIA_PROFILES lacked it. A
# monitor waiting for a profile in a group no VM's profiles are read for could
# never be told on or off, so it is refused rather than guessed at.
PROFILES = {"media": "MEDIA_PROFILES", "apps": "APPS_PROFILES", "personal": "PERSONAL_PROFILES"}
profiles = {group: {p.strip() for p in env.get(var, "").split(",") if p.strip()} for group, var in PROFILES.items()}
password = env.get("UPTIME_KUMA_PASSWORD", "")
out = {"groups": groups, "unmonitored": unmonitored, "monitors": {}, "skipped": {}, "status_page": page,
       "interval": int(defaults.get("interval", 60)),
       "order": {"groups": list(groups), "monitors": list(monitors)}, "maintenance": []}

# A window is HH:MM-HH:MM in the server's zone, which the settings below make
# TZ's, every day. With weekly: in its place, a day and a time, as Sun 04:45,
# it starts once a week and lasts its minutes:. Either is Kuma's cron
# strategy, from its start for its length, whose day of the week counts from
# Sunday as 0 (croner). It covers the groups it names, and Kuma holds a
# group's monitors under their group's maintenance (server/model/monitor.js
# L1602-L1624 at 2.5.13). A group its block left out, as one whose host is
# unset, is passed over.
DAYS = ("Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat")
for key, w in windows.items():
    title = str(w.get("title") or "").strip()
    if not title:
        sys.exit("maintenance %s has no title" % key)
    if "weekly" in w:
        when, minutes = str(w.get("weekly") or ""), w.get("minutes")
        hit = re.fullmatch(r"(%s) ([01]\d|2[0-3]):([0-5]\d)" % "|".join(DAYS), when)
        if not hit or type(minutes) is not int or not 0 < minutes < 1440:
            sys.exit("maintenance %s is weekly %r for %r minutes, not a day and a time, as Sun 04:45, for 1 to "
                     "1439 minutes" % (key, when, minutes))
        cron = "%d %d * * %d" % (int(hit.group(3)), int(hit.group(2)), DAYS.index(hit.group(1)))
    else:
        hours = str(w.get("window") or "")
        hit = re.fullmatch(r"([01]\d|2[0-3]):([0-5]\d)-([01]\d|2[0-3]):([0-5]\d)", hours)
        if not hit or hours[:5] == hours[6:]:
            sys.exit("maintenance %s's window %r is not HH:MM-HH:MM, two different times" % (key, hours))
        h1, m1, h2, m2 = (int(x) for x in hit.groups())
        cron, minutes = "%d %d * * *" % (m1, h1), ((h2 * 60 + m2) - (h1 * 60 + m1)) % 1440
    out["maintenance"].append({
        "key": key, "title": title, "cron": cron, "durationMinutes": minutes,
        "groups": [g for g in (w.get("groups") or []) if g in groups]})
for key, m in monitors.items():
    kind = m.get("type", "http")
    d = {"name": m["name"], "type": kind, "group": m.get("group"), "routers": m.get("routers") or [],
         "profile": m.get("profile"),
         "interval": int(m.get("interval", out["interval"])),
         "maxretries": 0 if kind == "push" else int(m.get("maxretries", defaults.get("maxretries", 2))),
         "timeout": int(m.get("timeout", defaults.get("timeout", 30)))}
    d["retryInterval"] = d["interval"] if kind == "push" else int(m.get("retryInterval", defaults.get("retryInterval", 60)))
    if kind == "http":
        d.update(url=m["url"], accepted=[str(c) for c in m.get("accepted") or ["200-299"]],
                 ignore_tls=bool(m.get("ignore_tls")), expiry=bool(m.get("expiry")),
                 domain_expiry=bool(m.get("domain_expiry")),
                 headers={str(k): str(v) for k, v in (m.get("headers") or {}).items()} or None)
    elif kind == "dns":
        d.update(hostname=m["hostname"], server=m["server"], record=str(m.get("record", "A")),
                 expect=m.get("expect"), suffix=m.get("suffix"))
        # Kuma matches an MX record by its host alone (server/monitor-types/
        # dns.js at 2.5.13), so an address to equal means nothing there.
        if d["record"] not in ("A", "MX") or (d["record"] == "MX" and d["expect"]):
            sys.exit("monitor %s asks for record %s%s: A, or MX with a suffix to match"
                     % (key, d["record"], " to equal an address" if d["record"] == "MX" else ""))
    elif kind == "port":
        d.update(hostname=m["hostname"], port=int(m["port"]))
    elif kind == "push":
        d["job"] = m["job"]
        if mode == "input":
            d["pushToken"] = hashlib.sha256(("%s:%s" % (password, m["job"])).encode()).hexdigest()[:32]
    else:
        sys.exit("monitor %s has type %s, which this does not converge" % (key, kind))
    if d["profile"] and d["group"] not in PROFILES:
        sys.exit("monitor %s waits for profile %s, and its group %s is no VM's, whose profiles this reads"
                 % (key, d["profile"], d["group"]))
    out["skipped" if d["profile"] and d["profile"] not in profiles[d["group"]] else "monitors"][key] = d

if mode == "input":
    out["user"], out["password"] = env["KUMA_USER"], password
    out["check"] = env.get("KUMA_MODE") == "check"
    out["look"] = env.get("KUMA_MODE") == "look"
    # The groups that are a VM's, and of them those a look asks again.
    out["vms"] = [g for g in groups if g in ("media", "apps", "personal", "renovate")]
    out["installed"] = [g for g in out["vms"] if g not in env.get("KUMA_NOT_INSTALLED", "").split()]
    out["settings"] = {"checkUpdate": False, "trustProxy": True,
                       "primaryBaseURL": "https://status.%s" % env["DOMAIN"]}
    if env.get("TZ"):
        out["settings"]["serverTimezone"] = env["TZ"]
    alert = env.get("ALERT_URL", "")
    # A plain-text POST to ALERT_URL with a Title, as alert.sh sends: the
    # webhook type, not ntfy's own, so any ALERT_URL alert.sh accepts works.
    # The Pi's own ntfy is posted to at its address on gw_edge, where Kuma's
    # hosts line finds it: Kuma's containers resolve no name under DOMAIN,
    # and through Traefik it would come from gw_edge, which lan-only refuses.
    # That address replaces the URL's host and its user part with it, so the
    # user part's password goes in an Authorization header, Basic, as curl
    # sends it from ALERT_URL. axios, 0.32.0 in Kuma 2.5.13, would drop that
    # header for a URL that kept a user part (lib/adapters/http.js).
    headers = {"Title": "gateway: Uptime Kuma"}
    url = urllib.parse.urlsplit(alert)
    if url.username is not None:
        headers["Authorization"] = "Basic " + base64.b64encode(
            ("%s:%s" % (urllib.parse.unquote(url.username), urllib.parse.unquote(url.password or ""))).encode()).decode()
        url = url._replace(netloc=url.netloc.rpartition("@")[2])
    if url.hostname == "ntfy." + env["DOMAIN"]:
        url = url._replace(scheme="http", netloc="ntfy:8080")
    out["notification"] = {
        "name": "ALERT_URL", "type": "webhook", "webhookURL": urllib.parse.urlunsplit(url), "webhookContentType": "custom",
        "webhookCustomBody": "{{ msg }}", "webhookAdditionalHeaders": json.dumps(headers),
        "isDefault": True, "applyExisting": False, "active": True} if alert else None
print(json.dumps(out, indent=None if mode == "input" else 2, sort_keys=True))
PY
)"

# The client, run with node inside the container. It reads its input on
# stdin and prints one KEY=value line per finding. See the case below.
CLIENT_JS="$(cat <<'JS'
const { io } = require("socket.io-client");
const input = JSON.parse(require("fs").readFileSync(0, "utf8"));
const say = (key, value) => console.log(key + "=" + value);
const socket = io("http://127.0.0.1:3001", { transports: ["websocket"], reconnection: false, timeout: 20000 });
const state = { monitors: null, notifications: null, beats: {}, maintenance: null };
socket.on("monitorList", (list) => { state.monitors = list; });
socket.on("notificationList", (list) => { state.notifications = list; });
socket.on("heartbeatList", (id, list) => { state.beats[id] = list; });
socket.on("maintenanceList", (list) => { state.maintenance = list; });

const call = (event, ...args) => new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(event + " was not answered")), 60000);
    socket.emit(event, ...args, (res) => { clearTimeout(timer); resolve(res); });
});
const must = async (event, ...args) => {
    const res = await call(event, ...args);
    if (res && res.ok === false) throw new Error(event + ": " + res.msg);
    return res;
};
const same = (a, b) => JSON.stringify(a ?? null) === JSON.stringify(b ?? null);
const TAG = "declared";
const DECLARED = "Declared in config/templates/uptime-kuma: changed there, not here.";

function payload(d, parent, notificationID) {
    const p = {
        name: d.name, type: d.type, parent, interval: d.interval, retryInterval: d.retryInterval,
        resendInterval: 0, maxretries: d.maxretries, timeout: d.timeout, upsideDown: false,
        description: DECLARED,
        notificationIDList: notificationID ? { [notificationID]: true } : {},
        accepted_statuscodes: d.accepted || ["200-299"], conditions: [],
    };
    if (d.type === "http") {
        // Kuma keeps a monitor's headers as the JSON they are typed in as.
        Object.assign(p, {
            url: d.url, method: "GET", ignoreTls: d.ignore_tls, expiryNotification: d.expiry, maxredirects: 10,
            domainExpiryNotification: d.domain_expiry, headers: d.headers ? JSON.stringify(d.headers) : null,
        });
    } else if (d.type === "dns") {
        Object.assign(p, {
            hostname: d.hostname, port: 53, dns_resolve_server: d.server, dns_resolve_type: d.record,
            conditions: [["equals", d.expect], ["ends_with", d.suffix]].filter(([, value]) => value)
                .map(([operator, value]) => ({ type: "expression", andOr: "and", variable: "record", operator, value })),
        });
    } else if (d.type === "port") {
        Object.assign(p, { hostname: d.hostname, port: d.port });
    } else if (d.type === "push") {
        p.pushToken = d.pushToken;
    }
    return p;
}

// The monitors this made, by the key each one's tag holds.
function declared(tag) {
    const managed = {};
    for (const m of Object.values(state.monitors || {})) {
        const mine = tag && (m.tags || []).find((t) => t.tag_id === tag.id);
        if (mine) managed[mine.value] = m;
    }
    return managed;
}

// What the file owns in a monitor. Anything else is Kuma's or the UI's.
function differences(have, want) {
    const keys = Object.keys(want).filter((k) => k !== "description");
    return keys.filter((k) => {
        if (k === "notificationIDList") {
            const on = (list) => Object.keys(list || {}).filter((id) => list[id]).sort();
            return !same(on(have[k]), on(want[k]));
        }
        return !same(have[k], want[k]);
    });
}

// A monitor that is not up, and why, as its last beat says.
const down = (d, beat) => say("DOWN", [d.name, String(beat.msg || "down").replace(/\s+/g, " "), d.job || "-",
    input.groups[d.group] || d.group || "-", d.group || "-"].join("\t"));

// What each VM's monitors find now. Kuma asks each every two minutes, so what
// one last found may be from before its VM came up: one that is not up is asked
// again at once, as the UI's Resume does, and its answer waited for. A check
// already under way as this begins does not count.
async function look(managed) {
    if (!input.vms.length) say("NOTE", "no VM is watched, as .env has no VM's address");
    const began = Date.now(), beats = {}, waiting = new Set();
    const watched = Object.entries(input.monitors).filter(([key, d]) => input.vms.includes(d.group) && managed[key] && managed[key].active);
    for (const [key, d] of watched) {
        const id = managed[key].id;
        beats[id] = (state.beats[id] || []).slice(-1)[0] || { status: 2, msg: "Kuma has not asked it yet" };
        if (beats[id].status !== 1 && input.installed.includes(d.group)) waiting.add(id);
    }
    const answers = new Promise((resolve) => {
        if (!waiting.size) resolve();
        setTimeout(resolve, 1000 * (15 + Math.max(0, ...watched.map(([, d]) => d.timeout)))).unref();
        socket.on("heartbeat", (beat) => {
            if (Date.parse(beat.time.replace(" ", "T") + "Z") < began || !waiting.delete(beat.monitorID)) return;
            beats[beat.monitorID] = beat;
            if (!waiting.size) resolve();
        });
    });
    await Promise.all([...waiting].map((id) => must("resumeMonitor", id)));
    await answers;
    for (const group of input.vms) {
        const mine = watched.filter(([, d]) => d.group === group).map(([key, d]) => [d, beats[managed[key].id]]);
        const count = (status) => mine.filter(([, beat]) => beat.status === status).length;
        const off = mine.filter(([, beat]) => beat.status !== 1 && beat.status !== 3);
        if (!mine.length) {
            say("NOTE", "nothing is watched in " + input.groups[group] + ": each monitor is paused, or missing until make monitors adds it");
        } else if (!off.length || input.installed.includes(group)) {
            say("LOOK", [input.groups[group], count(1), mine.length, count(3)].join("\t"));
        }
        for (const [d, beat] of off) down(d, beat);
    }
}

async function main() {
    // Kuma sends info first and only then listens for anything else, so an
    // event sent on connect alone is dropped unanswered.
    await new Promise((resolve, reject) => { socket.once("info", resolve); socket.on("connect_error", reject); });
    let drift = 0;
    // A check says what differs, and a converge says what it did.
    const change = async (differs, did, apply) => {
        drift += 1;
        if (input.check) { say("DRIFT", differs); return null; }
        const res = await apply();
        say("CHANGED", did);
        return res;
    };

    if (await call("needSetup")) {
        if (input.check || input.look) { say("DRIFT", "Uptime Kuma has no admin account yet"); return 1; }
        await must("setup", input.user, input.password);
        say("CHANGED", "created the admin account " + input.user);
    }
    const login = await call("login", { username: input.user, password: input.password, token: "" });
    if (!login.ok) {
        say("REFUSED", login.tokenRequired
            ? "the admin account has Kuma's own 2FA on, which this cannot answer, and Authentik already asks for a second factor"
            : "UPTIME_KUMA_PASSWORD is not the admin account's password");
        return 2;
    }
    if (input.look) {
        const tag = ((await must("getTags")).tags || []).find((t) => t.name === TAG);
        await look(declared(tag));
        return 0;
    }

    const settings = (await must("getSettings")).data || {};
    const stale = Object.keys(input.settings).filter((k) => !same(settings[k], input.settings[k]));
    if (stale.length) {
        await change("settings differ: " + stale.join(", "), "set Kuma's settings " + stale.join(", "),
            () => must("setSettings", { ...settings, ...input.settings }, input.password));
    }

    let notificationID = null;
    const existing = (state.notifications || []).find((n) => n.name === "ALERT_URL");
    if (input.notification) {
        const have = existing ? JSON.parse(existing.config || "{}") : null;
        const fields = ["type", "webhookURL", "webhookContentType", "webhookCustomBody", "webhookAdditionalHeaders", "isDefault"];
        if (!have || fields.some((f) => !same(have[f], input.notification[f]))) {
            const res = await change(existing ? "the ALERT_URL notification differs" : "the ALERT_URL notification is missing",
                (existing ? "updated" : "added") + " the ALERT_URL notification",
                () => must("addNotification", input.notification, existing ? existing.id : null));
            notificationID = res ? res.id : existing && existing.id;
        } else {
            notificationID = existing.id;
        }
    } else if (existing) {
        await change("the ALERT_URL notification is still there, with ALERT_URL unset",
            "removed the ALERT_URL notification: ALERT_URL is unset", () => must("deleteNotification", existing.id));
    } else {
        say("NOTE", "ALERT_URL is unset, so a monitor going down tells nobody");
    }

    const tags = (await must("getTags")).tags || [];
    let tag = tags.find((t) => t.name === TAG);
    if (!tag && !input.check) tag = (await must("addTag", { name: TAG, color: "#2563EB" })).tag;
    const managed = declared(tag);
    for (const m of Object.values(state.monitors || {}).filter((m) => !Object.values(managed).includes(m))) {
        say("NOTE", "made by hand, so left alone: " + m.name);
    }

    const add = async (key, p) => {
        const res = await must("add", p);
        await must("addMonitorTag", tag.id, res.monitorID, key);
        return res.monitorID;
    };
    const update = async (m, p) => {
        const full = (await must("getMonitor", m.id)).monitor;
        return must("editMonitor", { ...full, ...p, id: m.id, active: full.active });
    };

    // Kuma looks a registration up over RDAP, which some registries do not
    // answer. On for one of theirs, it would log a warning at every check.
    for (const d of Object.values(input.monitors).filter((d) => d.domain_expiry)) {
        const res = await call("checkDomain", { type: d.type, url: d.url });
        if (!res.ok) {
            d.domain_expiry = false;
            say("NOTE", "the registration behind " + d.name + " is not watched: " +
                (res.meta && res.meta.publicSuffix ? "Kuma cannot look up ." + res.meta.publicSuffix : res.msg));
        }
    }

    const parents = {};
    for (const [key, name] of Object.entries(input.groups)) {
        const m = managed["group:" + key];
        const p = payload({ name, type: "group", interval: input.interval, retryInterval: 60, maxretries: 0, timeout: 48 },
            null, notificationID);
        if (!m) {
            parents[key] = await change("group " + name + " is missing", "added group " + name, () => add("group:" + key, p));
            continue;
        }
        parents[key] = m.id;
        const diff = differences(m, { name, parent: null, interval: p.interval });
        if (diff.length) {
            await change("group " + name + " differs: " + diff.join(", "), "updated group " + name + ": " + diff.join(", "),
                () => update(m, p));
        }
    }

    const ids = {};
    for (const [key, d] of Object.entries(input.monitors)) {
        const m = managed[key];
        const p = payload(d, parents[d.group] ?? null, notificationID);
        if (!m) {
            ids[key] = await change(d.name + " is missing", "added " + d.name, () => add(key, p));
            continue;
        }
        ids[key] = m.id;
        const full = (await must("getMonitor", m.id)).monitor;
        const diff = differences(full, p);
        if (diff.length) {
            await change(d.name + " differs: " + diff.join(", "), "updated " + d.name + ": " + diff.join(", "),
                () => update(m, p));
        }
        if (!m.active) say("PAUSED", d.name);
        const beats = state.beats[m.id] || [];
        const last = beats[beats.length - 1];
        if (m.active && last && last.status === 0) down(d, last);
    }

    const wanted = new Set([...Object.keys(input.monitors), ...Object.keys(input.groups).map((k) => "group:" + k)]);
    const leftovers = Object.entries(managed).filter(([key]) => !wanted.has(key))
        .sort(([a], [b]) => Number(a.startsWith("group:")) - Number(b.startsWith("group:")));
    for (const [, m] of leftovers) {
        await change(m.name + " is no longer declared", "removed " + m.name + ": no longer declared",
            () => must("deleteMonitor", m.id, false));
    }

    // Each declared maintenance, found by its title among those this made,
    // whose description says so. One paused in the UI stays paused, as a
    // monitor does. A run the window covers skips the check outright, so a
    // guest asleep in it is neither asked nor reported
    // (server/model/monitor.js L476-L478 at 2.5.13).
    await must("getMaintenanceList");
    const windows = Object.values(state.maintenance || {}).filter((w) => w.description === DECLARED);
    for (const d of input.maintenance) {
        const w = windows.find((x) => x.title === d.title);
        const want = {
            title: d.title, description: DECLARED, strategy: "cron", cron: d.cron, durationMinutes: d.durationMinutes,
            timezoneOption: "SAME_AS_SERVER", intervalDay: 1, dateRange: [], weekdays: [], daysOfMonth: [],
            timeRange: [{ hours: 0, minutes: 0 }, { hours: 0, minutes: 0 }],
        };
        let id = w && w.id;
        if (!w) {
            const res = await change("maintenance " + d.title + " is missing", "added maintenance " + d.title,
                () => must("addMaintenance", { ...want, active: true }));
            id = res && res.maintenanceID;
        } else {
            const diff = ["strategy", "cron", "durationMinutes", "timezoneOption"].filter((k) => !same(w[k], want[k]));
            if (diff.length) {
                await change("maintenance " + d.title + " differs: " + diff.join(", "),
                    "updated maintenance " + d.title + ": " + diff.join(", "),
                    () => must("editMaintenance", { ...want, id: w.id, active: w.active }));
            }
            if (!w.active) say("PAUSED", "maintenance " + d.title);
        }
        const wantIDs = d.groups.map((g) => parents[g]).filter((x) => x).sort((a, b) => a - b);
        const haveIDs = id ? ((await must("getMonitorMaintenance", id)).monitors || []).map((m) => m.id).sort((a, b) => a - b) : [];
        if (id && !same(haveIDs, wantIDs)) {
            await change("maintenance " + d.title + " covers other groups", "updated maintenance " + d.title + ": the groups it covers",
                () => must("addMonitorMaintenance", id, wantIDs.map((x) => ({ id: x }))));
        }
    }
    for (const w of windows.filter((x) => !input.maintenance.some((d) => d.title === x.title))) {
        await change("maintenance " + w.title + " is no longer declared", "removed maintenance " + w.title + ": no longer declared",
            () => must("deleteMaintenance", w.id));
    }

    // The status page lists every declared monitor under its group, shows no
    // URL, tag or certificate, and looks as the file says. Which groups and
    // monitors it shows is read from Kuma's own public answer, as the
    // dashboard reads it.
    const page = input.status_page;
    if (page) {
        // In the order declared: the keys above arrive sorted.
        const want = input.order.groups.map((key) => ({
            name: input.groups[key],
            ids: input.order.monitors.filter((k) => input.monitors[k] && input.monitors[k].group === key && ids[k])
                .map((k) => ids[k]),
        })).filter((g) => g.ids.length);
        let config = null;
        const found = await call("getStatusPage", page.slug);
        if (found && found.ok) {
            config = found.config;
        } else {
            await change("the status page " + page.slug + " is missing", "added the status page " + page.slug, async () => {
                await must("addStatusPage", page.title, page.slug);
                config = (await must("getStatusPage", page.slug)).config;
            });
        }
        if (config) {
            const res = await fetch("http://127.0.0.1:3001/api/status-page/" + page.slug, { signal: AbortSignal.timeout(10000) });
            if (!res.ok) throw new Error("the status page " + page.slug + " answered " + res.status);
            const have = ((await res.json()).publicGroupList || []).map((g) => ({
                id: g.id, name: g.name, ids: (g.monitorList || []).map((m) => m.id),
                urls: (g.monitorList || []).some((m) => m.sendUrl),
            }));
            const stale = [];
            if (config.title !== page.title) stale.push("title");
            if (!same(have.map((g) => [g.name, g.ids]), want.map((g) => [g.name, g.ids]))) stale.push("monitors");
            if (have.some((g) => g.urls) || config.showTags || config.showCertificateExpiry) stale.push("what it shows");
            if (config.theme !== page.theme || (config.customCSS || "") !== page.css) stale.push("look");
            // Kuma keeps a logo it was sent as /upload/logo<id>.png, the time
            // it was saved after it, and serves that file itself, so the file
            // it serves is what is compared. Without a logo declared, the page
            // shows Kuma's own.
            const icon = config.icon || "";
            let logo = icon !== "" && icon !== "/icon.svg";
            if (page.logo) {
                const at = /^\/upload\/[^?#]+/.exec(icon);
                const got = at && await fetch("http://127.0.0.1:3001" + at[0], { signal: AbortSignal.timeout(10000) });
                const sum = got && got.ok
                    ? require("crypto").createHash("sha256").update(Buffer.from(await got.arrayBuffer())).digest("hex") : "";
                logo = sum !== page.logoSha256;
            }
            if (logo) stale.push("logo");
            if (stale.length) {
                await change("the status page " + page.slug + " differs: " + stale.join(", "),
                    "updated the status page " + page.slug + ": " + stale.join(", "),
                    () => must("saveStatusPage", page.slug, {
                        ...config, slug: page.slug, title: page.title, theme: page.theme, customCSS: page.css,
                        showTags: false, showCertificateExpiry: false,
                        analyticsType: config.analyticsType ?? null,
                        domainNameList: Array.isArray(config.domainNameList) ? config.domainNameList : [],
                    }, logo ? page.logoData || "" : icon, want.map((g) => ({
                        id: (have.find((h) => h.name === g.name) || {}).id, name: g.name,
                        monitorList: g.ids.map((id) => ({ id, sendUrl: false })),
                    }))));
            }
        }
    }
    say("DONE", drift);
    return input.check && drift ? 1 : 0;
}

main().then((code) => { socket.close(); process.exit(code); })
      .catch((e) => { say("ERROR", e.message); socket.close(); process.exit(2); });
JS
)"

stage="$(mktemp -d)"
trap 'rm -rf "${stage}"' EXIT
if ! render_trees "${ROOT}" "${stage}" uptime-kuma >/dev/null 2>"${stage}/.err"; then
  echo "the monitors did not render:" >&2
  sed 's/^/  /' "${stage}/.err" >&2
  exit 2
fi

if [[ ${MODE} == expected ]]; then
  python3 -c "${DECLARED_PY}" expected "${stage}/uptime-kuma" "${ROOT}/config/static/uptime-kuma"
  exit $?
fi

input="$(KUMA_USER="${KUMA_USER}" KUMA_MODE="${MODE}" KUMA_NOT_INSTALLED="${NOT_INSTALLED}" \
  python3 -c "${DECLARED_PY}" input "${stage}/uptime-kuma" "${ROOT}/config/static/uptime-kuma")" || exit 2

# Kuma runs its migrations on a first start before it listens.
# stdin is /dev/null: from a terminal, a podman exec under timeout is stopped
# by SIGTTIN when it reads stdin, and would never answer in time.
reachable() {
  timeout -k 10 30 podman exec gw-uptime-kuma node -e '
    fetch("http://127.0.0.1:3001/api/entry-page", { signal: AbortSignal.timeout(10000) })
      .then((r) => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1));' </dev/null >/dev/null 2>&1
}
if [[ ${MODE} != converge ]]; then
  reachable || { echo "could not reach Uptime Kuma: gw-uptime-kuma is down, or still starting"; exit 2; }
else
  began=${SECONDS}
  until reachable; do
    if (( SECONDS - began >= READY_TIMEOUT )); then
      echo "    Uptime Kuma did not answer within ${READY_TIMEOUT}s: ../tools/stack.sh . logs uptime-kuma" >&2
      exit 1
    fi
    (( SECONDS - began < 5 )) && echo "    waiting for Uptime Kuma to start"
    sleep 5
  done
fi

result="$(printf '%s' "${input}" | timeout -k 10 600 podman exec -i gw-uptime-kuma node -e "${CLIENT_JS}" 2>&1)"
status=$?
if (( status == 124 || status == 137 )); then
  result="ERROR=Uptime Kuma had not finished answering after 10 minutes"
  status=2
fi
# Why a push monitor's job went quiet, from its own units: a timer that is not
# running, or a last run that failed, with the first breach a health check
# found, which it writes as it fails. Its push alone reports it, and only after
# a run that passed.
quiet_job() {
  local job="$1" result file breaches=()
  if ! systemctl is-active --quiet "${job}.timer" 2>/dev/null; then
    echo "${job}.timer is not running, so nothing reports. setup's schedule step installs it."
    return 0
  fi
  result="$(systemctl show -p Result --value "${job}.service" 2>/dev/null)" || result=""
  case "${result}" in
    success) echo "${job}.service's last run passed, so its report did not reach Uptime Kuma." ;;
    timeout) echo "${job}.service's last run overran its time limit." ;;
    exit-code) echo "${job}.service's last run failed." ;;
    "") echo "systemd knows no ${job}.service." ;;
    *) echo "${job}.service's last run ended in ${result}." ;;
  esac
  file="/run/selfhost-health/${job%-health}.breaches"
  if [[ "${result}" == exit-code && "${job}" == *-health && -r "${file}" ]]; then
    mapfile -t breaches <"${file}"
    if (( ${#breaches[@]} > 1 )); then
      echo "It found ${#breaches[@]} breaches, the first: ${breaches[0]}."
    elif (( ${#breaches[@]} )); then
      echo "It found a breach: ${breaches[0]}."
    fi
  fi
  echo "journalctl -u ${job}.service says more."
}

indent=""
[[ ${MODE} == converge ]] && indent="    "
# Monitors down for the same reason in the same group are named on one line: a
# VM asleep has every one of its services time out. Those of a VM not installed
# yet are only counted, under no reason.
down_keys=() down_names=() down_count=()
down_notes() {
  local i key are
  for ((i = 0; i < ${#down_keys[@]}; i++)); do
    key="${down_keys[i]}"
    if [[ "${key}" == *$'\t' ]]; then
      are=are
      ((down_count[i] > 1)) || are=is
      echo "${indent}note: ${key%$'\t'} is not installed yet, so ${down_count[i]} of its monitors ${are} down: make proxmox-vm installs it"
    elif ((down_count[i] == 1)); then
      echo "${indent}note: down now: ${down_names[i]}: ${key#*$'\t'}"
    else
      echo "${indent}note: down now in ${key%%$'\t'*}, ${down_count[i]} monitors: ${down_names[i]}: ${key#*$'\t'}"
    fi
  done
  down_keys=() down_names=() down_count=()
}
while IFS= read -r line; do
  case "${line}" in
    CHANGED=*) echo "${indent}${line#CHANGED=}" ;;
    DRIFT=*)   echo "${indent}${line#DRIFT=}" ;;
    PAUSED=*)  echo "${indent}note: paused in the UI, and left paused: ${line#PAUSED=}" ;;
    DOWN=*)
      IFS=$'\t' read -r name why job group vm <<<"${line#DOWN=}"
      [[ " ${NOT_INSTALLED} " != *" ${vm} "* ]] || group="the ${vm/#renovate/Renovate} VM" why=""
      if [[ "${job}" != "-" ]]; then
        echo "${indent}note: down now: ${name}: ${why}"
        while IFS= read -r reason; do echo "${indent}  ${reason}"; done < <(quiet_job "${job}")
      else
        key="${group}"$'\t'"${why}"
        for ((i = 0; i < ${#down_keys[@]}; i++)); do
          [[ "${down_keys[i]}" == "${key}" ]] && break
        done
        if ((i == ${#down_keys[@]})); then
          down_keys+=("${key}") down_names+=("") down_count+=(0)
        fi
        down_count[i]=$((down_count[i] + 1))
        down_names[i]+="${down_names[i]:+, }${name}"
      fi ;;
    LOOK=*)
      IFS=$'\t' read -r group up total held <<<"${line#LOOK=}"
      if ((held)); then held=", and ${held} under maintenance, so not asked"; else held=""; fi
      echo "${group}: ${up} of ${total} monitors up${held}" ;;
    NOTE=*)    echo "${indent}note: ${line#NOTE=}" ;;
    REFUSED=*) echo "${indent}Uptime Kuma refused the login: ${line#REFUSED=}" >&2 ;;
    ERROR=*)   echo "${indent}Uptime Kuma: ${line#ERROR=}" >&2 ;;
    DONE=0)    down_notes; [[ ${MODE} == converge ]] && echo "${indent}Uptime Kuma already matches its monitors" ;;
    DONE=*)    down_notes; [[ ${MODE} == converge ]] && echo "${indent}Uptime Kuma matches its monitors" ;;
  esac
done <<<"${result}"
down_notes
exit "${status}"
