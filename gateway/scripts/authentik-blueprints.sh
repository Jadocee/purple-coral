#!/usr/bin/env bash
# Converges Authentik on the blueprints in config/static/authentik/blueprints.
#
# The worker applies a blueprint when it first finds it and, within the hour,
# after the file changes. At no other time. What the blueprints read from its
# environment: DOMAIN, in every forward-auth host and in the outpost's
# sign-in address, and the OpenID clients' secrets: is invisible to that, and
# an edit in Authentik's UI stands until the file next changes. So this reads
# Authentik back, compares it with what the blueprints declare as they
# resolve against .env, and applies only the blueprints that differ.
#
# The comparison covers what decides who reaches what: every forward-auth
# provider, its host, its application and exactly its bindings, and that none
# lets a path through, shares its cookie or signs in by a flow of its own. The
# embedded outpost's providers and sign-in address. The four groups, the
# parents of every group a blueprint declares, and that no group the household
# lands in sits under gateway-admins, and no other group under personal,
# whatever the blueprints say. Each OpenID client by its provider's name, its
# secret compared by hash, and no OpenID provider the blueprints do not
# declare. An entry under conditions that read .env alone, such as Nametag's
# client, is judged as Authentik judges it, and expected only while they
# hold. Jellyfin's profile scope compared by hash, judged to be the only
# one and to put sso- before preferred_username, and held with --check to
# upstream's, which it copies but for that line, and that no two usernames
# differ only in case. The invitation flow and every policy that decides
# whether one of its stages runs, the groups marked for invitations, none of
# them personal, gateway-admins, jellyfin-admins or a superuser group or
# beneath one, and the second factor: the stage, that the brand's sign-in
# flow runs it before it logs anyone in, and that the policies there are
# upstream's own. Sign in with Apple, with Google and with GitHub: each on
# exactly while .env holds all of its values, and with those, linking an
# account by the provider's own identifier alone, joining and signing in by
# the flows sources.yaml names, GitHub's by PKCE, Apple's and Google's
# holding the provider's signing keys, the sign-in page offering exactly the
# providers that are on, and no provider admitting a token signed by the
# keys a source holds, which for GitHub are GitHub Actions'. What the security
# hardening guide asked of the sign-in: the policy and stage that turn away a
# device whose sign-ins keep failing, a sign-in page that shows what was typed
# rather than the account it matched, the password policy's check against
# breached passwords and alerts.yaml's rules, each to gateway-admins. The
# household's look: look.css by its hash, the brand's name, logo, icon,
# background and settings for the user interface, the reef look.yaml gives
# each flow, the title and layout it gives the sign-in flow and the title it
# gives the signing-out flow, which upstream's own blueprints put back
# whenever they are applied: on an upgrade that changes one, and with
# require-mfa.yaml, which applies the sign-in's first. Each name access.yaml
# keeps by an account no one can sign in as, such as actual-bot: there, and
# deactivated. That Authentik's
# last apply of each blueprint succeeded: one that fails stops partway, and can
# leave its status unknown rather than failed. Besides the blueprints, it holds
# Authentik to having recorded its setup, which closes the initial-setup flow,
# to its bootstrap blueprint being disabled and to the settings no blueprint
# can reach, Authentik's system settings being internally managed
# (blueprints/v1/importer.py is_model_allowed at 2026.11.1): impersonation off
# and a reason asked for it should it be turned back on, both as the guide asks,
# avatars drawn from initials, each name's score on a device free to fall far
# below the five failures that turn it away and never to rise above 0, no footer
# link on its pages, and permission checks off, each of which is Python the
# server runs. Upstream's default for avatars asks Gravatar first, which sends
# Gravatar a hash of each member's email (lib/avatars.py at 2026.11.1). Those
# settings it sets itself, outside any apply. A permission check all the same
# and a flow that runs a redirect stage, which may lead to a script, it names:
# Traefik refuses the write that would make either. The bootstrap blueprint
# disabled stops the worker applying it on its own, not Authentik's events
# blueprint applying it on an upgrade that changes that file, and then it makes
# a missing akadmin again. So every account that can sign in as a superuser must
# be in gateway-admins, and with everyone in a group no invitation may name must
# have a second factor too. No role made in Authentik is anyone's either, since
# one can let a member reset another's password, and no token a person made is a
# superuser's or lasts for good, since it is used with no second factor. An
# apply notes each that is not so, and make smoke fails it. akadmin is
# deactivated, never deleted or renamed. Membership of the groups is Authentik's
# to keep, and is not compared. Their parents are, so one added in the UI is
# named until it is removed there or declared.
#
# Upstream, every save of a provider an outpost serves rebuilds that outpost's
# permissions for all of its providers, and queues the worker a task that
# rebuilds them again (outposts/signals.py at 2026.11.1). Applying access.yaml
# as it stands saves each provider twice: minutes of rebuilds, and at 2026.8.3
# the queued ones deadlocked against the apply's own transaction (observed).
# Since 2026.11.0 a rebuild writes only the rows that change, upstream's own
# answer to such deadlocks, but it still works out every row of every
# provider (outposts/models.py build_user_permissions). So the embedded
# outpost's providers are detached inside that transaction first and
# reattached by access.yaml itself: nothing outside it ever sees the outpost
# empty, and a rebuild for each provider becomes one for them all. On a first
# start this waits for the worker to finish its own pass over the blueprints
# before comparing, rather than racing it.
#
#   (none)      apply the blueprints Authentik differs from
#   --force     apply all of them whether or not it differs
#   --check     compare only, and change nothing. What make smoke runs.
#               Exits 1 when Authentik differs, 2 when it could not be read,
#               3 when only an account is named, by what it lacks or holds
#   --expected  print what the blueprints declare, as JSON, without Podman.
#               What validate.sh reads
#
# Root, but for --expected: the stack is root's Podman.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"
require_pyyaml "$(basename "$0")" || exit 2

# Dependency order: enrollment binds the stage require-mfa sets, and the
# sign-in providers enrol through enrollment's flow. Recovery's prompt holds
# the password policy enrollment adds to. The look needs none, but comes after
# all of them: three put upstream's heading back on the sign-in flow, and
# recovery makes a flow look.yaml gives a reef. The alerts need only the group
# access.yaml makes.
BLUEPRINTS=(require-mfa.yaml access.yaml enrollment.yaml sources.yaml recovery.yaml look.yaml alerts.yaml)
BLUEPRINT_DIR="${ROOT}/config/static/authentik/blueprints"
READY_TIMEOUT="${READY_TIMEOUT:-3600}"
STALL_TIMEOUT="${STALL_TIMEOUT:-600}"
SETTLE_TIMEOUT="${SETTLE_TIMEOUT:-300}"
# A Pi applied the three blueprints there then were in 27 minutes on its first
# install, with the worker's own first pass still running (docs/records.md,
# under the Pi's first install), so an hour.
APPLY_TIMEOUT="${APPLY_TIMEOUT:-3600}"

MODE=converge
case "${1:-}" in
  "") ;;
  --force) MODE=force ;;
  --check) MODE=check ;;
  --expected) MODE=expected ;;
  *) echo "Usage: $0 [--force | --check | --expected]" >&2; exit 1 ;;
esac
[[ ${MODE} == expected ]] || require_root

# What the blueprints declare, and how Authentik differs from it. Only the
# tags these files use are understood, and each only as far as the comparison
# needs: a !Find stays a lookup, a !KeyOf becomes the name of its entry.
DECLARED_PY="$(cat <<'PY'
import difflib, hashlib, json, os, re, sys
import yaml

ENV = {"GATEWAY_DOMAIN": os.environ.get("DOMAIN", ""),
       "JELLYFIN_OIDC_CLIENT_SECRET": os.environ.get("JELLYFIN_OIDC_CLIENT_SECRET", ""),
       "HOMARR_OIDC_CLIENT_SECRET": os.environ.get("HOMARR_OIDC_CLIENT_SECRET", ""),
       "QUI_OIDC_CLIENT_SECRET": os.environ.get("QUI_OIDC_CLIENT_SECRET", ""),
       "AURRAL_OIDC_CLIENT_SECRET": os.environ.get("AURRAL_OIDC_CLIENT_SECRET", ""),
       "AUDIOBOOKSHELF_OIDC_CLIENT_SECRET": os.environ.get("AUDIOBOOKSHELF_OIDC_CLIENT_SECRET", ""),
       "ACTUAL_OIDC_CLIENT_SECRET": os.environ.get("ACTUAL_OIDC_CLIENT_SECRET", ""),
       "GHOSTFOLIO_OIDC_CLIENT_SECRET": os.environ.get("GHOSTFOLIO_OIDC_CLIENT_SECRET", ""),
       "WALLOS_OIDC_CLIENT_SECRET": os.environ.get("WALLOS_OIDC_CLIENT_SECRET", ""),
       "LINKDING_OIDC_CLIENT_SECRET": os.environ.get("LINKDING_OIDC_CLIENT_SECRET", ""),
       "NAMETAG_OIDC_CLIENT_SECRET": os.environ.get("NAMETAG_OIDC_CLIENT_SECRET", ""),
       "OPENGYM_OIDC_CLIENT_SECRET": os.environ.get("OPENGYM_OIDC_CLIENT_SECRET", ""),
       "INBOX_ZERO_OIDC_CLIENT_SECRET": os.environ.get("INBOX_ZERO_OIDC_CLIENT_SECRET", ""),
       "DAWARICH_OIDC_CLIENT_SECRET": os.environ.get("DAWARICH_OIDC_CLIENT_SECRET", "")}
ENV.update({key: os.environ.get(key, "") for key in (
    "GOOGLE_CLIENT_ID", "GOOGLE_CLIENT_SECRET", "APPLE_SERVICES_ID", "APPLE_TEAM_ID", "APPLE_KEY_ID",
    "APPLE_PRIVATE_KEY", "GITHUB_CLIENT_ID", "GITHUB_CLIENT_SECRET", "EMAIL_SEND_FROM")})


class Tag:
    def __init__(self, kind, value):
        self.kind, self.value = kind, value


class Loader(yaml.SafeLoader):
    pass


def tagged(loader, suffix, node):
    if isinstance(node, yaml.SequenceNode):
        return Tag(suffix, loader.construct_sequence(node, deep=True))
    return Tag(suffix, loader.construct_scalar(node))


Loader.add_multi_constructor("!", tagged)


# A key ENV lacks would read as empty here whatever the worker holds, so what
# it decides would look different from Authentik's, and be applied, every run.
def given(key):
    if key not in ENV:
        sys.exit("a blueprint reads %s, which is not in ENV here, so what it declares cannot be judged: add it to "
                 "ENV in this script, and to the worker's environment in stacks/identity.yaml" % key)
    return ENV[key]


def resolve(value, context):
    if isinstance(value, Tag):
        if value.kind == "Format":
            parts = [resolve(v, context) for v in value.value]
            return parts[0] % tuple(parts[1:])
        if value.kind == "Context":
            return resolve(context.get(value.value), context)
        if value.kind == "Env":
            key, default = (value.value, None) if isinstance(value.value, str) else value.value[:2]
            return given(key) or default
        if value.kind == "KeyOf":
            return ("ref", value.value)
        # A choice on .env alone, made as Authentik makes it (If in
        # blueprints/v1/common.py at 2026.11.1). Any other stays a tag.
        if value.kind == "If" and isinstance(value.value[0], Tag) and value.value[0].kind == "Env":
            branches = value.value[1:] if len(value.value) == 3 else [True, False]
            return resolve(branches[0] if resolve(value.value[0], context) else branches[1], context)
        if value.kind == "Find":
            return ("find", value.value[0], value.value[1][0], resolve(value.value[1][1], context))
        # A file beside the blueprints, which the worker reads under
        # /blueprints/custom and trims (File in blueprints/v1/common.py at
        # 2026.11.1), or else its default.
        if value.kind == "File":
            path, default = (value.value, None) if isinstance(value.value, str) else value.value[:2]
            if not path.startswith("/blueprints/custom/"):
                sys.exit("!File %s: only a file beside the blueprints, which the worker reads under "
                         "/blueprints/custom, can be read here" % path)
            try:
                with open(os.path.join(os.environ["BLUEPRINT_DIR"], path[len("/blueprints/custom/"):]),
                          encoding="utf-8") as f:
                    return f.read().strip()
            except OSError:
                return default
        return ("tag", value.kind)
    if isinstance(value, list):
        return [resolve(v, context) for v in value]
    if isinstance(value, dict):
        return {k: resolve(v, context) for k, v in value.items()}
    return value


# Whether an entry's conditions hold, where each reads .env alone: Authentik
# applies an entry only when every one resolves to something true
# (check_all_conditions_match in blueprints/v1/common.py at 2026.11.1), and a
# !Env resolves to the worker's value or else its default. None for any other
# condition, which only Authentik can judge.
# Authentik applies an entry only while every condition holds, so one read
# from .env that does not decides it, whatever another beside it would say. An
# !If on .env is judged by the branch it takes, unless that branch asks
# Authentik.
def conditions_hold(conditions):
    if not conditions:
        return True
    if not isinstance(conditions, list):
        return None
    known = []
    for c in conditions:
        if isinstance(c, Tag) and c.kind == "Env":
            known.append(bool(resolve(c, {})))
        elif isinstance(c, Tag) and c.kind == "If" and isinstance(c.value[0], Tag) and c.value[0].kind == "Env":
            value = resolve(c, {})
            known.append(None if isinstance(value, tuple) else bool(value))
        else:
            known.append(None)
    if False in known:
        return False
    return True if all(known) else None


# The entries each file's conditions skip with this .env, by file.
SKIPPED = {}


def load(name):
    with open(os.path.join(os.environ["BLUEPRINT_DIR"], name)) as f:
        doc = yaml.load(f, Loader=Loader) or {}
    context = doc.get("context") or {}
    raw = doc.get("entries") or []
    if isinstance(raw, dict):
        raw = [e for section in raw.values() for e in (section or [])]
    entries, skipped = [], set()
    for e in raw:
        met = conditions_hold(e.get("conditions"))
        entry = {"model": e.get("model"), "id": e.get("id"),
                 "state": resolve(e.get("state", "present"), context),
                 "conditions": None if met else e.get("conditions"),
                 "identifiers": resolve(e.get("identifiers") or {}, context),
                 "attrs": resolve(e.get("attrs") or {}, context),
                 "env": env_names(e.get("attrs") or {})}
        if met is False:
            if e.get("id"):
                skipped.add(e["id"])
            entry["unmet"] = sorted(c.value if isinstance(c.value, str) else c.value[0] for c in e["conditions"]
                                    if isinstance(c, Tag) and c.kind == "Env")
            SKIPPED.setdefault(name, []).append(entry)
            continue
        entries.append(entry)
    # Authentik resolves a !KeyOf only to an entry it has already applied,
    # walking the file in order, and refuses the whole file otherwise
    # (KeyOf.resolve in blueprints/v1/common.py, _apply_models in importer.py at
    # 2026.11.1). An entry its conditions skip is never applied.
    # Nor to one it deletes, which it never saves: it refuses a file that names
    # one, or keeps an entry it was to delete with it.
    applied, absent = set(), set()
    for e in entries:
        for ref in sorted(refs([e["identifiers"], e["attrs"]]) - applied):
            if ref in absent:
                sys.exit("%s: the %s entry %s names !KeyOf %s, which this .env deletes, so Authentik cannot resolve "
                         "it: name it by !Find" % (name, e["model"], e["id"] or e["identifiers"], ref))
            if ref in skipped:
                sys.exit("%s: the %s entry %s names !KeyOf %s, which its conditions skip with this .env, so "
                         "Authentik refuses the whole file: give it the same conditions"
                         % (name, e["model"], e["id"] or e["identifiers"], ref))
            sys.exit("%s: the %s entry %s names !KeyOf %s before any entry with that id, so Authentik refuses the "
                     "whole file: put the entry it names first" % (name, e["model"], e["id"] or e["identifiers"], ref))
        if e["id"] and e["state"] == "absent":
            absent.add(e["id"])
        elif e["id"]:
            applied.add(e["id"])
    return entries


def refs(value):
    if isinstance(value, tuple) and value[0] == "ref":
        return {value[1]}
    if isinstance(value, (list, tuple)):
        return set().union(*map(refs, value)) if value else set()
    if isinstance(value, dict):
        return refs(list(value.values()))
    return set()


# Which .env variable each attribute's !Env reads, so a difference names it.
def env_names(attrs):
    out = {}
    for key, value in attrs.items():
        if isinstance(value, Tag) and value.kind == "Env":
            out[key] = value.value if isinstance(value.value, str) else value.value[0]
    return out


def label(value, by_id):
    if isinstance(value, tuple) and value[0] == "ref":
        ident = by_id[value[1]]["identifiers"]
        return ident.get("name") or ident.get("slug")
    if isinstance(value, tuple) and value[0] == "find":
        return value[3]
    return value


# Every binding on the application access.yaml declares as target_id, however
# it names the application, in the form LIVE_PY reads one back: '!' when
# negated, and none when disabled or deleted. One whose effect cannot be told
# from the file is refused, not guessed at. Bindings cannot be made to expire
# from a blueprint: expiring and expires are read-only in PolicyBindingSerializer
# at 2026.11.1. An application's bindings are kept in access.yaml beside it, the
# file the comparison applies when one differs. One in another blueprint is
# refused rather than missed.
def application(target, ids):
    if isinstance(target, tuple) and target[0] == "ref":
        entry = ids.get(target[1]) or {}
        if entry.get("model") == "authentik_core.application":
            return ("slug", entry["identifiers"].get("slug"))
    elif isinstance(target, tuple) and target[0] == "find" and target[1] == "authentik_core.application":
        return target[2:4]
    return None


def bindings(entries, by_id, target_id):
    for blueprint in ("enrollment.yaml", "require-mfa.yaml"):
        own = others(blueprint)
        ids = {e["id"]: e for e in own if e["id"]}
        for e in own:
            if e["model"] == "authentik_policies.policybinding" \
                    and application(dict(e["attrs"], **e["identifiers"]).get("target"), ids):
                sys.exit("%s binds an application: its bindings belong in access.yaml, beside it" % blueprint)
    app = by_id[target_id]
    names = {"slug": app["identifiers"].get("slug"), "name": app["attrs"].get("name")}
    out = []
    for e in entries:
        if e["model"] != "authentik_policies.policybinding":
            continue
        b = dict(e["attrs"], **e["identifiers"])
        target = application(b.get("target"), by_id)
        if target is None:
            continue
        if target[0] not in names:
            sys.exit("access.yaml binds an application found by %s, which cannot be compared" % target[0])
        if target[1] != names[target[0]]:
            continue
        if e["conditions"] or e["state"] not in ("present", "created", "must_created", "absent") \
                or not isinstance(b.get("enabled", True), bool) or not isinstance(b.get("negate", False), bool):
            sys.exit("access.yaml binds %s only under a condition or a tag, which cannot be judged before "
                     "Authentik applies it: bind it outright, or under conditions that read .env alone"
                     % names["slug"])
        if e["state"] == "absent" or not b.get("enabled", True):
            continue
        kind = next((k for k in ("group", "user", "policy") if b.get(k)), None)
        out.append(("!" if b.get("negate") else "") + "%s:%s" % (kind, label(b.get(kind), by_id)))
    return sorted(out)


_others = {}


def others(blueprint):
    if blueprint not in _others:
        _others[blueprint] = load(blueprint)
    return _others[blueprint]


# Each group a blueprint declares, and those it inherits from. A group binding
# admits the members of every descendant (User.all_groups at 2026.11.1), so a
# household group under gateway-admins passes every chain-admin binding. The
# relation is read only as the child's parents, the field Authentik reads back:
# a group's children are refused, since whether a blueprint can set them was
# never verified, and a relation the comparison cannot see would be drift on
# every run, or none where there is some.
def parents():
    out = {}
    for blueprint in ("access.yaml", "enrollment.yaml", "require-mfa.yaml"):
        own = others(blueprint)
        ids = {e["id"]: e for e in own if e["id"]}
        for e in own:
            if e["model"] != "authentik_core.group":
                continue
            group = e["identifiers"].get("name")
            if "children" in e["attrs"]:
                sys.exit("%s gives group %s children. Write the relation as each child's parents, which this "
                         "script compares" % (blueprint, group))
            out.setdefault(group, {}).update((label(p, ids), blueprint) for p in e["attrs"].get("parents") or [])
    return out


def ancestors(group, parents):
    seen, todo = set(), list(parents.get(group) or [])
    while todo:
        g = todo.pop()
        if g not in seen:
            seen.add(g)
            todo.extend(parents.get(g) or [])
    return seen


# Of code as Authentik keeps it: its serializers trim the ends of every string.
def sha256(text):
    return hashlib.sha256((text or "").strip().encode()).hexdigest()


# A policy as the comparison names it: an expression by its name and the hash
# of its code, anything else by its name alone.
def policy(value, by_id):
    if isinstance(value, tuple) and value[0] == "ref" and by_id[value[1]]["model"].endswith(".expressionpolicy"):
        e = by_id[value[1]]
        return "%s sha256:%s" % (e["identifiers"]["name"], sha256(e["attrs"].get("expression")))
    return label(value, by_id)


# A scope by its name and where it comes from: one of Authentik's own by its
# managed key, one declared here by the hash of its code.
def scope(value, by_id):
    if isinstance(value, tuple) and value[0] == "find":
        return "%s %s" % (value[3].rsplit("-", 1)[-1], value[3])
    e = by_id[value[1]]
    return "%s sha256:%s" % (e["attrs"].get("scope_name"), sha256(e["attrs"].get("expression")))


# Code as two copies of it are compared: its ends trimmed, as Authentik keeps
# it, and each line's trailing whitespace dropped, a CR with it.
def code_lines(code):
    return [line.rstrip() for line in (code or "").strip().split("\n")]


# A line that sets preferred_username, however its key is quoted: up to where
# its value begins, then the value.
PREFERRED = re.compile(r"""^(\s*(['"])preferred_username\2\s*:\s*)(.*)$""")
SSO = '"sso-" + '


def shown(lines):
    return " and ".join(repr(line) for line in lines) or "nothing"


# Jellyfin's profile scope is upstream's with sso- before preferred_username
# (AGENTS.md §5). Judged as well as compared: an access.yaml that hands Jellyfin
# the bare username would otherwise apply, and then compare clean. Authentik
# merges every profile scope a client lists, ordered by scope name alone
# (2026.11.1 providers/oauth2/views/userinfo.py), so a second one may decide the
# claim. With check, the copy is held to upstream's too: an upgrade that
# changes upstream's leaves the copy as it was, still matching what was applied
# from it.
def profile_drift(oidc, upstream, check):
    profiles = [s for s in oidc["scopes"] if s.split(" ", 1)[0] == "profile"]
    if not oidc["profiles"]:
        return ["Jellyfin's client has no profile scope of its own, so its preferred_username is not "
                "sso-<username>, the name that keeps an invitee off every other Jellyfin account: list access.yaml's "
                "scope-jellyfin-profile, and no other profile scope"]
    if len(profiles) > 1:
        return ["Jellyfin's client lists %d profile scopes, which Authentik merges in no set order, so its "
                "preferred_username may not be sso-<username>; list access.yaml's scope-jellyfin-profile alone"
                % len(profiles)]
    mine = code_lines(oidc["profiles"][0])
    have = [line for line in mine if PREFERRED.match(line)]
    out = []
    if not have or not all(PREFERRED.match(line).group(3).startswith(SSO) for line in have):
        out.append("Jellyfin's profile scope has %s for preferred_username, not a line that puts %sbefore its "
                   "value, the name that keeps an invitee off every other Jellyfin account: put the prefix back in "
                   "access.yaml" % (shown(have), SSO))
    if not check:
        return out
    if upstream is None:
        return out + ["Authentik's own profile scope, goauthentik.io/providers/oauth2/scope-profile, could not be "
                      "read, so whether Jellyfin's, a copy of it, has fallen behind is unverified"]
    theirs = code_lines(upstream)
    want = [m.group(1) + SSO + m.group(3) for m in map(PREFERRED.match, theirs) if m]
    if have != want and not out:
        out.append("Jellyfin's profile scope has %s where upstream's, with the sso- prefix, gives %s"
                   % (shown(have), shown(want)))
    mine = [line for line in mine if not PREFERRED.match(line)]
    theirs = [line for line in theirs if not PREFERRED.match(line)]
    if sha256("\n".join(mine)) != sha256("\n".join(theirs)):
        hunks = [h for h in difflib.SequenceMatcher(None, theirs, mine, autojunk=False).get_opcodes()
                 if h[0] != "equal"]
        (_, i1, i2, j1, j2), more = hunks[0], len(hunks) - 1
        out.append("Jellyfin's profile scope is not upstream's beyond its preferred_username line: upstream's has %s "
                   "where the copy in access.yaml has %s%s: copy upstream's code again, keeping the sso- prefix"
                   % (shown(theirs[i1:i2]), shown(mine[j1:j2]),
                      ", and they differ in %d more place%s" % (more, "s" if more > 1 else "") if more else ""))
    return out


# Instances that apply Authentik's bootstrap blueprint: itself, and the events
# blueprint, whose first entry applies it by path (2026.11.1
# blueprints/default/events-default.yaml).
BOOTSTRAPS = {("name", "authentik Bootstrap"), ("path", "system/bootstrap.yaml"),
              ("name", "Default - Events Transport & Rules"), ("path", "default/events-default.yaml")}


def may_bootstrap(identifiers):
    if not isinstance(identifiers, dict) or len(identifiers) != 1:
        return True
    (key, value), = identifiers.items()
    return key not in ("name", "path") or not isinstance(value, str) or (key, value) in BOOTSTRAPS


# An OpenID client as the comparison names it, its secret by hash.
def client(e, by_id, app, bound):
    attrs = e["attrs"]
    return {
        "name": e["identifiers"]["name"], "client_id": attrs.get("client_id"),
        "client_type": attrs.get("client_type"),
        "secret_sha256": hashlib.sha256((attrs.get("client_secret") or "").encode()).hexdigest(),
        "secret_env": e["env"].get("client_secret"),
        "grant_types": sorted(attrs.get("grant_types") or []),
        "redirect_uris": sorted("%s %s" % (r["matching_mode"], r["url"]) for r in attrs.get("redirect_uris") or []),
        "signing_key": label(attrs.get("signing_key"), by_id),
        "scopes": sorted(scope(m, by_id) for m in attrs.get("property_mappings") or []),
        "profiles": [by_id[m[1]]["attrs"].get("expression") for m in attrs.get("property_mappings") or []
                     if m[0] == "ref" and by_id[m[1]]["attrs"].get("scope_name") == "profile"],
        "authentication_flow": label(attrs.get("authentication_flow"), by_id),
        "app": app["identifiers"]["slug"] if app else None,
        "bindings": bound}


# What a file binds to a flow: the bindings themselves, its stages in order,
# and the policies on the flow or one of its stages, which decide whether it
# runs. An invitation stage a policy skips is skipped for everyone, and so is
# the second factor. A negated one by a leading !, as LIVE_PY reads it back. A
# binding the file removes is no stage of the flow.
def flow_parts(entries, flow, by_id):
    bound = [e for e in entries if e["model"] == "authentik_flows.flowstagebinding" and e["state"] != "absent"
             and e["identifiers"]["target"] == ("ref", flow["id"])]
    named = lambda e: "%d %s" % (e["identifiers"]["order"], label(e["identifiers"]["stage"], by_id))
    keys = {e["id"]: named(e) for e in bound if e["id"]}
    keys[flow["id"]] = "flow"
    gates = {}
    for e in entries:
        target = e["identifiers"].get("target")
        if e["model"] == "authentik_policies.policybinding" and isinstance(target, tuple) and target[1] in keys:
            gates.setdefault(keys[target[1]], []).append(
                ("!" if e["attrs"].get("negate") else "") + policy(e["identifiers"].get("policy"), by_id))
    return (bound, [named(e) for e in sorted(bound, key=lambda e: e["identifiers"]["order"])],
            {k: sorted(v) for k, v in gates.items()})


def declared():
    access = load("access.yaml")
    by_id = {e["id"]: e for e in access if e["id"]}
    apps = {e["attrs"]["provider"][1]: e for e in access
            if e["model"] == "authentik_core.application" and isinstance(e["attrs"].get("provider"), tuple)}
    state = {"forward_auth": {}, "groups": [], "outpost": None, "oidc": {}, "retired": [], "kept": []}
    # Every file is read for this: an apply of any of them that applies
    # Authentik's bootstrap blueprint makes a missing akadmin again. The
    # instance is looked up by whatever its identifiers say, its path as
    # readily as its name, and Authentik's own events blueprint applies it
    # first. An entry that names an instance any other way may be either.
    files = {name: load(name) for name in ("access.yaml", "alerts.yaml", "enrollment.yaml", "look.yaml",
                                           "recovery.yaml", "require-mfa.yaml", "sources.yaml")}
    state["blueprints"] = sorted(files)
    state["bootstrap"] = {
        "applied_by": sorted({name for name, entries in files.items() for e in entries
                              if e["model"] == "authentik_blueprints.metaapplyblueprint"
                              and may_bootstrap(e["attrs"].get("identifiers"))})}
    for e in access:
        model, ident, attrs = e["model"], e["identifiers"], e["attrs"]
        app = apps.get(e["id"])
        if model == "authentik_core.group":
            state["groups"].append(ident["name"])
        elif model == "authentik_core.user":
            # A name kept by an account no one can sign in as. A blueprint
            # makes no one's own account.
            if attrs.get("is_active") is not False or set(ident) != {"username"}:
                sys.exit("access.yaml declares the account %s other than deactivated, by its username alone"
                         % ident.get("username"))
            state["kept"].append(ident["username"])
        elif model == "authentik_providers_proxy.proxyprovider" and e["state"] == "absent":
            # A route retired: its provider must be gone, and nothing else.
            state["retired"].append(ident["name"])
        elif model == "authentik_providers_proxy.proxyprovider":
            state["forward_auth"][ident["name"]] = {
                "external_host": attrs.get("external_host"), "mode": attrs.get("mode"),
                "intercept_header_auth": attrs.get("intercept_header_auth", True),
                "skip_path_regex": attrs.get("skip_path_regex", ""),
                "cookie_domain": attrs.get("cookie_domain", ""),
                "authentication_flow": label(attrs.get("authentication_flow"), by_id),
                "app": app["identifiers"]["slug"] if app else None,
                "bindings": bindings(access, by_id, app["id"]) if app else []}
        elif model == "authentik_outposts.outpost":
            state["outpost"] = {
                "authentik_host": (attrs.get("config") or {}).get("authentik_host", ""),
                "providers": sorted(label(p, by_id) for p in attrs.get("providers") or [])}
        elif model == "authentik_providers_oauth2.oauth2provider":
            state["oidc"][ident["name"]] = client(e, by_id, app, bindings(access, by_id, app["id"]) if app else [])
    # A client its conditions leave out with this .env: what it would be, and
    # what it waits for. Nothing of it is in Authentik, nor expected there.
    skipped = SKIPPED.get("access.yaml") or []
    later = {e["attrs"]["provider"][1]: e for e in skipped
             if e["model"] == "authentik_core.application" and isinstance(e["attrs"].get("provider"), tuple)}
    state["unapplied"] = {e["identifiers"]["name"]: dict(client(e, by_id, later.get(e["id"]), []), unmet=e["unmet"])
                          for e in skipped if e["model"] == "authentik_providers_oauth2.oauth2provider"}
    state["groups"].sort()
    state["kept"].sort()
    state["parents"] = parents()
    state["superuser_groups"] = sorted({e["identifiers"].get("name") for b in ("access.yaml", "enrollment.yaml",
                                                                               "require-mfa.yaml")
                                        for e in others(b) if e["model"] == "authentik_core.group"
                                        and e["attrs"].get("is_superuser")})
    # Providers access.yaml lets admit a token another source or provider
    # signed: none, since GitHub's source holds GitHub Actions' keys.
    state["federated"] = sorted(e["identifiers"].get("name") for e in access
                                if e["model"] in ("authentik_providers_oauth2.oauth2provider",
                                                  "authentik_providers_proxy.proxyprovider")
                                and (e["attrs"].get("jwt_federation_sources") or
                                     e["attrs"].get("jwt_federation_providers")))

    enrol = load("enrollment.yaml")
    by_id = {e["id"]: e for e in enrol if e["id"]}
    first = lambda model: next(e for e in enrol if e["model"] == model)
    flow, invitation = first("authentik_flows.flow"), first("authentik_stages_invitation.invitationstage")
    write = first("authentik_stages_user_write.userwritestage")
    bound, stages, gates = flow_parts(enrol, flow, by_id)
    # The write's binding, and when its policies are judged: as the stage is
    # reached, after the invitation is taken, and never at the plan, before
    # any is. Authentik's defaults when a blueprint names neither
    # (flows/models.py at 2026.11.1).
    write_binding = next((e for e in bound if label(e["identifiers"]["stage"], by_id)
                          == write["identifiers"]["name"]), None)
    # The groups an invitation may name, as the blueprints mark them. An apply
    # sets a group's attributes whole, so two blueprints that declare them
    # must declare the same.
    attributes = {}
    for blueprint in ("access.yaml", "enrollment.yaml", "require-mfa.yaml"):
        for e in others(blueprint):
            if e["model"] == "authentik_core.group" and "attributes" in e["attrs"]:
                attributes.setdefault(e["identifiers"].get("name"), {})[blueprint] = json.dumps(
                    e["attrs"]["attributes"] or {}, sort_keys=True)
    for group, by in sorted(attributes.items()):
        if len(set(by.values())) > 1:
            sys.exit("group %s has other attributes in %s, and an apply sets them whole, so each apply undoes "
                     "the other: declare them identically" % (group, " than in ".join(sorted(by))))
    invitable = sorted(g for g, by in attributes.items()
                       if json.loads(next(iter(by.values()))).get("gateway_invitable") is True)
    # And the groups the invitation policy gives an invitation that names
    # none, as one made in Authentik's own pages, read from its code.
    invited = next((e for e in enrol if e["model"] == "authentik_policies_expression.expressionpolicy"
                    and e["identifiers"].get("name") == "household-enrollment-invited"), None)
    found = re.search(r'\.get\("household_groups", \[([^\]]*)\]\)', ((invited or {}).get("attrs") or {}).get("expression") or "")
    if not found:
        sys.exit("enrollment.yaml's household-enrollment-invited policy has no .get(\"household_groups\", [...]) "
                 "for this script to read the groups of an invitation that names none from")
    state["enrollment"] = {
        "slug": flow["identifiers"]["slug"], "designation": flow["attrs"].get("designation"),
        "authentication": flow["attrs"].get("authentication"),
        "invitation_stage": invitation["identifiers"]["name"],
        "write_stage": write["identifiers"]["name"],
        "login_stage": first("authentik_stages_user_login.userloginstage")["identifiers"]["name"],
        "stages": stages,
        "without_invitation": invitation["attrs"].get("continue_flow_without_invitation", False),
        "group": label(write["attrs"].get("create_users_group"), by_id),
        "invitable": invitable,
        "default_groups": re.findall(r'"([^"]*)"', found.group(1)),
        "refuses": sorted(w for w in ("gateway-admins", "jellyfin-admins", "personal", "is_superuser")
                          if w in invited["attrs"]["expression"]),
        "write_flags": [write_binding["attrs"].get("evaluate_on_plan", False),
                        write_binding["attrs"].get("re_evaluate_policies", True)] if write_binding else None,
        "user_type": write["attrs"].get("user_type"),
        "creation": write["attrs"].get("user_creation_mode"),
        "validation_policies": {e["identifiers"]["name"]: sorted(policy(p, by_id)
                                                                 for p in e["attrs"].get("validation_policies") or [])
                                for e in enrol if e["model"] == "authentik_stages_prompt.promptstage"},
        "gates": gates}

    # Each sign-in provider: on while its entry's conditions hold with this
    # .env, and then as the entry resolves, its credentials by hash.
    src = load("sources.yaml")
    src_ids = {e["id"]: e for e in src if e["id"]}
    state["sources"] = {}
    for slug in ("apple", "github", "google"):
        entry = next((e for e in src if e["model"] == "authentik_sources_oauth.oauthsource"
                      and e["identifiers"].get("slug") == slug and e["attrs"].get("consumer_key") is not None
                      and not e["conditions"]), None)
        attrs = entry["attrs"] if entry else {}
        state["sources"][slug] = {
            "on": bool(entry and attrs.get("enabled", True)),
            "key": sha256(attrs.get("consumer_key")), "secret": sha256(attrs.get("consumer_secret")),
            "matching": attrs.get("user_matching_mode"), "path": attrs.get("user_path_template"),
            "pkce": attrs.get("pkce"),
            "enrollment": label(attrs.get("enrollment_flow"), src_ids),
            "authentication": label(attrs.get("authentication_flow"), src_ids),
            "mappings": sorted("%s sha256:%s" % (src_ids[m[1]]["identifiers"]["name"],
                                                 sha256(src_ids[m[1]]["attrs"].get("expression")))
                               for m in attrs.get("user_property_mappings") or [])} if entry else {"on": False}
    # The flow all three sign a member in by, declared whether or not one is on.
    flow = next(e for e in src if e["model"] == "authentik_flows.flow")
    _, stages, gates = flow_parts(src, flow, src_ids)
    state["source_sign_in"] = {
        "slug": flow["identifiers"]["slug"], "designation": flow["attrs"].get("designation"),
        "authentication": flow["attrs"].get("authentication"), "stages": stages, "gates": gates}

    require = load("require-mfa.yaml")
    for e in require:
        if e["model"].startswith("authentik_stages_") and (e["state"] != "present" or e["conditions"]):
            sys.exit("require-mfa.yaml: the %s entry %s has a state or conditions, so an apply may leave Authentik as it "
                     "is: the second factor is always applied" % (e["model"], e["id"] or e["identifiers"]))
    mfa = next(e for e in require
               if e["model"] == "authentik_stages_authenticator_validate.authenticatorvalidatestage"
               and e["identifiers"].get("name") == "default-authentication-mfa-validation")
    state["mfa"] = {
        "name": mfa["identifiers"]["name"],
        "not_configured_action": mfa["attrs"].get("not_configured_action"),
        "last_auth_threshold": mfa["attrs"].get("last_auth_threshold"),
        "device_classes": sorted(mfa["attrs"].get("device_classes") or []),
        "configuration_stages": sorted(label(s, {e["id"]: e for e in require if e["id"]})
                                       for s in mfa["attrs"].get("configuration_stages") or [])}
    brand = next((e for e in require if e["model"] == "authentik_brands.brand"), None)
    state["login"] = {"flow": label(brand["attrs"].get("flow_authentication"), {}) if brand else None}
    # The stage the sign-in page signs a passkey in by, which skips the
    # password and the second factor after it: none, unless declared here.
    ids = {e["id"]: e for e in require if e["id"]}
    ident = next((e for e in require if e["model"] == "authentik_stages_identification.identificationstage"), None)
    ref = (ident or {}).get("attrs", {}).get("webauthn_stage")
    stage = ids.get(ref[1]) if isinstance(ref, tuple) and ref[0] == "ref" else None
    state["passkey"] = {
        "identification": ident["identifiers"]["name"],
        "stage": stage["identifiers"]["name"] if stage else None,
        "user_verification": stage["attrs"].get("webauthn_user_verification", "preferred") if stage else None,
        "device_classes": sorted(stage["attrs"].get("device_classes") or []) if stage else None,
        "passwordless_flow": label(ident["attrs"].get("passwordless_flow"), ids)} if ident else None
    # The stage passkeys are set up through, and what it requires of one.
    setup = next((e for e in require
                  if e["model"] == "authentik_stages_authenticator_webauthn.authenticatorwebauthnstage"), None)
    state["passkey_setup"] = {
        "name": setup["identifiers"]["name"], "friendly_name": setup["attrs"].get("friendly_name"),
        "user_verification": setup["attrs"].get("user_verification", "preferred"),
        "resident_key_requirement": setup["attrs"].get("resident_key_requirement", "preferred")} if setup else None
    # And the authenticator app's, by the name it is offered under. Upstream's
    # own blueprint names both, and wherever it applies after this one, as on
    # a first start, its names stand until this file applies again.
    app = next((e for e in require if e["model"] == "authentik_stages_authenticator_totp.authenticatortotpstage"), None)
    state["app_setup"] = {"name": app["identifiers"]["name"],
                          "friendly_name": app["attrs"].get("friendly_name")} if app else None
    # The stages this file binds to the sign-in flow itself, the passkey
    # offer's, each with the policies that decide whether it runs and when
    # they are judged, in the form LIVE_PY reads them back.
    keys, flags, own = {}, {}, {}
    for e in require:
        target = e["identifiers"].get("target")
        if e["model"] == "authentik_flows.flowstagebinding" and isinstance(target, tuple) \
                and target[0] == "find" and target[3] == state["login"]["flow"]:
            key = "%d %s" % (e["identifiers"]["order"], label(e["identifiers"]["stage"], ids))
            keys[e["id"]] = key
            flags[key] = [e["attrs"].get("evaluate_on_plan", False), e["attrs"].get("re_evaluate_policies", True)]
    for e in require:
        target = e["identifiers"].get("target")
        if e["model"] == "authentik_policies.policybinding" and isinstance(target, tuple) \
                and target[0] == "ref" and target[1] in keys:
            own.setdefault(keys[target[1]], []).append(policy(e["identifiers"].get("policy"), ids))
    state["login"]["own_gates"] = {k: sorted(v) for k, v in own.items()}
    state["login"]["own_flags"] = flags
    # The household's look: look.css by its hash as the worker reads it,
    # None when it cannot be read, as the worker's apply would then fail. The
    # brand's other fields as declared, its settings for the user interface
    # whole, as an apply replaces them whole, and what look.yaml sets on a flow.
    look = next(e for e in files["look.yaml"] if e["model"] == "authentik_brands.brand")
    css = look["attrs"].get("branding_custom_css")
    state["look"] = {
        "css": sha256(css) if isinstance(css, str) else None,
        "brand": {k: v for k, v in look["attrs"].items() if k not in ("branding_custom_css", "attributes")},
        "attributes": look["attrs"].get("attributes") or {},
        "flows": {e["identifiers"]["slug"]: e["attrs"] for e in files["look.yaml"]
                  if e["model"] == "authentik_flows.flow"}}
    # What the security hardening guide asked of the sign-in. The policy
    # that turns away a device whose sign-ins keep failing, with Authentik's
    # defaults for what an entry leaves out.
    rep = next((e for e in require if e["model"] == "authentik_policies_reputation.reputationpolicy"), None)
    state["reputation"] = dict({"check_ip": True, "check_username": True, "threshold": -5}, **{
        k: rep["attrs"][k] for k in ("check_ip", "check_username", "threshold") if k in rep["attrs"]},
        name=rep["identifiers"]["name"]) if rep else None
    # What the page after the name shows, which both files that declare the
    # stage set, and must set alike or each apply undoes the other's.
    pages = {}
    for name in ("require-mfa.yaml", "sources.yaml"):
        for e in files[name]:
            if e["model"] == "authentik_stages_identification.identificationstage" \
                    and e["identifiers"].get("name") == "default-authentication-identification":
                pages[name] = {k: e["attrs"].get(k, True) for k in ("show_matched_user", "pretend_user_exists")}
    if len({json.dumps(v, sort_keys=True) for v in pages.values()}) > 1:
        sys.exit("require-mfa.yaml and sources.yaml set the sign-in page's show_matched_user or "
                 "pretend_user_exists differently, so each apply undoes the other's: %s" % pages)
    state["identification"] = pages.get("require-mfa.yaml")
    # The fields it matches a name against, which recovery.yaml states as well,
    # since Authentik refuses the stage without them.
    fields = {name: e["attrs"].get("user_fields") for name in ("recovery.yaml", "require-mfa.yaml", "sources.yaml")
              for e in files[name] if e["model"] == "authentik_stages_identification.identificationstage"
              and e["identifiers"].get("name") == "default-authentication-identification"}
    if len({json.dumps(v) for v in fields.values()}) > 1:
        sys.exit("the blueprints that declare the sign-in page give it different user_fields, so each apply "
                 "undoes another's: %s" % fields)
    # Password recovery by email: on while .env sets EMAIL_SEND_FROM, and then
    # the flow as recovery.yaml declares it, which the sign-in page and the
    # brand link. Off, no flow by its slug, and no link to one.
    recovery = files["recovery.yaml"]
    rids = {e["id"]: e for e in recovery if e["id"]}
    flow = rids["flow"]
    state["recovery"] = {"slug": flow["identifiers"]["slug"], "on": flow["state"] == "present",
                         "parts": sorted(e["identifiers"]["name"] for e in recovery
                                         if str(e["identifiers"].get("name", "")).startswith(PARTS))}
    # While it is off its conditions skip its parts, so it is read once more as
    # if on, for make validate to judge before it is turned on.
    if not state["recovery"]["on"]:
        ENV["EMAIL_SEND_FROM"] = "on"
        recovery = load("recovery.yaml")
        ENV["EMAIL_SEND_FROM"] = ""
        rids = {e["id"]: e for e in recovery if e["id"]}
        flow = rids["flow"]
    def stage_of(model):
        return next(e for e in recovery if e["model"] == model and e["id"])

    email, mfa, ident = (stage_of("authentik_stages_email.emailstage"),
                         stage_of("authentik_stages_authenticator_validate.authenticatorvalidatestage"),
                         stage_of("authentik_stages_identification.identificationstage"))
    state["recovery"].update({
        "designation": flow["attrs"].get("designation"), "authentication": flow["attrs"].get("authentication"),
        "title": flow["attrs"].get("title"),
        "stages": ["%d %s" % b for b in sorted(
            (e["identifiers"]["order"], label(e["identifiers"]["stage"], rids)) for e in recovery
            if e["model"] == "authentik_flows.flowstagebinding")],
        "email": {k: email["attrs"].get(k) for k in RECOVERY_EMAIL},
        "mfa": {"not_configured_action": mfa["attrs"].get("not_configured_action"),
                "last_auth_threshold": mfa["attrs"].get("last_auth_threshold"),
                "device_classes": sorted(mfa["attrs"].get("device_classes") or [])},
        "identification": {k: ident["attrs"].get(k) for k in ("pretend_user_exists", "show_matched_user")},
        "validation_policies": sorted(policy(v, rids) for e in recovery
                                      if e["model"] == "authentik_stages_prompt.promptstage"
                                      for v in e["attrs"].get("validation_policies") or []),
        "creation": stage_of("authentik_stages_user_write.userwritestage")["attrs"].get("user_creation_mode")})
    # The password policy's check against breached passwords.
    pw = next((e for e in files["enrollment.yaml"] if e["model"] == "authentik_policies_password.passwordpolicy"),
              None)
    state["password"] = {"name": pw["identifiers"]["name"],
                         "hibp": pw["attrs"].get("check_have_i_been_pwned", False),
                         "allowed": pw["attrs"].get("hibp_allowed_count", 0)} if pw else None
    # Each alert, by what it tells of, to whom and how.
    alerts = files["alerts.yaml"]
    aids = {e["id"]: e for e in alerts if e["id"]}

    def transport(t):
        return "%s %s" % (label(t, aids), aids[t[1]]["attrs"].get("mode") if t[0] == "ref" else "?")
    rules = {e["id"]: {"severity": e["attrs"].get("severity", "notice"),
                       "group": label(e["attrs"].get("destination_group"), aids),
                       "transports": sorted(transport(t) for t in e["attrs"].get("transports") or []),
                       "actions": [], "name": e["identifiers"]["name"]}
             for e in alerts if e["model"] == "authentik_events.notificationrule"}
    for e in alerts:
        target, matcher = e["identifiers"].get("target"), e["identifiers"].get("policy")
        if e["model"] == "authentik_policies.policybinding" and isinstance(target, tuple) and target[1] in rules:
            rules[target[1]]["actions"].append(aids[matcher[1]]["attrs"]["action"])
    state["alerts"] = {r["name"]: dict(r, actions=sorted(r["actions"])) for r in rules.values()}
    # Set outside any apply, since no blueprint can reach the system settings.
    # The limits on a name's score at one address let every failure count:
    # below, a guesser would otherwise reach the floor and guess on, and
    # above, a sign-in would leave a score for failures to use up.
    state["settings"] = {"impersonation": False, "impersonation_require_reason": True, "avatars": "initials",
                         "reputation_lower_limit": -1000, "reputation_upper_limit": 0, "footer_links": [],
                         "rbac_custom_permissions": False}
    return state


# The prefix of the stages and prompts recovery.yaml makes, which it keeps
# while the flow is there and deletes with it.
PARTS = "gateway-recovery-"
# What recovery.yaml's mail stage holds that the comparison reads.
RECOVERY_EMAIL = ("use_global_settings", "activate_user_on_success", "token_expiry", "recovery_max_attempts",
                  "recovery_cache_timeout", "template", "subject")


def judged(flags):
    plan, again = flags
    return " and ".join([w for w, on in (("at the plan", plan), ("as the stage runs", again)) if on] or ["never"])


def gate_drift(where, want, have, out, label):
    """Policies deciding whether a flow or stage runs, compared by name and code."""
    for key in sorted(set(want) | set(have)):
        w = dict(p.split(" sha256:") if " sha256:" in p else (p, "") for p in want.get(key, []))
        h = dict(p.split(" sha256:") if " sha256:" in p else (p, "") for p in have.get(key, []))
        what = where if key == "flow" else "%s's stage %s" % (where, key)
        for name in sorted(set(h) - set(w)):
            out.append((label, "%s runs only when %s allows it, which nothing declares: remove that binding in "
                               "Authentik, since an apply never removes one" % (what, name)))
        for name in sorted(set(w) - set(h)):
            out.append((label, "%s lacks %s, which decides whether it runs" % (what, name)))
        for name in sorted(n for n in set(w) & set(h) if w[n] != h[n]):
            out.append((label, "the code of %s, which decides whether %s runs, is not what is declared" % (name, what)))


# A superuser outside gateway-admins, once access.yaml has made that group,
# which compare() names whatever else it lacks.
def outside(account, have):
    return account["superuser"] and "gateway-admins" not in account["groups"] and "gateway-admins" in have["groups"]


def unsecured(have):
    """What only a person puts right, and no blueprint declares: an account
    that reaches past a member's own with no second factor enrolled, akadmin as
    an install leaves it until its first sign-in, one that holds a role, and a
    token that gives a superuser's rights or never ends."""
    out = []
    for a in have["accounts"]:
        if a["signs_in"] and not a["device"] and not outside(a, have):
            out.append("%s can sign in as %s and has no second factor enrolled, so whoever signs in first with its "
                       "password enrols one: sign in as it and enrol, or deactivate it"
                       % (a["username"], "a superuser" if a["superuser"]
                          else "a member of " + " and ".join(a["groups"])))
    for role, holders in have["roles"]:
        out.append("the role %s gives permissions in Authentik to %s, and nothing here gives anyone one: a role can "
                   "let a member reset another's password. Take it from them, or from the group that gives it to them, under Directory"
                   % (json.dumps(role), ", ".join(holders)))
    for t in have["tokens"]:
        wrong = ["gives a superuser's rights over Authentik"] * t["superuser"] + ["never expires"] * t["lasts"]
        if wrong:
            out.append("%s's token %s %s, and whoever holds it needs no second factor: delete it under Directory, "
                       "Tokens and App passwords, and make any still needed %swith an expiry"
                       % (t["username"], json.dumps(t["identifier"]), " and ".join(wrong),
                          "for an account that is no superuser, " if t["superuser"] else ""))
    return out


def compare(want, have, check=False):
    """Each difference, as (the blueprint that declares it, bootstrap for the
    one the script puts right itself, or "-" for one only a person can, and
    what it means). With check, also upstream code a copy here has fallen
    behind, which make smoke reports and a converge must not stop at, and each
    account unsecured() names, as account."""
    out = []
    auth = (want["outpost"] or {}).get("authentik_host") or "auth.<domain>"
    # Each blueprint as the worker last left it. An apply that failed, or one
    # it lost, leaves its status otherwise, and what that file declares may
    # be missing however the rest reads: an apply that raised what the
    # importer does not catch leaves the status as it was, unknown for a file
    # it has only found (blueprints/v1/tasks.py apply_blueprint at 2026.11.1,
    # observed at 2026.8.7).
    said = {None: "has not begun, the worker not having found the file",
            "unknown": "has not finished, or ended in an error Authentik did not record",
            "error": "failed", "warning": "ended in warnings", "orphaned": "finds no file"}
    for name in want.get("blueprints") or []:
        status = (have.get("applied") or {}).get(name)
        if status != "successful":
            out.append((name, "Authentik's last apply of %s %s" % (name, said.get(status, "ended " + str(status)))))
    # Until Authentik records its setup, / sends every visitor to the
    # initial-setup flow, which sets akadmin's password for the first who
    # arrives whenever akadmin has none.
    if not have.get("setup"):
        if have.get("akadmin") != "usable":
            out.append(("-", "Authentik has not finished its setup and akadmin has no password, so %s/ offers "
                             "anyone who opens it, any lan-only client, akadmin's password and a superuser's "
                             "session. Set AUTHENTIK_BOOTSTRAP_PASSWORD in .env, then: sudo ../tools/stack.sh . "
                             "up authentik-worker, whose start records the setup, and then sudo "
                             "../tools/stack.sh . exec authentik-worker ak create_recovery_key 15 akadmin, to set "
                             "akadmin's password from the link it prints" % auth))
        else:
            out.append(("-", "Authentik has not recorded its setup, so %s/ sends everyone to its initial-setup "
                             "flow: sudo ../tools/stack.sh . restart authentik-worker records it" % auth))
    wb, hb = want["bootstrap"], have.get("bootstrap") or {}
    # Only a person can put this right, by editing the file: applying it is
    # exactly what makes akadmin again.
    for name in wb["applied_by"]:
        out.append(("-", "%s may apply Authentik's bootstrap blueprint, which makes a missing akadmin again: a "
                         "superuser with AUTHENTIK_BOOTSTRAP_PASSWORD and no second factor" % name))
    if hb.get("enabled"):
        out.append(("bootstrap", "Authentik's bootstrap blueprint is enabled, so the next upgrade that changes it "
                                   "makes a deleted or renamed akadmin again, a superuser with "
                                   "AUTHENTIK_BOOTSTRAP_PASSWORD"))
    # Disabled, it still runs: Authentik's events blueprint applies it by path
    # whenever an upgrade changes that file, and a restore of an older dump into
    # a newer image does the same. It makes akadmin, if no account has that
    # name, in authentik Admins and nowhere else, with no device, so whoever
    # holds the password enrols the first. That is a superuser outside
    # gateway-admins, which nothing here makes, whatever its name. Until
    # access.yaml has made that group, with akadmin in it, nobody is in it.
    for a in have["accounts"]:
        if outside(a, have):
            out.append(("-", "%s can sign in as a superuser and is not in gateway-admins, as an akadmin Authentik's "
                             "bootstrap blueprint made again would be: if it is not meant, deactivate it under "
                             "Directory, Users, never delete or rename it. If it is, add it to gateway-admins"
                        % a["username"]))
    if check:
        out.extend(("account", line) for line in unsecured(have))
    for names in have.get("same_name") or []:
        out.append(("-", "the users %s differ only in case, and Jellyfin's SSO plugin signs them all in as one "
                         "Jellyfin account: rename all but one in Authentik" % ", ".join(names)))
    for name, w in sorted(want["forward_auth"].items()):
        h, app = have["forward_auth"].get(name), w["app"] or name
        if not h:
            out.append(("access.yaml", "no forward-auth provider %s: %s answers 404" % (name, w["external_host"])))
            continue
        if h["external_host"] != w["external_host"]:
            out.append(("access.yaml", "%s answers for %s, not %s" % (name, h["external_host"], w["external_host"])))
        if h["mode"] != w["mode"]:
            out.append(("access.yaml", "%s is in mode %s, not %s" % (name, h["mode"], w["mode"])))
        if h["intercept_header_auth"] != w["intercept_header_auth"]:
            out.append(("access.yaml", "%s has intercept_header_auth %s, not %s as access.yaml states"
                        % (name, "on" if h["intercept_header_auth"] else "off",
                           "on" if w["intercept_header_auth"] else "off")))
        # Each is wrong whatever a blueprint says, so the value is judged and
        # not compared.
        if h["skip_path_regex"].strip():
            out.append(("access.yaml", "%s lets %s through with no session and no second factor"
                        % (name, " and ".join(repr(r) for r in h["skip_path_regex"].split()))))
        if h["cookie_domain"].strip():
            out.append(("access.yaml", "%s sets its session cookie on %s, which hands it to every name under that"
                        % (name, h["cookie_domain"])))
        if h["authentication_flow"]:
            out.append(("access.yaml", "%s signs people in through %s, not the brand's flow, which asks for the "
                                       "second factor" % (name, h["authentication_flow"])))
        if h["app"] != w["app"]:
            out.append(("access.yaml", "%s belongs to application %s, not %s" % (name, h["app"], w["app"])))
        if w["bindings"] and not h["bindings"]:
            out.append(("access.yaml", "%s has no binding: anyone who can sign in reaches it" % app))
            continue
        for extra in sorted(set(h["bindings"]) - set(w["bindings"])):
            out.append(("access.yaml", "%s also admits %s, which no blueprint declares: remove that binding "
                                       "in Authentik, since an apply adds bindings and never removes one" % (app, extra)))
        for missing in sorted(set(w["bindings"]) - set(h["bindings"])):
            out.append(("access.yaml", "%s lacks its %s binding" % (app, missing)))
    for name in sorted(set(want.get("retired") or []) & set(have["forward_auth"])):
        out.append(("access.yaml", "Authentik still holds the forward-auth provider %s, whose route access.yaml "
                                   "retires" % name))
    for name in sorted(set(want["groups"]) - set(have["groups"])):
        out.append(("access.yaml", "group %s does not exist" % name))
    for name in want.get("kept") or []:
        if name not in (have.get("inactive") or []):
            out.append(("access.yaml", "no deactivated account holds the name %s, so whoever enrols under it, or is "
                                       "given it, signs in to Actual as the household job, which opens both "
                                       "partners' budgets" % name))
    # Who inherits from whom decides who passes a group binding as surely as the
    # bindings do: compared for every group a blueprint declares, and judged
    # for the groups the household lands in, whatever the blueprints say.
    for group, declared_parents in sorted(want["parents"].items()):
        if group not in have["parents"]:
            continue
        for parent, blueprint in sorted(declared_parents.items()):
            if parent not in have["parents"][group]:
                out.append((blueprint, "group %s does not inherit from %s" % (group, parent)))
        for parent in sorted(set(have["parents"][group]) - set(declared_parents)):
            out.append(("access.yaml", "group %s also inherits from %s, which no blueprint declares: remove that "
                                       "parent in Authentik" % (group, parent)))
    household = {(want["enrollment"] or {}).get("group"), (have["enrollment"] or {}).get("group")}
    household |= set((want["enrollment"] or {}).get("invitable") or []) | set(have.get("invitable") or {})
    household |= {b.split(":", 1)[1] for o in list(want["oidc"].values()) + list(have["oidc"].values())
                  + list(want["forward_auth"].values()) + list(have["forward_auth"].values())
                  for b in o.get("bindings", []) if b.startswith("group:")}
    for group in sorted(household - {None, "gateway-admins"}):
        if "gateway-admins" in ancestors(group, have["parents"]):
            out.append(("access.yaml", "group %s inherits gateway-admins, so each of its members passes every "
                                       "chain-admin binding: remove that parent in Authentik" % group))
    # personal is the couple's, and every other group is kept out of it the
    # same way, gateway-admins too: administering the network is no reason to
    # read the budget (access.yaml).
    for group in sorted((household | {"gateway-admins"}) - {None, "personal"}):
        if "personal" in ancestors(group, have["parents"]):
            out.append(("access.yaml", "group %s inherits personal, so each of its members passes every "
                                       "chain-personal binding and the personal VM's clients: remove that parent "
                                       "in Authentik" % group))
    wo, ho = want["outpost"], have["outpost"]
    if not ho:
        out.append(("access.yaml", "there is no embedded outpost, so every forward-auth route answers 404"))
    else:
        if ho["authentik_host"] != wo["authentik_host"]:
            out.append(("access.yaml", "the embedded outpost signs browsers in at %r, not %s"
                        % (ho["authentik_host"], wo["authentik_host"])))
        for name in sorted(set(wo["providers"]) - set(ho["providers"])):
            out.append(("access.yaml", "the embedded outpost does not serve %s: its route answers 404" % name))
        for name in sorted(set(ho["providers"]) - set(wo["providers"])):
            out.append(("access.yaml", "the embedded outpost also serves %s, which no blueprint declares" % name))
    for name, wj in sorted(want["oidc"].items()):
        hj = have["oidc"].get(name)
        if not hj:
            out.append(("access.yaml", "there is no %s OpenID provider, so %s's sign-in fails" % (name, name)))
            continue
        for key, what in (("client_id", "client ID"), ("client_type", "client type"),
                          ("grant_types", "grant types"), ("redirect_uris", "redirect URIs"),
                          ("signing_key", "signing key"), ("scopes", "scopes"), ("app", "application")):
            if hj[key] != wj[key]:
                out.append(("access.yaml", "%s's %s is %s, not %s" % (name, what, hj[key], wj[key])))
        if hj["secret_sha256"] != wj["secret_sha256"]:
            out.append(("access.yaml", "%s's client secret is not %s" % (
                name, wj["secret_env"] or "the one access.yaml declares")))
        if hj["authentication_flow"]:
            out.append(("access.yaml", "%s signs people in through %s, not the brand's flow, which asks for the "
                                       "second factor" % (name, hj["authentication_flow"])))
        if hj["bindings"] != wj["bindings"]:
            out.append(("access.yaml", "%s admits %s, not %s" % (
                name, ", ".join(hj["bindings"]) or "anyone who can sign in", ", ".join(wj["bindings"]))))
    # An apply never deletes a provider, so only a person can.
    for name in sorted(set(have["oidc"]) - set(want["oidc"])):
        if name in want.get("unapplied", {}):
            out.append(("-", "Authentik holds the OpenID provider %s, which access.yaml applies only while .env holds "
                             "%s, and this .env does not. Put that value back, or delete the provider, and its "
                             "application, in Authentik" % (name, " and ".join(want["unapplied"][name]["unmet"]))))
            continue
        out.append(("-", "Authentik also holds the OpenID provider %s, which no blueprint declares: a sign-in no "
                         "file records. Delete it, and its application, in Authentik, or declare it in access.yaml"
                    % name))
    if "Jellyfin" in want["oidc"]:
        out.extend(("-", d) for d in profile_drift(want["oidc"]["Jellyfin"], have.get("upstream_profile"), check))
    we, he = want["enrollment"], have["enrollment"]
    if not he:
        out.append(("enrollment.yaml", "there is no %s flow, so make invite has nothing to invite to" % we["slug"]))
    else:
        if he["without_invitation"]:
            out.append(("enrollment.yaml", "%s continues without an invitation: anyone can make an account"
                        % we["slug"]))
        for key in ("designation", "authentication", "stages", "group", "user_type", "creation",
                    "validation_policies"):
            if he[key] != we[key]:
                out.append(("enrollment.yaml", "%s's %s is %s, not %s"
                            % (we["slug"], key.replace("_", " "), he[key], we[key])))
        if he["write_flags"] != we["write_flags"]:
            out.append(("enrollment.yaml", "%s judges its write's policies %s, not %s, so the account's groups are "
                                           "not those its invitation names" % (
                                               we["slug"], judged(he["write_flags"] or [False, False]),
                                               judged(we["write_flags"] or [False, False]))))
        gate_drift(we["slug"], we["gates"], he["gates"], out, "enrollment.yaml")
    # The groups an invitation may name: those the blueprints mark, marked,
    # and any marked by hand judged as the invitation policy judges them.
    hi = have.get("invitable") or {}
    for group in sorted(set(we["invitable"]) - set(hi)):
        out.append(("enrollment.yaml", "group %s is not marked gateway_invitable, so an invitation that names it%s "
                                       "is refused" % (group, ", or names no group," if group in we["default_groups"]
                                                       else "")))
    for group, refused in sorted(hi.items()):
        if refused:
            out.append(("-", "group %s is marked gateway_invitable, and is or sits beneath personal, gateway-admins, "
                             "jellyfin-admins or a superuser group, so every invitation that names it is refused: "
                             "remove the mark in Authentik, under Directory, Groups" % group))
    # A token signed by the keys a source holds, GitHub Actions' for GitHub's,
    # admitted as a sign-in. Nothing here declares one, and an apply never
    # clears one.
    for name in want.get("federated") or []:
        out.append(("access.yaml", "access.yaml lets %s admit a token another source or provider signed" % name))
    for name in sorted(set(have.get("federated") or []) - set(want.get("federated") or [])):
        out.append(("-", "%s admits a token another source or provider signed (jwt_federation_sources or "
                         "jwt_federation_providers), which no blueprint declares: with GitHub's source, any GitHub "
                         "Actions workflow's token. Clear both in Authentik" % name))
    # Each sign-in provider: on exactly while .env holds its credentials, with
    # those, and joining and signing in by the flows sources.yaml names.
    names = {"apple": "Apple", "github": "GitHub", "google": "Google"}
    for slug, ws in sorted(want["sources"].items()):
        hs = have.get("sources", {}).get(slug)
        if not ws["on"]:
            if hs and hs["on"]:
                out.append(("sources.yaml", "Sign in with %s is on in Authentik, and .env lacks its credentials"
                            % names[slug]))
            continue
        if not hs:
            out.append(("sources.yaml", "Sign in with %s is set in .env and absent from Authentik" % names[slug]))
            continue
        if not hs["on"]:
            out.append(("sources.yaml", "Sign in with %s is switched off in Authentik" % names[slug]))
        for key, what in (("key", "client ID"), ("secret", "secret"), ("matching", "way of matching an account"),
                          ("path", "path for the accounts it makes"), ("enrollment", "enrolment flow"),
                          ("authentication", "sign-in flow"), ("mappings", "property mappings"),
                          ("pkce", "PKCE method")):
            if hs[key] != ws[key] and (key != "pkce" or ws[key] is not None):
                out.append(("sources.yaml", "Sign in with %s has another %s than sources.yaml gives it"
                            % (names[slug], what)))
        # GitHub's answers are checked by its API, not by keys: those its
        # source holds are GitHub Actions'.
        if slug != "github" and not hs["keys"]:
            out.append(("sources.yaml", "Authentik holds no signing keys of %s's, so it can check no answer of "
                                        "theirs: an apply fetches them" % names[slug]))
    # The flow they all sign a member in by, its second factor before its
    # session, compared with every provider off as well: one switched on later
    # signs in by whatever stands there.
    ws, hs = want["source_sign_in"], have.get("source_sign_in")
    if not hs:
        out.append(("sources.yaml", "there is no %s flow, by which a member signs in with a provider" % ws["slug"]))
    else:
        for key in ("designation", "authentication", "stages"):
            if hs[key] != ws[key]:
                out.append(("sources.yaml", "%s's %s is %s, not %s" % (ws["slug"], key, hs[key], ws[key])))
        gate_drift(ws["slug"], ws["gates"], hs["gates"], out, "sources.yaml")
    buttons = sorted(slug for slug, ws in want["sources"].items() if ws["on"])
    if have.get("source_buttons", []) != buttons:
        offered = lambda slugs: (", ".join(names.get(s, s) for s in slugs[:-1]) + " and " + names.get(slugs[-1], slugs[-1])
                                 if len(slugs) > 1 else "".join(names.get(s, s) for s in slugs) or "no provider")
        out.append(("sources.yaml", "the sign-in page offers %s, where sources.yaml offers %s"
                    % (offered(have.get("source_buttons") or []), offered(buttons))))
    wm, hm = want["mfa"], have["mfa"]
    if not hm:
        out.append(("require-mfa.yaml", "there is no %s stage: the default flow was replaced" % wm["name"]))
    else:
        # Judged as well as compared: a require-mfa.yaml that itself says skip
        # would otherwise apply, and then compare clean.
        if wm["not_configured_action"] != "configure":
            out.append(("require-mfa.yaml", "require-mfa.yaml sets the MFA stage to %r, not 'configure': a login "
                        "with no second factor gets through" % wm["not_configured_action"]))
        elif hm["not_configured_action"] != wm["not_configured_action"]:
            out.append(("require-mfa.yaml", "the MFA stage says %r, not %r: a login with no second factor "
                        "gets through" % (hm["not_configured_action"], wm["not_configured_action"])))
        # Judged too: above zero, a browser that presented a factor within the
        # threshold skips the stage on a cookie (stage.py:373-419 at 2026.11.1).
        if wm["last_auth_threshold"] != "seconds=0":
            out.append(("require-mfa.yaml", "require-mfa.yaml sets the MFA stage's last_auth_threshold to %r, not "
                        "'seconds=0': a browser that presented a second factor within it signs in without one"
                        % wm["last_auth_threshold"]))
        elif hm["last_auth_threshold"] != wm["last_auth_threshold"]:
            out.append(("require-mfa.yaml", "the MFA stage's last_auth_threshold is %r, not %r: a browser that "
                        "presented a second factor within it signs in without one"
                        % (hm["last_auth_threshold"], wm["last_auth_threshold"])))
        for key in ("device_classes", "configuration_stages"):
            if hm[key] != wm[key]:
                out.append(("require-mfa.yaml", "the MFA stage's %s are %s, not %s"
                            % (key.replace("_", " "), hm[key], wm[key])))
    # The stage's settings mean nothing unless the flow that signs people in
    # runs it, before it logs them in, whenever upstream's own policy says so.
    wl, hl = want["login"], have.get("login") or {}
    if hl.get("flow") != wl["flow"]:
        out.append(("require-mfa.yaml", "the brand that answers for %s, %s, signs people in through %s, not %s, "
                                        "the flow that asks for the second factor"
                    % (auth, hl.get("brand"), hl.get("flow") or "no flow of its own", wl["flow"])))
    # The look, so one edited in the UI, or a look.css changed since the
    # last apply, is put back from the files.
    wk, hk = want["look"], hl.get("look") or {}
    if wk["css"] is None:
        out.append(("look.yaml", "look.css cannot be read, so applying look.yaml fails and the pages keep the "
                                 "styles they have"))
    elif hl.get("css") != wk["css"]:
        out.append(("look.yaml", "the brand that answers for %s, %s, does not draw the pages in look.css"
                    % (auth, hl.get("brand"))))
    for key, value in sorted(wk["brand"].items()):
        if (hk.get("brand") or {}).get(key) != value:
            out.append(("look.yaml", "the brand that answers for %s, %s, has the %s %r, not %r"
                        % (auth, hl.get("brand"), key, (hk.get("brand") or {}).get(key), value)))
    if hk.get("attributes") != wk["attributes"]:
        out.append(("look.yaml", "the brand that answers for %s, %s, does not hold look.yaml's settings for the "
                                 "user interface" % (auth, hl.get("brand"))))
    # A flow look.yaml retitles or gives a reef, compared only while it
    # exists, as the entry's condition applies it: require-mfa.yaml's
    # comparison names a missing sign-in flow.
    flows = have.get("flows") or {}
    for slug, attrs in sorted(wk["flows"].items()):
        for key, value in sorted(attrs.items()):
            if slug in flows and flows[slug].get(key) != value:
                out.append(("look.yaml", "the flow %s has the %s %r, not %r"
                            % (slug, key, flows[slug].get(key), value)))
    if "mfa_first" not in hl:
        out.append(("require-mfa.yaml", "there is no %s, the flow that asks for the second factor" % wl["flow"]))
    else:
        if not hl["mfa_first"]:
            out.append(("require-mfa.yaml", "%s does not run %s before it logs anyone in" % (wl["flow"], wm["name"])))
        if hl.get("shipped") is None:
            out.append(("-", "the %s Authentik ships could not be read, so what decides whether its stages run "
                             "is unverified" % wl["flow"]))
        else:
            gate_drift(wl["flow"], dict(hl["shipped"], **(wl.get("own_gates") or {})), hl.get("gates") or {}, out,
                       "require-mfa.yaml")
        # Judged at the plan, before anyone is known, the offer's policies
        # would see no one and the stages would never run.
        for key, want_flags in sorted((wl.get("own_flags") or {}).items()):
            have_flags = (hl.get("flags") or {}).get(key)
            if have_flags is None:
                out.append(("require-mfa.yaml", "%s does not run stage %s" % (wl["flow"], key)))
            elif have_flags != want_flags:
                out.append(("require-mfa.yaml", "%s judges stage %s's policies %s, not %s" % (
                    wl["flow"], key, judged(have_flags), judged(want_flags))))
    ws = want.get("passkey_setup")
    if ws:
        if ws["user_verification"] != "required" or ws["resident_key_requirement"] != "required":
            out.append(("require-mfa.yaml", "require-mfa.yaml sets up passkeys with user verification %r and a "
                        "resident key %r, not both 'required': such a passkey could not sign in on its own"
                        % (ws["user_verification"], ws["resident_key_requirement"])))
        wa = want.get("app_setup")
        ha = (have.get("app_setup") or {}).get(wa["name"]) if wa else None
        if wa and not ha:
            out.append(("require-mfa.yaml", "there is no %s, the stage an authenticator app is set up through"
                        % wa["name"]))
        elif wa and ha["friendly_name"] != wa["friendly_name"]:
            out.append(("require-mfa.yaml", "%s is offered as %r, not %r"
                        % (wa["name"], ha["friendly_name"], wa["friendly_name"])))
        hs = (have.get("passkey_setup") or {}).get(ws["name"])
        if not hs:
            out.append(("require-mfa.yaml", "there is no %s, the stage passkeys are set up through" % ws["name"]))
        else:
            for key in ("friendly_name", "user_verification", "resident_key_requirement"):
                if hs[key] != ws[key]:
                    out.append(("require-mfa.yaml", "%s's %s is %r, not %r"
                                % (ws["name"], key.replace("_", " "), hs[key], ws[key])))
    # A passkey the sign-in page takes skips the password and the second
    # factor alike (upstream's policies on the default flow, at 2026.11.1), so
    # it counts as both only where it proves the device's PIN or biometric as
    # well: user verification required, whatever a blueprint says. Any
    # passwordless flow the page links signs people in by a flow no blueprint
    # here declares.
    wp = want.get("passkey")
    if wp and wp["stage"] and wp["user_verification"] != "required":
        out.append(("require-mfa.yaml", "require-mfa.yaml lets a passkey sign in with user verification %r, not "
                    "'required': one with no PIN or biometric would skip the second factor" % wp["user_verification"]))
    for hi in hl.get("identification") or []:
        hp = hi["passkey"]
        if hi["passwordless_flow"]:
            out.append(("require-mfa.yaml", "the sign-in page's %s links the passwordless flow %s, which no blueprint "
                                            "declares" % (hi["name"], hi["passwordless_flow"])))
        if hp and hp["user_verification"] != "required":
            out.append(("require-mfa.yaml", "the sign-in page takes a passkey through %s with user verification %r, "
                                            "not 'required': one with no PIN or biometric skips the second factor"
                        % (hp["stage"], hp["user_verification"])))
        declared = wp and hi["name"] == wp["identification"] and wp["stage"]
        if hp and not declared:
            out.append(("require-mfa.yaml", "the sign-in page's %s takes passkeys through %s, which no blueprint "
                                            "declares" % (hi["name"], hp["stage"])))
        elif declared and not hp:
            out.append(("require-mfa.yaml", "the sign-in page's %s takes no passkey, which require-mfa.yaml offers"
                        % hi["name"]))
        elif declared:
            if hp["stage"] != wp["stage"]:
                out.append(("require-mfa.yaml", "the sign-in page's %s takes passkeys through %s, not %s"
                            % (hi["name"], hp["stage"], wp["stage"])))
            if hp["device_classes"] != wp["device_classes"]:
                out.append(("require-mfa.yaml", "%s takes %s, not %s" % (
                    hp["stage"], ", ".join(hp["device_classes"]) or "nothing", ", ".join(wp["device_classes"]))))
    # What the security hardening guide asked of the sign-in. The device a
    # run of failures came from is turned away only while the policy that
    # gates the stage reads as declared. Its binding is compared above.
    wr, hr = want.get("reputation"), have.get("reputation")
    if wr and not hr:
        out.append(("require-mfa.yaml", "there is no %s, the policy that turns away a device whose sign-ins keep "
                                        "failing" % wr["name"]))
    elif wr:
        for key in ("check_ip", "check_username", "threshold"):
            if hr[key] != wr[key]:
                out.append(("require-mfa.yaml", "%s's %s is %r, not %r"
                            % (wr["name"], key.replace("_", " "), hr[key], wr[key])))
    wi = want.get("identification") or {}
    for hi in hl.get("identification") or []:
        if "show_matched_user" in wi and hi.get("show_matched_user") != wi["show_matched_user"]:
            out.append(("require-mfa.yaml", "the sign-in page's %s %s" % (hi["name"], (
                "shows the account a name matched, its own name and avatar, so the page tells which names exist"
                if hi.get("show_matched_user") else "shows what was typed, which require-mfa.yaml does not ask"))))
        if "pretend_user_exists" in wi and hi.get("pretend_user_exists") != wi["pretend_user_exists"]:
            out.append(("require-mfa.yaml", "the sign-in page's %s %s" % (hi["name"], (
                "stops at a name that matches no one, so the page tells which names exist"
                if not hi.get("pretend_user_exists") else "leads a name that matches no one on to a password, "
                                                          "which require-mfa.yaml does not ask"))))
    wr, hr = want["recovery"], have.get("recovery") or {}
    link = wr["slug"] if wr["on"] else None
    if wr["on"] and not hr.get("on"):
        out.append(("recovery.yaml", "there is no %s flow, so a forgotten password has no way back but an "
                                     "administrator, though EMAIL_SEND_FROM is set" % wr["slug"]))
    elif not wr["on"] and hr.get("on"):
        out.append(("recovery.yaml", "the %s flow is still there, though EMAIL_SEND_FROM is empty and nothing "
                                     "sends its mail" % wr["slug"]))
    elif not wr["on"] and set(hr.get("parts") or []) & set(wr["parts"]):
        out.append(("recovery.yaml", "Authentik still holds %s, which recovery.yaml deletes with the %s flow"
                    % (", ".join(sorted(set(hr["parts"]) & set(wr["parts"]))), wr["slug"])))
    elif wr["on"]:
        for key in ("designation", "authentication", "title", "stages", "email", "mfa", "identification",
                    "validation_policies", "creation"):
            if hr.get(key) != wr[key]:
                out.append(("recovery.yaml", "%s's %s is %s, not %s"
                            % (wr["slug"], key.replace("_", " "), hr.get(key), wr[key])))
        gate_drift(wr["slug"], {}, hr.get("gates") or {}, out, "recovery.yaml")
        if set(wr["parts"]) - set(hr.get("parts") or []):
            out.append(("recovery.yaml", "there is no %s, which recovery.yaml makes for the %s flow"
                        % (", ".join(sorted(set(wr["parts"]) - set(hr.get("parts") or []))), wr["slug"])))
    for where, key in (("the sign-in page", "page"), ("the brand that answers for %s" % auth, "brand")):
        if hr.get(key) == link:
            continue
        if hr.get(key) in (None, wr["slug"]):
            out.append(("recovery.yaml", "%s links %s for a forgotten password, not %s"
                        % (where, hr.get(key) or "nothing", link or "nothing")))
        else:
            out.append(("-", "%s links %s for a forgotten password, which no blueprint declares: clear it in "
                             "Authentik%s" % (where, hr[key], ", and recovery.yaml links its own" if link else "")))
    wpw, hpw = want.get("password"), have.get("password")
    if wpw and not hpw:
        out.append(("enrollment.yaml", "there is no %s, the policy a chosen password is held to" % wpw["name"]))
    elif wpw and hpw["hibp"] != wpw["hibp"]:
        out.append(("enrollment.yaml", "%s %s a password found in a breach" % (
            wpw["name"], "accepts" if wpw["hibp"] else "refuses")))
    elif wpw and wpw["hibp"] and hpw["allowed"] != wpw["allowed"]:
        out.append(("enrollment.yaml", "%s accepts a password found in up to %d breaches, not %d"
                    % (wpw["name"], hpw["allowed"], wpw["allowed"])))
    for name, wa in sorted((want.get("alerts") or {}).items()):
        ha = (have.get("alerts") or {}).get(name)
        if not ha:
            out.append(("alerts.yaml", "there is no %s, which tells %s of %s"
                        % (name, wa["group"], " and ".join(wa["actions"]))))
            continue
        if ha["group"] != wa["group"]:
            out.append(("alerts.yaml", "%s tells %s, not %s" % (name, ha["group"] or "nobody", wa["group"])))
        if ha["actions"] != wa["actions"]:
            out.append(("alerts.yaml", "%s tells of %s, not %s" % (
                name, " and ".join(ha["actions"]) or "nothing", " and ".join(wa["actions"]))))
        if ha["transports"] != wa["transports"]:
            out.append(("alerts.yaml", "%s sends by %s, not %s" % (
                name, ", ".join(ha["transports"]) or "nothing", ", ".join(wa["transports"]))))
        if ha["severity"] != wa["severity"]:
            out.append(("alerts.yaml", "%s says %s, not %s" % (name, ha["severity"], wa["severity"])))
    # Settings of Authentik's own, which this script sets itself.
    hs = have.get("settings") or {}
    if hs.get("impersonation") != want["settings"]["impersonation"]:
        out.append(("settings", "Authentik %s an administrator act as any other account, impersonation under "
                                "System, Settings" % ("lets" if hs.get("impersonation") else "does not let")))
    if hs.get("impersonation_require_reason") != want["settings"]["impersonation_require_reason"]:
        out.append(("settings", "Authentik %s a reason of an administrator who impersonates an account"
                    % ("asks" if hs.get("impersonation_require_reason") else "does not ask")))
    if hs.get("avatars") != want["settings"]["avatars"]:
        out.append(("settings", "Authentik draws avatars by %s, not by %s alone, under System, Settings"
                    % (hs.get("avatars"), want["settings"]["avatars"])))
    limits = [(hs.get(k), want["settings"][k]) for k in ("reputation_lower_limit", "reputation_upper_limit")]
    if any(h != w for h, w in limits):
        out.append(("settings", "Authentik keeps a name's score on a device between %s and %s, not %s and %s, so a "
                                "device may guess on past the failures that turn it away"
                    % (limits[0][0], limits[1][0], limits[0][1], limits[1][1])))
    if hs.get("footer_links") != want["settings"]["footer_links"]:
        out.append(("settings", "Authentik's pages carry a footer link, under System, Settings, which runs a script "
                                "for whoever follows it if its address is one: %s" % json.dumps(hs.get("footer_links"))))
    if hs.get("rbac_custom_permissions") != want["settings"]["rbac_custom_permissions"]:
        out.append(("settings", "Authentik lets permission checks decide who reaches its API, each of them Python its "
                                "server runs (the flag rbac_custom_permissions, under System, Settings)"))
    # What Traefik refuses a write to and nothing here makes, so one that
    # stands was made around it. Only a person can say whose session did.
    for name in have["permission_checks"]:
        out.append(("-", "Authentik holds the permission check %s, Python its server runs once permission checks are "
                         "on, and nothing here makes one: whoever did held an administrator's session. Delete every "
                         "one with: sudo ../tools/stack.sh . exec authentik-worker ak shell -c 'from "
                         "authentik.rbac.models import PermissionCheck as P; P.objects.all().delete()'"
                    % json.dumps(name)))
    for flow, binding in sorted(have["redirects"]):
        out.append(("-", "the flow %s runs the redirect stage %s, which sends whoever reaches it to any address, a "
                         "script's among them, and nothing here makes one: delete that binding in Authentik, under "
                         "Flows and Stages, Flows" % (flow, json.dumps(binding))))
    return out


if sys.argv[1] == "declared":
    print(json.dumps(declared(), indent=2, sort_keys=True))
elif sys.argv[1] == "settings":
    print(json.dumps(declared()["settings"]))
elif sys.argv[1] == "unsecured":
    print("\n".join(unsecured(json.loads(open(sys.argv[2]).read()))))
else:
    drift = compare(declared(), json.loads(open(sys.argv[2]).read()), sys.argv[3:] == ["check"])
    print("\n".join("%s\t%s" % d for d in drift))
PY
)"

# What Authentik holds, in the same shape. Runs in the worker.
LIVE_PY="$(cat <<'PY'
import hashlib, json, os
from datetime import timedelta
import yaml
from django.db.models import Q
from django.test import RequestFactory
from django.utils import timezone
from authentik.admin.models import SystemSettings
from authentik.blueprints.models import BlueprintInstance
from authentik.brands.utils import get_brand_for_request
from authentik.core.apps import Setup
from authentik.core.models import Application, Group, Token, TokenIntents, User, UserSourceConnection
from authentik.stages.authenticator import devices_for_user
from authentik.crypto.models import CertificateKeyPair
from authentik.events.models import NotificationRule
from authentik.flows.models import Flow, FlowStageBinding, Stage
from authentik.lib.config import CONFIG
from authentik.outposts.models import Outpost
from authentik.policies.event_matcher.models import EventMatcherPolicy
from authentik.policies.expression.models import ExpressionPolicy
from authentik.policies.models import PolicyBinding
from authentik.policies.password.models import PasswordPolicy
from authentik.policies.reputation.models import ReputationPolicy
from authentik.providers.oauth2.models import OAuth2Provider, ScopeMapping
from authentik.providers.proxy.models import ProxyProvider
from authentik.rbac.apps import EnableCustomPermissions
from authentik.rbac.models import PermissionCheck, Role
from authentik.sources.oauth.models import OAuthSource
from authentik.stages.authenticator_validate.models import AuthenticatorValidateStage
from authentik.stages.authenticator_totp.models import AuthenticatorTOTPStage
from authentik.stages.authenticator_webauthn.models import AuthenticatorWebAuthnStage
from authentik.stages.email.models import EmailStage
from authentik.stages.identification.models import IdentificationStage
from authentik.stages.invitation.models import InvitationStage
from authentik.stages.prompt.models import Prompt, PromptStage
from authentik.stages.redirect.models import RedirectStage
from authentik.stages.user_login.models import UserLoginStage
from authentik.stages.user_write.models import UserWriteStage
from authentik.tasks.models import Task

MFA_STAGE = "default-authentication-mfa-validation"
LOGIN_FLOW = "default-authentication-flow"


# Of code as Authentik keeps it: its serializers trim the ends of every string.
def sha256(text):
    return hashlib.sha256((text or "").strip().encode()).hexdigest()


def policy(p):
    expression = ExpressionPolicy.objects.filter(pk=p.pk).first()
    return "%s sha256:%s" % (p.name, sha256(expression.expression)) if expression else p.name


# What decides whether a flow, or each stage bound to it, runs.
def gates(flow):
    out = {}
    for key, target in [("flow", flow)] + [("%d %s" % (b.order, b.stage.name), b) for b in
                                           FlowStageBinding.objects.filter(target=flow).select_related("stage")]:
        for b in PolicyBinding.objects.filter(target=target, enabled=True):
            if b.group_id:
                item = "group:" + b.group.name
            elif b.user_id:
                item = "user:" + b.user.username
            else:
                item = policy(b.policy)
            out.setdefault(key, []).append(("!" if b.negate else "") + item)
    return {k: sorted(v) for k, v in out.items()}


# The same, as Authentik's own blueprint for the default flow declares it.
def shipped(path):
    class Loader(yaml.SafeLoader):
        pass
    Loader.add_multi_constructor("!", lambda loader, suffix, node: (suffix, (
        loader.construct_sequence(node, deep=True) if isinstance(node, yaml.SequenceNode)
        else loader.construct_scalar(node))))
    try:
        entries = (yaml.load(open(os.path.join(CONFIG.get("blueprints_dir"), path)), Loader=Loader) or {})["entries"]
    except (OSError, KeyError, TypeError, yaml.YAMLError):
        return None
    by_id = {e["id"]: e for e in entries if e.get("id")}
    keys = {e["id"]: "%d %s" % (e["identifiers"]["order"], by_id[e["identifiers"]["stage"][1]]["identifiers"]["name"])
            for e in entries if e["model"] == "authentik_flows.flowstagebinding" and e.get("id")}
    keys["flow"] = "flow"
    out = {}
    for e in entries:
        if e["model"] != "authentik_policies.policybinding" or e["identifiers"]["target"][1] not in keys:
            continue
        p = by_id[e["identifiers"]["policy"][1]]
        out.setdefault(keys[e["identifiers"]["target"][1]], []).append(
            ("!" if (e.get("attrs") or {}).get("negate") else "")
            + "%s sha256:%s" % (p["identifiers"]["name"], sha256(p["attrs"]["expression"])))
    return {k: sorted(v) for k, v in out.items()}


def bindings(target):
    out = []
    for b in PolicyBinding.objects.filter(target=target, enabled=True):
        if b.group_id:
            item = "group:" + b.group.name
        elif b.user_id:
            item = "user:" + b.user.username
        else:
            item = "policy:" + b.policy.name
        out.append(("!" if b.negate else "") + item)
    return sorted(out)


embedded = Outpost.objects.filter(managed="goauthentik.io/outposts/embedded").first()
state = {
    "ready": bool(embedded) and CertificateKeyPair.objects.filter(name="authentik Self-signed Certificate").exists(),
    "unapplied": BlueprintInstance.objects.filter(enabled=True, status="unknown").count(),
    "applying": Task.objects.filter(actor_name__in=("authentik.blueprints.v1.tasks.apply_blueprint",
                                                    "authentik.blueprints.v1.tasks.blueprints_discovery"),
                                    mtime__gte=timezone.now() - timedelta(minutes=15))
                            .exclude(state__in=("done", "rejected")).count(),
    "applied": {b.path.split("/", 1)[1]: b.status for b in BlueprintInstance.objects.filter(path__startswith="custom/")},
    "groups": sorted(Group.objects.filter(name__in=["gateway-admins", "jellyfin-users", "jellyfin-admins",
                                                    "personal"]).values_list("name", flat=True)),
    "parents": {g.name: sorted(p.name for p in g.parents.all()) for g in Group.objects.prefetch_related("parents")},
    "outpost": {"authentik_host": embedded.config.authentik_host,
                "providers": sorted(p.name for p in embedded.providers.all())} if embedded else None,
    "forward_auth": {}, "oidc": {}, "enrollment": None, "mfa": None,
}
akadmin = User.objects.filter(username="akadmin").first()
# The names access.yaml keeps are compared with these.
state["inactive"] = sorted(User.objects.filter(is_active=False).values_list("username", flat=True))
state["setup"] = bool(Setup.get())
state["akadmin"] = "usable" if akadmin and akadmin.has_usable_password() else ("unusable" if akadmin else None)
state["bootstrap"] = {"enabled": BlueprintInstance.objects.filter(path="system/bootstrap.yaml", enabled=True).exists()}
# The groups no invitation may name, each with every group beneath it, whose
# members hold what it gives.
ABOVE = ["gateway-admins", "jellyfin-admins", "personal"]
above = set(Group.objects.filter(Q(is_superuser=True) | Q(name__in=ABOVE)).with_descendants()
            .values_list("pk", flat=True))
# Every account in one of them, whether it can sign in, by a password or a
# provider linked to it, and whether it has a second factor. A password is a
# device since 2026.11.0, but not one devices_for_user yields
# (stages/authenticator/__init__.py device_classes at 2026.11.1).
state["accounts"] = sorted(
    ({"username": u.username, "superuser": u.is_superuser,
      "groups": sorted(u.all_groups().filter(name__in=ABOVE).values_list("name", flat=True)),
      "signs_in": u.has_usable_password() or UserSourceConnection.objects.filter(user=u).exists(),
      "device": next(devices_for_user(u), None) is not None}
     for u in User.objects.filter(is_active=True, groups__in=above).distinct()), key=lambda a: a["username"])
# Each role with a permission, and who holds it, by themselves or through a
# group. A superuser gains nothing by one. Authentik makes a role for one
# account or group alone, an outpost's among them, and marks it so
# (core/models.py at 2026.11.1).
state["roles"] = []
for role in Role.objects.exclude(managed__startswith="ak-managed-role--").filter(
        Q(rolemodelpermission__isnull=False) | Q(roleobjectpermission__isnull=False)).distinct().order_by("name"):
    holders = sorted(u.username for u in User.objects.filter(is_active=True).filter(
        Q(roles=role) | Q(groups__in=Group.objects.filter(roles=role).with_descendants())).distinct()
        if not u.is_superuser)
    if holders:
        state["roles"].append((role.name, holders))
# Every API token and app password a person made, never its key. Authentik marks
# its own, an outpost's, as managed.
state["tokens"] = [
    {"identifier": t.identifier, "username": t.user.username, "superuser": t.user.is_superuser, "lasts": not t.expiring}
    for t in Token.objects.filter(intent__in=[TokenIntents.INTENT_API, TokenIntents.INTENT_APP_PASSWORD],
                                  managed__isnull=True, user__is_active=True)
    .select_related("user").order_by("identifier")]
# Usernames Jellyfin would take for one account: it compares them upper-cased.
same = {}
for name in User.objects.values_list("username", flat=True):
    same.setdefault(name.upper(), []).append(name)
state["same_name"] = sorted(sorted(v) for v in same.values() if len(v) > 1)
for p in ProxyProvider.objects.all():
    app = Application.objects.filter(provider=p).first()
    state["forward_auth"][p.name] = {
        "external_host": p.external_host, "mode": p.mode, "intercept_header_auth": p.intercept_header_auth,
        "skip_path_regex": p.skip_path_regex, "cookie_domain": p.cookie_domain,
        "authentication_flow": p.authentication_flow.slug if p.authentication_flow else None,
        "app": app.slug if app else None, "bindings": bindings(app) if app else []}
# A proxy provider is an OAuth2Provider too (providers/proxy/models.py), so
# every forward-auth provider, read above, is left out here.
for j in OAuth2Provider.objects.filter(proxyprovider__isnull=True):
    app = Application.objects.filter(provider=j).first()
    scopes = ScopeMapping.objects.filter(pk__in=j.property_mappings.values_list("pk", flat=True))
    state["oidc"][j.name] = {
        "name": j.name, "client_id": j.client_id, "client_type": j.client_type,
        "secret_sha256": hashlib.sha256(j.client_secret.encode()).hexdigest(),
        "grant_types": sorted(j.grant_types),
        "redirect_uris": sorted("%s %s" % (r.matching_mode, r.url) for r in j.redirect_uris),
        "signing_key": j.signing_key.name if j.signing_key else None,
        "scopes": sorted("%s %s" % (m.scope_name, m.managed or "sha256:" + sha256(m.expression)) for m in scopes),
        "authentication_flow": j.authentication_flow.slug if j.authentication_flow else None,
        "app": app.slug if app else None, "bindings": bindings(app) if app else []}
# Upstream's profile scope as it runs: the row Authentik's own blueprint keeps,
# which the worker rewrites as it starts on an image whose blueprint changed.
upstream = ScopeMapping.objects.filter(managed="goauthentik.io/providers/oauth2/scope-profile").first()
state["upstream_profile"] = upstream.expression if upstream else None
flow = Flow.objects.filter(slug="household-enrollment").first()
if flow:
    bound = list(FlowStageBinding.objects.filter(target=flow).order_by("order").select_related("stage"))
    pks = [b.stage.pk for b in bound]
    invitation = InvitationStage.objects.filter(pk__in=pks).first()
    write = UserWriteStage.objects.filter(pk__in=pks).first()
    write_binding = next((b for b in bound if write and b.stage.pk == write.pk), None)
    state["enrollment"] = {
        "designation": flow.designation, "authentication": flow.authentication,
        "stages": ["%d %s" % (b.order, b.stage.name) for b in bound],
        "without_invitation": invitation.continue_flow_without_invitation if invitation else None,
        "group": write.create_users_group.name if write and write.create_users_group else None,
        "write_flags": [write_binding.evaluate_on_plan, write_binding.re_evaluate_policies] if write_binding else None,
        "user_type": write.user_type if write else None,
        "creation": write.user_creation_mode if write else None,
        "validation_policies": {p.name: sorted(policy(v) for v in p.validation_policies.all())
                                for p in PromptStage.objects.filter(pk__in=pks)},
        "gates": gates(flow)}
# Each group marked for invitations, and whether the invitation policy
# refuses it all the same: it, or a group above it, is one no invitation may
# name.
state["invitable"] = {g.name: g.pk in above for g in Group.objects.filter(attributes__gateway_invitable=True)}
# Every provider that admits a token another source or provider signed.
state["federated"] = sorted(p.name for p in OAuth2Provider.objects.all()
                            if p.jwt_federation_sources.exists() or p.jwt_federation_providers.exists())
# Each sign-in provider as Authentik holds it, and the sign-in page's buttons.
state["sources"] = {}
for source in OAuthSource.objects.filter(slug__in=["apple", "github", "google"]).select_related(
        "enrollment_flow", "authentication_flow"):
    state["sources"][source.slug] = {
        "on": source.enabled, "key": sha256(source.consumer_key), "secret": sha256(source.consumer_secret),
        "matching": source.user_matching_mode, "path": source.user_path_template, "pkce": source.pkce,
        "enrollment": source.enrollment_flow.slug if source.enrollment_flow else None,
        "authentication": source.authentication_flow.slug if source.authentication_flow else None,
        "mappings": sorted("%s sha256:%s" % (m.name, sha256(m.expression))
                           for m in source.user_property_mappings.all().select_subclasses()),
        "keys": len((source.oidc_jwks or {}).get("keys") or [])}
flow = Flow.objects.filter(slug="household-source-authentication").first()
state["source_sign_in"] = {
    "designation": flow.designation, "authentication": flow.authentication,
    "stages": ["%d %s" % (b.order, b.stage.name) for b in
               FlowStageBinding.objects.filter(target=flow).order_by("order").select_related("stage")],
    "gates": gates(flow)} if flow else None
page = IdentificationStage.objects.filter(name="default-authentication-identification").first()
state["source_buttons"] = sorted(s.slug for s in page.sources.all()) if page else []
mfa = AuthenticatorValidateStage.objects.filter(name=MFA_STAGE).first()
if mfa:
    state["mfa"] = {
        "name": mfa.name, "not_configured_action": mfa.not_configured_action,
        "last_auth_threshold": mfa.last_auth_threshold,
        "device_classes": sorted(mfa.device_classes),
        "configuration_stages": sorted(s.name for s in mfa.configuration_stages.all())}
# The flow auth.<domain> signs people in through: its brand's, picked as a
# request to that host picks it. Then the flow that should be.
brand = get_brand_for_request(RequestFactory().get("/", HTTP_HOST="auth." + os.environ.get("GATEWAY_DOMAIN", "")))
state["login"] = {"brand": brand.domain,
                  "flow": brand.flow_authentication.slug if brand.flow_authentication else None,
                  "css": sha256(brand.branding_custom_css),
                  "look": {"brand": {k: getattr(brand, k) for k in (
                      "branding_title", "branding_logo", "branding_favicon", "branding_default_flow_background")},
                           "attributes": brand.attributes}}
# What a flow's pages show of it, for every flow.
state["flows"] = {f.slug: {"title": f.title, "layout": f.layout, "background": f.background}
                  for f in Flow.objects.all()}
login = Flow.objects.filter(slug=LOGIN_FLOW).first()
if login:
    bound = list(FlowStageBinding.objects.filter(target=login).select_related("stage"))
    first = min((b.order for b in bound if b.stage.name == MFA_STAGE), default=None)
    logins = [b.order for b in bound if UserLoginStage.objects.filter(pk=b.stage.pk).exists()]
    state["login"].update({
        "mfa_first": first is not None and all(first < order for order in logins),
        "gates": gates(login),
        "shipped": shipped("default/flow-default-authentication-flow.yaml"),
        "flags": {"%d %s" % (b.order, b.stage.name): [b.evaluate_on_plan, b.re_evaluate_policies] for b in bound},
        "identification": [
            {"name": i.name, "passwordless_flow": i.passwordless_flow.slug if i.passwordless_flow else None,
             "show_matched_user": i.show_matched_user, "pretend_user_exists": i.pretend_user_exists,
             "passkey": {"stage": i.webauthn_stage.name,
                         "user_verification": i.webauthn_stage.webauthn_user_verification,
                         "device_classes": sorted(i.webauthn_stage.device_classes)} if i.webauthn_stage else None}
            for i in IdentificationStage.objects.filter(pk__in=[b.stage.pk for b in bound])
            .select_related("webauthn_stage", "passwordless_flow").order_by("name")]})
# Password recovery's flow, and what the sign-in page and the brand link
# for a forgotten password.
flow = Flow.objects.filter(slug="gateway-recovery").first()
state["recovery"] = {"on": bool(flow), "page": page.recovery_flow.slug if page and page.recovery_flow else None,
                     "brand": brand.flow_recovery.slug if brand.flow_recovery else None,
                     "parts": sorted([s.name for s in Stage.objects.filter(name__startswith="gateway-recovery-")]
                                     + [p.name for p in Prompt.objects.filter(name__startswith="gateway-recovery-")])}
if flow:
    bound = list(FlowStageBinding.objects.filter(target=flow).order_by("order").select_related("stage"))
    pks = [b.stage.pk for b in bound]
    email = EmailStage.objects.filter(pk__in=pks).first()
    check = AuthenticatorValidateStage.objects.filter(pk__in=pks).first()
    ident = IdentificationStage.objects.filter(pk__in=pks).first()
    write = UserWriteStage.objects.filter(pk__in=pks).first()
    state["recovery"].update({
        "designation": flow.designation, "authentication": flow.authentication, "title": flow.title,
        "stages": ["%d %s" % (b.order, b.stage.name) for b in bound],
        "email": {k: getattr(email, k) for k in ("use_global_settings", "activate_user_on_success", "token_expiry",
                                                 "recovery_max_attempts", "recovery_cache_timeout", "template",
                                                 "subject")} if email else None,
        "mfa": {"not_configured_action": check.not_configured_action,
                "last_auth_threshold": check.last_auth_threshold,
                "device_classes": sorted(check.device_classes)} if check else None,
        "identification": {"pretend_user_exists": ident.pretend_user_exists,
                           "show_matched_user": ident.show_matched_user} if ident else None,
        "validation_policies": sorted(policy(v) for p in PromptStage.objects.filter(pk__in=pks)
                                      for v in p.validation_policies.all()),
        "creation": write.user_creation_mode if write else None,
        "gates": gates(flow)})
state["passkey_setup"] = {
    s.name: {"friendly_name": s.friendly_name, "user_verification": s.user_verification,
             "resident_key_requirement": s.resident_key_requirement}
    for s in AuthenticatorWebAuthnStage.objects.all()}
state["app_setup"] = {s.name: {"friendly_name": s.friendly_name} for s in AuthenticatorTOTPStage.objects.all()}
rep = ReputationPolicy.objects.filter(name="gateway-sign-in-reputation").first()
state["reputation"] = {"name": rep.name, "check_ip": rep.check_ip, "check_username": rep.check_username,
                       "threshold": rep.threshold} if rep else None
pw = PasswordPolicy.objects.filter(name="default-password-change-password-policy").first()
state["password"] = {"name": pw.name, "hibp": pw.check_have_i_been_pwned,
                     "allowed": pw.hibp_allowed_count} if pw else None
state["alerts"] = {
    r.name: {"name": r.name, "severity": r.severity,
             "group": r.destination_group.name if r.destination_group else None,
             "transports": sorted("%s %s" % (t.name, t.mode) for t in r.transports.all()),
             "actions": sorted(EventMatcherPolicy.objects.filter(pk__in=PolicyBinding.objects.filter(
                 target=r, enabled=True).values_list("policy", flat=True)).values_list("action", flat=True))}
    for r in NotificationRule.objects.filter(name__startswith="gateway-").select_related("destination_group")}
system = SystemSettings.objects.get(pk=True)
state["settings"] = {"impersonation": system.impersonation,
                     "impersonation_require_reason": system.impersonation_require_reason,
                     "avatars": system.avatars,
                     "reputation_lower_limit": system.reputation_lower_limit,
                     "reputation_upper_limit": system.reputation_upper_limit,
                     "footer_links": system.footer_links,
                     "rbac_custom_permissions": EnableCustomPermissions.get(system)}
state["permission_checks"] = sorted(PermissionCheck.objects.values_list("name", flat=True))
state["redirects"] = [(b.target.slug, "%d %s" % (b.order, b.stage.name)) for b in FlowStageBinding.objects.filter(
    stage__in=RedirectStage.objects.values("pk")).select_related("target", "stage")]
print("STATE=" + json.dumps(state))
PY
)"

# The apply, as the worker's own task does it, so each instance records the
# hash it applied and the worker's hourly discovery does not apply it again.
# The hash is Authentik's own, which covers what the file's !Env and !File
# tags read as well, keyed with the secret key (blueprints/v1/hash.py at
# 2026.11.1), so it is made here in the worker, which reads them as its
# discovery does.
APPLY_PY="$(cat <<'PY'
import os
from dataclasses import asdict
from django.db import DatabaseError, transaction
from django.utils.timezone import now
from authentik.blueprints.models import BlueprintInstance, BlueprintInstanceStatus
from authentik.blueprints.v1.hash import blueprint_hash
from authentik.blueprints.v1.importer import Importer
from authentik.events.logs import capture_logs
from authentik.outposts.models import Outpost


class Refused(Exception):
    pass


for path in os.environ["BLUEPRINTS"].split():
    instance = BlueprintInstance.objects.filter(path=path).first() or BlueprintInstance(
        path=path, context={}, enabled=True, managed_models=[], metadata={})
    content = instance.retrieve()
    importer = Importer.from_string(content, instance.context)
    meta = importer.blueprint.metadata
    if meta:
        instance.metadata = asdict(meta)
    if not instance.pk:
        instance.name = meta.name if meta else path
    applied, failed = False, ""
    with capture_logs() as logs:
        try:
            with transaction.atomic():
                if path.endswith("/access.yaml"):
                    for outpost in Outpost.objects.filter(managed="goauthentik.io/outposts/embedded"):
                        outpost.providers.clear()
                applied = importer.apply()
                if not applied:
                    raise Refused()
        except Refused:
            pass
        # The importer catches IntegrityError alone (blueprints/v1/importer.py
        # at 2026.11.1). A deadlock is an OperationalError, and a delete of what
        # an absent entry did not find raised RelatedObjectDoesNotExist
        # (observed at 2026.8.7). Either would otherwise end ak shell with a
        # traceback and leave nothing here to say why, or to retry on.
        except Exception as exc:
            failed = ("%s: %s" % (type(exc).__name__, " ".join(str(exc).split())))[:300]
    if not applied:
        try:
            instance.status = BlueprintInstanceStatus.ERROR
            instance.save()
        except DatabaseError:
            pass
        print("REFUSED=%s" % path)
        if failed:
            print("REASON=%s" % failed)
        for log in logs:
            if log.log_level in ("warning", "error"):
                print("REASON=%s %s" % (log.event, log.attributes.get("error", "")))
        break
    instance.status = BlueprintInstanceStatus.SUCCESSFUL
    instance.last_applied_hash = blueprint_hash(content)
    instance.last_applied = now()
    instance.save()
    print("APPLIED=%s" % path)
PY
)"

# Applied, Authentik's bootstrap blueprint makes a missing akadmin again, and
# the worker applies it whenever an upgrade changes it unless it is disabled.
# Disabled, Authentik's events blueprint still applies it by path whenever an
# upgrade changes that one: the meta entry never asks whether an instance is
# enabled (apply_blueprint.py at 2026.11.1, observed at 2026.8.3). The account
# it makes is what compare() then names.
# A blueprint cannot disable it: an entry for the instance must name its path,
# and the serializer then waits on a worker task the open transaction hides
# (ResultTimeout, observed). One row, outside any apply: inside access.yaml's,
# it cost a first start that apply, which deadlocked against the worker's own
# outpost rebuilds (observed).
DISABLE_PY="$(cat <<'PY'
from authentik.blueprints.models import BlueprintInstance
print("DISABLED=%d" % BlueprintInstance.objects.filter(path="system/bootstrap.yaml", enabled=True).update(enabled=False))
PY
)"

# The settings no blueprint can reach, as declared() gives them in SETTINGS,
# saved as Authentik's own settings page saves them.
SETTINGS_PY="$(cat <<'PY'
import json, os
from authentik.admin.models import SystemSettings
from authentik.rbac.apps import EnableCustomPermissions
system = SystemSettings.objects.get(pk=True)
want = json.loads(os.environ["SETTINGS"])
# One of Authentik's flags, a JSON object: set by its own key, so that every
# other flag stays as it is.
checks = want.pop("rbac_custom_permissions")
changed = sorted(k for k, v in want.items() if getattr(system, k) != v)
for k in changed:
    setattr(system, k, want[k])
if changed:
    system.save(update_fields=changed)
if EnableCustomPermissions.get(system) != checks:
    EnableCustomPermissions.set(checks, system)
    changed.append("rbac_custom_permissions")
print("SETTINGS=%s" % (",".join(changed) or "none"))
PY
)"

declared_py() { BLUEPRINT_DIR="${BLUEPRINT_DIR}" python3 -c "${DECLARED_PY}" "$@"; }

# Writes Authentik's state to $1, and what ak shell said on stderr to $1.err.
# Fails when the worker cannot be asked, which is also what it does while
# Authentik migrates on its first start.
#
# Bounded twice. Against a database that accepts and never answers, ak shell
# waits for ever, and so would the wait below and every make smoke. The outer
# timeout frees this script, the inner one ends ak shell itself, which a
# killed podman exec leaves running in the worker. stdin is /dev/null
# because timeout puts its command outside the terminal's foreground group,
# where a reader of the terminal is stopped by SIGTTIN until killed, so every
# probe would last its whole bound.
# The subshell keeps bash's own report of a killed probe off the terminal.
live_state() {
  ( timeout -k 10 200 podman exec gw-authentik-worker timeout -k 5 180 ak shell -c "${LIVE_PY}" \
      </dev/null 2>"$1.err" | sed -n 's/^STATE=//p' | tail -n1 > "$1" ) 2>/dev/null
  [[ -s "$1" ]]
}

if [[ ${MODE} == expected ]]; then
  declared_py declared
  exit $?
fi

state="$(mktemp)"
trap 'rm -f "${state}" "${state}.err" "${state}.apply" "${state}.apply.err"' EXIT

# What the last failed read ended with: the exception a traceback names, not
# the JSON log lines before it or the caret under Postgres's quoted query.
# $1 is what ak shell wrote to stderr. The last read's, unless named.
unread() {
  local err="${1:-${state}.err}" last
  last="$(grep -E '^[A-Za-z_][A-Za-z0-9_.]*(Error|Exception|Exit)[A-Za-z0-9_]*: ' "${err}" 2>/dev/null | tail -n1)"
  [[ -n "${last}" ]] ||
    last="$(grep -v -e '^[[:space:]]*$' -e '^[[:space:]]*{' -e '^[[:space:]^~]*$' "${err}" 2>/dev/null | tail -n1)"
  echo "${last:-no error was printed}" | cut -c1-240
}

# Each difference on a line of its own, then each account an install leaves
# until its first sign-in led by "account: ", which no blueprint declares.
# Exits 1 for a difference, or 3 for such accounts alone.
if [[ ${MODE} == check ]]; then
  live_state "${state}" || { echo "could not read Authentik: $(unread)"; exit 2; }
  drift="$(declared_py compare "${state}" check)" || { echo "could not compare Authentik with the blueprints"; exit 2; }
  [[ -z "${drift}" ]] && exit 0
  awk -F'\t' '$1 != "account"' <<<"${drift}" | cut -f2-
  awk -F'\t' '$1 == "account" { print "account: " $2 }' <<<"${drift}"
  awk -F'\t' '$1 != "account" { found = 1 } END { exit found ? 1 : 3 }' <<<"${drift}"
  exit $?
fi

# The embedded outpost and the signing key are created as Authentik starts,
# after its migrations, and access.yaml names both. How long that takes is the
# hardware's business: a first start runs some 800 migrations, about two
# minutes on a desktop and several times that on a Pi 4. So this waits while
# Authentik's containers run and it makes progress, says how far it has got,
# and stops at the first sign it will not arrive: a container gone, exited or
# restarting over and over, or nothing moving for STALL_TIMEOUT seconds.
# READY_TIMEOUT only bounds the whole.
AUTHENTIK_SERVICES=(authentik-postgres authentik-server authentik-worker)

# "<status> <restarts>" of a service's container, or "absent". systemd
# restarts a unit whose container exits, each time a container of its own,
# so the restarts are its unit's, and a container gone while its unit is
# activating again is restarting, as Docker said of one.
container_state() {
  local status restarts
  restarts="$(systemctl show -p NRestarts --value "gw-$1.service" 2>/dev/null)"
  status="$(pm inspect -f '{{.State.Status}}' "gw-$1" 2>/dev/null)"
  if [[ -z "${status}" ]]; then
    case "$(systemctl is-active "gw-$1.service" 2>/dev/null)" in
      activating|reloading) status=restarting ;;
      *) status=absent ;;
    esac
  fi
  echo "${status} ${restarts:-0}"
}

# Migrations applied so far. Empty until Postgres answers and the table exists.
migrations() {
  ( timeout -k 10 30 podman exec -e PGCONNECT_TIMEOUT=10 gw-authentik-postgres \
      psql -U authentik -d authentik -tAc 'select count(*) from django_migrations' </dev/null |
      tr -d '[:space:]' ) 2>/dev/null
}

# Says why, with what each named service last logged, and stops. Authentik
# logs JSON, read here as "level: event" with repeats counted. Its lines at
# error level, and the plain ones a traceback or a refused command prints, say
# more than the latest few. Failing those, the latest few.
LOG_PY="$(cat <<'PY'
import json, sys
lines = []
for raw in sys.stdin.read().splitlines():
    try:
        d = json.loads(raw)
        level, text = str(d.get("level", "")), "%s: %s" % (d.get("level", "?"), d.get("event", raw))
    except ValueError:
        level, text = "plain", raw
    if not text.strip():
        continue
    if lines and lines[-1][1] == text:
        lines[-1][2] += 1
    else:
        lines.append([level, text, 1])
telling = [l for l in lines if l[0] in ("error", "critical", "plain")]
for level, text, n in (telling or lines)[-6:]:
    print(text if n == 1 else "%s (x%d)" % (text, n))
PY
)"
minutes() { local n=$(( ($1 + 59) / 60 )); (( n == 1 )) && echo "1 minute" || echo "${n} minutes"; }

gave_up() {
  local svc
  echo "    Authentik will not finish starting: $1" >&2
  for svc in "${@:2}"; do
    echo "    from the log of ${svc}:" >&2
    pm logs --tail 300 "gw-${svc}" 2>&1 | python3 -c "${LOG_PY}" | sed 's/^/      /' >&2
  done
  exit 1
}

declare -A restarted
for svc in "${AUTHENTIK_SERVICES[@]}"; do
  read -r _ count <<<"$(container_state "${svc}")"
  restarted[${svc}]="${count:-0}"
done
# Wall-clock time, not a count of sleeps: asking Authentik takes seconds
# of its own on a Pi.
began=${SECONDS}
moved=${SECONDS}
said=$(( SECONDS - 60 ))
seen=""
reported=""
until live_state "${state}" && grep -q '"ready": true' "${state}"; do
  for svc in "${AUTHENTIK_SERVICES[@]}"; do
    read -r status count <<<"$(container_state "${svc}")"
    case "${status}" in
      absent) gave_up "${svc} has no container: make up starts it" ;;
      created) gave_up "${svc} was created and never started: make up starts it" ;;
      exited|dead) gave_up "${svc} has stopped" "${svc}" ;;
    esac
    if (( count - ${restarted[${svc}]} >= 2 )); then
      gave_up "${svc} has restarted $(( count - ${restarted[${svc}]} )) times while starting" "${svc}"
    fi
  done
  applied="$(migrations)"
  now="${applied}|$(cat "${state}" 2>/dev/null)"
  if [[ "${now}" != "${seen}" ]]; then
    seen="${now}"
    moved=${SECONDS}
  fi
  waited=$(( SECONDS - began ))
  if (( SECONDS - said >= 60 )); then
    if [[ -z "${applied}" ]]; then
      echo "    waiting for Authentik to start ($(( waited / 60 ))m): its database is not answering yet"
    elif [[ ! -s "${state}" && "${applied}" != "${reported:-}" ]]; then
      echo "    waiting for Authentik to start ($(( waited / 60 ))m): ${applied} migrations applied"
    elif [[ ! -s "${state}" ]]; then
      echo "    waiting for Authentik to start ($(( waited / 60 ))m): ${applied} migrations applied, and reading it says: $(unread)"
    else
      echo "    waiting for Authentik to start ($(( waited / 60 ))m): migrated, making its embedded outpost and signing key"
    fi
    said=${SECONDS}
    reported="${applied}"
  fi
  if (( SECONDS - moved >= STALL_TIMEOUT )); then
    gave_up "nothing has moved for $(minutes "${STALL_TIMEOUT}"), with ${applied:-no} migrations applied. Reading it: $(unread)" \
      authentik-server authentik-worker
  fi
  if (( waited >= READY_TIMEOUT )); then
    gave_up "it is still not ready after $(minutes "${READY_TIMEOUT}")" authentik-server authentik-worker
  fi
  sleep 10
done

# A first start queues every blueprint at once. After that the worker's watcher
# applies a blueprint as soon as its file changes, and looks over them all
# again when one is made anew, as git and tar make them. Applying over either
# would race it, and comparing before it ends would miss what it undoes:
# require-mfa.yaml applies upstream's sign-in flow again, which puts back the
# heading look.yaml gives it (observed in the sandbox, docs/records.md, under
# From empty, and upgraded in place). So each task is waited for until it ends,
# running as well as queued, but not forever, since a queued apply the worker
# lost waits for the next hourly discovery. Only the last quarter hour's tasks
# count, so one a crashed worker left half done holds nothing up.
pending() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "${state}" "$1"; }
settling=${SECONDS}
left=""
while (( ($(pending unapplied) > 0 || $(pending applying) > 0) && SECONDS - settling < SETTLE_TIMEOUT )); do
  if [[ "$(pending unapplied) $(pending applying)" != "${left}" ]]; then
    left="$(pending unapplied) $(pending applying)"
    if (( $(pending unapplied) > 0 )); then
      echo "    waiting for the worker's own first pass over the blueprints ($(pending unapplied) left)"
    else
      echo "    waiting for the worker to finish applying what changed on disk ($(pending applying) left)"
    fi
  fi
  sleep 10
  live_state "${state}" || { echo "    could not read Authentik while waiting for the worker: $(unread)" >&2; exit 1; }
done
if (( $(pending unapplied) > 0 || $(pending applying) > 0 )); then
  echo "    the worker is still applying after $(minutes "${SETTLE_TIMEOUT}"), so this compares while it works:" \
    "make reload again once it is done" >&2
fi

drift="$(declared_py compare "${state}")" || { echo "    could not compare Authentik with the blueprints" >&2; exit 1; }
# No blueprint declares these, so they are said apart from the blueprints, and
# make smoke fails until they are put right.
unsecured="$(declared_py unsecured "${state}")" || unsecured=""
if [[ -n "${unsecured}" ]]; then
  sed 's/^/    note: /' <<<"${unsecured}"
fi
if [[ -n "${drift}" ]]; then
  echo "    Authentik differs from the blueprints:"
  cut -f2- <<<"${drift}" | sed 's/^/      /'
elif [[ ${MODE} != force ]]; then
  echo "    Authentik already matches the blueprints"
  exit 0
fi

# require-mfa.yaml applies upstream's sign-in flow again, enrollment.yaml
# applies require-mfa.yaml and sources.yaml applies both, so each puts back the
# heading look.yaml gives that flow. recovery.yaml makes a flow afresh, which
# has no reef until look.yaml gives it one. Each takes look.yaml with it, which
# BLUEPRINTS applies after all four.
paths=()
heading=0
for bp in "${BLUEPRINTS[@]}"; do
  if [[ ${MODE} == force ]] || grep -qx "${bp}" < <(cut -f1 <<<"${drift}") ||
       [[ ${bp} == look.yaml && ${heading} -eq 1 ]]; then
    paths+=("custom/${bp}")
    case "${bp}" in require-mfa.yaml | enrollment.yaml | sources.yaml | recovery.yaml) heading=1 ;; esac
  fi
done
disable=0
if [[ ${MODE} == force ]] || grep -qx bootstrap < <(cut -f1 <<<"${drift}"); then
  disable=1
fi
settings=0
if [[ ${MODE} == force ]] || grep -qx settings < <(cut -f1 <<<"${drift}"); then
  settings=1
fi
if [[ ${#paths[@]} -eq 0 && ${disable} -eq 0 && ${settings} -eq 0 ]]; then
  echo "    no blueprint changes that. It is put right in Authentik, as said above" >&2
  exit 1
fi
if [[ ${disable} -eq 1 ]]; then
  disabled="$( ( timeout -k 10 200 podman exec gw-authentik-worker timeout -k 5 180 ak shell -c "${DISABLE_PY}" \
                   </dev/null 2>"${state}.err" | sed -n 's/^DISABLED=//p' | tail -n1 ) 2>/dev/null )"
  if [[ -z "${disabled}" ]]; then
    echo "    could not disable Authentik's bootstrap blueprint: $(unread)" >&2
    exit 1
  fi
  [[ "${disabled}" == 0 ]] || echo "      disabled Authentik's bootstrap blueprint"
fi
if [[ ${settings} -eq 1 ]]; then
  if ! want="$(declared_py settings)"; then
    echo "    could not read the settings Authentik should have" >&2
    exit 1
  fi
  set_now="$( ( timeout -k 10 200 podman exec -e SETTINGS="${want}" gw-authentik-worker timeout -k 5 180 \
                  ak shell -c "${SETTINGS_PY}" </dev/null 2>"${state}.err" | sed -n 's/^SETTINGS=//p' | tail -n1 ) \
              2>/dev/null )"
  if [[ -z "${set_now}" ]]; then
    echo "    could not change Authentik's settings: $(unread)" >&2
    exit 1
  fi
  [[ "${set_now}" == none ]] || echo "      set Authentik's ${set_now//,/, }"
fi

# Refused means rolled back whole. A deadlock with a task the worker happened
# to be running is the one refusal worth another attempt.
# On a Pi an apply takes minutes, so it runs aside and is said to be running
# each minute. On stderr, since the result is read from stdout. Bounded twice,
# as live_state is, and generously: a Postgres that stops answering half way
# would otherwise hold the step for ever, saying it is still applying.
apply() {
  local out="${state}.apply" began=${SECONDS} said=${SECONDS} bound=$(( APPLY_TIMEOUT + 30 )) pid
  ( timeout -k 10 "${bound}" podman exec -e BLUEPRINTS="${paths[*]}" gw-authentik-worker \
      timeout -k 5 "${APPLY_TIMEOUT}" ak shell -c "${APPLY_PY}" </dev/null 2>"${out}.err" |
      grep -E '^(APPLIED|REFUSED|REASON)=' > "${out}" ) 2>/dev/null &
  pid=$!
  while kill -0 "${pid}" 2>/dev/null; do
    sleep 2
    if (( SECONDS - said >= 60 )); then
      echo "    still applying ($(( (SECONDS - began) / 60 ))m)" >&2
      said=${SECONDS}
    fi
  done
  wait "${pid}"
  cat "${out}"
  if ! grep -qE '^(APPLIED|REFUSED)=' "${out}"; then
    if (( SECONDS - began >= APPLY_TIMEOUT )); then
      echo "FAILED=it was stopped after $(minutes "${APPLY_TIMEOUT}") (APPLY_TIMEOUT); $(unread "${out}.err")"
    else
      echo "FAILED=$(unread "${out}.err")"
    fi
  fi
}
result=""
if [[ ${#paths[@]} -gt 0 ]]; then
  echo "    applying ${paths[*]#custom/}"
  result="$(apply)"
fi
# After a first start the worker spends minutes rebuilding outpost
# permissions its own pass queued, and an apply at once deadlocked twice in a
# row against them (observed), so a retry waits for them first.
for attempt in 2 3; do
  grep -q '^REFUSED=' <<<"${result}" && grep -qi 'deadlock' <<<"${result}" || break
  echo "    a worker task held the same rows. Applying again in a minute (attempt ${attempt} of 3)"
  sleep 60
  result="$(apply)"
done
sed -n 's/^APPLIED=custom\//      applied /p' <<<"${result}"
if grep -q '^REFUSED=' <<<"${result}"; then
  echo "    Authentik refused $(sed -n 's/^REFUSED=custom\///p' <<<"${result}"), and kept what it had:" >&2
  sed -n 's/^REASON=/      /p' <<<"${result}" >&2
  exit 1
fi
if grep -q '^FAILED=' <<<"${result}"; then
  echo "    the apply did not finish, and Authentik kept what it had: $(sed -n 's/^FAILED=//p' <<<"${result}")" >&2
  exit 1
fi

live_state "${state}" || { echo "    could not read Authentik back after the change: $(unread)" >&2; exit 1; }
drift="$(declared_py compare "${state}")" ||
  { echo "    could not compare Authentik with the blueprints after the change" >&2; exit 1; }
if [[ -n "${drift}" ]]; then
  echo "    changed, and Authentik still differs:" >&2
  cut -f2- <<<"${drift}" | sed 's/^/      /' >&2
  exit 1
fi
echo "    Authentik matches the blueprints"
