#!/usr/bin/env bash
# One invitation to the household: a link that creates an Authentik account in
# the groups it names, works once, and expires.
#
#   make invite [FOR=name] [DAYS=7] [GROUPS=jellyfin-users]
#   ./scripts/invite.sh [--for name] [--days 7] [--groups jellyfin-users,...]
#
# The name only labels the invitation in Authentik's list, under Directory,
# Invitations, which is also where one is revoked. The person chooses their
# own username. Whoever finishes joining with the link first gets the
# account, so send it privately. It opens from the LAN or over WireGuard only,
# like every name in DOMAIN: someone away from home needs a WireGuard peer
# before they can use it.
#
# The groups are jellyfin-users unless named, and an invitation names only a
# group marked gateway_invitable in its attributes, never personal,
# gateway-admins or jellyfin-admins, a group beneath one of them or a
# superuser group (enrollment.yaml). The link is judged by the flow's own
# policy as it is made, and taken back if refused, so a link printed here is
# one the flow takes.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

usage() { sed -n '2,/^[^#]/p' "${ROOT}/scripts/${0##*/}" | sed '$d' | sed 's/^# \?//'; }

label=household
days=7
# Not GROUPS, which bash keeps for itself and will not let a script set.
groups_csv=jellyfin-users
while [[ $# -gt 0 ]]; do
  case "$1" in
    --for) label="${2:?--for needs a name}"; shift ;;
    --days) days="${2:?--days needs a number}"; shift ;;
    --groups) groups_csv="${2:?--groups needs one or more group names, separated by commas}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
  shift
done
# Authentik keeps the label as a slug.
if [[ ! "${label}" =~ ^[A-Za-z0-9_-]{1,40}$ ]]; then
  echo "--for takes up to 40 letters, digits, '-' or '_'" >&2
  exit 1
fi
if [[ ! "${groups_csv}" =~ ^[A-Za-z0-9._-]{1,80}(,[A-Za-z0-9._-]{1,80}){0,9}$ ]]; then
  echo "--groups takes up to ten group names, separated by commas, each of letters, digits, '.', '_' or '-'" >&2
  exit 1
fi
# No leading zero: bash reads 010 as octal, and the Python below as ten.
if [[ ! "${days}" =~ ^[1-9][0-9]?$ ]] || (( days < 1 || days > 30 )); then
  echo "--days takes a whole number from 1 to 30" >&2
  exit 1
fi

INVITE_PY="$(cat <<'PY'
import os
from datetime import timedelta
from django.contrib.auth.models import AnonymousUser
from django.db import transaction
from django.utils.timezone import now
from authentik.core.models import Group, User
from authentik.flows.models import Flow
from authentik.policies.expression.models import ExpressionPolicy
from authentik.policies.types import PolicyRequest
from authentik.stages.invitation.models import Invitation


class Refused(Exception):
    pass


# Why a group would be refused, for the operator. The policy decides, and
# this only names the reason.
def why(name):
    group = Group.objects.filter(name=name).first()
    if group is None:
        return "%s does not exist" % name
    if group.attributes.get("gateway_invitable") is not True:
        return "%s is not marked gateway_invitable" % name
    above = Group.objects.filter(pk=group.pk).with_ancestors()
    if above.filter(is_superuser=True).exists() or \
            above.filter(name__in=["gateway-admins", "jellyfin-admins", "personal"]).exists():
        return "%s is, or sits beneath, personal, gateway-admins, jellyfin-admins or a superuser group" % name
    return None


groups = os.environ["INVITE_GROUPS"].split(",")
flow = Flow.objects.filter(slug="household-enrollment").first()
judge = ExpressionPolicy.objects.filter(name="household-enrollment-invited").first()
creator = (User.objects.filter(username="akadmin", is_active=True).first()
           or User.objects.filter(is_active=True, groups__is_superuser=True).order_by("pk").first())
if not flow or not judge:
    print("INVITE=noflow")
elif not creator:
    print("INVITE=nocreator")
else:
    stamp = now()
    try:
        with transaction.atomic():
            invitation = Invitation.objects.create(
                name="%s-%s" % (os.environ["INVITE_LABEL"].lower(), stamp.strftime("%Y%m%d-%H%M%S")),
                flow=flow, single_use=True, fixed_data={"household_groups": groups}, created_by=creator,
                expires=stamp + timedelta(days=int(os.environ["INVITE_DAYS"])))
            # As the flow judges it when the link is opened: its token in the
            # page's data, nobody signed in.
            request = PolicyRequest(AnonymousUser())
            request.context["prompt_data"] = {"token": str(invitation.pk)}
            result = judge.passes(request)
            if not result.passing:
                reasons = [r for r in map(why, groups) if r] or list(result.messages) or ["no reason given"]
                raise Refused("; ".join(reasons))
    except Refused as refused:
        print("INVITE=refused|%s" % refused)
    except Exception as failed:
        print("INVITE=failed|%s" % failed)
    else:
        print("INVITE=%s|%s|%s" % (invitation.invite_uuid, invitation.name,
                                   invitation.expires.astimezone().strftime("%Y-%m-%d %H:%M %Z")))
PY
)"

# Bounded as authentik-blueprints.sh bounds its reads, and for the same
# reasons: a database that accepts and never answers holds ak shell for ever,
# and timeout puts the command where a read from the terminal stops it.
result="$( ( timeout -k 10 200 podman exec -e INVITE_LABEL="${label}" -e INVITE_DAYS="${days}" \
               -e INVITE_GROUPS="${groups_csv}" gw-authentik-worker \
               timeout -k 5 180 ak shell -c "${INVITE_PY}" </dev/null 2>/dev/null |
             sed -n 's/^INVITE=//p' | tail -n1 ) 2>/dev/null )"
case "${result}" in
  "")
    echo "Could not reach Authentik: gw-authentik-worker is down, or ak shell failed." >&2
    exit 1 ;;
  noflow)
    echo "Authentik has no household-enrollment flow, or not its invitation policy, yet. ./scripts/authentik-blueprints.sh applies them." >&2
    exit 1 ;;
  nocreator)
    echo "Authentik has no active administrator to create the invitation as." >&2
    exit 1 ;;
  refused\|*)
    echo "No invitation made: the household-enrollment flow would refuse one to ${groups_csv//,/, }, as ${result#refused|}. A link names only groups marked gateway_invitable, and never personal, gateway-admins, jellyfin-admins, a group beneath one of them or a superuser group." | fmt -w 80 >&2
    exit 1 ;;
  failed\|*)
    echo "No invitation made: Authentik failed as it judged one (${result#failed|})." >&2
    exit 1 ;;
esac

# Forward auth admits anyone who can sign in wherever a route's application
# is bound to no group, which is what chain-authenticated and chain-household
# mean, and what admits each group the account joins. Read from the
# blueprints, so a route or client added there is named here too.
admitted="$(./scripts/authentik-blueprints.sh --expected 2>/dev/null | python3 -c '
import json, sys
state = json.load(sys.stdin)
fa, oidc = state["forward_auth"], state["oidc"]
host = lambda p: p["external_host"].replace("https://", "")
listed = lambda items: items[0] if len(items) < 2 else ", ".join(items[:-1]) + " and " + items[-1]
print("OPEN=" + " ".join(sorted(host(p) for p in fa.values() if not p["bindings"])))
for group in sys.argv[1].split(","):
    by = sorted(name for name, c in oidc.items() if "group:" + group in c["bindings"])
    by += sorted(host(p) for p in fa.values() if "group:" + group in p["bindings"])
    print("GROUP=%s|%s" % (group, listed(by) if by else ""))
' "${groups_csv}" 2>/dev/null)"
open_routes="$(sed -n 's/^OPEN=//p' <<<"${admitted}")"

# Words joined as a sentence lists them: a, b and c.
listed() {
  local word="$1" out="" i=0
  shift
  for item in "$@"; do
    i=$((i + 1))
    if (( i == 1 )); then out="${item}"
    elif (( i == $# )); then out+=" ${word} ${item}"
    else out+=", ${item}"; fi
  done
  printf '%s' "${out}"
}

joins=()
IFS=',' read -r -a wanted <<<"${groups_csv}"
for group in "${wanted[@]}"; do
  by="$(sed -n "s/^GROUP=${group//./\\.}|//p" <<<"${admitted}")"
  joins+=("${group}${by:+ (which ${by} admit)}")
done

IFS='|' read -r token name expires <<<"${result}"
# The providers sources.yaml applies with this .env, whose buttons the link's
# page shows beside a username and password.
providers=()
[[ -n "${APPLE_SERVICES_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_KEY_ID:-}" &&
   -n "${APPLE_PRIVATE_KEY:-}" ]] && providers+=(Apple)
[[ -n "${GITHUB_CLIENT_ID:-}" && -n "${GITHUB_CLIENT_SECRET:-}" ]] && providers+=(GitHub)
[[ -n "${GOOGLE_CLIENT_ID:-}" && -n "${GOOGLE_CLIENT_SECRET:-}" ]] && providers+=(Google)
cat <<DONE
Invitation ${name}, for one use, until ${expires}:

  https://auth.${DOMAIN}/if/flow/household-enrollment/?itoken=${token}

DONE
printf '%s\n' "The account it makes enrols a passkey or an authenticator app before its first sign-in, and joins $(listed and "${joins[@]}"). Like every account, it passes every route whose application is bound to no group: ${open_routes:-each route on chain-authenticated or chain-household (make validate lists the routers)}. It is never in personal, which the couple's apps admit alone: that is given by hand in Authentik, under Directory, Groups, personal." | fmt -w 80
if [[ ${#providers[@]} -gt 0 ]]; then
  case ${#providers[@]} in
    1) pick=it ;;
    2) pick=either ;;
    *) pick="any of them" ;;
  esac
  printf '\nThe page also offers Sign in with %s, so the person may join with %s in place of a password and sign in with it from then on. The invitation still decides: no %s account admits anyone without one.\n' \
    "$(listed and "${providers[@]}")" "${pick}" "$(listed or "${providers[@]}")" | fmt -w 80
fi
