# shellcheck shell=bash disable=SC2034  # read by the scripts that source this
# What keepalived's own log says of the configuration it runs. Sourced, never
# executed, by each Pi's failover-setup.sh and smoke.sh and the standby's
# standby-watch.sh. keepalived carries on without what it cannot use, active and
# healthy to anything that asks no more, so only its log tells.
#
#   KA_DROPPED       matches a line written when it drops a script, a file or an
#                    address, or runs a script it should not. Any of them means
#                    an instance that tracks less than its configuration says
#   KA_REFUSED       matches the line its parent writes when a reload would
#                    change one of seven settings only a restart can. It then
#                    signals no child, so the VRRP process runs on with what it
#                    had, whatever the file now says (keepalived 2.3.3
#                    keepalived/core/main.c:784-827 and :937-938)
#   keepalived_log   puts what the running process has logged into ka_log, empty
#                    where the journal has rotated or cannot be read, and what it
#                    has logged since it last read its configuration into
#                    ka_loaded. ka_reloaded is 1 where that was a reload, or 0

KA_DROPPED='Disabling track script|track script .* not found|SECURITY VIOLATION|Unsafe permissions'
KA_DROPPED+='|Unable to set default user|Unable to set uid|not executable for uid|Cannot find script'
KA_DROPPED+='|Permissions failure for script|Unable to access script| - removing'
KA_REFUSED='Cannot change .* at a reload'

# A line from before the last restart is of a configuration no longer loaded. So
# is one from before the last reload, which make failover does and which keeps
# the invocation: a complaint since fixed would otherwise be found until a
# restart. The VRRP child logs a bare "Reloading" and then reads the whole
# configuration again (keepalived/vrrp/vrrp_daemon.c:824). The parent's own
# "Reloading ..." is no boundary, as a reload it refuses reaches no child, and
# no template starts a checker or BFD child, whose reloads log the same word.
# The state is kept across a reload, so it is read from ka_log. The lines are
# kept by index: appending each to one string is quadratic under mawk, Debian's
# awk, and took two minutes over 100,000 lines where this takes a fifth of a
# second.
keepalived_log() {
  local inv
  ka_log="" ka_reloaded=0
  inv="$(systemctl show -p InvocationID --value keepalived 2>/dev/null)"
  [[ -z "${inv}" ]] ||
    ka_log="$(journalctl -q -o cat --no-pager "_SYSTEMD_INVOCATION_ID=${inv}" 2>/dev/null)"
  ka_loaded="${ka_log}"
  grep -qx Reloading <<<"${ka_log}" || return 0
  ka_reloaded=1
  ka_loaded="$(awk '$0 == "Reloading" { n = 0 } { kept[++n] = $0 }
    END { for (i = 1; i <= n; i++) print kept[i] }' <<<"${ka_log}")"
}
