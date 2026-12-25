# shellcheck shell=bash disable=SC2034  # fail, nl, work and scratch are the caller's
# The checks the VMs' scripts/validate.sh have in common, and how each check
# reports. Sourced by validate.sh once it has sourced its lib.sh, never
# executed, with the caller's own argument: --install, which make setup and
# make reload pass, prints no check that passes. A directory's validate.sh
# keeps the checks of its own stacks, and the model its firewall is walked
# against. What a check prints:
#
#   pass, bad, note LINE     a verdict. bad makes the run fail (fail=1)
#   indented TEXT            TEXT below a verdict, six spaces in
#   report NAME OUTPUT       each line of a check's output to its kind, OK,
#                            FAIL or NOTE. A line of no kind is an error it
#                            met, and no line at all a check that did not
#                            finish: each fails
#   python_check NAME ARG... <<'PY'
#                            runs the Python on its input, with STACK_TOOLS set
#                            to import tools/ from, and reports what it prints
#
# The checks, in the order a validate.sh makes them:
#
#   env_checks               .env is there, its owner's alone, plain KEY=value
#                            and each key set once. Loads it, and makes work,
#                            a directory of the run's own
#   values_check <<'PY'      runs the Python with what lib.sh's firewall_values
#                            prints in FIREWALL_VALUES (envcheck.py's Values)
#   render_checks TREE...    each tree renders with this .env, into
#                            ${work}/real, and with every profile on, into
#                            ${work}/all, and uses only what render.sh knows
#   nft_parses FILE...       sets scratch, how to run nft in an empty network
#                            namespace, and fails unless every FILE parsed
#   nft_listing TABLE FILE NAME
#                            TABLE as nft reads FILE, in ${work}/NAME.json, and
#                            the whole ruleset without it and with it, in
#                            ${work}/NAME-before.json and NAME-after.json. Each
#                            is empty when nft could not load FILE
#   proxmox_check <<'PY'     runs the Python with what make proxmox-firewall
#                            prints in PVEFW (pvewalk.py walks it)
#   stacks_check             the stacks resolve with this .env, use no variable
#                            it lacks, and render to units
#   resolves NAME WHERE [ARG...]
#                            the stacks with every profile on, and quadlet.py's
#                            ARGs, in ${work}/NAME.json, empty when they do not
#   invariants_hold FUNCTION HELD FIRST WHERE SECOND WHERE
#                            FUNCTION prints what is wrong with the model it is
#                            given, for ${work}/FIRST.json and SECOND's
#   scripts_check FILE...    each script parses, and ShellCheck finds nothing.
#                            FILEs are the scripts outside scripts/
#   timezone_check           TZ is a zone systemd reads
#   run_by_something         each script but render.sh, which lib.sh runs, is
#                            run by setup.sh, by a unit schedule.sh installs or
#                            by a make target
#   validate_end             the closing line and the exit code

fail=0
INSTALL=0
[[ "${1:-}" == --install ]] && INSTALL=1
nl=$'\n'

pass() { ((INSTALL)) || printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }
indented() { printf '%s\n' "$1" | sed 's/^/      /'; }

report() {
  local name="$1" out="$2" line
  [[ -n "${out}" ]] || { bad "${name} printed nothing, so it was NOT checked"; return; }
  while IFS= read -r line; do
    case "${line}" in
      "OK "*) pass "${line#OK }" ;;
      "FAIL "*) bad "${line#FAIL }" ;;
      "NOTE "*) note "${line#NOTE }" ;;
      "") ;;
      *) bad "${name}: ${line}" ;;
    esac
  done <<<"${out}"
}

python_check() {
  local name="$1" out
  shift
  out="$(STACK_TOOLS="${STACK_TOOLS}" python3 -I -B - "$@")" ||
    out+="${nl}FAIL ${name} stopped on the error above, so nothing after it was checked"
  report "${name}" "${out}"
}

# Every secret here is in .env. The env step makes it 600, but a restore
# decrypted with a redirect, or a copy, leaves it at the umask: readable by
# every local account until the env step runs again.
env_checks() {
  local mode lines
  [[ -f .env ]] || { bad ".env is missing: cp .env.example .env, then fill it in"; exit 1; }
  load_env "${ROOT}/.env"
  command -v python3 >/dev/null || { bad "python3 is required for the checks below"; exit 1; }
  work="$(mktemp -d)"
  trap 'rm -rf "${work:?}"' EXIT
  mode="$(stat -L -c %a .env 2>/dev/null)"
  if [[ -z "${mode}" ]]; then
    bad "could not read the mode of .env"
  elif (( 8#${mode} & 8#077 )); then
    bad ".env is mode ${mode}, so other local accounts can read every secret in it: chmod 600 .env"
  else
    pass ".env is readable by its owner alone (mode ${mode})"
  fi
  if ! lines="$(STACK_TOOLS="${STACK_TOOLS}" python3 -I -B - .env <<'LINES'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from envcheck import lines
print("\n".join(lines(sys.argv[1])))
LINES
  )"; then
    bad "the check of .env's lines stopped on the error above, so they were NOT checked"
  elif [[ -z "${lines}" ]]; then
    pass ".env is plain KEY=value throughout, so the stacks and the scripts read the same values"
  else
    bad ".env has lines the stacks and the scripts read differently: write each as KEY=value, unquoted:"
    indented "${lines}"
  fi
}

values_check() {
  local fw
  fw="$(firewall_values)" ||
    fw="firewall_values in scripts/lib.sh did not run: the values the firewall is rendered from were NOT checked"
  FIREWALL_VALUES="${fw}" python_check "the values check"
}

# Every tree renders with the real values, and once more with every profile
# on, so a template error on a path that is off today cannot wait until the
# day it is switched on. A value only a profile that is off needs is rightly
# empty, so in the second render each empty variable the templates name is a
# stand-in. The first has failed any that a profile that is on needs. Each
# runs under set -e, as firewall.sh renders: bash ignores that inside an if,
# and a render that stops the firewall step would pass here.
#
# RENDER_PROFILES stands for COMPOSE_PROFILES in the first render, where a
# caller sets it. A directory with no KNOWN_PROFILES has no second.
render_checks() {
  local out rc drift
  out="$(set -e; COMPOSE_PROFILES="${RENDER_PROFILES-${COMPOSE_PROFILES:-}}" render_trees "${ROOT}" "${work}/real" "$@" 2>&1)"
  rc=$?
  if (( rc == 0 )); then
    pass "every template renders with this .env"
  else
    bad "a template does not render with this .env:"
    printf '%s\n' "${out}" | grep ERROR | sed 's/^/      /'
  fi
  if [[ -n "${KNOWN_PROFILES:-}" ]]; then
    out="$(
      set -e
      export COMPOSE_PROFILES="${KNOWN_PROFILES// /,}"
      while read -r v; do
        [[ -n "${!v:-}" ]] || export "${v}=stand-in"
      done < <(grep -rhoE '\$\{[A-Za-z_][A-Za-z0-9_]*\}' config/templates | tr -d '${}' | sort -u)
      render_trees "${ROOT}" "${work}/all" "$@" 2>&1
    )"
    rc=$?
    if (( rc == 0 )); then
      pass "every template renders with every profile on"
    else
      bad "a template fails with every profile on:"
      printf '%s\n' "${out}" | grep ERROR | sed 's/^/      /'
    fi
  fi
  # A template may only use what render.sh substitutes.
  if ! drift="$(python3 -I - scripts/render.sh <<'DRIFT'
import glob, re, sys
known = set(re.search(r"VARS='([^']*)'", open(sys.argv[1]).read()).group(1).split())
for tmpl in sorted(glob.glob("config/templates/**/*.tmpl", recursive=True)):
    for v in sorted(set(re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", open(tmpl).read())) - known):
        print(f"{tmpl} uses ${{{v}}}, which is not in VARS in scripts/render.sh")
DRIFT
  )"; then
    bad "the check of the templates' variables stopped on the error above, so they were NOT checked"
  elif [[ -n "${drift}" ]]; then
    bad "template variables have drifted:"
    indented "${drift}"
  else
    pass "every template variable is in render.sh's VARS"
  fi
}

# nft -c needs a netlink socket even to parse. An unprivileged user namespace
# is enough on Debian 13. Otherwise root, or passwordless sudo. Each checks
# in an empty network namespace, as nft_listing loads the file: checked
# against this host's own ruleset, a file deleting a table only the host
# holds would parse, then fail to load there, and go unwalked with a note.
nft_parses() {
  local file out rc
  scratch=()
  for file in "$@"; do
    [[ -f "${file}" ]] || { bad "the firewall did not render: its syntax was NOT checked"; return 1; }
  done
  if ! command -v nft >/dev/null; then
    note "nft is not installed here: the firewall's syntax was NOT checked"
    return 1
  fi
  if [[ $EUID -eq 0 ]]; then
    scratch=(unshare --net)
  elif unshare -rn true 2>/dev/null; then
    scratch=(unshare -rn)
  elif sudo -n true 2>/dev/null; then
    scratch=(sudo -n unshare --net)
  else
    note "the firewall's syntax was NOT checked: nft -c needs root, a user namespace or sudo"
    return 1
  fi
  # shellcheck disable=SC2016  # the namespace's own shell expands this
  out="$("${scratch[@]}" sh -c 'for f in "$@"; do nft -c -f "$f" || exit 1; done' sh "$@" 2>&1)"
  rc=$?
  if (( rc )); then
    bad "the firewall does not parse:"
    indented "${out}"
    return 1
  elif (( $# > 1 )); then
    pass "both tables parse (nft -c): the VM's and the one inside the account's namespace"
  else
    pass "the firewall parses (nft -c)"
  fi
}

# As nft reads it: the order of its chains' rules, and the addresses they
# name, 172.27.1.53/32, 2887450933 and 0xac1b0135 each 172.27.1.53 to it.
# Loaded beside a stand-in for a table of another's, netavark's on the VM and
# in the account's namespace, so the walk can hold the file to its own table
# (nftwalk.py's held_alone).
nft_listing() {
  local table="$1" file="$2" name="$3"
  printf 'table inet netavark {\n  chain forward {\n    type filter hook forward priority filter; policy accept;\n    counter\n  }\n}\n' \
    > "${work}/other.nft"
  # shellcheck disable=SC2016  # the namespace's own shell expands this
  "${scratch[@]}" sh -c 'nft -f "$2" && nft -j list ruleset > "$3" && nft -f "$1" &&
    nft -j list ruleset > "$4" && nft -j list table inet "$5"' sh "${file}" "${work}/other.nft" \
    "${work}/${name}-before.json" "${work}/${name}-after.json" "${table}" > "${work}/${name}.json" 2>/dev/null ||
    : > "${work}/${name}.json"
}

proxmox_check() {
  local text
  if text="$(proxmox_firewall 2>&1)"; then
    PVEFW="${text}" python_check "the walk of Proxmox's firewall"
  else
    bad "Proxmox's firewall for this VM did not render: ${text}"
    cat >/dev/null
  fi
}

# compose.yaml as tools/quadlet.py reads it, as Compose did, which is what the
# units are rendered from.
model() { python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" "$@"; }

stacks_check() {
  local out unset_vars units
  if out="$(model -q 2>&1)"; then
    pass "the stacks resolve with this .env"
    # A ${VAR} with no ':?' that .env does not set is an empty string, said
    # once in a warning, as Compose said it: a misspelt name becomes a blank
    # value.
    unset_vars="$(sed -nE 's/.*The \\?"([A-Za-z_][A-Za-z0-9_]*)\\?" variable is not set.*/\1/p' <<<"${out}" | sort -u)"
    [[ -z "${unset_vars}" ]] ||
      bad "the stack uses variables .env does not set, which are filled with nothing: $(paste -sd' ' <<<"${unset_vars}")"
  else
    bad "the stacks do not resolve:"
    indented "${out}"
  fi
  units="$(stack_check_units)"
  case "${units}" in
    "OK "*) pass "${units#OK }" ;;
    "NOTE "*) note "${units#NOTE }" ;;
    *) bad "${units#FAIL }" ;;
  esac
}

# Every profile is '*', not KNOWN_PROFILES: a service under a profile lib.sh
# does not know would otherwise drop out of every check of the model. A
# directory's invariants hold KNOWN_PROFILES to the profiles its services
# carry.
resolves() {
  local name="$1" where="$2"
  shift 2
  if COMPOSE_PROFILES='*' model "$@" --format json > "${work}/${name}.json" 2>"${work}/${name}.err"; then
    pass "the stack resolves with every profile ${where}"
  else
    bad "the stack does not resolve with every profile ${where}:"
    sed 's/^/      /' "${work}/${name}.err"
    : > "${work}/${name}.json"
  fi
}

invariants_hold() {
  local check="$1" held="$2" i
  local -a models=("$3" "$5") where=("$4" "$6") found=()
  if [[ ! -s "${work}/$3.json" && ! -s "${work}/$5.json" ]]; then
    bad "the resolved model is empty: the invariants were NOT checked"
    return
  fi
  for i in 0 1; do
    found[i]="it did not resolve, so nothing in it was checked"
    [[ -s "${work}/${models[i]}.json" ]] || continue
    found[i]="$("${check}" "${work}/${models[i]}.json")" ||
      found[i]+="${found[i]:+${nl}}the check stopped on the error above, so nothing after it was checked"
  done
  if [[ -z "${found[0]}${found[1]}" ]]; then
    pass "invariants hold: ${held}"
  elif [[ "${found[0]}" == "${found[1]}" ]]; then
    bad "invariants broken:"
    indented "${found[0]}"
  else
    for i in 0 1; do
      [[ -z "${found[i]}" ]] || { bad "invariants broken with ${where[i]}:"; indented "${found[i]}"; }
    done
  fi
}

scripts_check() {
  local f out
  for f in scripts/*.sh "$@"; do
    if [[ "$(head -n 1 "${f}")" == '#!/bin/sh' ]]; then
      sh -n "${f}" || bad "${f} does not parse as POSIX sh"
    else
      bash -n "${f}" || bad "${f} does not parse"
    fi
  done
  for f in scripts/*.py; do
    [[ -e "${f}" ]] || continue
    python3 -I -c 'import sys; compile(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1], "exec")' "${f}" ||
      bad "${f} does not parse"
  done
  if ! command -v shellcheck >/dev/null; then
    note "shellcheck is not installed: the scripts were only parsed"
  # One process a script, as many at once as there are processors: run as one,
  # ShellCheck was this check's slowest part, and so takes half the time or less.
  elif out="$(printf '%s\0' scripts/*.sh "$@" | xargs -0 -P "$(nproc)" -n 1 shellcheck -x -S warning 2>&1)"; then
    pass "shellcheck finds nothing at warning level"
  else
    bad "shellcheck:"
    indented "${out}"
  fi
}

# Every timer schedule.sh writes names TZ's zone, and systemd refuses one
# whose zone it cannot read, so systemd's own parser judges TZ.
timezone_check() {
  [[ -n "${TZ:-}" ]] || return 0
  if ! command -v systemd-analyze >/dev/null; then
    note "TZ NOT checked as a zone: systemd-analyze is not installed here"
  elif systemd-analyze calendar "daily ${TZ}" >/dev/null 2>&1; then
    pass "TZ=${TZ} is a zone systemd reads, which every timer here names"
  else
    bad "TZ=${TZ} is not a zone systemd reads, and every timer schedule.sh writes names it: pick one from timedatectl list-timezones"
  fi
}

# A script nobody runs is worse than none. Each is read from a line that runs
# rather than from a comment.
run_by_something() {
  local f base orphans=0
  for f in scripts/*.sh; do
    base="${f##*/}"
    [[ "${base}" == render.sh ]] && continue
    grep -qE "^[[:space:]]*[^#[:space:]].*scripts/${base//./\\.}" scripts/setup.sh scripts/schedule.sh && continue
    grep -qE $'^\t'".*scripts/${base//./\\.}" Makefile && continue
    bad "${base} is neither a setup.sh step, a unit schedule.sh installs nor a make target"
    orphans=1
  done
  (( orphans )) || pass "every script is a setup.sh step, a scheduled unit or a make target"
}

validate_end() {
  if (( fail )); then
    echo "Validation failed."
  else
    echo "All checks passed."
  fi
  exit "${fail}"
}
