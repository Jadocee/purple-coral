#!/usr/bin/env bash
# Restores CONFIG_ROOT from a backup.sh archive, or proves one would restore.
#
#   --drill [ARCHIVE]   non-destructive: unpack the newest archive (or the one
#                       named) into a scratch directory, check every checksum,
#                       open every database, and hold the archive to what its
#                       own record says it must hold. Run weekly by
#                       apps-drill.timer.
#   ARCHIVE             stop the stack, move CONFIG_ROOT aside, unpack the
#                       archive in its place, and start the stack again.
#
# An untested backup is a belief: the drill is what turns the nightly archive
# into evidence, and it runs unattended because it touches nothing live.
# shellcheck disable=SC2154  # archive, scratch and aside are set by ../tools/archive-vm.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/archive-vm.sh
source "${STACK_TOOLS}/archive-vm.sh"

restore_begin "$@"

# The checksums vouch only for what MANIFEST lists, and an archive cut down
# before it was summed would list less. backup.sh writes each of these every
# time, whatever runs: .env in one form or the other, and SearXNG's settings,
# as SearXNG always runs.
for f in config.tar PROFILES OWNERS static/searxng/settings.yml; do
  [[ -f "${scratch}/${f}" ]] || { echo "FAIL ${archive} holds no ${f}, which backup.sh writes into every archive" >&2; exit 1; }
done
[[ -f "${scratch}/env.age" || -f "${scratch}/env.names" ]] ||
  { echo "FAIL ${archive} holds .env in neither form, env.age or env.names" >&2; exit 1; }

"${SQLITE[@]}" check --least 0 "${scratch}/sqlite"

# media/ fails an archive with no database at all. Here one is
# whole without any while no optional profile is on. What stands in for that
# check is the archive's own record of the profiles it was made with: each
# database lib.sh's APPS_DATABASES ties to one of them must be among those
# just opened.
archived="$(sed -n 's/^COMPOSE_PROFILES=//p' "${scratch}/PROFILES")"
for row in "${APPS_DATABASES[@]}"; do
  profile="${row%%|*}" db="${row#*|}"
  if COMPOSE_PROFILES="${archived}" profile_on "${profile}" && [[ ! -f "${scratch}/sqlite/${db}" ]]; then
    echo "FAIL ${archive} was made with the ${profile} profile on, and holds no sqlite/${db}" >&2
    exit 1
  fi
done
echo "profiles when archived: ${archived:-none}, and every database they need is there"

# The restore below gives every file to PUID:PGID, which is right only while
# every file belonged to that account: one that did not is something a
# container writes as another, or a copy made by hand as root, and the
# restore would change its owner without a word. OWNERS names the account
# and each tree's owner, and config.tar records every file's, so both are
# held to the account, and a stranger fails the drill by name.
python3 -I - "${scratch}/OWNERS" "${scratch}/config.tar" <<'OWNERS'
import sys, tarfile
lines = open(sys.argv[1]).read().splitlines()
account = lines[0].split()[1] if lines and lines[0].startswith("account ") else None
if account is None:
    sys.exit("FAIL OWNERS names no account")
others = [line for line in lines[1:] if line.split(" ", 1)[0] != account]
for line in others:
    owner, mode, path = line.split(" ", 2)
    print(f"FAIL {path} belonged to {owner}, not the stack's account {account}: restore.sh would give it to"
          " PUID:PGID", file=sys.stderr)
strangers, count = [], 0
with tarfile.open(sys.argv[2]) as archive:
    for member in archive:
        count += 1
        if f"{member.uid}:{member.gid}" != account:
            strangers.append(f"{member.name} ({member.uid}:{member.gid})")
for name in strangers[:10]:
    print(f"FAIL config.tar holds {name}, not the stack's account {account}'s: restore.sh would give it to"
          " PUID:PGID", file=sys.stderr)
if len(strangers) > 10:
    print(f"FAIL and {len(strangers) - 10} more files of other owners in config.tar", file=sys.stderr)
if others or strangers:
    sys.exit(1)
print(f"owners: every tree, and all {count} entries in config.tar, belonged to {account}")
OWNERS
restore_proven

# ------------------------------------------------------------------ restore
omada=0
[[ ",${archived}," != *,omada,* ]] || omada=1
(( omada == 0 )) || {
  echo "The Omada controller starts empty, at its wizard: the archive holds the backups it writes itself,"
  echo "not its database. Restore the newest of them there (docs/03-services.md)."
}
restore_confirm
cd "${ROOT}"
"${ROOT}/../tools/stack.sh" "${ROOT}" down
restore_aside "${PUID}:${PGID}"
tar -C "${CONFIG_ROOT}" -xf "${scratch}/config.tar"
"${SQLITE[@]}" place "${scratch}/sqlite" "${CONFIG_ROOT}"
# Every container with state runs as this account (stacks/extras.yaml), and
# the drill above has held the archive to it. The snapshots were written by
# root, and PUID may have changed since.
chown -R "${PUID}:${PGID}" "${CONFIG_ROOT}"
rm -f "${STACK_RESTORE:?}"
./scripts/host-prep.sh >/dev/null
echo "Previous tree kept at ${aside}."

# The settings are the checkout's, which git holds. The archive has what ran
# when it was made. One that differs is left beside its file as .bak, which
# git ignores, rather than written over a file git tracks.
while IFS= read -r -d '' f; do
  rel="${f#"${scratch}/static/"}"
  dest="${ROOT}/config/static/${rel}"
  if ! cmp -s "${f}" "${dest}"; then
    install -D -m 0644 -o "$(stat -c %u "${ROOT}")" -g "$(stat -c %g "${ROOT}")" "${f}" "${dest}.bak"
    echo "note: config/static/${rel} differs from the archive's. Its copy is config/static/${rel}.bak"
  fi
done < <(find "${scratch}/static" -type f -print0)

restore_up
(( omada == 0 )) || {
  echo "Before the previous tree goes: finish the Omada controller's wizard and restore the newest file in"
  echo "${CONFIG_ROOT}/omada/data/autobackup there (docs/03-services.md)."
}
exit "${up}"
