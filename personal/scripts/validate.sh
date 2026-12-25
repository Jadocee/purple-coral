#!/usr/bin/env bash
# Pre-flight checks. Run before every change, not just the first. setup.sh
# runs it before it touches the host, and make up, restart and update before
# they start anything.
#
# Every check here enforces something AGENTS.md records, and each one can
# fail: a check that could not run says so and never counts as a pass. Do not
# disable a check to make a change pass. Change the check, and say why in
# AGENTS.md.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/validate-lib.sh
source "${STACK_TOOLS}/validate-lib.sh"
env_checks

# --- the values themselves ------------------------------------------------------
KNOWN_PROFILES="${KNOWN_PROFILES}" RUN_ONLY_PROFILES="${RUN_ONLY_PROFILES}" \
  PERSONAL_RANGE="${PERSONAL_RANGE}" values_check <<'VALUES'
import datetime, ipaddress, os, re, sys, urllib.parse
sys.path.insert(0, os.environ["STACK_TOOLS"])
from envcheck import Values, parsed, sso_secret
v = Values(".env")
env, fail, note = v.env, v.fail, v.note
profiles = v.profiles(os.environ["KNOWN_PROFILES"].split(), os.environ["RUN_ONLY_PROFILES"].split())

# setup.sh generates each of these once, and never one a database already
# holds. Inbox Zero's, Nametag's and openNutrition's only while their profile
# is on.
generated = """GHOSTFOLIO_DB_PASSWORD GHOSTFOLIO_REDIS_PASSWORD GHOSTFOLIO_ACCESS_TOKEN_SALT
GHOSTFOLIO_JWT_SECRET""".split()
if "inbox" in profiles:
    generated += """INBOX_ZERO_DB_PASSWORD INBOX_ZERO_EMAIL_ENCRYPT_SECRET INBOX_ZERO_EMAIL_ENCRYPT_SALT
INBOX_ZERO_AUTH_SECRET INBOX_ZERO_INTERNAL_API_KEY INBOX_ZERO_CRON_SECRET INBOX_ZERO_PUBSUB_TOKEN
INBOX_ZERO_KV_TOKEN INBOX_ZERO_CACHE_PASSWORD""".split()
# Nametag's likewise, only while circle is on, openNutrition's while nutrition
# is and Dawarich's while places is.
if "circle" in profiles:
    generated += "NAMETAG_DB_PASSWORD NAMETAG_AUTH_SECRET NAMETAG_CRON_SECRET".split()
if "nutrition" in profiles:
    generated.append("OPENNUTRITION_DB_PASSWORD")
if "places" in profiles:
    generated += "DAWARICH_DB_PASSWORD DAWARICH_SECRET_KEY_BASE DAWARICH_CACHE_PASSWORD".split()
v.required("""TZ DOMAIN CURRENCY LAN_IF VM_PERSONAL_HOST PI_LAN_IP ADMIN_SUBNET DNS_SERVERS
CONFIG_ROOT PUID PGID UMASK COMPOSE_FILE BACKUP_DEST BACKUP_KEEP""".split(), generated)
v.placeholders()
v.vm("VM_PERSONAL_HOST", os.environ["PERSONAL_RANGE"])
v.domain()
v.account()
v.roots()

# --- secrets --------------------------------------------------------------------
# setup.sh makes each of these 32 hex characters: most databases' sit inside
# their app's DATABASE_URL, and one cache's inside a REDIS_URL, where anything
# else would need escaping.
for k, why in (("GHOSTFOLIO_DB_PASSWORD", ", as DATABASE_URL carries it unescaped"), ("GHOSTFOLIO_REDIS_PASSWORD", ""),
               ("NAMETAG_DB_PASSWORD", ", as DATABASE_URL carries it unescaped"),
               ("OPENNUTRITION_DB_PASSWORD", ", as DATABASE_URL carries it unescaped"),
               ("DAWARICH_DB_PASSWORD", ""), ("DAWARICH_CACHE_PASSWORD", ", as REDIS_URL carries it unescaped")):
    if env.get(k) and not re.fullmatch(r"[0-9a-f]{32,}", env[k]):
        fail(f"{k} is not 32 or more lowercase hex characters, the form setup.sh generates{why}")
# Nametag refuses to start with a session key under 32 characters or a cron
# secret under 16 (lib/env.ts at 0.70.0). Dawarich starts with any key, and
# warns of one shape alone, CHANGE_ME, which its own Compose file ships.
for k, least in (("GHOSTFOLIO_ACCESS_TOKEN_SALT", 32), ("GHOSTFOLIO_JWT_SECRET", 32), ("NAMETAG_AUTH_SECRET", 32),
                 ("NAMETAG_CRON_SECRET", 16), ("DAWARICH_SECRET_KEY_BASE", 64)):
    if env.get(k) and len(env[k]) < least:
        fail(f"{k} is shorter than {least} characters")
# Wallos makes its one account in this, and Ghostfolio takes it as each
# account's base currency: both read an ISO 4217 code, upper case, and
# Ghostfolio quotes nothing in a currency its data provider does not list.
currency = env.get("CURRENCY", "")
if currency and not re.fullmatch(r"[A-Z]{3}", currency):
    fail(f"CURRENCY is {currency!r}, not an ISO 4217 code such as AUD: three capital letters")

# --- single sign-on -------------------------------------------------------------
# Every client is the gateway's: its access.yaml fixes each ID, and each
# secret is what ../tools/sso-secret.py derives from the seed the two hold,
# the gateway's PERSONAL_SSO_SEED and SSO_SEED here, so its .env and this one
# hold the same value and only the seed is copied. setup.sh's env step, which
# make reload runs, fills each one that is empty. Each app refuses to start
# without its own, so the core's four are required, Nametag's while circle is
# on and openGym's while gym is. Inbox Zero's, while inbox is on, is too:
# without it the image's start writes no client, and Google's sign-in would
# be the one left. Dawarich's is while places is on: it starts without one,
# and then has no way in, as its passwords are off.
sso = sso_secret()
seed = env.get("SSO_SEED", "")
if sso.unset(seed):
    seed = ""
elif not re.fullmatch(r"[A-Za-z0-9._~-]{32,}", seed):
    fail("SSO_SEED is not 32 or more of A-Z a-z 0-9 . _ ~ -, which the gateway's validate.sh holds its"
         " PERSONAL_SSO_SEED to")
clients = {"ACTUAL": "actual", "GHOSTFOLIO": "ghostfolio", "WALLOS": "wallos", "LINKDING": "linkding"}
if "circle" in profiles:
    clients["NAMETAG"] = "nametag"
if "gym" in profiles:
    clients["OPENGYM"] = "opengym"
if "inbox" in profiles:
    clients["INBOX_ZERO"] = "inbox_zero"
if "places" in profiles:
    clients["DAWARICH"] = "dawarich"
assert set(clients.values()) <= set(sso.CLIENTS["personal"]), "a client here that tools/sso-secret.py does not derive"
for app, cid in clients.items():
    if env.get(f"{app}_SSO_CLIENT_ID") != cid:
        fail(f"{app}_SSO_CLIENT_ID is {env.get(app + '_SSO_CLIENT_ID', '')!r}, not {cid!r}, the client the gateway's"
             " access.yaml declares")
    secret = env.get(f"{app}_SSO_CLIENT_SECRET", "")
    if not secret and not seed:
        fail(f"{app}_SSO_CLIENT_SECRET and SSO_SEED are both empty: bring the gateway's PERSONAL_SSO_SEED here by"
             " its make vm-env piped into make env-import, and make reload derives the secret")
    elif not secret:
        note(f"{app}_SSO_CLIENT_SECRET is empty: setup.sh's env step derives it from SSO_SEED, which make reload runs")
    elif not re.fullmatch(r"[A-Za-z0-9._~-]{32,}", secret):
        fail(f"{app}_SSO_CLIENT_SECRET is not 32 or more of A-Z a-z 0-9 . _ ~ -, which the gateway's validate.sh"
             f" holds its {app}_OIDC_CLIENT_SECRET to")
    elif seed and secret != sso.derive(seed, cid):
        note(f"{app}_SSO_CLIENT_SECRET is not what SSO_SEED derives, so it was set by hand: it signs in while the"
             f" gateway's {app}_OIDC_CLIENT_SECRET holds the same value. Empty both, and each side's make reload"
             " derives the pair from the seed")
# One value in two places is one secret: revoking either revokes both.
secrets = [k for k in generated + ["SSO_SEED"] + [f"{a}_SSO_CLIENT_SECRET" for a in clients] if env.get(k)]
for i, a in enumerate(secrets):
    for b in secrets[i + 1:]:
        if env[a] == env[b]:
            fail(f"{a} and {b} are the same value. Each must be replaceable on its own")

# --- Nametag's mail -------------------------------------------------------------
# Nametag will not start with any of a port, an account or a password and no
# host (lib/env.ts at 0.70.0), so without a host all three stay empty. With
# one, it sends by nodemailer: TLS from the first byte when secure, else
# STARTTLS, which SMTP_REQUIRE_TLS makes it insist on. The firewall lets it
# reach 465 and 587 on the internet alone.
nt = {k: env.get("NAMETAG_MAIL_" + k, "") for k in ("HOST", "PORT", "SECURE", "USERNAME", "PASSWORD", "FROM_ADDRESS")}
if not nt["HOST"]:
    stray = [f"NAMETAG_MAIL_{k}" for k in ("PORT", "USERNAME", "PASSWORD") if nt[k]]
    if stray:
        fail(", ".join(stray) + " set while NAMETAG_MAIL_HOST is empty: Nametag will not start with either and no host."
             " Empty them, or set the host")
    elif "circle" in profiles:
        note("Nametag's mail is off: its reminders wait on its dashboard, unsent, until NAMETAG_MAIL_HOST is set")
else:
    if (nt["PORT"], nt["SECURE"]) not in (("465", "true"), ("587", "false")):
        fail(f"NAMETAG_MAIL_PORT={nt['PORT']!r} with NAMETAG_MAIL_SECURE={nt['SECURE']!r}: 465 with true, TLS from the"
             " first byte, or 587 with false, STARTTLS, are what the firewall and Nametag allow")
    if not re.fullmatch(r"[^@\s]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+", nt["FROM_ADDRESS"]):
        fail(f"NAMETAG_MAIL_FROM_ADDRESS={nt['FROM_ADDRESS']!r} is not a mail address, and with a host Nametag sends every"
             f" mail from it")
    if parsed(ipaddress.ip_address, nt["HOST"]) and not ipaddress.ip_address(nt["HOST"]).is_global:
        fail(f"NAMETAG_MAIL_HOST={nt['HOST']} is not on the internet, where the firewall lets Nametag's mail go, and nowhere else")

# --- openNutrition's contact ----------------------------------------------------
# A mail address, or empty: it goes into the User-Agent of every Open Food
# Facts lookup and onto the privacy page, so nothing else belongs there.
contact = env.get("OPENNUTRITION_CONTACT", "")
if contact and not re.fullmatch(r"[^@\s()]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+", contact):
    fail(f"OPENNUTRITION_CONTACT={contact!r} is not a mail address, which Open Food Facts asks each app to send")
elif not contact and "nutrition" in profiles:
    note("OPENNUTRITION_CONTACT is empty: openNutrition's lookups name no contact, which Open Food Facts asks for")

# --- Dawarich's administrator ---------------------------------------------------
# The address of the one account scripts/places.sh keeps as its administrator,
# or empty for nobody.
keeper = env.get("DAWARICH_ADMIN_EMAIL", "")
if keeper and not re.fullmatch(r"[^@\s'\"]+@[^@\s'\"]+", keeper):
    fail(f"DAWARICH_ADMIN_EMAIL={keeper!r} is not a mail address: it is the one that person has in Authentik, or empty for"
         " nobody")
elif keeper and "places" in profiles:
    note("DAWARICH_ADMIN_EMAIL names an administrator of Dawarich, who can open the other's key, and so all their phone"
         " has recorded")

# --- the household ledger -------------------------------------------------------
# Empty is allowed while the mirror is off. A value that is set is checked as
# the job checks it (tools/household/src/config.js), so a mistake is named
# here rather than by the first run of the timer.
def h(k): return env.get("HOUSEHOLD_" + k, "")
mirror = h("MIRROR") or "false"
if mirror not in ("true", "false"):
    fail("HOUSEHOLD_MIRROR must be true or false")
if mirror == "true":
    lacking = ["HOUSEHOLD_" + k for k in ("SINCE", "SPLIT", "A_NAME", "A_BUDGET", "A_ACCOUNTS", "A_SETTLE_MATCH",
                                         "B_NAME", "B_BUDGET", "B_ACCOUNTS", "B_SETTLE_MATCH") if not h(k)]
    if lacking:
        fail("HOUSEHOLD_MIRROR is true, and the mirror needs " + ", ".join(lacking) + " (docs/06-household.md, section 3)")
    # make household makes the job's session and writes it here.
    if not h("TOKEN"):
        note("HOUSEHOLD_MIRROR is true and HOUSEHOLD_TOKEN is empty: make household makes the job's session, which the"
             " mirror signs in with (docs/06-household.md, section 3)")
    if not env.get("ALERT_URL"):
        note("HOUSEHOLD_MIRROR is true and ALERT_URL is empty: a mirror that fails, or IOU accounts that disagree, tell no one")
# Actual makes every session token a UUID (accounts/openid.ts at 26.12.0).
if h("TOKEN") and not re.fullmatch(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", h("TOKEN")):
    fail("HOUSEHOLD_TOKEN is not a session token, which Actual makes a UUID: empty it, and make household makes the job's"
         " own (docs/06-household.md, section 3)")
if h("SINCE"):
    try:
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", h("SINCE")):
            raise ValueError
        datetime.date.fromisoformat(h("SINCE"))
    except ValueError:
        fail(f"HOUSEHOLD_SINCE={h('SINCE')!r} is not a day as YYYY-MM-DD")
if h("SPLIT") and not (re.fullmatch(r"[0-9]{1,2}", h("SPLIT")) and 1 <= int(h("SPLIT")) <= 99):
    fail(f"HOUSEHOLD_SPLIT={h('SPLIT')!r} is not A's whole percentage, from 1 to 99")
for p, o in (("A", "B"), ("B", "A")):
    if len(h(p + "_NAME")) > 40:
        fail(f"HOUSEHOLD_{p}_NAME is longer than 40 characters")
    if re.search(r"\s", h(p + "_USER")):
        fail(f"HOUSEHOLD_{p}_USER holds a space: it is the Authentik username the partner signs in to Actual with")
    if h(p + "_USER") == "actual-bot":
        fail(f"HOUSEHOLD_{p}_USER is actual-bot, the job's own account, which no partner signs in as")
    names = h(p + "_ACCOUNTS")
    accounts = [a.strip() for a in names.split(",")] if names else []
    if any(not a for a in accounts):
        fail(f"HOUSEHOLD_{p}_ACCOUNTS has an empty name between commas: the names are comma-separated, so an account"
             " whose name holds a comma cannot be listed: rename it in Actual")
    if len(set(accounts)) != len(accounts):
        fail(f"HOUSEHOLD_{p}_ACCOUNTS names an account twice")
    if h(o + "_NAME") and f"IOU {h(o + '_NAME')}" in accounts:
        fail(f"HOUSEHOLD_{p}_ACCOUNTS lists IOU {h(o + '_NAME')}, the IOU account itself: shares would be split into it again")
    # Matched anywhere in a bank's description, in any case.
    if h(p + "_SETTLE_MATCH") and len(h(p + "_SETTLE_MATCH")) < 4:
        fail(f"HOUSEHOLD_{p}_SETTLE_MATCH is shorter than 4 characters, which would match ordinary purchases")
if h("A_NAME") and h("A_NAME").lower() == h("B_NAME").lower():
    fail("HOUSEHOLD_A_NAME and HOUSEHOLD_B_NAME are the same name")
if h("A_BUDGET") and h("A_BUDGET") == h("B_BUDGET"):
    fail("HOUSEHOLD_A_BUDGET and HOUSEHOLD_B_BUDGET name the same budget")
if h("A_USER") and h("A_USER") == h("B_USER"):
    fail("HOUSEHOLD_A_USER and HOUSEHOLD_B_USER name the same account")
# The joint budget (docs/06-household.md, section 12).
if h("JOINT_BUDGET") and h("JOINT_BUDGET") in (h("A_BUDGET"), h("B_BUDGET")):
    fail("HOUSEHOLD_JOINT_BUDGET names a partner's own budget")
if (h("JOINT_OWNER") or "A") not in ("A", "B"):
    fail(f"HOUSEHOLD_JOINT_OWNER={h('JOINT_OWNER')!r} is not A or B")

# Up's feed (docs/06-household.md, section 11), checked as up-fetch and the
# job check it (tools/up-fetch/src/config.rs and tools/household/src/config.js):
# a partner is fed with a token, accounts and a cut-over date together, or with
# none of them.
up = h("UP") or "false"
if up not in ("true", "false"):
    fail("HOUSEHOLD_UP must be true or false")
if (h("UP_TAGS") or "true") not in ("true", "false"):
    fail("HOUSEHOLD_UP_TAGS must be true or false")
def up_map(var, raw, iou):
    pairs = [x.split("=") for x in raw.split(",")] if raw else []
    if any(len(x) != 2 or not x[0].strip() or not x[1].strip() for x in pairs):
        fail(f"{var} is not Up name=Actual name, comma-separated")
        return
    ups, actuals = [x[0].strip() for x in pairs], [x[1].strip() for x in pairs]
    if len(set(ups)) != len(ups):
        fail(f"{var} names an Up account twice")
    if len(set(actuals)) != len(actuals):
        fail(f"{var} feeds two Up accounts into one Actual account")
    if iou and iou in actuals:
        fail(f"{var} feeds into {iou}, the IOU account itself")


def up_day(var, since):
    try:
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", since):
            raise ValueError
        datetime.date.fromisoformat(since)
    except ValueError:
        fail(f"{var}={since!r} is not a day as YYYY-MM-DD")


joint_raw, joint_since = h("JOINT_UP_ACCOUNTS"), h("JOINT_UP_SINCE")
fed, readers = [], []
for p, o in (("A", "B"), ("B", "A")):
    token, raw, since = h(p + "_UP_TOKEN"), h(p + "_UP_ACCOUNTS"), h(p + "_UP_SINCE")
    if not (token or raw or since):
        continue
    if re.search(r"\s", token):
        fail(f"HOUSEHOLD_{p}_UP_TOKEN holds a space: copy the token alone")
    elif token and not re.fullmatch(r"[!-~]+", token):
        fail(f"HOUSEHOLD_{p}_UP_TOKEN holds a character no Up token has: copy the token alone")
    # A token alone reads the joint accounts and feeds nothing of the partner's.
    if token and not raw and not since and joint_raw:
        readers.append(p)
        continue
    lacking = [f"HOUSEHOLD_{p}_UP_{k}" for k, v in (("TOKEN", token), ("ACCOUNTS", raw), ("SINCE", since)) if not v]
    if lacking:
        fail(f"HOUSEHOLD_{p}'s Up feed lacks " + ", ".join(lacking) + ": a partner is fed with all three, or none")
    else:
        fed.append(p)
        readers.append(p)
    up_map(f"HOUSEHOLD_{p}_UP_ACCOUNTS", raw, f"IOU {h(o + '_NAME')}" if h(o + "_NAME") else "")
    if since:
        up_day(f"HOUSEHOLD_{p}_UP_SINCE", since)
if joint_raw or joint_since:
    if not (joint_raw and joint_since):
        fail("HOUSEHOLD_JOINT_UP_ACCOUNTS and HOUSEHOLD_JOINT_UP_SINCE go together: the joint accounts are fed with both, or neither")
    if not h("JOINT_BUDGET"):
        fail("HOUSEHOLD_JOINT_UP_ACCOUNTS is set, and HOUSEHOLD_JOINT_BUDGET, the budget it feeds, is empty")
    if not readers:
        fail("HOUSEHOLD_JOINT_UP_ACCOUNTS is set, and neither partner has an Up token to read it with")
    up_map("HOUSEHOLD_JOINT_UP_ACCOUNTS", joint_raw, "")
    if joint_since:
        up_day("HOUSEHOLD_JOINT_UP_SINCE", joint_since)
if up == "true":
    if not fed and not joint_raw:
        fail("HOUSEHOLD_UP is true, and no partner has an Up token, accounts and a cut-over date, nor the joint accounts"
             " a token to read them with (docs/06-household.md, section 11)")
    if mirror != "true":
        note("HOUSEHOLD_UP is true and HOUSEHOLD_MIRROR is false: the feed runs only by hand, make feeds")

# The rent book (docs/06-household.md, section 13), checked as the job checks
# it (tools/household/src/config.js). Its timer runs while HOUSEHOLD_RENT is
# true, which needs the reference and the last statement.
rent = h("RENT") or "false"
if rent not in ("true", "false"):
    fail("HOUSEHOLD_RENT must be true or false")
if rent == "true":
    lacking = ["HOUSEHOLD_" + k for k in ("A_NAME", "A_BUDGET", "B_NAME", "B_BUDGET", "RENT_REFERENCE", "RENT_STATEMENT",
                                         "RENT_OWING", "RENT_WEEKLY") if not h(k)]
    if lacking:
        fail("HOUSEHOLD_RENT is true, and the rent book needs " + ", ".join(lacking) + " (docs/06-household.md, section 13)")
    if not h("TOKEN"):
        note("HOUSEHOLD_RENT is true and HOUSEHOLD_TOKEN is empty: make household makes the job's session, which the"
             " rent book signs in with (docs/06-household.md, section 3)")
    if not env.get("HOUSEHOLD_ALERT_URL") and not env.get("ALERT_URL"):
        note("HOUSEHOLD_RENT is true, and HOUSEHOLD_ALERT_URL and ALERT_URL are empty: the rent book keeps its schedule"
             " and page in Actual, and sends no notice")
    notice_url = env.get("HOUSEHOLD_ALERT_URL") or env.get("ALERT_URL", "")
    notice_host = (urllib.parse.urlsplit(notice_url).hostname or "").lower()
    domain = env.get("DOMAIN", "").lower()
    if notice_url and h("RENT_ALERT_AMOUNTS") != "false" and not (
            domain and (notice_host == domain or notice_host.endswith("." + domain))):
        if h("RENT_ALERT_AMOUNTS") == "true":
            note("HOUSEHOLD_RENT_ALERT_AMOUNTS is true and the rent notices go to another service's URL, which is told"
                 " each amount and an account's name")
        else:
            note("the rent notices go to another service's URL, so they carry no amount: the Pi's own ntfy is told"
                 " them (the gateway's make ntfy, then make vm-env VM=personal | make env-import)")
rent_budget = h("RENT_BUDGET") or "A"
if rent_budget not in ("A", "B", "JOINT"):
    fail(f"HOUSEHOLD_RENT_BUDGET={rent_budget!r} is not A, B or JOINT")
elif rent_budget == "JOINT" and not h("JOINT_BUDGET"):
    fail("HOUSEHOLD_RENT_BUDGET is JOINT, and HOUSEHOLD_JOINT_BUDGET is empty")
# Matched anywhere in a payment's imported payee or notes, in any case.
for k in ("RENT_REFERENCE", "RENT_OTHER_REFERENCE"):
    if h(k) and len(h(k).strip()) < 4:
        fail(f"HOUSEHOLD_{k} is shorter than 4 characters, which would match ordinary payments")
if h("RENT_OTHER_REFERENCE") and h("RENT_OTHER_REFERENCE").strip().lower() == h("RENT_REFERENCE").strip().lower():
    fail("HOUSEHOLD_RENT_OTHER_REFERENCE is HOUSEHOLD_RENT_REFERENCE, so no payment could tell the two accounts apart")
if (h("RENT_OTHER_OWING") or h("RENT_OTHER_WEEKLY")) and not h("RENT_OTHER_REFERENCE"):
    fail("HOUSEHOLD_RENT_OTHER_OWING and HOUSEHOLD_RENT_OTHER_WEEKLY need HOUSEHOLD_RENT_OTHER_REFERENCE, the non-rent"
         " account's own reference")
elif h("RENT_OTHER_REFERENCE") and not h("RENT_OTHER_OWING"):
    fail("HOUSEHOLD_RENT_OTHER_REFERENCE is set, and HOUSEHOLD_RENT_OTHER_OWING, the non-rent account's balance on the"
         " statement, is empty")
# Dollars and cents, as rentbook.js's centsOf reads them.
for k, signed, positive in (("RENT_OWING", True, False), ("RENT_WEEKLY", False, True),
                            ("RENT_OTHER_OWING", True, False), ("RENT_OTHER_WEEKLY", False, False)):
    value = h(k).strip()
    m = re.fullmatch(r"(-?)(\d{1,7})(?:\.(\d{1,2}))?", value)
    if value and (not m or (m.group(1) and not signed) or (positive and not int(m.group(2) + (m.group(3) or "0")))):
        fail(f"HOUSEHOLD_{k}={value!r} is not an amount, such as "
             + ("1234.50 or -80.00 in credit" if signed else "455.00"))
if h("RENT_STATEMENT"):
    try:
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", h("RENT_STATEMENT")):
            raise ValueError
        statement = datetime.date.fromisoformat(h("RENT_STATEMENT"))
    except ValueError:
        fail(f"HOUSEHOLD_RENT_STATEMENT={h('RENT_STATEMENT')!r} is not a day as YYYY-MM-DD")
    else:
        # Today in TZ, as the job reads it. A TZ no zone file knows is
        # failed below, by systemd's own parser.
        try:
            import zoneinfo
            here = datetime.datetime.now(zoneinfo.ZoneInfo(env.get("TZ") or "UTC")).date()
        except Exception:
            here = datetime.date.today()
        if statement > here:
            fail(f"HOUSEHOLD_RENT_STATEMENT={statement} is after today, {here}")
weekdays = ("sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday")
day_name = (h("RENT_CHARGE_DAY") or "Monday").strip().lower()
if not any(w == day_name or (len(day_name) == 3 and w.startswith(day_name)) for w in weekdays):
    fail(f"HOUSEHOLD_RENT_CHARGE_DAY={h('RENT_CHARGE_DAY')!r} is not a weekday, such as Monday")
every_raw = h("RENT_EVERY") or "14"
every_ok = bool(re.fullmatch(r"\d+", every_raw)) and int(every_raw) in (7, 14, 21, 28)
if not every_ok:
    fail(f"HOUSEHOLD_RENT_EVERY={every_raw!r} is not 7, 14, 21 or 28 days")
remind_raw = h("RENT_REMIND") or "2"
if not re.fullmatch(r"\d{1,2}", remind_raw) or int(remind_raw) >= (int(every_raw) if every_ok else 7):
    fail(f"HOUSEHOLD_RENT_REMIND={remind_raw!r} is not a whole number of days fewer than HOUSEHOLD_RENT_EVERY")
funds = [x.strip() for x in h("RENT_FUNDS").split(",")] if h("RENT_FUNDS") else []
if any(not x for x in funds):
    fail("HOUSEHOLD_RENT_FUNDS has an empty name between commas")
if len(set(funds)) != len(funds):
    fail("HOUSEHOLD_RENT_FUNDS names an account twice")
if h("RENT_ALERT_AMOUNTS") not in ("", "true", "false"):
    fail("HOUSEHOLD_RENT_ALERT_AMOUNTS must be empty, true or false")

# The bills (docs/06-household.md, section 14), checked as the job checks
# them (tools/household/src/config.js). Their timer runs while HOUSEHOLD_BILLS
# is true, and the profile bills serves the calendar each run writes, at the
# address HOUSEHOLD_BILLS_CALENDAR_TOKEN makes secret.
bills = h("BILLS") or "false"
bills_on = "bills" in profiles
if bills not in ("true", "false"):
    fail("HOUSEHOLD_BILLS must be true or false")
if bills == "true":
    lacking = ["HOUSEHOLD_" + k for k in ("A_NAME", "A_BUDGET", "B_NAME", "B_BUDGET") if not h(k)]
    if lacking:
        fail("HOUSEHOLD_BILLS is true, and the bills need " + ", ".join(lacking) + " (docs/06-household.md, section 3)")
    if not h("TOKEN"):
        note("HOUSEHOLD_BILLS is true and HOUSEHOLD_TOKEN is empty: make household makes the job's session, which the"
             " bills are read with (docs/06-household.md, section 3)")
    if not env.get("HOUSEHOLD_ALERT_URL") and not env.get("ALERT_URL"):
        note("HOUSEHOLD_BILLS is true, and HOUSEHOLD_ALERT_URL and ALERT_URL are empty: the bills' calendar is written,"
             " and no notice is sent")
    notice_url = env.get("HOUSEHOLD_ALERT_URL") or env.get("ALERT_URL", "")
    notice_host = (urllib.parse.urlsplit(notice_url).hostname or "").lower()
    domain = env.get("DOMAIN", "").lower()
    if notice_url and h("BILLS_ALERT_AMOUNTS") != "false" and not (
            domain and (notice_host == domain or notice_host.endswith("." + domain))):
        if h("BILLS_ALERT_AMOUNTS") == "true":
            note("HOUSEHOLD_BILLS_ALERT_AMOUNTS is true and the bill notices go to another service's URL, which is told"
                 " each amount and an account's name")
        else:
            note("the bill notices go to another service's URL, so they carry no amount: the Pi's own ntfy is told"
                 " them (the gateway's make ntfy, then make vm-env VM=personal | make env-import)")
    if not bills_on:
        note("HOUSEHOLD_BILLS is true and the profile bills is off: the bills' calendar is written, and no phone can"
             " read it (docs/06-household.md, section 14)")
elif bills_on:
    fail("the profile bills is on, and HOUSEHOLD_BILLS is false: nothing writes the calendar it serves")
bills_budgets = [k.strip() for k in (h("BILLS_BUDGETS") or ("JOINT" if h("JOINT_BUDGET") else "A")).split(",")]
for k in bills_budgets:
    if k not in ("A", "B", "JOINT"):
        fail(f"HOUSEHOLD_BILLS_BUDGETS names {k!r}, which is not A, B or JOINT")
    elif k == "JOINT" and not h("JOINT_BUDGET"):
        fail("HOUSEHOLD_BILLS_BUDGETS names JOINT, and HOUSEHOLD_JOINT_BUDGET is empty")
if len(set(bills_budgets)) != len(bills_budgets):
    fail("HOUSEHOLD_BILLS_BUDGETS names a budget twice")
bills_remind = h("BILLS_REMIND") or "2"
if not re.fullmatch(r"\d{1,2}", bills_remind) or int(bills_remind) > 14:
    fail(f"HOUSEHOLD_BILLS_REMIND={bills_remind!r} is not a whole number of days from 0 to 14")
credit = [x.strip() for x in h("BILLS_CREDIT").split(",")] if h("BILLS_CREDIT") else []
if any(not x for x in credit):
    fail("HOUSEHOLD_BILLS_CREDIT has an empty name between commas")
if len(set(credit)) != len(credit):
    fail("HOUSEHOLD_BILLS_CREDIT names an account twice")
if h("BILLS_ALERT_AMOUNTS") not in ("", "true", "false"):
    fail("HOUSEHOLD_BILLS_ALERT_AMOUNTS must be empty, true or false")
if h("BILLS_CALENDAR_TOKEN") and not re.fullmatch(r"[0-9a-f]{64}", h("BILLS_CALENDAR_TOKEN")):
    fail("HOUSEHOLD_BILLS_CALENDAR_TOKEN is not 64 hexadecimal characters: empty it, and make reload generates one")
elif bills_on and not h("BILLS_CALENDAR_TOKEN"):
    fail("the profile bills is on, and HOUSEHOLD_BILLS_CALENDAR_TOKEN is empty: make reload generates it")

v.offbox("no archive leaves this VM, so the loss of the host takes the budgets and every backup of them. That is the"
         " operator's decision to make (docs/05-operations.md, Backups), not a default to forget",
         "each archive holds the household's finances and .env, sign-in secrets and all. The gateway's make age-key"
         " asks for it or makes its key pair, and its make vm-env VM=personal piped into make env-import here brings it")
v.alert()
v.alert("HOUSEHOLD_ALERT_URL")

# --- openGym ------------------------------------------------------------------
# Its account IDs are 12 random bytes in base64url (api/server.js).
admins = [a for a in env.get("OPENGYM_ADMIN_UIDS", "").split(",") if a]
bad_ids = [a for a in admins if not re.fullmatch(r"[A-Za-z0-9_-]{16}", a)]
if bad_ids:
    fail("OPENGYM_ADMIN_UIDS holds " + ", ".join(repr(a) for a in bad_ids) + ", not openGym account IDs: 16 letters,"
         " digits, - or _, from Settings, Account, comma-separated with no space")
elif admins:
    note(f"openGym's admin dashboard admits {len(admins)} account(s), each able to sign in by passkey: it shows each"
         " profile's counts, storage and roles and disables accounts, though no one's workouts")

# --- Inbox Zero ---------------------------------------------------------------
# It connects Gmail by Google's consent and its notifications come through
# Pub/Sub, so with the profile on it starts only with the project's client,
# topic, subscription and key, the addresses that may make an account, and a
# model, with its key unless it is the media VM's. Each is the household's
# own, from docs/02-install.md, section 7.
if "inbox" in profiles:
    provider = env.get("INBOX_ZERO_LLM_PROVIDER", "")
    lacking = [k for k in ("INBOX_ZERO_ALLOWED_EMAILS", "INBOX_ZERO_GOOGLE_CLIENT_ID", "INBOX_ZERO_GOOGLE_CLIENT_SECRET",
                           "INBOX_ZERO_PUBSUB_TOPIC", "INBOX_ZERO_PUBSUB_SUBSCRIPTION", "INBOX_ZERO_PUBSUB_KEY",
                           "INBOX_ZERO_LLM_PROVIDER") + (("INBOX_ZERO_LLM_API_KEY",) if provider != "ollama" else ())
               if not env.get(k)]
    if lacking:
        fail("the profile inbox is on, and .env lacks " + ", ".join(lacking) + " (docs/02-install.md, section 7)")
    emails = [e.strip() for e in env.get("INBOX_ZERO_ALLOWED_EMAILS", "").split(",") if e.strip()]
    for e in emails:
        if not re.fullmatch(r"[^@\s,]+@[^@\s,]+\.[A-Za-z]{2,}", e):
            fail(f"INBOX_ZERO_ALLOWED_EMAILS holds {e!r}, not an email address")
    if len(emails) > 4:
        note(f"INBOX_ZERO_ALLOWED_EMAILS admits {len(emails)} addresses: each may make an account and link a mailbox")
    cid = env.get("INBOX_ZERO_GOOGLE_CLIENT_ID", "")
    if cid and not cid.endswith(".apps.googleusercontent.com"):
        fail("INBOX_ZERO_GOOGLE_CLIENT_ID is not an OAuth client ID, which ends in .apps.googleusercontent.com")
    project = r"[a-z][a-z0-9-]{4,28}[a-z0-9]"
    topic = re.fullmatch(rf"projects/({project})/topics/[A-Za-z][\w.~+%-]{{2,254}}", env.get("INBOX_ZERO_PUBSUB_TOPIC", ""))
    sub = re.fullmatch(rf"projects/({project})/subscriptions/[A-Za-z][\w.~+%-]{{2,254}}", env.get("INBOX_ZERO_PUBSUB_SUBSCRIPTION", ""))
    if env.get("INBOX_ZERO_PUBSUB_TOPIC") and not topic:
        fail("INBOX_ZERO_PUBSUB_TOPIC is not projects/<project>/topics/<topic>")
    if env.get("INBOX_ZERO_PUBSUB_SUBSCRIPTION") and not sub:
        fail("INBOX_ZERO_PUBSUB_SUBSCRIPTION is not projects/<project>/subscriptions/<name>")
    if env.get("INBOX_ZERO_PUBSUB_KEY"):
        import base64, binascii, json
        try:
            key = json.loads(base64.b64decode(env["INBOX_ZERO_PUBSUB_KEY"], validate=True))
        except (binascii.Error, ValueError):
            key = None
        # Not echoed: it is the key itself.
        if not isinstance(key, dict):
            fail("INBOX_ZERO_PUBSUB_KEY is not a JSON key file base64-encoded on one line (base64 -w0 key.json)")
        elif key.get("type") != "service_account" or "PRIVATE KEY" not in str(key.get("private_key", "")):
            fail("INBOX_ZERO_PUBSUB_KEY is not a service account's key with its private key")
        elif key.get("token_uri", "https://oauth2.googleapis.com/token") != "https://oauth2.googleapis.com/token":
            fail("INBOX_ZERO_PUBSUB_KEY's token_uri is not Google's, https://oauth2.googleapis.com/token: the relay"
                 " sends its signed assertion there, and refuses another")
        elif not str(key.get("client_email", "")).endswith(".iam.gserviceaccount.com"):
            fail("INBOX_ZERO_PUBSUB_KEY's client_email is not a service account's")
        elif sub and key.get("project_id") and key["project_id"] != sub.group(1):
            note(f"the relay's service account is {key['project_id']}'s and the subscription {sub.group(1)}'s: it needs"
                 " Pub/Sub Subscriber on that subscription in that project")
    if provider and provider not in ("ollama", "anthropic", "openai", "google", "openrouter", "groq"):
        fail(f"INBOX_ZERO_LLM_PROVIDER is {provider!r}, not ollama, anthropic, openai, google, openrouter or groq: the"
             " others need settings this stack does not pass, or a server the firewall keeps out of reach")
    elif provider == "ollama" and env.get("INBOX_ZERO_LLM_MODEL"):
        fail(f"INBOX_ZERO_LLM_MODEL is {env['INBOX_ZERO_LLM_MODEL']!r} with ollama, whose one model is inbox-zero, the"
             " name the media VM's ollama step makes and the stack gives as OLLAMA_MODEL: leave it empty")
    elif provider == "ollama":
        note("Inbox Zero reads mail with the media VM's inbox-zero, through https://ollama.DOMAIN on the Pi: the"
             " media VM's ollama profile and the gateway's MEDIA_PROFILES must name ollama, which this does not see")
for k in ("INBOX_ZERO_KV_TOKEN", "INBOX_ZERO_CRON_SECRET", "INBOX_ZERO_INTERNAL_API_KEY", "INBOX_ZERO_PUBSUB_TOKEN"):
    if env.get(k) and (len(env[k]) < 32 or not re.fullmatch(r"[A-Za-z0-9]+", env[k])):
        fail(f"{k} is shorter than 32 characters or holds more than letters and digits: setup.sh generates it,"
             " 64 hex digits, and the bridge refuses a shorter token")

v.compose_file()
v.strangers()
v.finish("addresses, the currency, secrets, sign-in, mail, the household ledger, backups and profiles are consistent")
VALUES

# --- rendering --------------------------------------------------------------
# Nothing here renders inside a container, so the firewall's is the one tree.
render_checks nftables

# --- the firewall -----------------------------------------------------------
# The VM's table and the one inside the account's network namespace alike.
nft_file="${work}/real/nftables/personal.nft"
netns_file="${work}/real/nftables/personal-netns.nft"
: > "${work}/nft.json"
: > "${work}/netns.json"
if nft_parses "${nft_file}" "${netns_file}"; then
  nft_listing personal "${nft_file}" nft
  nft_listing personal_netns "${netns_file}" netns
fi

# --- the firewall, walked ---------------------------------------------------
# That nft reads a file says nothing of what it does: an accept for the whole
# LAN, or SSH from any address, parses as well as the rule it replaced, and
# smoke.sh cannot see this VM's input chain from inside it. So each table nft
# listed above is walked as the kernel evaluates it (../tools/nftwalk.py),
# and each flow is held to the model AGENTS.md records.
#
# The VM's table, table inet personal. In: SSH from the Pi and ADMIN_SUBNET
# on LAN_IF, the Pi to the ports the stacks publish on VM_PERSONAL_HOST, and
# nothing else but the ICMP types the input chain lists, with its policy
# drop. This VM routes nothing. Out: every account as before but the one the
# stack runs as, PUID, which reaches DNS_SERVERS' 53, the Pi's 443 and the
# internet over IPv4, and nothing else at home.
#
# The namespace's table, table inet personal_netns, inside the account's
# network namespace, where the bridges are and each container's address is its
# source. personal_direct reaches DNS_SERVERS' 53 and the internet, and the
# Pi's 443 from the fixed addresses of the apps that sign in through Authentik
# and of Inbox Zero, which asks Ollama there, alone. personal_ingress reaches
# nothing but the Pi's 443 from the fixed addresses of Actual, Nametag,
# openGym's server and Dawarich, and DNS_SERVERS' 53 and SMTP submission on
# the internet from Nametag's. The internal networks reach nothing out. No
# container on the two outward networks reaches its neighbour, each internal
# network carries its bridge's own traffic, and nothing crosses from one
# network to another, but openNutrition's fixed address on personal_gym, which
# opens openGym's server's port there and nothing else, and which nothing
# there opens. A bridge no network declares, Podman's own podman0 among them,
# to or from nothing.
#
# Every address and port a table names is walked at its edges, and a rule
# the walk cannot read fails rather than passing unread. And each file is
# held to its own table: firewall.sh loads each whole, so another table in
# one would take effect unwalked, and a flush in one would empty netavark's.
if [[ -s "${work}/nft.json" && -s "${work}/netns.json" ]]; then
  NETWORKS="$(printf '%s\n' "${PERSONAL_NETWORKS[@]}")" FIXED="$(printf '%s\n' "${PERSONAL_FIXED[@]}")" \
    NAMED="$(printf '%s\n' "${PERSONAL_NAMED[@]}")" PERSONAL_PORTS="$(published_ports)" \
    python_check "the walk of the firewall" "${work}" "${nft_file}" "${netns_file}" <<'FWWALK'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from nftwalk import DHCP, HOME, LISTED, Table, Walk, edges, flows_for, held_alone, home, ip, net
env, out = os.environ, []
def fail(msg): out.append("FAIL " + msg)
lan_if = env["LAN_IF"]
vm, pi = ip(env["VM_PERSONAL_HOST"]), ip(env["PI_LAN_IP"])
admin = net(env["ADMIN_SUBNET"], strict=False)
resolvers = {ip(s.strip()) for s in env["DNS_SERVERS"].split(",") if s.strip()}
account = int(env["PUID"])
published = {int(p) for p in env.get("PERSONAL_PORTS", "").replace(" ", "").split(",") if p}
if not published:
    fail("the stacks publish no port, so the walk has no published port to hold the Pi's accept to")

# Each declared network, its bridge, and who on it holds which exception: the
# Pi's 443 for the apps that sign in through Authentik and for Inbox Zero,
# which asks Ollama there, and Nametag's mail, DNS_SERVERS' 53 and SMTP
# submission, each by its fixed address (scripts/lib.sh, PERSONAL_FIXED).
# Nametag holds both. A container is walked from an address in its network's
# dynamic range too, and from each address the table names in its subnet,
# since a container given that address would be the one a rule keyed on it
# lets through.
AUTH = {"actual", "linkding", "wallos", "ghostfolio", "nametag", "opengym-api", "inbox-zero", "dawarich"}
MAIL = {"nametag"}
# A fixed address on an internal network that opens one backend's port
# there and nothing else, and that nothing there opens: service | the
# backend, as PERSONAL_NAMED names it on the same network | its port.
PEER = {"opennutrition": ("opengym-api", 3000)}
OUTWARD = {"personal_direct": "internet", "personal_ingress": "none"}
bridge_of, cls, icc, member, subnet = {}, {}, {}, {}, {}
for row in env["NETWORKS"].splitlines():
    name, sub, rng, internal, bridge, on = row.split("|")
    bridge_of[name] = bridge
    cls[bridge] = OUTWARD.get(name, "none")
    icc[bridge], member[bridge], subnet[bridge] = on == "true", net(rng).network_address + 2, net(sub)
auth, mail, peer = set(), set(), {}
backend = {tuple(row.split("|")[:2]): ip(row.split("|")[2]) for row in env["NAMED"].splitlines()}
for row in env["FIXED"].splitlines():
    service, network, addr = row.split("|")
    if service in AUTH:
        auth.add(ip(addr))
    if service in MAIL:
        mail.add(ip(addr))
    if service in PEER:
        to, port = PEER[service]
        if (to, network) not in backend:
            fail(f"{service} keys an exception to {to} on {network}, which PERSONAL_NAMED does not place there")
        else:
            peer[ip(addr)] = (backend[(to, network)], port)
STRAY, OUT = "podman0", "pasta0"
cls[STRAY], icc[STRAY], member[STRAY], subnet[STRAY] = "nothing", False, ip("10.88.0.2"), net("10.88.0.0/16")

work, nft_file, netns_file = sys.argv[1:]
host = Table(work + "/nft.json", "table inet personal", fail)
ns = Table(work + "/netns.json", "table inet personal_netns", fail)
for hook in sorted(set(host.hooks) - {"input", "forward", "output"}):
    fail(f"table inet personal has a chain on the {hook} hook, which the walk does not model")
for hook in ("input", "forward", "output"):
    if hook not in host.hooks:
        fail(f"table inet personal has no chain on the {hook} hook")
for chain in host.hooks.get("input", []) + host.hooks.get("forward", []):
    if chain.get("policy", "accept") != "drop":
        fail(f"table inet personal's {chain['hook']} chain {chain['name']} has the policy"
             f" {chain.get('policy', 'accept')}, so whatever no rule names passes")
for hook in sorted(set(ns.hooks) - {"forward"}):
    fail(f"table inet personal_netns has a chain on the {hook} hook, which the walk does not model")
if "forward" not in ns.hooks:
    fail("table inet personal_netns has no chain on the forward hook")

if not out:
    named, flows, others = flows_for((host, ns), published)
    lan = net(f"{vm}/24", strict=False)
    near = [pi, *sorted(resolvers), lan.network_address + 1, vm - 1, vm + 1, admin.network_address,
            admin.broadcast_address, lan.broadcast_address - 1, ip("1.1.1.1"), ip("8.8.8.8")]
    v4 = sorted(a for a in named if a.version == 4)
    on_bridge = {b: [member[b], *(a for a in v4 if a in subnet[b] and a != member[b])] for b in cls}
    sources = [a for a in dict.fromkeys(near + v4) if a != vm]
    targets = [a for a in dict.fromkeys(near + v4 + sorted(a for h in HOME for a in edges(h[0], h[-1]))) if a != vm]
    w = Walk()

    # The VM's input.
    v6 = [ip("fe80::1"), ip("fd00::1"), ip("2606:4700:4700::1111"), *sorted(a for a in named if a.version == 6)]
    for src in sources + list(dict.fromkeys(v6)):
        for proto, sport, dport in flows + others[src.version]:
            to = vm if src.version == 4 else ip("fe80::2")
            if (proto, sport, dport) == DHCP or (proto, dport) in LISTED:
                w.expect(host, "pass", "input", "DHCP's answer and the ICMP listed", lan_if, src, None, to, proto, sport,
                         dport)
                continue
            ssh = proto == "tcp" and dport == 22 and src.version == 4 and (src == pi or src in admin)
            port = proto == "tcp" and dport in published and src == pi
            label = ("SSH from the Pi and ADMIN_SUBNET" if ssh else "the Pi, to a published port" if port else
                     "nothing else from the LAN reaches this VM")
            w.expect(host, "pass" if ssh or port else "drop", "input", label, lan_if, src, None,
                     vm if src.version == 4 else ip("fe80::2"), proto, sport, dport)
    for proto, sport, dport in [(p, 40000, d) for p in ("tcp", "udp") for d in published]:
        for to in (vm + 1, lan.network_address + 1):
            w.expect(host, "drop", "input", "the Pi's accept is for VM_PERSONAL_HOST alone", lan_if, pi, None, to,
                     proto, sport, dport)
    # The VM routes nothing.
    for src in sources:
        for dst in (lan.network_address + 1, ip("1.1.1.1"), member[bridge_of["personal_direct"]]):
            for proto, sport, dport in flows + others[4]:
                w.expect(host, "drop", "forward", "this VM routes nothing", lan_if, src, lan_if, dst, proto, sport,
                         dport)

    # The VM's output.
    for uid in (0, 1000, account):
        for dst in targets + list(dict.fromkeys(v6)):
            for proto, sport, dport in flows + others[dst.version]:
                if uid != account:
                    want, label = "pass", "every other account's traffic passes"
                elif dst.version == 6:
                    want, label = "drop", "the stack's account has no IPv6"
                elif dst in resolvers and dport == 53 and proto in ("tcp", "udp"):
                    want, label = "pass", "the stack's account to DNS_SERVERS' 53"
                elif dst == pi and (proto, dport) == ("tcp", 443):
                    want, label = "pass", "the stack's account to the Pi's 443"
                elif home(dst):
                    want, label = "drop", "the stack's account never home but there"
                elif not dst.is_global:
                    continue
                else:
                    want, label = "pass", "the stack's account to the internet"
                w.expect(host, want, "output", label, None, vm if dst.version == 4 else ip("fe80::2"), lan_if, dst,
                         proto, sport, dport, uid=uid)
    # What smoke.sh's ping of ff02::1 needs to hear an answer, and no more.
    w.pinged(host, lan_if, vm, (pi, admin.network_address), list(dict.fromkeys(v6)), flows, others)

    # The namespace's forward.
    for b, c in cls.items():
        sources_b = list(dict.fromkeys(on_bridge[b] + [a for a in auth | mail if a in subnet[b]]))
        for src, dst in ((s, d) for s in sources_b for d in targets):
            for proto, sport, dport in flows + others[4]:
                dns = dst in resolvers and dport == 53 and proto in ("tcp", "udp")
                sso = dst == pi and (proto, dport) == ("tcp", 443) and src in auth
                smtp = proto == "tcp" and dport in (465, 587) and dst.is_global and not home(dst) and src in mail
                if c == "nothing":
                    want, label = "drop", "a bridge no network declares sends nothing"
                elif c == "internet":
                    if dns:
                        want, label = "pass", f"{b} to DNS_SERVERS' 53"
                    elif sso:
                        want, label = "pass", f"{b}'s Traefik clients to the Pi's 443"
                    elif home(dst):
                        want, label = "drop", f"{b} never home but there"
                    elif not dst.is_global:
                        continue
                    else:
                        want, label = "pass", f"{b} to the internet"
                elif b == bridge_of.get("personal_ingress"):
                    if sso:
                        want, label = "pass", f"{b}'s Traefik clients to the Pi's 443"
                    elif src in mail and (dns or smtp):
                        want, label = "pass", "Nametag's address to DNS_SERVERS' 53 and SMTP submission"
                    else:
                        want, label = "drop", f"{b} starts nothing but its exceptions"
                else:
                    want, label = "drop", f"{b}, internal, reaches nothing out"
                w.expect(ns, want, "forward", label, b, src, OUT, dst, proto, sport, dport)
        for o in cls:
            if o == b and icc[b]:
                # A bridge whose table names no address holds one here, and it takes two to talk.
                two = list(dict.fromkeys(on_bridge[b] + [member[b] + 1]))
                for src, to in ((s, t) for s in two for t in two if s != t):
                    for proto, sport, dport in (flows + others[4] if src in peer or to in peer else flows[:4]):
                        if src in peer:
                            want = "pass" if (to, proto, dport) == (peer[src][0], "tcp", peer[src][1]) else "drop"
                            label = (f"{src} on {b} to {peer[src][0]}'s {peer[src][1]}" if want == "pass" else
                                     f"{src} on {b} reaches nothing else there")
                        elif to in peer:
                            want, label = "drop", f"nothing on {b} opens {to}"
                        else:
                            want, label = "pass", f"{b} carries its own traffic"
                        w.expect(ns, want, "forward", label, b, src, o, to, proto, sport, dport)
                continue
            label = ("a bridge no network declares sends and receives nothing" if STRAY in (b, o) else
                     "no container on an outward network reaches its neighbour" if o == b else
                     "nothing crosses from one network to another")
            for src, to in ((s, t) for s in sources_b for t in on_bridge[o]):
                for proto, sport, dport in flows + others[4]:
                    w.expect(ns, "drop", "forward", label, b, src, o, to, proto, sport, dport)

    for t in (host, ns):
        for line in t.untried():
            fail(line)
    if w.wrong():
        fail(f"the two tables decide {w.wrong()} of {w.total} walked flows against their model:")
        out.extend(w.report())
    else:
        out.append(f"OK both tables hold their model, walked over {w.total} flows. In come SSH from the Pi and ADMIN_SUBNET"
                   f" and the ICMP listed, alone, and the published ports, {', '.join(map(str, sorted(published)))},"
                   f" from the Pi alone. Nothing is routed. UID {account} reaches DNS_SERVERS, the Pi's 443 and the"
                   " internet, nothing else at home. In its namespace personal_direct reaches DNS_SERVERS and the"
                   " internet, the Pi's 443 from the Traefik clients' addresses alone, personal_ingress its"
                   " exceptions alone, and the internal networks nothing out. No neighbour on an outward network"
                   " reaches another, nothing crosses networks, openNutrition's address on personal_gym opens"
                   " openGym's server's port alone, and an undeclared bridge reaches nothing")

out += held_alone("inet personal", nft_file, work + "/nft")
out += held_alone("inet personal_netns", netns_file, work + "/netns")
print("\n".join(out))
FWWALK
else
  note "the firewall was NOT walked against its model: nft did not list it from a scratch namespace"
fi

# --- Proxmox's firewall around the VM ---------------------------------------
# What make proxmox-firewall prints, held to docs/01-proxmox.md section 6
# (../tools/pvewalk.py). A container's own address, which pasta makes the
# VM's, is one the VM must not send as. The ports are every one the stack
# files publish, whichever profiles are on.
FIXED="$(printf '%s\n' "${PERSONAL_FIXED[@]}")" proxmox_check <<'PVEWALK'
import glob, os, re, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from pvewalk import walk
published = sorted({int(p) for f in glob.glob("stacks/*.yaml") for p in
                    re.findall(r"(?m)^\s*-\s*[\"']?\$\{VM_PERSONAL_HOST(?::\?[^}]*)?\}:(\d+):\d+", open(f).read())})
if not published:
    print("FAIL the walk found no port the stacks publish on VM_PERSONAL_HOST, so the Pi's reach to them was NOT checked")
print("\n".join(walk("VM_PERSONAL_HOST", "config/templates/nftables/personal.nft.tmpl", published=published,
                     spoofed=[row.split("|")[2] for row in os.environ["FIXED"].splitlines()],
                     internet=[("tcp", 443), ("tcp", 587), ("udp", 51820)])))
PVEWALK

# --- the stacks' model ------------------------------------------------------
stacks_check
resolves all "from compose.yaml alone" -f compose.yaml
resolves real "from COMPOSE_FILE"

# --- invariants, on the fully resolved model --------------------------------
# On the model COMPOSE_FILE starts, override files and all, and on
# compose.yaml alone. Each with every profile on.
invariants() {
  NETWORKS="$(printf '%s\n' "${PERSONAL_NETWORKS[@]}")" FIXED="$(printf '%s\n' "${PERSONAL_FIXED[@]}")" \
    NAMED="$(printf '%s\n' "${PERSONAL_NAMED[@]}")" IMAGE_OWNED="$(printf '%s\n' "${PERSONAL_IMAGE_OWNED[@]}")" DATABASES="$(printf '%s\n' "${PERSONAL_DATABASES[@]}")" \
    DIRS="$(COMPOSE_PROFILES="${KNOWN_PROFILES// /,}" personal_dirs)" RUN_ONLY="${RUN_ONLY_PROFILES}" PERSONAL_RANGE="${PERSONAL_RANGE}" REPO="${ROOT}" \
    VM_PERSONAL_HOST="${VM_PERSONAL_HOST:-}" PI_LAN_IP="${PI_LAN_IP:-}" DOMAIN="${DOMAIN:-}" LAN_IF="${LAN_IF:-}" \
    CONFIG_ROOT="${CONFIG_ROOT:-}" PUID="${PUID:-}" PGID="${PGID:-}" COMPOSE_FILE="${COMPOSE_FILE:-compose.yaml}" \
    ON_PROFILES="${COMPOSE_PROFILES:-}" \
    python3 - "$1" config/templates/nftables/personal-netns.nft.tmpl "${work}/netns.json" <<'INVARIANTS'
import glob, ipaddress, json, os, re, sys

model = json.load(open(sys.argv[1]))
# The template as nft reads it: a rule in a comment is no rule.
nft = re.sub(r"#[^\n]*", "", open(sys.argv[2]).read())
listed = json.load(open(sys.argv[3]))["nftables"] if os.path.getsize(sys.argv[3]) else []
services = model.get("services") or {}
E = os.environ
vm, pi, domain, repo = E["VM_PERSONAL_HOST"], E["PI_LAN_IP"], E["DOMAIN"], E["REPO"]
config_root = os.path.normpath(E["CONFIG_ROOT"] or "/nonexistent")
puid = f"{E['PUID']}:{E['PGID']}"
run_only = set(E["RUN_ONLY"].split())
# The profiles .env turns on. The model has every one on, so a part switched
# off is still judged, though its generated values may be empty.
on = {p.strip() for p in E["ON_PROFILES"].split(",") if p.strip()}
containers = ipaddress.ip_network(E["PERSONAL_RANGE"])
out = []
def fail(msg): out.append(msg)

if model.get("name") != "personal":
    fail(f"the project is named {model.get('name')!r}, not personal: every script finds its containers by that name")
if not services:
    fail("the model holds no services")

declared = {}
for line in E["NETWORKS"].splitlines():
    name, subnet, rng, internal, bridge, icc = line.split("|")
    declared[name] = (ipaddress.ip_network(subnet), ipaddress.ip_network(rng), internal == "true", bridge, icc == "true")
# The fixed addresses, each by service and network: those an exception is
# keyed to (PERSONAL_FIXED), and the backends an app finds by address in its
# extra_hosts (PERSONAL_NAMED).
fixed_rows, named_rows = {}, {}
for list_name, rows in (("PERSONAL_FIXED", fixed_rows), ("PERSONAL_NAMED", named_rows)):
    for line in E["FIXED" if rows is fixed_rows else "NAMED"].splitlines():
        service, network, addr = line.split("|")
        rows[(service, network)] = addr
        if network not in declared:
            fail(f"{list_name} in scripts/lib.sh puts {service} on {network}, which PERSONAL_NETWORKS does not declare")
        elif ipaddress.ip_address(addr) not in declared[network][0] or ipaddress.ip_address(addr) in declared[network][1]:
            fail(f"{list_name} in scripts/lib.sh fixes {service} at {addr}, outside {declared[network][0]} or inside"
                 f" its dynamic range {declared[network][1]}")
for key in sorted(set(fixed_rows) & set(named_rows)):
    fail(f"{key[0]} is fixed on {key[1]} in both PERSONAL_FIXED and PERSONAL_NAMED: an address keys an exception or"
         " names a backend, not both")

# Networks: all external, all declared, and the firewall names every bridge.
for key, net in (model.get("networks") or {}).items():
    if not net.get("external"):
        fail(f"network {key} is not external: host-prep.sh creates every network, with its bridge name pinned")
    elif net.get("name") not in declared:
        fail(f"network {net.get('name')} is not in PERSONAL_NETWORKS in scripts/lib.sh")
def netname(key):
    return ((model.get("networks") or {}).get(key) or {}).get("name")
for name, (_, _, _, bridge, _) in declared.items():
    if f'"{bridge}"' not in nft:
        fail(f"the firewall template never names bridge {bridge} ({name}), so it would drop that network's traffic as undeclared")
named = set(re.findall(r'"(pers-[a-z0-9-]+)"', nft))
# Whole addresses: 172.29.1.1 is not named by 172.29.1.11.
addrs = set(re.findall(r"(?<![\d.])\d{1,3}(?:\.\d{1,3}){3}(?![\d.])", nft))
extra = named - {b for *_, b, _ in declared.values()}
if extra:
    fail("the firewall names bridges no network uses: " + ", ".join(sorted(extra)))
# icc off is a pair: the option host-prep.sh creates the network with, and the
# template's drop of the bridge's traffic to itself, which outlives a network
# recreated by hand without it. On a network with icc on, the same drop would
# cut an app off from its own database. A drop that names an address is one
# container's fence, not the bridge's, and the walk below judges it.
looped = set(re.findall(r'iifname\s+"(pers-[a-z0-9-]+)"\s+oifname\s+"\1"\s+(?:counter\s+)?drop\b', nft))
for name, (_, _, _, bridge, icc) in declared.items():
    if not icc and bridge not in looped:
        fail(f"PERSONAL_NETWORKS has icc off on {name}, and the firewall template does not drop {bridge}'s traffic"
             " to itself: recreated without the option, its containers would reach each other")
    if icc and bridge in looped:
        fail(f"the firewall template drops {bridge}'s traffic to itself, and PERSONAL_NETWORKS has icc on there,"
             " so what shares it, an app and its database or Actual and the household job, could not talk")

# Each service's capabilities beyond none: the two images whose start, as
# root, hands their files to the account they then run as (stacks/*.yaml says
# why each one is needed). Nothing else adds any.
CAP_ADD = {"wallos": {"CHOWN", "DAC_OVERRIDE", "FOWNER", "KILL", "SETGID", "SETUID"},
           "linkding": {"CHOWN", "DAC_OVERRIDE", "KILL", "SETGID", "SETUID"}}
# Who each runs as: the stack's account wherever the image allows it. Wallos
# and linkding as root at first, which is the stack's account on the VM,
# changing account themselves (None: no user:).
RUNS_AS = {"wallos": None, "linkding": None}
DATA = ("docker.io/library/postgres", "docker.io/postgis/postgis", "docker.io/library/mariadb",
        "docker.io/library/mysql", "docker.io/valkey/valkey", "docker.io/library/redis")
trees = {os.path.normpath(p): puid for p in E["DIRS"].splitlines() if p}
for line in E["IMAGE_OWNED"].splitlines():
    rel, owner = line.split("|")
    trees[os.path.normpath(os.path.join(config_root, rel))] = owner
def within(path, root):
    path, root = os.path.normpath(path), os.path.normpath(root)
    return path == root or path.startswith(root + "/")
def image_repo(image):
    image = image.partition("@")[0]
    return image.rpartition(":")[0] if ":" in image.rpartition("/")[2] else image
def oidc(s):
    return any(f"https://auth.{domain}/" in str(v) for v in (s.get("environment") or {}).values())
# Inbox Zero's model, the media VM's Ollama, through the gateway's route
# that admits this VM alone.
def ollama(s):
    return any(f"https://ollama.{domain}/" in str(v) for v in (s.get("environment") or {}).values())

# The ports as the stack files write them, which is how the gateway's
# validate.sh reads them: ${VM_PERSONAL_HOST:?...}:HOST:CONTAINER, nothing else.
written = set()
for f in sorted(glob.glob("stacks/*.yaml")) + [f for f in E["COMPOSE_FILE"].split(":") if f and f != "compose.yaml"]:
    try:
        text = open(f).read()
    except OSError:
        continue
    written |= {(int(a), int(b)) for a, b in
                re.findall(r"(?m)^\s*-\s*[\"']?\$\{VM_PERSONAL_HOST(?::\?[^}]*)?\}:(\d+):(\d+)", text)}
bound = {}

for name, s in sorted(services.items()):
    where = f"service {name}"
    mode = s.get("network_mode")
    nets = s.get("networks") or {}
    profiles = s.get("profiles") or []
    if not mode and (not nets or "default" in nets):
        fail(f"{where} declares no networks, so it joins the project's default network, as Compose put it: an undeclared bridge the firewall drops")
    if mode and mode != "none":
        fail(f"{where} uses network_mode {mode}")
    if s.get("container_name") != f"personal-{name}":
        fail(f"{where} is named {s.get('container_name')!r}, not personal-{name}: backup.sh, smoke.sh and household.sh"
             " find it by that name")
    if len(profiles) > 1:
        fail(f"{where} carries profiles {', '.join(profiles)}; the gateway's monitor for it waits for one")
    if "no-new-privileges:true" not in (s.get("security_opt") or []):
        fail(f"{where} lacks no-new-privileges")
    # A PID limit, at most 2048, so a fork bomb or a thread leak in one
    # service stops there rather than at the VM's own (docs/decisions.md).
    limit = s.get("pids_limit")
    if not isinstance(limit, int) or isinstance(limit, bool) or not 0 < limit <= 2048:
        fail(f"{where} has no pids_limit from 1 to 2048, so a fork bomb or a thread leak in it could take every"
             " process the VM can start")
    if s.get("privileged"):
        fail(f"{where} is privileged")
    # Every service drops ALL, so NET_RAW, which crafts packets on any
    # network a container shares, is never held whatever a containers.conf
    # grants. Podman reads a name in any case, with or without CAP_.
    caps = {key: {c.upper().removeprefix("CAP_") for c in s.get(key) or []} for key in ("cap_drop", "cap_add")}
    if "ALL" not in caps["cap_drop"]:
        fail(f"{where} keeps its runtime's default capabilities: drop ALL, and add back what a run of its start"
             " shows it needs")
    beyond = caps["cap_add"] - CAP_ADD.get(name, set())
    if beyond:
        fail(f"{where} adds {', '.join(sorted(beyond))}: only Wallos and linkding add capabilities, those their"
             " start as root needs. Anything more is reach a compromised container has past itself")
    want = RUNS_AS.get(name, puid)
    if s.get("user") != want:
        fail(f"{where} runs as {s.get('user') or 'its image account'}, not {want or 'its image account, root at first'}"
             ", so what it writes would not be what host-prep.sh and a restore give it")
    # Root at first, it gives its folders to its image's own account. Wallos's
    # start would renumber that account to a PUID, which the VM does not know
    # as the PUID host-prep.sh gives folders to: only a container's root, or
    # one keep-id maps, is the stack's account there.
    if want is None and {"PUID", "PGID"} & set(s.get("environment") or {}):
        fail(f"{where} is given a PUID or PGID, so it would write as an account that host-prep.sh does not give its"
             " folders to (PERSONAL_IMAGE_OWNED in scripts/lib.sh): the next reload would lock it out of them")
    for v in s.get("volumes") or []:
        source = v.get("source") or ""
        if "docker.sock" in source or "podman.sock" in source:
            fail(f"{where} mounts a container engine's socket")
        elif v.get("type") == "volume":
            fail(f"{where} keeps {v.get('target')} in a named volume, which backup.sh never reads: bind a tree under CONFIG_ROOT")
        elif v.get("type") != "bind":
            continue
        elif within(config_root, source):
            fail(f"{where} mounts {source}, which holds all of CONFIG_ROOT: every app's state")
        elif within(source, config_root):
            owner = trees.get(os.path.normpath(source))
            if owner is None:
                fail(f"{where} mounts {source}, which is not a tree host-prep.sh makes (personal_dirs or"
                     " PERSONAL_IMAGE_OWNED in scripts/lib.sh), and Podman refuses a mount of nothing")
            elif re.fullmatch(r"\d+:\d+", s.get("user") or "") and owner != puid:
                fail(f"{where} runs as {s['user']}, which keep-id makes the stack's account on the VM, and mounts"
                     f" {source}, which host-prep.sh and a restore give {owner}")
        elif within(source, repo):
            if not v.get("read_only"):
                fail(f"{where} mounts {os.path.relpath(source, repo)} from the repository writable: root runs what is there")
        else:
            fail(f"{where} mounts {source}, outside CONFIG_ROOT and the repository: nothing backs it up, and nothing made it")
    # An exact release names its version whole: major.minor.patch, or
    # major.minor for Postgres, whose releases have two parts, and for
    # PostGIS's image over it, whose tags name both majors and PostGIS's
    # minor, and no more of either (19-3.7-alpine). A shorter tag (alpine:3.25,
    # valkey:9) is an alias that moves with each release.
    # A pulled image is pinned by its tag and by the digest of the index that
    # tag named when it was chosen, name:tag@sha256:<64 hex>: the tag says
    # which release, the digest that every host runs the same bytes of it.
    image = s.get("image", "")
    ref, _, digest = image.partition("@")
    repo_, _, tag = ref.rpartition(":")
    if name == "wallos":
        # Built here over upstream's image, with its logo search asking GitHub
        # rather than jsDelivr: tagged personal-wallos:<the release its
        # Dockerfile's upstream stage builds from>, never pulled, since a
        # registry's image of that name is no one's here, and fetching
        # nothing.
        try:
            dockerfile = open(os.path.join(repo, "tools/wallos/Dockerfile"), encoding="utf-8").read()
        except OSError:
            dockerfile = ""
        up = re.search(r"(?m)^FROM\s+(\S+)\s+AS\s+upstream\s*$", dockerfile)
        base = up.group(1) if up else ""
        base_ref, _, base_digest = base.partition("@")
        if not re.match(r"^(ghcr\.io|docker\.io)/[^:@]+:[^:@]+$", base_ref) or \
                not re.search(r"(?<![\d.])\d+(\.\d+){2,}(?![\d.])", base_ref.rpartition(":")[2]) or \
                not re.fullmatch(r"sha256:[0-9a-f]{64}", base_digest):
            fail(f"tools/wallos/Dockerfile's upstream stage is {base or 'missing'}, not an exact tag on an explicit"
                 " registry pinned by its digest")
        elif image != f"personal-wallos:{base_ref.rpartition(':')[2]}":
            fail(f"{where} image {image!r} is not personal-wallos:{base_ref.rpartition(':')[2]}, the release"
                 " tools/wallos/Dockerfile builds from")
        if s.get("pull_policy") != "never":
            fail(f"{where} may be pulled: personal-wallos is built here, and a registry's image of that name is no one's here")
        if os.path.realpath(str((s.get("build") or {}).get("context") or "")) != os.path.realpath(os.path.join(repo, "tools/wallos")):
            fail(f"{where} is not built from tools/wallos")
        for line in re.findall(r"(?m)^ADD\b.*$", dockerfile):
            fail(f"tools/wallos/Dockerfile adds a file, though it is built from upstream's image alone: {line.strip()[:90]}")
    elif name == "inbox-zero":
        # Built here over upstream's image, with its pages' settings written
        # in for the household's origin, and the estate's two helpers:
        # tagged personal-inbox-zero:<the release its Dockerfile's upstream
        # stage builds from>, never pulled, fetching nothing.
        try:
            dockerfile = open(os.path.join(repo, "tools/inbox-zero/Dockerfile"), encoding="utf-8").read()
        except OSError:
            dockerfile = ""
        up = re.search(r"(?m)^FROM\s+(\S+)\s+AS\s+upstream\s*$", dockerfile)
        base = up.group(1) if up else ""
        base_ref, _, base_digest = base.partition("@")
        if not re.match(r"^ghcr\.io/elie222/inbox-zero:[^:@]+$", base_ref) or \
                not re.search(r"(?<![\d.])\d+(\.\d+){2,}(?![\d.])", base_ref.rpartition(":")[2]) or \
                not re.fullmatch(r"sha256:[0-9a-f]{64}", base_digest):
            fail(f"tools/inbox-zero/Dockerfile's upstream stage is {base or 'missing'}, not upstream's image at an"
                 " exact release pinned by its digest")
        elif image != f"personal-inbox-zero:{base_ref.rpartition(':')[2]}":
            fail(f"{where} image {image!r} is not personal-inbox-zero:{base_ref.rpartition(':')[2]}, the release"
                 " tools/inbox-zero/Dockerfile builds from")
        if s.get("pull_policy") != "never":
            fail(f"{where} may be pulled: personal-inbox-zero is built here, and a registry's image of that name is no one's here")
        build = s.get("build") or {}
        if os.path.realpath(str(build.get("context") or "")) != os.path.realpath(os.path.join(repo, "tools/inbox-zero")):
            fail(f"{where} is not built from tools/inbox-zero")
        if (build.get("args") or {}) != {"ORIGIN": f"https://inbox.{domain}"}:
            fail(f"{where} is built with {build.get('args')!r}, not ORIGIN https://inbox.{domain} alone: its pages"
                 " would send the browser to another origin than the route's")
        for line in re.findall(r"(?m)^ADD\b.*$", dockerfile):
            fail(f"tools/inbox-zero/Dockerfile adds a file, though it is built from upstream's image and its own: {line.strip()[:90]}")
        # The eleven settings upstream built as placeholders are written in at
        # build, into the server's code as well as the pages', so a value in
        # the stack's environment would change nothing and only mislead. The
        # Dockerfile decides each, and these three are held here: the origin,
        # no rule posting mail to the internet, and the model kept the
        # household's choice.
        baked = dict(re.findall(r"(?m)^\s*NEXT_PUBLIC_([A-Z0-9_]+)=(\S+)\s*\\$", dockerfile))
        for k, want, why in (("BASE_URL", '"${ORIGIN}"', "the pages would name another origin than the one built for"),
                             ("WEBHOOK_ACTION_ENABLED", "false", "a rule, or the assistant persuaded by a mail it read,"
                              " could post mail to any address on the internet"),
                             ("AI_MODEL_SETTINGS_DISABLED", "true", "each of you could store a key and a provider of"
                              " your own, a server on the LAN among them, which the firewall keeps out of reach")):
            if baked.get(k) != want:
                fail(f"tools/inbox-zero/Dockerfile writes NEXT_PUBLIC_{k} as {baked.get(k)!r}, not {want}: {why}")
        known = re.search(r'known=" ([A-Z0-9_ ]+) "', dockerfile)
        placeholders = set(known.group(1).split()) if known else set()
        if not placeholders or set(baked) - placeholders:
            fail("tools/inbox-zero/Dockerfile's list of the placeholders it decides could not be read, or misses one it writes")
        for k in sorted(s.get("environment") or {}):
            if k.startswith("NEXT_PUBLIC_") and k[len("NEXT_PUBLIC_"):] in placeholders:
                fail(f"{where} sets {k}, which the image's server reads from its build, never from here: decide it in"
                     " tools/inbox-zero/Dockerfile")
    elif name in ("inbox-zero-kv", "inbox-zero-relay"):
        # Inbox Zero's own image with a helper as its command, never pulled:
        # checked with Inbox Zero below.
        pass
    elif name == "up-fetch":
        # Up's feed, built here from tools/up-fetch: Rust compiled on the
        # pinned Rust image, and the binary alone in an image FROM scratch.
        # Tagged personal-up-fetch:<the Rust release it builds with>, never
        # pulled. What it holds is checked with the job below.
        try:
            dockerfile = open(os.path.join(repo, "tools/up-fetch/Dockerfile"), encoding="utf-8").read()
        except OSError:
            dockerfile = ""
        froms = re.findall(r"(?mi)^FROM\s+(?:--\S+\s+)*(\S+)", dockerfile)
        base = froms[0] if froms else ""
        base_ref, _, base_digest = base.partition("@")
        if not re.match(r"^(ghcr\.io|docker\.io)/[^:@]+:[^:@]+$", base_ref) or \
                not re.search(r"(?<![\d.])\d+(\.\d+){2,}(?![\d.])", base_ref.rpartition(":")[2]) or \
                not re.fullmatch(r"sha256:[0-9a-f]{64}", base_digest):
            fail(f"tools/up-fetch/Dockerfile builds FROM {base or 'nothing'}, not an exact tag on an explicit registry"
                 " pinned by its digest")
        elif image != f"personal-up-fetch:{base_ref.rpartition(':')[2]}":
            fail(f"{where} image {image!r} is not personal-up-fetch:{base_ref.rpartition(':')[2]}, the release"
                 " tools/up-fetch/Dockerfile builds with")
        if froms[1:] != ["scratch"]:
            fail("tools/up-fetch/Dockerfile's image is not the binary FROM scratch alone: what runs beside the Up"
                 " tokens would be more than the fetcher")
        if s.get("pull_policy") != "never":
            fail(f"{where} may be pulled: personal-up-fetch is built here, and a registry's image of that name is no one's here")
        if os.path.realpath(str((s.get("build") or {}).get("context") or "")) != os.path.realpath(os.path.join(repo, "tools/up-fetch")):
            fail(f"{where} is not built from tools/up-fetch")
    elif s.get("build"):
        # The job's image, built for the job and for the bills' calendar,
        # whose server it also holds: Quadlet renders a service's image as
        # built here only from a service in the same model, and the job's
        # profile is never on (checked with the job below).
        if name not in ("household", "bills"):
            fail(f"{where} is built here: the household job, Up's fetch, Wallos and Inbox Zero are the four images made here")
    else:
        parts = 2 if repo_ in ("docker.io/library/postgres", "docker.io/postgis/postgis") else 3
        if not re.match(r"^(ghcr\.io|docker\.io)/[^:@]+:[^:@]+$", ref) or \
                not re.search(r"(?<![\d.])\d+(\.\d+){%d,}(?![\d.])" % (parts - 1), tag) or \
                not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
            fail(f"{where} image {image!r} is not an exact tag on an explicit registry, pinned by its digest")
    ports = s.get("ports") or []
    for p in ports:
        if p.get("host_ip") != vm:
            fail(f"{where} publishes {p.get('published')} on {p.get('host_ip') or 'every address'}, not VM_PERSONAL_HOST")
        try:
            pair = (int(p.get("published")), int(p.get("target")))
        except (TypeError, ValueError):
            pair = None
        if pair not in written:
            fail(f"{where} publishes {p.get('published')}:{p.get('target')} in a form the gateway's validate.sh does not read:"
                 " write it ${VM_PERSONAL_HOST:?VM_PERSONAL_HOST must be set in .env}:HOST:CONTAINER")
        if pair and pair[0] in bound:
            fail(f"{where} publishes {pair[0]}, which {bound[pair[0]]} publishes too")
        elif pair:
            bound[pair[0]] = name
    # Wallos's php-fpm answers FastCGI on 9000 to whoever reaches it, which is
    # code execution: nginx's 80 is all it ever publishes.
    if name == "wallos" and {p.get("target") for p in ports} - {80}:
        fail(f"{where} publishes {', '.join(str(p.get('target')) for p in ports if p.get('target') != 80)}: nginx's 80"
             " is all it may publish, as php-fpm's 9000 runs whatever it is sent")
    # The gateway's monitor for a published service asks what its
    # healthcheck asks, read from http://127.0.0.1:<port>/<path> in the test.
    hc = s.get("healthcheck") or {}
    test = " ".join(str(t) for t in (hc.get("test") or []))
    if ports:
        health = re.search(r"http://(?:localhost|127\.0\.0\.1):(\d+)(/[^\s'\"|]*)", test)
        if not health or int(health.group(1)) not in {p.get("target") for p in ports}:
            fail(f"{where} publishes a port, and its healthcheck names no http://127.0.0.1:<that port>/<path> -"
                 " the gateway's monitor parity reads its path there")
    if set(profiles) & run_only:
        if s.get("restart") != "no":
            fail(f"{where} is a run-only job with restart {s.get('restart')!r}, not 'no': a unit made of it would start it again once it finished")
        if ports:
            fail(f"{where} is a run-only job and publishes ports")
        if name == "up-fetch":
            # Up's API is on the internet, and Actual must be out of reach.
            if sorted(netname(key) for key in nets) != ["personal_direct"]:
                fail(f"{where} is on {', '.join(sorted(str(netname(key)) for key in nets)) or 'no network'}, not personal_direct"
                     " alone: it reaches Up's API on the internet, and must not reach Actual")
        else:
            for key in nets:
                if netname(key) in declared and not declared[netname(key)][2]:
                    fail(f"{where} is a run-only job on {netname(key)}, which is not internal: the job needs Actual alone")
    else:
        if s.get("restart") not in ("unless-stopped", "always"):
            fail(f"{where} has restart {s.get('restart')!r}: it would stay down after a crash or a reboot")
        if not hc.get("test") or hc.get("disable") or hc.get("test") == ["NONE"]:
            fail(f"{where} has no healthcheck: depends_on, up --wait and smoke.sh would take it as ready whatever it is doing")
    for dep, cond in (s.get("depends_on") or {}).items():
        if (cond or {}).get("condition") != "service_healthy":
            fail(f"{where} depends on {dep} without condition service_healthy: it would start against one not yet ready")
    # A database or a cache answers its own app, on an internal network, alone.
    if image_repo(image) in DATA:
        for key in nets:
            if netname(key) in declared and not declared[netname(key)][2]:
                fail(f"{where} is a database or a cache, and joins {netname(key)}, which is not internal")
        if ports:
            fail(f"{where} is a database or a cache, and publishes a port")
    # Single sign-on: Authentik's name is pinned to the Pi, where the
    # firewall's exception for the client's fixed address leads.
    if oidc(s):
        hosts = s.get("extra_hosts") or []
        hosts = [f"{k}={v}" for k, v in hosts.items()] if isinstance(hosts, dict) else hosts
        if not any(re.fullmatch(rf"auth\.{re.escape(domain)}[=:]{re.escape(pi)}", str(e)) for e in hosts):
            fail(f"{where} signs in through Authentik without extra_hosts auth.DOMAIN:PI_LAN_IP. On ingress it has no"
                 " resolver, and elsewhere the name would follow DNS rather than the firewall's exception")
    if ollama(s):
        hosts = s.get("extra_hosts") or []
        hosts = [f"{k}={v}" for k, v in hosts.items()] if isinstance(hosts, dict) else hosts
        if not any(re.fullmatch(rf"ollama\.{re.escape(domain)}[=:]{re.escape(pi)}", str(e)) for e in hosts):
            fail(f"{where} asks Ollama through the gateway without extra_hosts ollama.DOMAIN:PI_LAN_IP, so the name"
                 " would follow DNS rather than the firewall's exception")
    for key, cfg in nets.items():
        addr = (cfg or {}).get("ipv4_address")
        if not addr:
            continue
        nname = netname(key)
        if addr not in (fixed_rows.get((name, nname)), named_rows.get((name, nname))):
            fail(f"{where} fixes {addr} on {nname}, which neither PERSONAL_FIXED nor PERSONAL_NAMED in scripts/lib.sh says")
        # An undeclared network has failed above, and has no range to hold it to.
        if nname in declared:
            subnet, rng = declared[nname][:2]
            a = ipaddress.ip_address(addr)
            if a not in subnet or a in rng:
                fail(f"{where} fixes {addr}, which is outside {subnet} or inside its dynamic range {rng}")
            if (name, nname) in fixed_rows and addr not in addrs:
                fail(f"{where} has the fixed address {addr}, which the firewall never mentions")
for list_name, rows in (("PERSONAL_FIXED", fixed_rows), ("PERSONAL_NAMED", named_rows)):
    for (service, network), addr in sorted(rows.items()):
        have = {netname(k): (c or {}).get("ipv4_address") for k, c in ((services.get(service) or {}).get("networks") or {}).items()}
        if service in services and have.get(network) != addr:
            fail(f"{list_name} in scripts/lib.sh fixes {service} at {addr} on {network}, and the stack does not")

# No network has a name service (scripts/lib.sh), so an app finds each
# backend whose name its settings hold by the backend's fixed address, named
# in its own extra_hosts as PERSONAL_NAMED fixes it.
backends = {service: addr for (service, _), addr in named_rows.items()}
for name, s in sorted(services.items()):
    hosts = s.get("extra_hosts") or []
    hosts = [f"{k}:{v}" for k, v in hosts.items()] if isinstance(hosts, dict) else [str(h) for h in hosts]
    pinned = dict(re.split(r"[=:]", h, maxsplit=1) for h in hosts if re.match(r"[^=:]+[=:]", h))
    settings = " ".join(str(v) for v in (s.get("environment") or {}).values())
    for backend, addr in sorted(backends.items()):
        if backend == name or backend not in services:
            continue
        uses = re.search(r"(?<![\w.-])%s(?![\w-])" % re.escape(backend), settings)
        if uses and pinned.get(backend) != addr:
            fail(f"service {name} finds {backend} by name, and its extra_hosts does not pin {backend} to {addr},"
                 " its address in PERSONAL_NAMED: with no name service it would find nothing")
        elif backend in pinned and pinned[backend] != addr:
            fail(f"service {name} pins {backend} to {pinned[backend]}, not {addr}, its address in PERSONAL_NAMED")

# And the other way: an address the firewall keys an exception on, left behind
# by a service that is gone, would pass to the next service fixed at it. Taken
# from nft's own listing, where a prefix or a range is every address it holds.
# One that holds all of the containers' range, as the private set's
# 172.16.0.0/12 does, singles out no container. A raw payload match
# (@nh,96,32) lists as a bare integer and is not read. Without the listing,
# the template's literal addresses stand in.
def spans(node):
    if isinstance(node, list):
        for v in node:
            yield from spans(v)
    elif isinstance(node, dict) and isinstance(node.get("prefix"), dict):
        n = ipaddress.ip_network(f"{node['prefix']['addr']}/{node['prefix']['len']}", strict=False)
        yield str(n), n[0], n[-1]
    elif isinstance(node, dict) and isinstance(node.get("range"), list):
        lo, hi = map(ipaddress.ip_address, node["range"])
        yield f"{lo}-{hi}", lo, hi
    elif isinstance(node, dict):
        for k, v in node.items():
            if k not in ("comment", "log"):
                yield from spans(v)
    elif isinstance(node, str):
        try:
            a = ipaddress.ip_address(node)
        except ValueError:
            return
        yield node, a, a

fixed = {ipaddress.ip_address(cfg["ipv4_address"]) for s in services.values()
         for cfg in (s.get("networks") or {}).values() if (cfg or {}).get("ipv4_address")}
stray = set()
for shown, lo, hi in (spans(listed) if listed else ((a, ipaddress.ip_address(a), ipaddress.ip_address(a)) for a in addrs)):
    if lo.version != 4:
        continue
    single = lo == hi
    lo, hi = max(lo, containers[0]), min(hi, containers[-1])
    if lo <= hi and (lo, hi) != (containers[0], containers[-1]):
        held = int(hi) - int(lo) + 1
        unfixed = held - sum(lo <= a <= hi for a in fixed)
        if unfixed:
            stray.add((shown, single, unfixed, held))
for shown, single, unfixed, held in sorted(stray):
    if single:
        fail(f"the firewall names {shown}, which no service fixes: a service later given that address would inherit its exception")
    else:
        fail(f"the firewall names {shown}, and no service fixes {unfixed} of the {held} addresses it holds: a service later given one would inherit its exception")

# The exception to the Pi's 443 belongs to the apps that sign in through
# Authentik, each by its fixed address, and to nothing else: read from the
# listing, every accept in forward to @pi on 443 and the sources it names.
def values(right):
    items = right.get("set") if isinstance(right, dict) and "set" in right else [right]
    shown = []
    for v in items:
        if isinstance(v, dict) and isinstance(v.get("prefix"), dict):
            shown.append(f"{v['prefix']['addr']}/{v['prefix']['len']}")
        elif isinstance(v, dict) and isinstance(v.get("range"), list):
            shown.append("-".join(map(str, v["range"])))
        else:
            shown.append(v)
    return shown

# Every way out to the LAN from a network other than the internet one is an
# exception, which names the fixed addresses it is for: unkeyed, every
# container there inherits it. personal_direct reaches the internet and
# DNS_SERVERS by design, as smoke.sh has it. Its exception to the Pi's 443 is
# keyed above. Read from the namespace's table, where each container's
# address is still its source.
INTERNET = "personal_direct"
lan_if = E["LAN_IF"]
bridges = {b for *_, b, _ in declared.values()}
keyed_from = bridges - {declared[INTERNET][3]} if INTERNET in declared else bridges
to_auth, unkeyed, wide = set(), False, set()
for item in listed:
    rule = item.get("rule") if isinstance(item, dict) else None
    if not rule or rule.get("chain") != "forward":
        continue
    src, pi_dst, https, accept, drop = None, False, False, False, False
    inif = outif = None
    conntrack = replies = dnat = narrowed = False
    for e in rule.get("expr") or []:
        m = e.get("match") if isinstance(e, dict) else None
        if isinstance(e, dict) and "accept" in e:
            accept = True
        if isinstance(e, dict) and "drop" in e:
            drop = True
        if not m:
            continue
        ct = ((m.get("left") or {}).get("ct") or {}).get("key")
        if ct == "state":
            conntrack = True
            # An accept of replies alone admits nothing new. One of ct state
            # new, or != invalid, admits as much as no match at all.
            states = m.get("right")
            states = states.get("set") if isinstance(states, dict) else states
            states = set(states) if isinstance(states, list) else {states}
            replies = replies or (m.get("op") in ("in", "==") and states <= {"established", "related"})
        elif ct == "status" and m.get("right") == "dnat" and m.get("op") in ("in", "=="):
            dnat = True
        else:
            narrowed = True
        if m.get("op") != "==":
            continue
        meta = ((m.get("left") or {}).get("meta") or {}).get("key")
        if meta == "iifname":
            inif = values(m.get("right"))
        elif meta == "oifname":
            outif = values(m.get("right"))
        field = ((m.get("left") or {}).get("payload") or {})
        if field.get("protocol") == "ip" and field.get("field") == "saddr":
            src = values(m.get("right"))
        elif field.get("protocol") == "ip" and field.get("field") == "daddr" and m.get("right") == "@pi":
            pi_dst = True
        elif field.get("protocol") in ("tcp", "th") and field.get("field") == "dport":
            https = 443 in values(m.get("right"))
    if pi_dst and https and accept:
        if src is None:
            unkeyed = True
        else:
            to_auth |= {str(v) for v in src}
    # No iifname is every bridge, and no oifname every way out.
    if accept and src is None and not replies and (outif is None or lan_if in outif):
        wide |= (set(inif) if inif is not None else bridges) & keyed_from
if listed:
    for bridge in sorted(wide):
        fail(f"the namespace's forward chain accepts from {bridge} to the LAN with no fixed source address,"
             " so every container there inherits the exception")
    clients = {name: {(c or {}).get("ipv4_address") for c in (s.get("networks") or {}).values()} - {None}
               for name, s in services.items() if oidc(s) or ollama(s)}
    if unkeyed:
        fail("the firewall lets any container reach the Pi's 443: each exception there must name its client's fixed address")
    for name, own in sorted(clients.items()):
        if not own & to_auth:
            fail(f"service {name} " + ("signs in through Authentik" if oidc(services[name]) else "asks Ollama through the gateway")
                 + ", and the firewall lets no fixed address of its reach the Pi's 443: "
                 + ("its code exchange" if oidc(services[name]) else "each request") + " would be dropped")
    for a in sorted(to_auth - set().union(*clients.values())):
        fail(f"the firewall lets {a} reach the Pi's 443, which is the fixed address of no client of Authentik or Ollama")

# The databases backup.sh dumps and restore.sh loads, as PERSONAL_DATABASES
# names them, against the stack: each is a service with that engine, account,
# database and profile, and every database server is one of them. A server
# missing from the list is neither dumped nor, its data directory being left
# out of the tar, archived at all. An engine's first image is the one that
# reads every dump in the drill. The rest serve it too, as PostGIS's does
# Postgres.
engines = {"postgres": (("docker.io/library/postgres", "docker.io/postgis/postgis"), "POSTGRES_USER", "POSTGRES_DB")}
servers = {repo_img for repo_imgs, _, _ in engines.values() for repo_img in repo_imgs}
by_container = {s.get("container_name"): (n, s) for n, s in services.items()}
listed_dbs = set()
for line in E["DATABASES"].splitlines():
    container, engine, user, db, _, profile = line.split("|")
    listed_dbs.add(container)
    name, s = by_container.get(container, (None, None))
    if s is None:
        fail(f"PERSONAL_DATABASES in scripts/lib.sh names {container}, which no service is")
        continue
    repo_imgs, ukey, dkey = engines.get(engine, ((), None, None))
    envs = s.get("environment") or {}
    if image_repo(s.get("image", "")) not in repo_imgs:
        fail(f"PERSONAL_DATABASES has {container} as {engine}, and it runs {s.get('image')}")
    elif (envs.get(ukey), envs.get(dkey)) != (user, db):
        fail(f"PERSONAL_DATABASES has {container}'s account and database as {user} and {db}, and the stack makes"
             f" {envs.get(ukey)} and {envs.get(dkey)}: backup.sh would dump nothing")
    if (s.get("profiles") or [""])[0] != profile:
        fail(f"PERSONAL_DATABASES has {container} under profile {profile or 'none'}, and it runs under"
             f" {(s.get('profiles') or ['none'])[0]}: backup.sh would fail, or pass, on the wrong one")
    # backup.sh looks for the data of a server that is not running at
    # CONFIG_ROOT/<service>, named from the container as restore.sh names the
    # service it starts, to say when a profile switched off leaves it out.
    data = os.path.join(config_root, name)
    if not any(v.get("type") == "bind" and os.path.normpath(v.get("source") or "") == data for v in s.get("volumes") or []):
        fail(f"PERSONAL_DATABASES has {container}, whose data backup.sh looks for in {data}, and the service keeps none there")
# restore.sh's drill reads each dump with the server the stack pins, taken
# from the stack files' image: lines, and refuses to check any while an
# engine is pinned at two tags, or none.
for engine, (repo_imgs, _, _) in sorted(engines.items()):
    tags = {repo_img: set() for repo_img in repo_imgs}
    for f, repo_img in ((f, r) for f in glob.glob("stacks/*.yaml") for r in repo_imgs):
        # [^\S\n] as grep's [[:space:]], within one line: \s would follow an
        # image: whose value YAML has on the next line, which grep never does.
        tags[repo_img] |= set(re.findall(rf"(?m)^[^\S\n]+image:[^\S\n]*{re.escape(repo_img)}:([^\s#]+)", open(f).read()))
    reader = tags[repo_imgs[0]]
    if len(reader) != 1:
        fail(f"the stack files pin {repo_imgs[0]} at {', '.join(sorted(reader)) or 'no tag'}, not one: restore.sh's drill"
             f" takes the server that reads the {engine} dumps from that pin, and checks none without it")
        continue
    # A dump opens only in its own major or a later one, so a server of
    # another major would be dumped into what the drill cannot read.
    major = re.match(r"\d+", next(iter(reader)))
    for repo_img in repo_imgs[1:]:
        for tag in sorted(tags[repo_img]):
            if not major or not re.match(rf"{major.group()}(?!\d)", tag):
                fail(f"the stack files pin {repo_img}:{tag.partition('@')[0]} beside {repo_imgs[0]}:"
                     f"{next(iter(reader)).partition('@')[0]}, another major of {engine}: restore.sh's drill reads"
                     " every dump with the second")
for name, s in sorted(services.items()):
    if image_repo(s.get("image", "")) in servers and s.get("container_name") not in listed_dbs:
        fail(f"service {name} is a database server that PERSONAL_DATABASES in scripts/lib.sh does not name: backup.sh would never dump it")
# Dumped, so never tarred: a live database's files copied as they change are
# torn. A bare name in EXCLUDES leaves out a directory at any depth, one with
# a slash the path from CONFIG_ROOT.
try:
    excludes = re.search(r"(?m)^EXCLUDES=\(([^)]*)\)", open(os.path.join(repo, "scripts/backup.sh")).read()).group(1).split()
except (OSError, AttributeError):
    excludes = None
    fail("EXCLUDES in scripts/backup.sh could not be read, so whether it leaves each database's files out of the tar was NOT checked")
for name, s in sorted(services.items()) if excludes is not None else ():
    if image_repo(s.get("image", "")) not in servers:
        continue
    for v in s.get("volumes") or []:
        source = os.path.normpath(v.get("source") or "")
        if v.get("type") != "bind" or not within(source, config_root) or source == config_root:
            continue
        rel = os.path.relpath(source, config_root)
        if not any(rel == e or rel.startswith(e + "/") if "/" in e else e in rel.split("/") for e in excludes):
            fail(f"service {name} keeps its database in {rel}, which EXCLUDES in scripts/backup.sh does not leave out of"
                 " the tar, so each archive would hold its files torn as well as its dump")

# The household job: built here from tools/household, and run against the
# server it was built for. @actual-app/api runs the budget engine itself, and
# one release apart from the server it can refuse its migrations, so the
# server's pin, the API in the lock file npm ci installs, and the image tag
# that names the server are one version.
job = services.get("household")
actual = services.get("actual") or {}
if not job:
    fail("there is no household service: the ledger's job (docs/06-household.md)")
else:
    context = os.path.realpath(str((job.get("build") or {}).get("context") or ""))
    if context != os.path.realpath(os.path.join(repo, "tools/household")):
        fail(f"the household job is built from {context or 'nowhere'}, not tools/household")
    server = actual.get("image", "").partition("@")[0]
    found = {"the server's pin": server.rpartition(":")[2] if "actual-server:" in server else None}
    m = re.fullmatch(r"personal-household:([^:@/]+)", job.get("image", ""))
    found["the job's tag"] = m.group(1) if m else None
    try:
        with open(os.path.join(repo, "tools/household/package-lock.json")) as fh:
            found["@actual-app/api in package-lock.json"] = json.load(fh)["packages"]["node_modules/@actual-app/api"]["version"]
        with open(os.path.join(repo, "tools/household/package.json")) as fh:
            found["@actual-app/api in package.json"] = json.load(fh)["dependencies"]["@actual-app/api"]
    except (OSError, ValueError, KeyError, TypeError) as e:
        fail(f"tools/household's package.json or package-lock.json could not be read ({e}), so the job's API was NOT compared with the server")
    if not m:
        fail(f"the household job's image is {job.get('image')!r}, not personal-household:<the server's version>")
    if len(set(found.values())) != 1 or None in found.values():
        fail("the household job is not in lockstep with Actual: " + ", ".join(f"{k} {v}" for k, v in found.items()) +
             ": move them together (docs/06-household.md, section 9)")
    # What it is built from is pinned as exactly as any image in the stack.
    try:
        froms = re.findall(r"(?mi)^FROM\s+(?:--\S+\s+)*(\S+)", open(os.path.join(context, "Dockerfile")).read())
    except OSError:
        froms = []
        fail("the household job's Dockerfile could not be read, so the image it is built from was NOT checked")
    for base in froms:
        base_ref, _, base_digest = base.partition("@")
        if not re.match(r"^(ghcr\.io|docker\.io)/[^:@]+:[^:@]+$", base_ref) or \
                not re.search(r"(?<![\d.])\d+(\.\d+){2,}(?![\d.])", base_ref.rpartition(":")[2]) or \
                not re.fullmatch(r"sha256:[0-9a-f]{64}", base_digest):
            fail(f"the household job is built FROM {base}, which is not an exact tag on an explicit registry pinned"
                 " by its digest")
    # The Shared group's categories, read as the job reads them
    # (tools/household/src/config.js, readCategories): converge refuses to
    # run on a list that is empty or names one twice.
    listing = "config/static/household/categories.txt"
    try:
        with open(os.path.join(repo, listing), encoding="utf-8") as fh:
            names = [n for n in (line.strip() for line in fh.read().split("\n")) if n and not n.startswith("#")]
    except (OSError, ValueError) as e:
        names = None
        fail(f"{listing} could not be read ({e}): make household would refuse to converge")
    if names is not None and not names:
        fail(f"{listing} lists no category: make household would refuse to converge")
    for n in sorted({n for n in names or () if names.count(n) > 1}):
        fail(f"{listing} lists {n} twice: make household would refuse to converge")

# Up's feed, split by what each half holds (docs/06-household.md, section 11):
# up-fetch reaches the internet with the Up tokens, and must never hold
# Actual's token or the budgets. The job reaches Actual, and must never hold
# an Up token. Each is what the other's compromise would add to.
fetcher = services.get("up-fetch")
if not fetcher:
    fail("there is no up-fetch service: Up's feed (docs/06-household.md, section 11)")
elif job:
    if fetcher.get("image") == job.get("image"):
        fail(f"up-fetch runs {fetcher.get('image')!r}, the household job's own image, which carries the job's code"
             " and Actual's API beside the Up tokens")
    ran = {k: fetcher.get(k) for k in ("entrypoint", "command") if fetcher.get(k) is not None}
    if ran:
        fail(f"up-fetch sets {', '.join(f'{k} {v!r}' for k, v in ran.items())}: its image's own entrypoint, the"
             " fetcher alone, is what runs")
    fenv, jenv = fetcher.get("environment") or {}, job.get("environment") or {}
    held = sorted(k for k in fenv if k in ("HOUSEHOLD_TOKEN", "ACTUAL_SERVER_URL") or "E2E" in k)
    if held:
        fail("up-fetch is given " + ", ".join(held) + ", but it reaches the internet, and must hold nothing of Actual's")
    tokens = sorted(k for k in jenv if k.endswith("_UP_TOKEN"))
    if tokens:
        fail("the household job is given " + ", ".join(tokens) + ", but it reaches Actual, and must hold no Up token")
    # The rent book's reference and amounts, and the bills' settings, stay
    # with the job.
    rent_values = sorted(k for k in fenv if k.startswith(("HOUSEHOLD_RENT", "HOUSEHOLD_BILLS")))
    if rent_values:
        fail("up-fetch is given " + ", ".join(rent_values) + ", but it reaches the internet, and the rent book and the"
             " bills are the job's alone")
    feeds = os.path.normpath(os.path.join(config_root, "household", "feeds"))
    mounts = [(os.path.normpath(v.get("source") or ""), v.get("target")) for v in fetcher.get("volumes") or []]
    if mounts != [(feeds, "/feeds")]:
        fail(f"up-fetch mounts {', '.join(f'{a}:{b}' for a, b in mounts) or 'nothing'}, not {feeds}:/feeds alone"
             ": the budgets' copies and the job's lock are not its to read")
    if not fetcher.get("read_only") or not job.get("read_only"):
        fail("up-fetch and the household job must both run on a read-only root")

# The bills' calendar (docs/06-household.md, section 14): the job's own image,
# running its server alone, on the calendar's folder alone and read only, with
# nothing of Actual's or Up's, and on ingress alone, where it answers the Pi
# and reaches nothing.
cal = services.get("bills")
if not cal:
    fail("there is no bills service: the bills' calendar (docs/06-household.md, section 14)")
else:
    if job and cal.get("image") != job.get("image"):
        fail(f"the bills service runs {cal.get('image')!r}, not the household job's image, {job.get('image')!r}")
    if os.path.realpath(str((cal.get("build") or {}).get("context") or "")) != os.path.realpath(os.path.join(repo, "tools/household")):
        fail("the bills service is not built from tools/household, as the job's image it runs is")
    if cal.get("entrypoint") != ["node", "/app/src/calendar.js"]:
        fail("the bills service must run node /app/src/calendar.js, the calendar's server, and never the job")
    given = sorted((cal.get("environment") or {}))
    if given != ["HOUSEHOLD_BILLS_CALENDAR_TOKEN"]:
        fail("the bills service is given " + (", ".join(given) or "nothing") + ", not HOUSEHOLD_BILLS_CALENDAR_TOKEN"
             " alone: it answers the network, and holds nothing of Actual's or Up's")
    calendar = os.path.normpath(os.path.join(config_root, "household", "calendar"))
    mounts = [(os.path.normpath(v.get("source") or ""), v.get("target"), bool(v.get("read_only"))) for v in cal.get("volumes") or []]
    if mounts != [(calendar, "/calendar", True)]:
        fail(f"the bills service mounts {', '.join(f'{a}:{b}' for a, b, _ in mounts) or 'nothing'}, not {calendar}:/calendar"
             " alone, read only: the budgets' copies, the feeds and the job's lock are not its to read")
    if not cal.get("read_only"):
        fail("the bills service must run on a read-only root")
    if sorted(cal.get("networks") or {}) != ["ingress"]:
        fail("the bills service must be on ingress alone, where it answers the Pi and reaches nothing")

# Each app's own sign-in, pinned here rather than left to its UI or its
# defaults, behind the gateway's forward authentication.
def env_of(name): return (services.get(name) or {}).get("environment") or {}
PINS = {
    "actual": {
        # OpenID alone from the first start: a password method ever allowed
        # signs in as the server's hidden admin, enforce or not.
        "ACTUAL_LOGIN_METHOD": ("openid", "a password sign-in would sit beside Authentik's"),
        "ACTUAL_ALLOWED_LOGIN_METHODS": ("openid", "a password left allowed signs in as the server's hidden admin"),
        "ACTUAL_OPENID_ENFORCE": ("true", "the server would offer a way round Authentik"),
        "ACTUAL_TRUSTED_PROXIES": (pi, "anything else on the VM could choose the address its failed sign-ins count against"),
    },
    "ghostfolio": {
        "ENABLE_FEATURE_AUTH_OIDC": ("true", "Ghostfolio would sign in by security token alone"),
        "ENABLE_FEATURE_AUTH_TOKEN": ("false", "the security-token sign-in would be offered beside Authentik's"),
        "ENABLE_FEATURE_MCP": ("false", "/mcp would take an access a member grants as a lasting key to the portfolio"),
        "ENABLE_FEATURE_MCP_OAUTH": ("false", "Ghostfolio would advertise an OAuth authorisation server of its own for /mcp"),
    },
    "wallos": {
        "OIDC_ENABLED": ("true", "Wallos would sign in by password"),
        "OIDC_DISABLE_PASSWORD_LOGIN": ("true", "a posted password would still sign in"),
        "OIDC_AUTO_CREATE_USER": ("false", "anyone Authentik admits would get an account of their own"),
        "OIDC_REQUIRE_EMAIL_VERIFIED": ("true", "the first sign-in would link the household account to an email no one vouched for"),
        "SSRF_ALLOWLIST": (f"auth.{domain}", "Wallos's server-side requests would reach more of the house than Authentik"),
    },
    "linkding": {
        "LD_ENABLE_OIDC": ("True", "linkding would sign in by password"),
        "LD_DISABLE_LOGIN_FORM": ("True", "the password form would be offered beside Authentik"),
        "LD_ENABLE_AUTH_PROXY": ("False", "linkding would trust a username header anything on the Pi could send"),
    },
}
# openGym signs in through Authentik, and by passkey to an administrator's
# profile alone, bound to its route's name (api/oidc and api/server.js at
# 1.4.7).
PINS["opengym-api"] = {
    "OIDC_ISSUER": (f"https://auth.{domain}/application/o/opengym/",
                    "it would find another application's client, or none, at discovery"),
    "OIDC_SCOPES": ("openid profile email opengym", "the group claim comes with the scope opengym alone, and without"
                                                   " it every sign-in is refused"),
    "OIDC_GROUPS_CLAIM": ("opengym_groups", "it would read a claim the gateway's client does not send, or one that"
                                            " leaves out the groups a partner inherits"),
    "OIDC_ALLOWED_GROUPS": ("personal", "any Authentik account that reached it could make a profile"),
    "OIDC_ONLY": ("1", "a passkey or a password sign-up would make a profile round Authentik"),
    "INVITE_ONLY": ("1", "were OIDC_ALLOWED_GROUPS ever emptied, every Authentik account could make a profile"),
    "OIDC_EMAIL_LINKING": ("0", "a first sign-in would take over the profile whose address matches, which a passkey"
                                " sign-up chose unverified"),
    "RP_ID": (f"gym.{domain}", "a passkey is bound to its relying party's name, and the browser refuses one the route does not serve"),
    "ORIGIN": (f"https://gym.{domain}", "every passkey ceremony at the route would fail its origin check"),
    "ALLOW_GUEST": ("0", "a guest's workouts would live in one browser, out of the backup's reach"),
    "COACH_DISABLED": ("1", "an admin could switch on the AI Coach, which sends workouts to a model's provider"),
    "TRUST_PROXY": ("1", "its sign-in throttle would count the web container rather than the address nginx passes"),
    "ADMIN_DATA_VIEW": ("0", "an admin would see every profile's workouts and body weight"),
    "API_TOKENS": ("0", "a member could make a bearer key to their workouts that outlives the session that made it,"
                          " and Authentik's"),
    "MCP": ("0", "openGym would serve OAuth sign-in for an AI assistant's connector"),
    "TRAINERS": ("0", "openGym would let trainer and gym accounts read and change what a member shares"),
}
# Nametag signs in through Authentik alone, and reaches nothing on the
# internet but its mail (lib/env.ts and lib/auth.ts at 0.70.0).
PINS["nametag"] = {
    "NEXTAUTH_URL": (f"https://circle.{domain}", "its sign-in would return to an address the route does not serve"),
    "OIDC_ISSUER_URL": (f"https://auth.{domain}/application/o/nametag/",
                        "it would find another application's client, or none, at discovery"),
    "DISABLE_PASSWORD_LOGIN": ("true", "a password form, its sign-up and its reset would sit beside Authentik"),
    "DISABLE_REGISTRATION": ("true", "were password sign-in ever on, anyone reaching it could make an account"),
    "DISABLE_GEOCODING": ("true", "each address would go to nominatim.openstreetmap.org, which the firewall drops"),
    "TRUSTED_PROXY_COUNT": ("1", "its sign-in throttle would count the wrong hop of X-Forwarded-For"),
    "TRUSTED_PROXY_HEADER": ("x-forwarded-for", "its sign-in throttle would trust a header the Pi does not set"),
    "SMTP_REQUIRE_TLS": ("true", "on 587 a server that offered no STARTTLS would receive the password in clear"),
}
for k, why in (("SAAS_MODE", "billing and its limits, for the hosted service"),
               ("GOOGLE_CLIENT_ID", "a sign-in by Google beside Authentik"),
               ("GOOGLE_CLIENT_SECRET", "a sign-in by Google beside Authentik"),
               ("RESEND_API_KEY", "its mail through Resend's service on the internet"),
               ("STRIPE_WEBHOOK_SECRET", "billing, for the hosted service"),
               ("GEOCODER_URL", "each address sent to a geocoder"),
               ("PHOTO_STORAGE_PATH", "its photos outside the tree the backup holds"),
               ("VAPID_PUBLIC_KEY", "push through the browsers' services on the internet, which the firewall drops"),
               ("VAPID_PRIVATE_KEY", "push through the browsers' services on the internet, which the firewall drops")):
    if k in env_of("nametag"):
        fail(f"nametag sets {k}: {why}")
if "nametag" in services:
    reach = {name: sorted(netname(k) for k in (services.get(name) or {}).get("networks") or {})
             for name in ("nametag", "nametag-db")}
    if reach["nametag"] != ["personal_circle", "personal_ingress"]:
        fail(f"nametag is on {', '.join(map(str, reach['nametag'])) or 'no network'}, not personal_ingress and"
             " personal_circle: it answers the Pi and reaches Authentik and its mail on the first, and its database on"
             " the second")
    if reach["nametag-db"] != ["personal_circle"]:
        fail(f"nametag-db is on {', '.join(map(str, reach['nametag-db'])) or 'no network'}, not personal_circle alone:"
             " it holds everyone the couple knows, which nothing outside needs")
    if (services.get("nametag-db") or {}).get("ports"):
        fail("nametag-db publishes a port: Nametag's own route is the one way in")
    url = re.match(r"postgresql://nametag:([^@]*)@nametag-db:5432/nametag\b", env_of("nametag").get("DATABASE_URL", ""))
    if not url or url.group(1) != env_of("nametag-db").get("POSTGRES_PASSWORD"):
        fail("nametag's DATABASE_URL is not nametag-db's database as its account, with its POSTGRES_PASSWORD:"
             " Postgres would refuse it")
# openNutrition keeps accounts of its own behind forward auth, reads openGym's
# server on its own network, and sends no meal photo to a model's provider
# (src/server/config.ts and src/modules/integration/opengym.ts at 0.3.3).
PINS["opennutrition"] = {
    "APP_URL": (f"https://nutrition.{domain}", "its cookies, links and passkeys would name an address the route does"
                                               " not serve"),
    "REGISTRATION_OPEN": ("false", "anyone past forward auth could make an account after the first, with no invite"),
    "LOGIN_REQUIRED": ("true", "whoever reached it would be its one user, with no account of their own"),
    "COOKIE_SECURE": ("true", "its session cookie could be sent without TLS"),
    "TRUST_PROXY": ("true", "its throttles on sign-in and the pairing code would count the Pi, so one client could"
                            " lock everyone out"),
    "OPENGYM_URL": ("http://172.29.6.10:3000", "it would look for openGym where the firewall lets it reach nothing, and"
                                               " no partner could link the two"),
    "INTEGRATION_ORIGINS": (f"https://gym.{domain}", "openGym's web app could not read its totals, or another origin"
                                                     " could"),
    "AI_PROVIDER": ("none", "meal photos would go to a model's provider"),
}
for k, why in (("ANTHROPIC_API_KEY", "meal photos sent to Anthropic"),
               ("OPENAI_COMPAT_API_KEY", "meal photos sent to a model's provider"),
               ("CLAUDE_CODE_BRIDGE_URL", "meal photos sent to a bridge outside the stack"),
               ("CLAUDE_CODE_BRIDGE_SECRET", "meal photos sent to a bridge outside the stack"),
               ("COMMERCIAL_BARCODE_API_KEY", "each barcode sent to a commercial provider"),
               ("RP_ID", "its passkeys bound to a name other than its route's")):
    if k in env_of("opennutrition"):
        fail(f"opennutrition sets {k}: {why}")
if "opennutrition" in services:
    reach = {name: sorted(netname(k) for k in (services.get(name) or {}).get("networks") or {})
             for name in ("opennutrition", "opennutrition-db", "opennutrition-seed")}
    if reach["opennutrition"] != ["personal_direct", "personal_gym", "personal_nutrition"]:
        fail(f"opennutrition is on {', '.join(map(str, reach['opennutrition'])) or 'no network'}, not personal_direct,"
             " personal_gym and personal_nutrition: its lookups go to the internet on the first, it reads openGym's"
             " server on the second, and its database on the third")
    for name in ("opennutrition-db", "opennutrition-seed"):
        if reach[name] != ["personal_nutrition"]:
            fail(f"{name} is on {', '.join(map(str, reach[name])) or 'no network'}, not personal_nutrition alone: it"
                 " needs nothing but the database there")
    if (services.get("opennutrition-db") or {}).get("ports"):
        fail("opennutrition-db publishes a port: openNutrition's own route is the one way in")
    for name in ("opennutrition", "opennutrition-seed"):
        url = re.match(r"postgres://opennutrition:([^@]*)@opennutrition-db:5432/opennutrition$",
                       env_of(name).get("DATABASE_URL", ""))
        if not url or url.group(1) != env_of("opennutrition-db").get("POSTGRES_PASSWORD"):
            fail(f"{name}'s DATABASE_URL is not opennutrition-db's database as its account, with its"
                 " POSTGRES_PASSWORD: Postgres would refuse it")
# Dawarich signs in through Authentik alone, asks no service on the internet
# where anyone has been, and shows its first-run page to nobody (config/ at
# 1.26.1: initializers/01_constants.rb, environments/production.rb and
# puma.rb).
PINS["dawarich"] = {
    "RAILS_ENV": ("production", "it would sign its sessions with the key its public image holds"),
    "SELF_HOSTED": ("true", "it would run as the authors' cloud does, with no sign-in by OpenID"),
    "APPLICATION_HOSTS": (f"places.{domain}", "it would answer the route 403, or answer for any name"),
    "APPLICATION_PROTOCOL": ("https", "its session cookie could be sent without TLS"),
    "OIDC_ISSUER": (f"https://auth.{domain}/application/o/dawarich/",
                    "it would find another application's client, or none, at discovery"),
    "OIDC_REDIRECT_URI": (f"https://places.{domain}/users/auth/openid_connect/callback",
                          "its sign-in would return to an address the gateway's client refuses"),
    "OIDC_PKCE_ENABLED": ("true", "whoever read a sign-in's code on its way back could spend it"),
    "OIDC_AUTO_REGISTER": ("true", "neither of you could sign in, as nothing else makes an account"),
    "ALLOW_EMAIL_PASSWORD_LOGIN": ("false", "a password would sign in beside Authentik, on the pages and on the API"),
    "ALLOW_EMAIL_PASSWORD_REGISTRATION": ("false", "whoever reached it could make an account round Authentik"),
    "STORE_GEODATA": ("false", "each position that arrives would queue a lookup of its address"),
    "PRINT_ORDER_URL": ("", "a button would send a map of someone's movements to the authors' printer"),
    "APP_PATH": ("/none", "its start would write into the image's folders, and stop on the read-only root"),
    "TMPDIR": ("/var/app/tmp", "a large upload would be held in memory, and end it at its limit"),
    "PIDFILE": ("/tmp/server.pid", "the start after a power cut would find the last one's, and stop"),
}
for k, why in (("PHOTON_API_HOST", "each position sent to a lookup service"),
               ("NOMINATIM_API_HOST", "each position sent to a lookup service"),
               ("GEOAPIFY_API_KEY", "each position sent to a lookup service"),
               ("LOCATIONIQ_API_KEY", "each position sent to a lookup service"),
               ("SENTRY_DSN", "its errors, and what they quote, sent to Sentry"),
               ("POSTHOG_ENABLED", "each page seen reported to PostHog from the browser"),
               ("MANAGER_URL", "each account made reported to the authors' cloud"),
               ("SUBSCRIPTION_WEBHOOK_SECRET", "routes of the authors' cloud opened, one of which says who has an account"),
               ("PROMETHEUS_EXPORTER_ENABLED", "its figures served at /metrics to whoever reaches it"),
               ("SMTP_SERVER", "a password reset by mail beside Authentik, and a server the firewall keeps out of reach"),
               ("PUID", "its entrypoint changing account, which it has no capability for"),
               ("PGID", "its entrypoint changing account, which it has no capability for")):
    if k in env_of("dawarich"):
        fail(f"dawarich sets {k}: {why}")
if "dawarich" in services:
    # What closes the page that makes the first visitor its administrator, and
    # the switch that outranks ALLOW_EMAIL_PASSWORD_REGISTRATION, ahead of the
    # server in one command: a server that listened first would offer both.
    ran = " ".join(str(c) for c in services["dawarich"].get("command") or [])
    shut = ran.find("DawarichSettings.set_registration_enabled(false)' && exec bundle exec puma")
    if not 0 <= ran.find("bin/rails runner 'User.mark_setup_complete!;") < shut:
        fail("dawarich's command does not run User.mark_setup_complete! and turn sign-up off before its server listens:"
             " whoever opened /setup first would be its administrator")
    if services["dawarich"].get("mem_limit") != "1073741824":
        fail(f"dawarich's mem_limit is {services['dawarich'].get('mem_limit') or 'unset'}, not 1g: one import read whole"
             " could take the memory of every app beside it (docs/decisions.md, \"Dawarich alone has a memory limit\")")
    reach = {name: sorted(netname(k) for k in (services.get(name) or {}).get("networks") or {})
             for name in ("dawarich", "dawarich-db", "dawarich-cache")}
    if reach["dawarich"] != ["personal_ingress", "personal_places"]:
        fail(f"dawarich is on {', '.join(map(str, reach['dawarich'])) or 'no network'}, not personal_ingress and"
             " personal_places: it answers the Pi and reaches Authentik on the first, and its database and its cache on"
             " the second. Any other lets it say where you have been")
    for name in ("dawarich-db", "dawarich-cache"):
        if reach[name] != ["personal_places"]:
            fail(f"{name} is on {', '.join(map(str, reach[name])) or 'no network'}, not personal_places alone: nothing"
                 " but Dawarich needs it")
    if env_of("dawarich").get("DATABASE_PASSWORD") != env_of("dawarich-db").get("POSTGRES_PASSWORD"):
        fail("dawarich's DATABASE_PASSWORD is not dawarich-db's POSTGRES_PASSWORD: Postgres would refuse it")
    url = re.fullmatch(r"redis://:([^@]*)@dawarich-cache:6379", env_of("dawarich").get("REDIS_URL", ""))
    if not url or {env_of("dawarich-cache").get(k) for k in ("VALKEY_PASSWORD", "REDISCLI_AUTH")} != {url.group(1)}:
        fail("dawarich's REDIS_URL is not dawarich-cache's with the password it asks for: every page would fail")
    # In memory alone, an import cut by a stop of the VM never runs again.
    if "--save 3600 1 " not in " ".join(str(c) for c in (services.get("dawarich-cache") or {}).get("command") or []):
        fail("dawarich-cache does not save its queue as it stops: an import that a stop of the VM cut short would never"
             " run again, though its page calls it completed")
for app, pins in PINS.items():
    if app not in services:
        fail(f"service {app} is gone, and its sign-in settings with it")
        continue
    have = env_of(app)
    for k, (want, why) in pins.items():
        if have.get(k) != want:
            fail(f"{app}'s {k} is {repr(have[k]) if k in have else 'unset'}, not {want!r}: {why}")
# openGym's first profile is made admin by nothing, nobody signs in by
# password, and its server answers its web container alone (api/server.js and
# web/nginx.conf.template at 1.4.7).
for k, why in (("FIRST_USER_ADMIN", "whoever made the first profile would be admin, seeing every profile's workouts"),
               ("PASSWORD_LOGIN", "a password would sign in beside the passkeys, throttled per address, and every"
                                  " address here is the Pi's")):
    if k in env_of("opengym-api"):
        fail(f"opengym-api sets {k}: {why}")
gym_nets = {name: sorted(netname(k) for k in (services.get(name) or {}).get("networks") or {})
            for name in ("opengym-api", "opengym")}
if gym_nets["opengym-api"] != ["personal_gym", "personal_ingress"]:
    fail(f"opengym-api is on {', '.join(map(str, gym_nets['opengym-api'])) or 'no network'}, not personal_gym and"
         " personal_ingress: its web container reaches it on the first, and it reaches Authentik from its fixed"
         " address on the second, and nothing else")
if gym_nets["opengym"] != ["personal_gym", "personal_ingress"]:
    fail(f"opengym is on {', '.join(map(str, gym_nets['opengym'])) or 'no network'}, not personal_ingress and"
         " personal_gym: it answers the Pi on the first and reaches its server on the second, and nothing else")
if (services.get("opengym-api") or {}).get("ports"):
    fail("opengym-api publishes a port: its server answers its web container alone, which overwrites the address"
         " its sign-in throttle and activity log read")
api_addr = next((((v or {}).get("ipv4_address")) for k, v in ((services.get("opengym-api") or {}).get("networks")
                 or {}).items() if netname(k) == "personal_gym"), None)
if (env_of("opengym").get("BACKEND"), env_of("opengym").get("PORT")) != (api_addr, env_of("opengym-api").get("PORT")):
    fail(f"opengym passes /api to {env_of('opengym').get('BACKEND')}:{env_of('opengym').get('PORT')}, not"
         f" opengym-api's fixed address, {api_addr}:{env_of('opengym-api').get('PORT')}. Its nginx resolves BACKEND"
         " at each request through Docker's 127.0.0.11, which nothing answers here, so a name answers 502")
# Inbox Zero: what it may send where, and its five containers' reach. The
# helpers run its own image, and each pair that must agree holds one value.
if "inbox-zero" in services:
    web = services["inbox-zero"]
    for k, (want, why) in {
        "SENSITIVE_DATA_POLICY_DEFAULT": ("REDACT", "a new mailbox would hand the model's provider whatever looks like a"
                                          " credential or a card number"),
        "INTERNAL_API_URL": ("http://127.0.0.1:3000", "the work it queues for itself would go through the gateway, whose"
                             " forward authentication answers it"),
        "HOSTNAME": ("0.0.0.0", "Next.js would listen on the container's name alone, and its calls to itself would fail"),
        "UPSTASH_REDIS_URL": ("http://inbox-zero-kv:8079", "its cache would be another than the bridge on its own network"),
        "NEXT_PUBLIC_EXTERNAL_API_ENABLED": ("false", "an API key would read and change the rules from outside a browser"),
        "NEXT_PUBLIC_BOOKING_LINKS_ENABLED": ("false", "it would offer booking pages nobody outside the house could reach"),
        "NEXT_PUBLIC_SMART_FILING_ENABLED": ("false", "it would file attachments into Drive, whose access is not set up"),
        "NEXT_PUBLIC_FOLLOW_UP_REMINDERS_ENABLED": ("false", "it would offer reminders whose scheduled call the relay does"
                                                    " not make"),
        "NEXT_PUBLIC_CONTACTS_ENABLED": ("false", "it would ask Google for every contact as well as the mail"),
        "NEXT_PUBLIC_WELCOME_UPGRADE_ENABLED": ("false", "it would offer the hosted service's plans"),
        "NEXT_PUBLIC_DISABLE_REFERRAL_SIGNATURE": ("true", "a reply could carry upstream's referral link"),
        "SSO_LOGIN_ENABLED": ("false", "its sign-in page would link a page asking for an organisation, whose"
                              " /api/sso/ the gateway refuses"),
        "ESTATE_SSO_ISSUER": (f"https://auth.{domain}/application/o/inbox-zero/", "its start would write another"
                              " application's endpoints, and every sign-in through Authentik would fail there"),
        "ESTATE_SSO_REDIRECT_URI": (f"https://inbox.{domain}/api/auth/sso/callback/authentik", "it would not be the"
                                    " return address Better Auth sends, and its start would write no client"),
        "ESTATE_SSO_SCOPES": ("openid profile inbox_zero", "the gateway's client gives a vouched-for address with the"
                              " scope inbox_zero alone, and without it every sign-in through Authentik is refused"),
        "APP_REVIEW_DEMO_ENABLED": ("false", "it would sign in the app stores' review accounts"),
        "CLI_LLM_ENABLED": ("false", "it could run a command line tool in a model's place"),
    }.items():
        if env_of("inbox-zero").get(k) != want:
            fail(f"inbox-zero's {k} is {env_of('inbox-zero').get(k)!r}, not {want!r}: {why}")
    for k in sorted(env_of("inbox-zero")):
        if re.match(r"(POSTHOG|SENTRY|AXIOM|TINYBIRD|LANGFUSE|QSTASH|LEMON_SQUEEZY|STRIPE|LOOPS|DUB|CRISP|RESEND)_", k) \
                or re.match(r"NEXT_PUBLIC_(POSTHOG|SENTRY|AXIOM|GTM|CRISP|DUB)_", k):
            fail(f"inbox-zero sets {k}: it would send what it sees, or schedule its work, through a service on the internet")
    if "HEALTH_API_KEY" in env_of("inbox-zero"):
        fail("inbox-zero sets HEALTH_API_KEY: its health check's header would be refused, and it would never be healthy")
    if env_of("inbox-zero").get("QUEUE_BACKEND") not in (None, "internal"):
        fail("inbox-zero sets QUEUE_BACKEND to another than internal: BullMQ needs a Redis it reaches itself and"
             " upstream's worker, neither of which runs here")
    reach = {name: sorted(netname(k) for k in (services.get(name) or {}).get("networks") or {})
             for name in ("inbox-zero", "inbox-zero-db", "inbox-zero-cache", "inbox-zero-kv", "inbox-zero-relay")}
    for name, want, why in (
            ("inbox-zero", ["personal_direct", "personal_inbox"], "it answers the Pi and reaches Google and the model on"
             " the first, and its database and the bridge on the second"),
            ("inbox-zero-db", ["personal_inbox"], "it holds every mailbox's tokens and history, which nothing outside needs"),
            ("inbox-zero-cache", ["personal_inbox"], "only the bridge asks it"),
            ("inbox-zero-kv", ["personal_inbox"], "only Inbox Zero asks it, and it needs nothing outside"),
            ("inbox-zero-relay", ["personal_direct", "personal_inbox"], "it pulls from Google on the first and posts"
             " to Inbox Zero on the second")):
        if reach[name] != want:
            fail(f"{name} is on {', '.join(map(str, reach[name])) or 'no network'}, not {' and '.join(want)}: {why}")
    for name in ("inbox-zero-db", "inbox-zero-cache", "inbox-zero-kv", "inbox-zero-relay"):
        if (services.get(name) or {}).get("ports"):
            fail(f"{name} publishes a port: Inbox Zero's own route is the one way in")
    for name, cmd in (("inbox-zero-kv", ["node", "/opt/estate/kv.mjs"]), ("inbox-zero-relay", ["node", "/opt/estate/relay.mjs"])):
        h = services.get(name) or {}
        if h.get("image") != web.get("image"):
            fail(f"{name} runs {h.get('image')!r}, not Inbox Zero's own {web.get('image')!r}, which carries the helper")
        if h.get("pull_policy") != "never" or h.get("build"):
            fail(f"{name} may be pulled, or is built apart: personal-inbox-zero is built once, as inbox-zero")
        if h.get("command") != cmd or h.get("entrypoint"):
            fail(f"{name}'s command is {h.get('command')!r}, not {' '.join(cmd)}")
    for (a, ka), (b, kb), what in (
            (("inbox-zero", "UPSTASH_REDIS_TOKEN"), ("inbox-zero-kv", "KV_TOKEN"), "the bridge would refuse Inbox Zero"),
            (("inbox-zero-kv", "VALKEY_PASSWORD"), ("inbox-zero-cache", "VALKEY_PASSWORD"), "Valkey would refuse the bridge"),
            (("inbox-zero", "CRON_SECRET"), ("inbox-zero-relay", "CRON_SECRET"), "Inbox Zero would refuse every scheduled call"),
            (("inbox-zero", "GOOGLE_PUBSUB_VERIFICATION_TOKEN"), ("inbox-zero-relay", "PUBSUB_TOKEN"),
             "Inbox Zero's webhook would refuse every notification")):
        if env_of(a).get(ka) != env_of(b).get(kb):
            fail(f"{a}'s {ka} and {b}'s {kb} differ: {what}")
        elif not env_of(a).get(ka) and "inbox" in on:
            fail(f"{a}'s {ka} and {b}'s {kb} are empty, and the profile inbox is on: {what}")
    web_addr = next((((v or {}).get("ipv4_address")) for k, v in (web.get("networks") or {}).items()
                     if netname(k) == "personal_inbox"), None)
    relay_hosts = dict(re.split(r"[=:]", str(h), maxsplit=1)
                       for h in (services.get("inbox-zero-relay") or {}).get("extra_hosts") or [] if re.match(r"[^=:]+[=:]", str(h)))
    if relay_hosts.get("inbox-zero") != web_addr or env_of("inbox-zero-relay").get("APP_URL") != "http://inbox-zero:3000":
        fail(f"inbox-zero-relay does not reach Inbox Zero at http://inbox-zero:3000 by its fixed address, {web_addr}:"
             " no name service answers on personal_inbox")
for k in ("LD_SUPERUSER_NAME", "LD_SUPERUSER_PASSWORD"):
    if k in env_of("linkding"):
        fail(f"linkding sets {k}: a superuser with a password signs in by a posted form, round Authentik")

print("\n".join(out))
INVARIANTS
}
[[ -s "${work}/netns.json" ]] ||
  note "the firewall was NOT read as nft reads it: nft could not load it in a scratch namespace. Its literal addresses stood in for its exceptions, which were not checked for a fixed address each (Authentik's for its clients'), nor its forward chain for the drop of a container's connection to a published port"
invariants_hold invariants "networks, firewall, publishing, images, accounts, mounts, sign-in, databases, the household job" \
  real COMPOSE_FILE all "compose.yaml alone"

# --- the account's networks ---------------------------------------------------
# Every option a network is made with is fixed at its creation, so one made
# before PERSONAL_NETWORKS changed, or by hand, keeps what it was made with.
# Read in the account's Podman as host-prep.sh holds them, where reading them
# asks nothing: as root, or by sudo with no password (../tools/podman.sh).
account="$(getent passwd "${PUID}" | cut -d: -f1)"
if [[ -z "${account}" ]]; then
  note "the account's networks were NOT compared with PERSONAL_NETWORKS: there is no account ${PUID} here yet"
elif [[ $EUID -ne 0 ]] && ! sudo -n -u "${account}" true 2>/dev/null; then
  note "the account's networks were NOT compared with PERSONAL_NETWORKS: reading them needs root or sudo with no password"
else
  absent=() matched=0
  for entry in "${PERSONAL_NETWORKS[@]}"; do
    IFS='|' read -r name subnet range internal bridge _ <<<"${entry}"
    drift="$(stack_network_drift "${name}" "${subnet}" "${range}" "${internal}" "${bridge}" false 2>&1)"
    if [[ "${drift}" == absent ]]; then
      absent+=("${name}")
    elif [[ -n "${drift}" ]]; then
      bad "the account's network ${name} differs from PERSONAL_NETWORKS: make down, then sudo podman network rm it as the account, then sudo ./scripts/host-prep.sh makes it again:"
      printf '%s\n' "${drift}" | sed 's/^/      /'
    else
      matched=$((matched + 1))
    fi
  done
  (( matched == 0 )) || pass "the ${matched} networks the account holds are made as PERSONAL_NETWORKS declares: bridge, subnet, range, internal, and no name service"
  (( ${#absent[@]} == 0 )) || note "the account holds no ${absent[*]} yet: host-prep.sh, setup's host step, makes them"
fi

# --- scripts ----------------------------------------------------------------
scripts_check
timezone_check
run_by_something
validate_end
