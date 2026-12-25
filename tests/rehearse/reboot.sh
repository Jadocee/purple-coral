#!/usr/bin/env bash
# reboot.sh VM: in the box, the stack's units stopped and the data disk taken
# off and put back, which empties the caches of every file on it, then the
# account's manager started, which starts every unit at once as a boot does.
# Says how long each unit took to be active and to be healthy, and which
# passed its start limit.
set -uo pipefail
vm="${1:?apps or personal}"
home="/var/lib/selfhost-${vm}/podman"
as() { (cd / && runuser -u "${vm}" -- env HOME="${home}" XDG_RUNTIME_DIR=/run/user/2000 "$@"); }
units="$(cd /etc/containers/systemd/users/2000 && ls -- *.container | sed 's/\.container$//')"
# The timers first, as a job of theirs would start the manager again. The next
# boot's come back at the end.
timers="$(cd /etc/systemd/system && ls -- "${vm}"-*.timer)"
# shellcheck disable=SC2086  # one unit a word
systemctl stop ${timers}
for _ in {1..60}; do
  [[ -n "$(systemctl list-units --no-legend --plain --state=activating "${vm}-*.service")" ]] || break
  sleep 5
done
systemctl stop user@2000.service user-runtime-dir@2000.service
sync -f "${home}"
# By hand, as a box has no udev to show systemd the disk's label.
umount "${home}/.local/share/containers/storage/overlay" 2>/dev/null
! mountpoint -q "${home}" || umount "${home}" || { fuser -vm "${home}"; exit 1; }
echo "$(date -u +%T) ${home} is off, so its files' caches are gone"
mount "$(blkid -L podman)" "${home}" -o noatime || exit 1
t0="$(date +%s.%N)"
systemctl start user@2000.service || exit 1
echo "$(date -u +%T) the account's manager runs, $(python3 -I -c 'import sys, time; print("%.1f" % (time.time() - float(sys.argv[1])))' "${t0}") s"
python3 -I - "${t0}" "${vm}" ${units} <<'PY'
import subprocess, sys, time
t0, vm, units = float(sys.argv[1]), sys.argv[2], sys.argv[3:]
base = ["runuser", "-u", vm, "--", "env", "XDG_RUNTIME_DIR=/run/user/2000", "HOME=/var/lib/selfhost-%s/podman" % vm]


def out(*args):
    return subprocess.run(base + list(args), cwd="/", capture_output=True, text=True).stdout


seen, healthy, last = {}, {}, 0
while time.time() - t0 < 1500 and len(healthy) < len(units):
    for block in out("systemctl", "--user", "show", "-p", "Id", "-p", "ActiveState", "-p", "SubState", "-p", "NRestarts", "-p", "Result", "-p", "TimeoutStartUSec",
                     *[u + ".service" for u in units]).split("\n\n"):
        p = dict(l.split("=", 1) for l in block.splitlines() if "=" in l)
        u = p.get("Id", "")[:-8]
        if u and p["ActiveState"] == "active" and u not in seen:
            seen[u] = (time.time() - t0, p["NRestarts"], p["SubState"], p["TimeoutStartUSec"])
        if u and p["ActiveState"] == "active" and p["SubState"] == "exited":
            healthy.setdefault(u, time.time() - t0)
    up = [u for u in seen if u not in healthy]
    if up:
        for line in out("podman", "container", "inspect", "-f", "{{.Name}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}", *up).splitlines():
            name, state = line.split()
            if state in ("healthy", "none"):
                healthy.setdefault(name, time.time() - t0)
    time.sleep(2)
for u in sorted(units, key=lambda u: seen.get(u, (9999,))[0]):
    s = seen.get(u)
    print("  %-28s %s" % (u, "active after %5.1f s, healthy after %s, %s restarts, start limit %s" % (
        s[0], "%5.1f s" % healthy[u] if u in healthy else "never", s[1], s[3]) if s else "never active"))
print("all %d %s after %.0f s" % (len(units), "up" if len(healthy) == len(units) else "NOT up", time.time() - t0))
sys.exit(len(healthy) != len(units))
PY
rc=$?
as journalctl --user --since "@${t0%.*}" --no-pager -o cat 2>/dev/null | grep -E 'timed out|Failed with|Scheduled restart' | sort | uniq -c
journalctl --since "@${t0%.*}" --no-pager -o cat _UID=2000 2>/dev/null | grep -E 'timed out|Failed with|Scheduled restart' | sort | uniq -c
# shellcheck disable=SC2086  # one unit a word
systemctl start ${timers}
exit "${rc}"
