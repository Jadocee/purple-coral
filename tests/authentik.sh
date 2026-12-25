#!/usr/bin/env bash
# gateway/scripts/authentik-blueprints.sh --check in a Debian 13 container,
# against a stand-in for Authentik's worker that answers what a case gives it.
# Authentik as the blueprints declare it first, then one thing changed at a
# time: each difference named, with the exit status make smoke reads, from one
# read of the worker and nothing asked of it after. Each case states what it
# expects, and the run exits 1 if any does not hold. Run it when the script's
# comparison or a blueprint it reads changes (the estate's AGENTS.md,
# section 2).
#
#   tests/authentik.sh     needs Podman, or Docker, and Debian's archive over
#                          HTTP
#
# How the script reads a worker is Authentik's own code, which this cannot
# show: gateway/docs/records.md, under Authentik, has the runs against one.
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
[[ "${1:-}" == --inside ]] || in_debian --network host

# --- inside the container, as root -------------------------------------------
G=/opt/selfhost/gateway
STATE=/tmp/state.json
ASKED=/tmp/asked

apt_ready
apt_get "Python and PyYAML" python3 python3-yaml

install -d /opt/selfhost
cp -a /tree/gateway /tree/tools /opt/selfhost/
install -m 600 /tree/tests/fixtures/gateway.env "${G}/.env"
# A provider and recovery's mail on, so that both are compared.
printf '%s\n' GOOGLE_CLIENT_ID=fixture-id GOOGLE_CLIENT_SECRET=fixture-secret \
  EMAIL_SEND_FROM=gateway@mail.fixture.test >/tmp/on.env
overlay_env "${G}/.env" /tmp/on.env

# The worker: a read answers with the case's state, or with nothing where the
# case has none. Anything else asked of it is a change.
cat >/usr/local/bin/podman <<STUB
#!/bin/bash
case "\$*" in
  *'print("STATE='*) echo read >>${ASKED}; [[ ! -s ${STATE} ]] || { echo -n STATE=; cat ${STATE}; } ;;
  *) echo "change \$*" | head -n 1 >>${ASKED} ;;
esac
STUB
chmod 0755 /usr/local/bin/podman

# Authentik once every blueprint has applied and akadmin has enrolled.
cat >/tmp/applied.py <<'PY'
import json, sys
want = json.load(open(sys.argv[1]))
login, look, page, enrol = want["login"], want["look"], want["passkey"], want["enrollment"]
profile = want["oidc"]["Jellyfin"]["profiles"][0]
mfa = {"40 " + want["mfa"]["name"]: ["asks-for-mfa sha256:upstream"]}
have = {
    "ready": True, "unapplied": 0, "applying": 0, "applied": {name: "successful" for name in want["blueprints"]},
    "setup": True, "akadmin": "usable", "bootstrap": {"enabled": False}, "same_name": [],
    "accounts": [{"username": "akadmin", "superuser": True, "groups": ["gateway-admins"], "signs_in": True,
                  "device": True},
                 {"username": "sam", "superuser": False, "groups": ["personal"], "signs_in": True, "device": True}],
    "roles": [], "tokens": [{"identifier": "ends", "username": "sam", "superuser": False, "lasts": False}],
    "groups": want["groups"], "parents": {name: sorted(above) for name, above in want["parents"].items()},
    "inactive": want["kept"], "forward_auth": want["forward_auth"], "outpost": want["outpost"],
    "oidc": want["oidc"], "upstream_profile": profile.replace('"sso-" + ', ""), "federated": want["federated"],
    "enrollment": enrol, "invitable": {name: False for name in enrol["invitable"]},
    "sources": {slug: dict(source, keys=1) for slug, source in want["sources"].items() if source["on"]},
    "source_buttons": sorted(slug for slug, source in want["sources"].items() if source["on"]),
    "source_sign_in": want["source_sign_in"],
    "mfa": want["mfa"], "flows": look["flows"],
    "login": {"brand": "authentik-default", "flow": login["flow"], "css": look["css"],
              "look": {"brand": look["brand"], "attributes": look["attributes"]}, "mfa_first": True, "shipped": mfa,
              "gates": dict(mfa, **login["own_gates"]), "flags": login["own_flags"],
              "identification": [dict(want["identification"], name=page["identification"], passwordless_flow=None,
                                      passkey={k: page[k] for k in ("stage", "user_verification", "device_classes")})]},
    "recovery": dict(want["recovery"], page=want["recovery"]["slug"], brand=want["recovery"]["slug"], gates={}),
    "passkey_setup": {want["passkey_setup"]["name"]: want["passkey_setup"]},
    "app_setup": {want["app_setup"]["name"]: want["app_setup"]},
    "reputation": want["reputation"], "password": want["password"], "alerts": want["alerts"],
    "settings": want["settings"], "permission_checks": [], "redirects": []}
print(json.dumps(have))
PY
"${G}/scripts/authentik-blueprints.sh" --expected >/tmp/expected.json || exit 2
python3 -I /tmp/applied.py /tmp/expected.json >/tmp/applied.json || exit 2

# One case: the state as applied, changed by each Python statement given,
# where s is the state.
check() {
  python3 -I - "$@" >"${STATE}" <<'PY'
import json, sys
s = json.load(open("/tmp/applied.json"))
for change in sys.argv[1:]:
    exec(change)
print(json.dumps(s))
PY
  asked
}
asked() { : >"${ASKED}"; out="$("${G}/scripts/authentik-blueprints.sh" --check 2>&1)"; rc=$?; }
only_read() { [[ "$(cat "${ASKED}")" == read ]]; }
# A case that differs: named, 1 to whoever asked, and nothing changed.
differs() {
  expect "$1" has "${out}" "$2"
  expect "  exit 1" test "${rc}" -eq 1
  expect "  and nothing asked of the worker after it" only_read
}

section "1. Authentik as the blueprints declare it"
check
expect "exit 0" test "${rc}" -eq 0
expect "nothing said" test -z "${out}"
expect "one read and no more" only_read

section "2. a difference an apply would mend"
check 's["mfa"]["not_configured_action"] = "skip"'
differs "the second factor switched off" "the MFA stage says 'skip', not 'configure'"
check 's["source_sign_in"]["stages"].pop(0)'
differs "a provider's sign-in without its second factor" \
  "household-source-authentication's stages is ['100 default-authentication-login'], not"
check 's["source_sign_in"]["gates"] = {}'
differs "a provider's sign-in anyone may open" \
  "household-source-authentication lacks household-source-authentication-if-sso"
check 's["source_sign_in"]["gates"]["10 default-authentication-mfa-validation"] = ["planted sha256:0"]'
differs "a policy on its second factor" "runs only when planted allows it"
check 's["source_sign_in"].update(designation="enrollment", authentication="none")'
differs "a provider's sign-in open to whoever is signed in already" \
  "household-source-authentication's authentication is none, not require_unauthenticated"
expect "  and its designation beside it" has "${out}" \
  "household-source-authentication's designation is enrollment, not authentication"
check 's["source_sign_in"] = None'
differs "a provider's sign-in with no flow" "there is no household-source-authentication flow"
check 's["settings"]["impersonation"] = True'
differs "impersonation switched on" "Authentik lets an administrator act as any other account"
check 's["settings"].update(reputation_lower_limit=-5, reputation_upper_limit=5)'
differs "the limits on a name's score as Authentik ships them" \
  "keeps a name's score on a device between -5 and 5, not -1000 and 0"
check 's["settings"]["footer_links"] = [{"name": "Help", "href": "javascript:alert(1)"}]'
differs "a footer link" 'follows it if its address is one: [{"name": "Help", "href": "javascript:alert(1)"}]'
check 's["settings"]["rbac_custom_permissions"] = True'
differs "permission checks on" "Authentik lets permission checks decide who reaches its API"

section "3. what only a person puts right"
check 's["permission_checks"] = ["planted"]'
differs "a permission check stored" 'Authentik holds the permission check "planted"'
check 's["redirects"] = [["default-authentication-flow", "0 planted"]]'
differs "a redirect stage on the sign-in flow" 'default-authentication-flow runs the redirect stage "0 planted"'
check 's["accounts"][0]["groups"] = []'
differs "a superuser outside gateway-admins" "akadmin can sign in as a superuser and is not in gateway-admins"
# An account named alone: 3, and led by what smoke.sh tells it by.
named() {
  expect "$1" has "${out}" "account: $2"
  expect "  exit 3" test "${rc}" -eq 3
  expect "  and nothing asked of the worker after it" only_read
}
check 's["accounts"][0]["device"] = False'
named "a superuser with no second factor" "akadmin can sign in as a superuser and has no second factor"
check 's["accounts"][1]["device"] = False'
named "one of personal with none" "sam can sign in as a member of personal and has no second factor"
check 's["accounts"][1].update(device=False, signs_in=False)'
expect "but not one with no way to sign in" test -z "${out}"
check 's["roles"] = [["Helpers", ["sam"]]]'
named "a role someone holds" 'the role "Helpers" gives permissions in Authentik to sam'
check 's["tokens"][0].update(username="akadmin", superuser=True)'
named "a superuser's token" "akadmin's token \"ends\" gives a superuser's rights over Authentik, and"
check 's["tokens"][0]["lasts"] = True'
named "a token that never ends" "sam's token \"ends\" never expires, and"
check 's["accounts"][0]["device"] = False' 's["mfa"] = None'
expect "beside a difference, both are named" has "${out}" "account: akadmin can sign in as a superuser"
differs "the difference" "there is no default-authentication-mfa-validation stage"

section "4. a worker that does not answer"
: >"${STATE}"
asked
expect "it says so" has "${out}" "could not read Authentik"
expect "  exit 2" test "${rc}" -eq 2
expect "  and nothing asked of the worker after it" only_read

finish
