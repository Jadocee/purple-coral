# 8. Failure modes worth knowing

Each row is a symptom as the operator first sees it, its likely cause and
the fix. A failure mode found is added as a row. Section numbers are
AGENTS.md's: §4 is who owns each AdGuard setting and §5 docs/decisions.md.
The gateway's [docs/failure-modes.md](../../gateway/docs/failure-modes.md)
covers what the two hosts share, such as packages and SSH.

## Install and packages

| Symptom | Cause | Fix |
|---|---|---|
| `make smoke` fails a package, or setup's packages step stops | A release other than Debian 13 (trixie), a package installed past its pin by hand, a version no source offers, Docker's engine installed, Raspberry Pi's keyring older than 2025.1+rpt1, whose key apt refuses as bound by SHA-1, or packages dpkg left half done by an upgrade that stopped | Follow the step's message. `make packages` runs the step alone, and installs the keyring itself (../gateway/docs/failure-modes.md). A host on another release, or with Docker's engine, is installed again from a clean image: Raspberry Pi OS Lite (64-bit), not a Legacy image |
| `make smoke` says the memory cgroup is enabled but "reboot pending" | `host-prep.sh` edited `cmdline.txt`, and the 300 MB limit is not enforced until the reboot | Reboot, then `./scripts/setup.sh --from firewall` |
| `firewall-setup.sh` refuses: "Another host already answers at STANDBY_LAN_IP" | A device the router's client list names by that MAC holds the address | Move that device, or set `STANDBY_LAN_IP` to a free address and reserve it on the router, then `make firewall` |
| `firewall-setup.sh` refuses: "This terminal reached the standby at …" | The login reached this host at an address the switch removes, outside tmux or screen | `tmux new -s fw`, then `make firewall` in it, or run it from the console. When the terminal freezes, `ssh` to `STANDBY_LAN_IP` from `ADMIN_SUBNET` and `tmux attach` |
| `firewall-setup.sh` reverts: `LAN_IF` "did not take static" within 20 seconds | Another `.network` file for `LAN_IF` wins (netplan's among them), or the link is down | Remove the other file or bring the link up, then run `make firewall` |
| `make up`, `restart` or `update` refuse: "table inet standby is not loaded, or could not be checked" | The firewall is not loaded, or `nft` could not run as root | `make firewall`, or `sudo -v` and again. `FORCE=1` opens the wizard to the LAN on a fresh volume |
| `adguard-setup.sh` says the wizard "closed before this script completed it" | Something else claimed AdGuard first: the firewall was not loaded | `make down`, remove both `sb_adguard_*` volumes, `sudo ./scripts/host-prep.sh`, `make firewall`, then `./scripts/setup.sh --from stack` |
| AdGuard logs `found unexpected permissions` for `/opt/adguardhome/work` at every start | The volume was made, or first mounted, without `nocopy`, so it took the image's 0755 | `sudo ./scripts/host-prep.sh` sets 0700 again (§5) |
| An ad hoc `sudo podman run` has no network | By design: nothing is forwarded for `podman0` | Use `--network host`, or troubleshoot from the gateway |

## AdGuard and Unbound

| Symptom | Cause | Fix |
|---|---|---|
| `sb-adguardhome` will not start: it cannot bind `DNS_VIP`, and `STANDBY_LAN_IP:53` goes down with it | `net.ipv4.ip_nonlocal_bind` is not 1, so Podman cannot bind `DNS_VIP` while the Pi holds it | `sudo ./scripts/host-prep.sh`. `validate.sh` notes a 0 until the host step has run, and fails it after |
| `adguard-setup.sh` says it `could not add` a blocklist, or `make smoke` that AdGuard does not hold one | GitHub or the WAN did not answer AdGuard. The setup went on, and everything else is in place | `make adguard`. Where the Pi has synced since, its next sync refuses over the new list until `make standby-sync FORCE=1` there |
| `sb-adguardhome` restarts (often during a list refresh) and `journalctl -k` shows an OOM kill | AdGuard reached its 300 MB limit, usually in a filter rebuild. The rules grew past the budget, `GOGC` was removed, the Pi's mirrored cache size was raised or a sync write made a concurrent rebuild | `make smoke` prints the count and reports a restart at once. Trim `filters.tsv`, restore `GOGC` (§5) or lower the cache size on the Pi |
| `journalctl -k` shows an OOM kill of a process other than AdGuard | The memory controller is not active until the reboot `host-prep.sh` asks for, so Podman discards AdGuard's limit and the kernel picks the victim | Reboot, which `make smoke` asks for. keepalived's `OOMScoreAdjust=-900` makes it the kernel's last choice meanwhile |
| Clients get public addresses for internal names while this host serves | The `*.${DOMAIN}` rewrite is missing or off here, or filtering is off, which turns rewrites off too | Fix it on the Pi, which owns all three. `make smoke` here names which |
| A change made in this AdGuard's UI has gone | The gateway's sync overwrote it: the setting is the Pi's (§4) | Make it on the Pi |
| Lookups are slow for the first minute after a takeover | Expected: this Unbound's cache is cold | None |
| Nothing resolves after a long power cut, and the clock probe fails | No real-time clock: DNSSEC fails against the stale time until NTP catches up | Wait for NTP, by address. `timedatectl` says when it has |
| An appliance on the IoT network stops resolving while this host holds `DNS_VIP` | `IOT_SUBNET` is empty here, or not the gateway's value | Set it as the gateway's `.env` has it, then `make validate` and `make firewall` |
| A work device stops resolving while this host holds `DNS_VIP` | `WORK_SUBNET` is empty here, or not the gateway's value | Set it as the gateway's `.env` has it, then `make validate` and `make firewall` |
| Every published port stops answering after a firewall change | Something flushed the whole ruleset, netavark's table with it | `sudo podman network reload --all`. Never `nft flush ruleset` |

## The sync from the Pi

| Symptom | Cause | Fix |
|---|---|---|
| The gateway's sync refuses, printing `diff` lines | A section it reads back (§4) was edited here, or the standby was only partly reset. A `blocklists:` line means this host's own lists changed | Make the edit on the Pi, or run `make standby-sync FORCE=1` there to discard it or to record new lists |
| The sync fails with `CERTIFICATE_VERIFY_FAILED` or `x509: certificate signed by unknown authority` | `adguard-setup.sh` made a new certificate, and the Pi still pins the old one | Copy `tls/adguard.crt` to the Pi. `make smoke` here says whether the file and AdGuard agree |
| The sync fails with `certificate has expired` | Nobody renewed it in the 30 days both smoke tests failed | `make adguard` here, then copy `tls/adguard.crt` to the Pi |
| `adguard-setup.sh` says `https://STANDBY_LAN_IP:3443/control/status does not answer` | AdGuard bound HTTPS on another port while reporting 3443, or never restarted it (§5) | `make restart` while the gateway holds `DNS_VIP`, then `make adguard` |
| `make smoke` says AdGuard's TLS settings are not `adguard-setup.sh`'s, or AdGuard redirects plain HTTP | Someone changed them in the UI, `force_https` among them | `make adguard` puts them back, with the same certificate |
| The sync fails with 401, then cannot log in for 15 minutes | `STANDBY_ADGUARD_*` in the gateway's `.env` differ from `ADGUARD_*` here, and AdGuard blocks a source after five failed logins | Make them agree, then wait out the block |
| The sync fails on `Versions do not match` | A pin's move is half done | Finish it on the Pi |

## keepalived and the watch

| Symptom | Cause | Fix |
|---|---|---|
| This host holds `DNS_VIP` while its own AdGuard is dead | keepalived dropped a track script: `keepalived_script` is missing, or `dns-health.sh` is missing or not executable by it. Its journal says `Disabling track script` | Fix the cause, then `make failover`, which installs the probe root-owned at 0755 and reloads keepalived |
| `make smoke` notes keepalived's start-up lines have rotated out of the journal | Expected on a long run as BACKUP: the journal rotated them away | `make failover` logs the script checks again, and `make smoke` then reads them |
| `make failover`, `make smoke` or the watch says keepalived refused a reload | A change in `global_defs` to one of the seven settings only a restart takes. keepalived runs on with the file it read before | `sudo systemctl restart keepalived`, then `make failover` |
| `failover-setup.sh` refuses: the firewall "does not admit VRRP from the gateway" | `table inet standby` is not loaded or predates the VRRP rule, or a rule above it drops VRRP | `make firewall`. `make validate` names a rule in the way |
| The watch reports "split-brain CONFIRMED" | VRRP is not arriving one way: a firewall lacks the other's accept, the TTL is not 255, or a switch or the router's ARP defence drops it | `tcpdump -ni <LAN_IF> vrrp` on both |
| The watch says the Pi's AdGuard answers but its Unbound does not | A correct takeover: the Pi's Unbound failed and it yielded | Repair Unbound on the Pi, which then takes `DNS_VIP` back |
| The watch says this host holds `DNS_VIP` while the Pi answers, "split-brain not confirmed" | The Pi's clock probe fails, it was handed over or VRRP is not reaching it. Without iputils' `arping` here, a real split-brain reads this way too (§5) | `make failover-status` on the Pi says which |
| `DNS_VIP` vanishes for a second when networkd restarts, or after `nmcli` on `LAN_IF` | `KeepConfiguration=static` is missing, or NetworkManager still manages `LAN_IF` | `make firewall` writes both again |
| `make down`, `restart`, `update`, `purge` or `reinstall` refuse: this host holds `DNS_VIP`, or they cannot tell | This host is the LAN's only resolver, or `DNS_VIP` in `.env` is not a dotted quad | Bring the Pi back first (`make status`), or `FORCE=1`. `make validate` names a bad value |
| The USB adapter drops out and the standby flaps | Under-voltage | A better supply. `make smoke` reads `vcgencmd get_throttled` |

## Alerts and access

| Symptom | Cause | Fix |
|---|---|---|
| The Pi was off and no takeover alert came | `ALERT_URL` is unset, the router or WAN was down too, or `ALERT_URL` is behind the Pi's Traefik | Use a service outside the house. `make validate` refuses one inside it, and `make smoke` names an alert that was not delivered |
| The heartbeat check pages, and nothing else came | This host is off or has lost its power or link, or the WAN is down. A `/fail` names AdGuard, Unbound, the clock or keepalived | Bring it back. A failing `standby-heartbeat.service` with a 404 means a deleted check or a mistyped `HEARTBEAT_URL` |
| The heartbeat step fails, or says healthchecks.io did not answer | A read-only, revoked or mistyped `HEALTHCHECKS_API_KEY`, the plan's check limit, or no route out. `.env` is as it was in each | The step names which. A read-write key from the project's Settings, API Keys, or room for a check, then `./scripts/setup.sh --from heartbeat`, which also installs the timer |
| SSH to the standby is refused from a machine that reaches the Pi | It is outside `ADMIN_SUBNET` | Jump through the Pi (`ssh -J`) to `STANDBY_LAN_IP`, never `DNS_VIP` |
| SSH refuses the login, or says `no matching key exchange method found` | The estate's SSH policy: an old client, a short RSA key or an account in neither `sudo` nor `ssh-users` | The gateway's docs/failure-modes.md has each |
