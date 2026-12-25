#!/usr/bin/env bash
# Proves the VM is ready for its next run of Renovate and its next scan of
# the estate's images, from the VM itself. Daily, by renovate-smoke.timer: a
# token that expires, a disk too full for the scan, or a firewall or a timer
# that changed, shows here days before the Monday it would fail on.
#
# As on every VM, each "must not reach" probe is paired with a "must reach"
# control run the same way, so a probe that could reach nothing at all
# cannot pass every negative test and prove nothing, and a check that could
# not run says so and counts as a failure, never as a pass. The probes run
# Renovate's own image, which is pinned and already here, so nothing else
# is pulled to test with.
set -uo pipefail
# Bash goes on from a child that takes Ctrl-C and exits by itself, as podman
# exec does, and would read it as a failed check.
trap 'exit 130' INT

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"
cd "${ROOT}" || exit 1
# Every request below means to arrive directly: a proxy in the caller's
# environment (the Pi's Squid, say, set for apt) would answer in their
# place, and Renovate's container uses none.
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY

# 1.1.1.1 answers HTTPS and DNS to anyone, which makes it the control for
# HTTPS and the canary for every other port. GitHub's API is what Renovate
# asks first. Overridable only to test this script against stand-ins.
INTERNET="${SMOKE_INTERNET:-1.1.1.1}"
GITHUB_API="${SMOKE_GITHUB_API:-https://api.github.com}"

fail=0
pass() { printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }
host_connect() { timeout 6 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null; echo $?; }

# --- Podman ------------------------------------------------------------------
# Renovate's Podman is the account renovate's, in a session that lingers so
# that it is there at boot: rootless, with the settings the host step gives
# it, and Renovate's image among its own.
podman_ok=1
home="$(getent passwd "${STACK_ACCOUNT}" | cut -d: -f6)"
if [[ -z "${home}" ]]; then
  bad "there is no account ${STACK_ACCOUNT}, which Renovate runs as: setup's host step makes it"
  podman_ok=0
elif [[ "$(loginctl show-user "${STACK_ACCOUNT}" -p Linger --value 2>/dev/null)" != yes ]]; then
  bad "${STACK_ACCOUNT}'s session does not linger, so its Podman is not there at boot: setup's host step keeps it"
  podman_ok=0
elif [[ "$(pm info --format '{{.Host.Security.Rootless}}' 2>/dev/null)" != true ]]; then
  bad "Podman does not answer as ${STACK_ACCOUNT}, rootless, so nothing below that runs a container was checked"
  podman_ok=0
else
  pass "Podman answers as ${STACK_ACCOUNT}, rootless, in a session that lingers"
  if cmp -s <(stack_containers_conf) "${home}/.config/containers/containers.conf"; then
    pass "${STACK_ACCOUNT}'s Podman resolves through DNS_SERVERS and logs to the journal, as the host step writes it"
  else
    bad "${home}/.config/containers/containers.conf differs from what the host step writes: setup's host step, or make reload"
  fi
fi

podman_up="${podman_ok}"
image="$(COMPOSE_PROFILES=job python3 "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --images 2>/dev/null | head -n1)"
if [[ -z "${image}" ]]; then
  bad "compose.yaml names no image that could be resolved, so Renovate cannot run (make validate says why)"
  podman_ok=0
elif (( podman_ok )) && ! pm image exists "${image}" 2>/dev/null; then
  bad "Renovate's image ${image} is not pulled here: setup's pull step, or make reload"
  podman_ok=0
elif (( podman_ok )); then
  pass "Renovate's image is here as compose.yaml pins it"
fi
trivy_image="$(COMPOSE_PROFILES=scan python3 "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --images 2>/dev/null | head -n1)"
if [[ -z "${trivy_image}" ]]; then
  bad "compose.yaml names no image for Trivy that could be resolved, so no scan can run (make validate says why)"
elif (( podman_up )) && ! pm image exists "${trivy_image}" 2>/dev/null; then
  bad "Trivy's image ${trivy_image} is not pulled here: setup's pull step, or make reload"
elif (( podman_up )); then
  pass "Trivy's image is here as compose.yaml pins it"
fi

# --- the VM's firewall ----------------------------------------------------------
if ./scripts/firewall.sh --check >/dev/null 2>&1; then
  pass "table inet renovate is loaded as .env renders it, and loads at boot"
else
  bad "table inet renovate differs from what .env renders, or does not load at boot: make firewall-check says how"
fi

# What Renovate's container reaches through pasta, whose every connection is
# the account's own, as the output chain allows it: the resolvers' 53, then
# HTTPS to public addresses, and nothing at home and no other port. The
# controls first: without them, a probe that could reach nothing would pass
# every refusal below.
probe() {
  pm run --rm --cap-drop ALL --security-opt no-new-privileges --network pasta \
    --entrypoint bash "${image}" -c "$1" 2>/dev/null | tail -n1
}
first_resolver="${DNS_SERVERS%%,*}"
if (( podman_ok )); then
  rc="$(probe 'getent hosts api.github.com >/dev/null; echo $?')"
  if [[ "${rc}" == 0 ]]; then
    pass "Renovate's container resolves api.github.com through DNS_SERVERS"
  else
    bad "Renovate's container cannot resolve api.github.com (${rc:-it did not start}): check DNS_SERVERS and the resolvers"
  fi
  rc="$(probe "timeout 6 bash -c \"exec 3<>/dev/tcp/${INTERNET}/443\"; echo \$?")"
  if [[ "${rc}" == 0 ]]; then
    pass "Renovate's container reaches HTTPS on the internet, the control for the refusals below"
    for target in "${INTERNET} 53 a port other than 443 on the internet" \
                  "${PI_LAN_IP} 443 the Pi, which is home" \
                  "${first_resolver} 443 a resolver on any port but 53"; do
      read -r addr port what <<<"${target}"
      rc="$(probe "timeout 6 bash -c \"exec 3<>/dev/tcp/${addr}/${port}\"; echo \$?")"
      case "${rc}" in
        0) bad "Renovate's container reached ${addr}:${port}, ${what}: the output chain no longer refuses it" ;;
        '') bad "the probe for ${addr}:${port} did not run, so it was NOT checked" ;;
        *) pass "Renovate's container is refused ${addr}:${port}, ${what}" ;;
      esac
    done
  else
    bad "Renovate's container cannot reach ${INTERNET}:443 (${rc:-it did not start}), so the refusals were NOT checked and the next run would fail"
  fi
fi

# --- Proxmox's firewall around the VM ------------------------------------------
# Nothing on this VM filters what the host itself sends, so from here only
# Proxmox's file refuses the Pi's 80, which Traefik answers, while its 443
# stays open: the other VMs' canary and control (docs/01-proxmox.md, section
# 5).
if [[ "$(host_connect "${PI_LAN_IP}" 443)" == 0 ]]; then
  if [[ "$(host_connect "${PI_LAN_IP}" 80)" == 0 ]]; then
    bad "this VM reached the Pi's 80, which Proxmox's firewall refuses it: make proxmox-firewall, then write the file (docs/01-proxmox.md, section 5)"
  else
    pass "Proxmox's firewall refuses this VM the Pi's 80 and passes its 443"
  fi
else
  bad "this VM cannot reach the Pi's 443, the control for Proxmox's firewall, so the canary was NOT checked"
fi

# --- the token -------------------------------------------------------------------
# GitHub is asked as Renovate would ask it: the token in a header on curl's
# standard input, never on its command line, where every local account could
# read it. A token GitHub gives an expiry carries it in a header of each
# answer.
if [[ -z "${RENOVATE_TOKEN:-}" ]]; then
  bad "RENOVATE_TOKEN is empty in .env, so the next run fails at once (docs/02-install.md, section 2)"
elif [[ ! "${RENOVATE_TOKEN}" =~ ${RENOVATE_TOKEN_FORM} ]]; then
  bad "RENOVATE_TOKEN is not a GitHub token as GitHub writes one"
else
  headers="$(mktemp)"
  body="$(printf 'header = "Authorization: Bearer %s"\n' "${RENOVATE_TOKEN}" |
    curl -K - -sS -m 20 -D "${headers}" -H 'Accept: application/vnd.github+json' \
      -H 'X-GitHub-Api-Version: 2022-11-28' "${GITHUB_API}/repos/${RENOVATE_REPOSITORY}" 2>/dev/null)"
  code="$(awk 'toupper($1) ~ /^HTTP\// {c=$2} END {print c}' "${headers}")"
  expires="$(tr -d '\r' <"${headers}" | sed -n 's/^[Gg]ithub-[Aa]uthentication-[Tt]oken-[Ee]xpiration: *//p' | tail -n1)"
  rm -f "${headers}"
  case "${code}" in
    200)
      push="$(python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("permissions", {}).get("push"))' <<<"${body}" 2>/dev/null)"
      if [[ "${push}" == True ]]; then
        pass "GitHub accepts RENOVATE_TOKEN for ${RENOVATE_REPOSITORY}, and it may push there"
      else
        bad "GitHub accepts RENOVATE_TOKEN but it may not push to ${RENOVATE_REPOSITORY}: give it Contents read and write"
      fi
      ;;
    301)
      # A renamed repository. Each run follows it under its new name
      # (lib.sh), but the old name redirects only until another repository
      # takes it, which the runs would then reach.
      now="$(repository_now "${GITHUB_API}")"
      bad "GitHub has renamed ${RENOVATE_REPOSITORY}${now:+ to ${now}}, which each run follows only while the old name redirects: set RENOVATE_REPOSITORY=${now:-<owner/name>} in .env"
      ;;
    401) bad "GitHub refuses RENOVATE_TOKEN (401): it has expired or been revoked. Make a new one (docs/02-install.md, section 2)" ;;
    403|404) bad "RENOVATE_TOKEN cannot see ${RENOVATE_REPOSITORY} (${code}): it is another account's, or not given this repository" ;;
    '') bad "GitHub did not answer, so RENOVATE_TOKEN was NOT checked" ;;
    *) bad "GitHub answered ${code} for ${RENOVATE_REPOSITORY}, so RENOVATE_TOKEN was NOT checked" ;;
  esac
  if [[ "${code}" == 200 ]]; then
    if [[ -z "${expires}" ]]; then
      note "RENOVATE_TOKEN has no expiry GitHub reports"
    elif left="$(( ( $(date -d "${expires}" +%s) - $(date +%s) ) / 86400 ))" 2>/dev/null; then
      if (( left < 7 )); then
        bad "RENOVATE_TOKEN expires in ${left} days, on ${expires}: make its successor now (docs/02-install.md, section 2)"
      elif (( left < 30 )); then
        note "RENOVATE_TOKEN expires in ${left} days, on ${expires}"
      else
        pass "RENOVATE_TOKEN expires in ${left} days"
      fi
    else
      bad "GitHub gave RENOVATE_TOKEN's expiry as '${expires}', which could not be read"
    fi
  fi
fi

# --- the run --------------------------------------------------------------------
if [[ "$(systemctl is-enabled renovate-run.timer 2>/dev/null)" == enabled &&
      "$(systemctl is-active renovate-run.timer 2>/dev/null)" == active ]]; then
  next="$(systemctl show -p NextElapseUSecRealtime --value renovate-run.timer 2>/dev/null)"
  pass "renovate-run.timer runs Renovate next at ${next:-a time systemd did not give}"
else
  bad "renovate-run.timer is not enabled and running, so Renovate never runs: setup's schedule step installs it"
fi
if [[ "$(systemctl is-enabled renovate-smoke.timer 2>/dev/null)" == enabled ]]; then
  pass "renovate-smoke.timer is enabled"
else
  bad "renovate-smoke.timer is not enabled: setup's schedule step installs it"
fi
stamp=/var/lib/selfhost-renovate/last-success
result="$(systemctl show -p Result --value renovate-run.service 2>/dev/null)"
if [[ "$(systemctl show -p ActiveState --value renovate-run.service 2>/dev/null)" == failed ]]; then
  bad "the last run of Renovate failed (${result}): journalctl -u renovate-run.service says why"
fi
if [[ -f "${stamp}" ]]; then
  age="$(( ($(date +%s) - $(stat -c %Y "${stamp}")) / 86400 ))"
  if (( age > 8 )); then
    bad "Renovate last ran to the end ${age} days ago: a week's run was missed or failed"
  else
    pass "Renovate last ran to the end ${age} days ago"
  fi
else
  note "no run of Renovate has ended well on this VM yet. make run starts one now"
fi

# --- the scan --------------------------------------------------------------------
if [[ "$(systemctl is-enabled renovate-scan.timer 2>/dev/null)" == enabled &&
      "$(systemctl is-active renovate-scan.timer 2>/dev/null)" == active ]]; then
  next="$(systemctl show -p NextElapseUSecRealtime --value renovate-scan.timer 2>/dev/null)"
  pass "renovate-scan.timer scans the estate's images next at ${next:-a time systemd did not give}"
else
  bad "renovate-scan.timer is not enabled and running, so the estate's images are never scanned: setup's schedule step installs it"
fi
scanning="$(systemctl show -p ActiveState --value renovate-scan.service 2>/dev/null)"
if [[ "${scanning}" == failed ]]; then
  bad "the last scan failed ($(systemctl show -p Result --value renovate-scan.service 2>/dev/null)): journalctl -u renovate-scan.service says why"
fi
stamp=/var/lib/selfhost-renovate/scan/last-success
if [[ -f "${stamp}" ]]; then
  age="$(( ($(date +%s) - $(stat -c %Y "${stamp}")) / 86400 ))"
  if (( age > 8 )); then
    bad "the image scan last ran to the end ${age} days ago: a week's scan was missed or failed"
  else
    pass "the image scan last ran to the end ${age} days ago"
  fi
else
  note "no scan of the estate's images has ended well on this VM yet. make scan starts one now"
fi
if seen="$(python3 -I scripts/findings.py summary /var/lib/selfhost-renovate/scan 2>&1)"; then
  note "${seen}"
else
  bad "the last scan's findings could not be read: ${seen}"
fi
# Room for the next scan's databases, unless a scan holds them now.
if [[ "${scanning}" == activating ]]; then
  note "a scan is running, so the room the next one needs was NOT checked"
elif room="$(scan_room)"; then
  pass "the disk has room for the next scan's databases, under HEALTH_DISK_PCT"
else
  bad "${room}"
fi

# --- the gateway's view -----------------------------------------------------------
# What the gateway's dashboard reads: renovate-status holding the gateway's key
# for status.sh alone, the document it prints, and proposals refreshed within
# the six hours renovate-status.timer allows, with an hour's room.
status_keys=/var/lib/renovate-status/.ssh/authorized_keys
if [[ -z "${GATEWAY_STATUS_KEY:-}" ]]; then
  note "GATEWAY_STATUS_KEY is empty, so the gateway's dashboard reads nothing of this VM"
  [[ ! -s "${status_keys}" ]] || bad "renovate-status still holds a key though GATEWAY_STATUS_KEY is empty: setup's host step removes it"
else
  want="restrict,command=\"${ROOT}/scripts/status.sh\" ${GATEWAY_STATUS_KEY}"
  if [[ "$(cat "${status_keys}" 2>/dev/null)" == "${want}" ]]; then
    pass "renovate-status holds the gateway's key alone, bound to scripts/status.sh"
  else
    bad "renovate-status's authorized_keys is not the gateway's key bound to scripts/status.sh: setup's host step writes it"
  fi
  if doc="$(runuser -u renovate-status -- "${ROOT}/scripts/status.sh" 2>&1)" &&
     verdict="$(python3 -I -c 'import datetime, json, sys
d = json.loads(sys.argv[1])
p = d.get("proposals") or {}
if d.get("version") != 1:
    print("FAIL it printed a document of version %r, not 1" % d.get("version")); sys.exit()
if p.get("error"):
    print("FAIL the last refresh of what Renovate proposes failed: %s" % p["error"]); sys.exit()
when = p.get("refreshed")
if not when:
    print("NOTE what Renovate proposes has not been refreshed yet. renovate-status.timer does it within ten minutes of a boot"); sys.exit()
age = datetime.datetime.now(datetime.timezone.utc) - datetime.datetime.fromisoformat(when.replace("Z", "+00:00"))
if age > datetime.timedelta(hours=7):
    print("FAIL what Renovate proposes was last refreshed %d hours ago: renovate-status.timer refreshes it every six" % (age.total_seconds() // 3600)); sys.exit()
print("OK status.sh, as renovate-status, says the last run %s and %d proposals are open, refreshed %d minutes ago"
      % (d["run"]["state"], p.get("open") or 0, age.total_seconds() // 60))' "${doc}" 2>&1)"; then
    case "${verdict}" in
      OK*) pass "${verdict#OK }" ;;
      NOTE*) note "${verdict#NOTE }" ;;
      *) bad "${verdict#FAIL }" ;;
    esac
  else
    bad "status.sh did not print its document as renovate-status: ${doc:0:200}"
  fi
  if [[ "$(systemctl is-enabled renovate-status.timer 2>/dev/null)" != enabled ]]; then
    bad "renovate-status.timer is not enabled, so what Renovate proposes is never refreshed: setup's schedule step installs it"
  fi
fi

# --- the operating system, the packages and the resources -----------------------
tools="$(cd "${ROOT}/.." && pwd)/tools"
# Each prints OK, FAIL and note lines. A line of no kind, or none at all, is
# a check that did not finish, as on every VM.
for check in host-baseline.sh host-packages.sh host-health.sh; do
  if [[ ! -x "${tools}/${check}" ]]; then
    bad "tools/${check} is not checked out beside this directory, so it was NOT checked: git -C ${ROOT}/.. sparse-checkout add tools"
    continue
  fi
  checked=0
  while IFS= read -r line; do
    checked=1
    case "${line}" in
      "OK    "*) pass "${line#OK    }" ;;
      "FAIL  "*) bad "${line#FAIL  }" ;;
      "note  "*) note "${line#note  }" ;;
      *) bad "tools/${check} --check: ${line}" ;;
    esac
  done < <("${tools}/${check}" "${ROOT}" --check 2>&1)
  (( checked )) || bad "tools/${check} --check printed nothing, so it was NOT checked"
done

if (( fail )); then
  echo "Smoke test FAILED."
  exit 1
fi
echo "Smoke test passed."
