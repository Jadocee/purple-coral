# 7. Known gaps

The gaps still open on the Pi. Each keeps its number, so a reference such as
"§7.46", or "docs/gaps.md, item 46", reads here. A gap that closes is removed,
and what closed it is described where it now lives: a decision in
docs/decisions.md, a check in the scripts or a run in docs/records.md. The
closed gaps are in this page's history up to commit 6e0eafe. A new gap takes the
next number, 61.

### 2. IPv6 can come back on at the router unseen

IPv6 stays off end to end, by decision (docs/decisions.md). Unbound has
`do-ip6: no` and the bouncer `ipv6.enabled: false`. The firewall writes no IPv6
ruleset and drops all IPv6 from `wg0`, and `make smoke` fails a kernel that
forwards IPv6. Off is a router setting no file here renders, and a firmware
update or an ISP change can turn it on. The Pi cannot see that happen, since it
ignores the router's advertisements and its input chain drops them.
`client-check.sh` fails a client with an IPv6 resolver, but between its runs a
device holds a path nothing here polices. Turning IPv6 on is the project that
decision describes, not a setting, because a policy for IPv4 alone on a host
with both is an open door.

### 4. The copy off the Pi is read back, but decrypted only by hand

`backup-push.sh` encrypts each night's backup to `BACKUP_AGE_RECIPIENT` and
copies it to `BACKUP_OFFBOX_REMOTE` (docs/01-install.md). On the 1st and the
15th, `gateway-offbox-verify.timer` reads the newest copy back, every byte,
against the size and SHA-256 the push recorded. Two things stay open:

- Nothing on the Pi can prove the copy decrypts, as the private key is never
  there. That drill is the operator's, on a machine that holds the key
  (../docs/operator-checklist.md).
- A copy fetched onto a new Pi does not prove where it came from. Encryption by
  age to a public recipient says nothing about who encrypted, and the record of
  what was pushed went with the lost card. After a compromise, restore a
  generation older than it, through the provider's versions. The drill and the
  restore treat every value a backup supplies as data, so a forged one fails
  them rather than running anything.

### 8. AppSec's one runner and Unbound's whole configuration have not been tested

- AppSec runs one routine, as `routines` is unset in `acquis.yaml`
  (`pkg/acquisition/modules/appsec/config.go` at v1.8.1). Whether a DMZ host can
  hold it until the plugin's timeout of 10 seconds passes other requests
  uninspected is unverified. With the body limit of 64 KiB and `lan-only` after
  it, the cost would be a missed ban, not a backend reached. The test needs the
  Pi. From a DMZ host, hold 50 parallel POSTs of 64 KiB to
  `https://auth.${DOMAIN}` and meanwhile send one request carrying a payload a
  virtual patch matches. `cscli alerts list` must then show its `appsec` alert.
  If it does not, set `routines` in `acquis.yaml` and repeat. Then remove the
  ban the test gives the DMZ host, with `cscli decisions delete --ip`.
- Unbound is checked only as far as its own `unbound-checkconf` goes.

### 9. A ban on the `forward` hook is read, not exercised

`make smoke` bans `203.0.113.250` for two minutes. The ban must reach a set in
`table ip crowdsec` within three of the bouncer's pulls, and a rule in its
`input` chain and one in its `forward` chain must drop every packet from that
set. A datagram forged from the address onto loopback must then die on the input
rule, while the same datagram from `203.0.113.251` arrives. The `forward` rule
is read rather than exercised, because from the Pi no packet crosses a wire.
Forward auth through Traefik meets `lan-only` or `admin-only` first when asked
from the Pi, so `client-check.sh` covers it from inside `${ADMIN_SUBNET}`.

### 10. `trusted_admin` covers the whole LAN until it is narrowed on the Pi

`chain-admin` admits `${ADMIN_SUBNET}` alone. By default every device on
`${LAN_SUBNET}` stays inside sshd's and wg-easy's source allowlist. It is always
inside `chain-internal`, `chain-recovery`, the CrowdSec whitelist,
`clientTrustedIPs` and Squid's `allow lan`. `TRUSTED_ADMIN_NARROW=1` narrows
sshd and wg-easy's port 51821 to `${ADMIN_SUBNET}`, through
`scripts/trusted-admin.sh` (docs/decisions.md). It is off by default because
narrowing is the dangerous half: `ct state established,related accept` keeps the
operator's own session through the reload, so `dmz-setup.sh`'s revert after 120
seconds misses a lockout that appears only at the next login.

Turning it on is the operator's. Prove a second way in first, a physical
console, since no WireGuard peer reaches sshd. Then set the switch, apply it
through `dmz-setup.sh` and log in afresh from `${ADMIN_SUBNET}` before typing
`keep`. The gap closes when that has been done on the Pi. `chain-internal`
cannot be narrowed while Seerr and Jellyfin's variant of it serve every LAN
device, nor `chain-recovery` while the recovery property stands
(docs/06-segments.md §2.1).

### 12. Router-side DNS enforcement has not been seen on the ER7206

Whether the ER7206 can hold an outbound ACL on destination ports 53 and 853 in
this mode and firmware, and whether its "DNS Override" exists at all (Omada
Controller v5.15.20 or later, with matching gateway firmware), decides whether
the only point of enforcement exists. Neither has been seen on the device.

Any such rule must exempt both `${PI_LAN_IP}` and `${STANDBY_LAN_IP}` as
sources, since each node's Unbound recurses from its own address. Miss the Pi
and the household loses DNS while the change reads as hardening. Miss the
standby and nothing shows until its first failover serves SERVFAIL to the whole
LAN, as its keepalived probes are local. Only the standby's daily smoke test,
which resolves a public name, would say so first. `${DNS_VIP}` needs no
exemption, as no query to an outside resolver is ever sent from it
(docs/05-router.md §2).

### 29. The IoT network's router half is outside the repository

The Pi and the standby carry their half through `IOT_SUBNET` (docs/09-iot.md).
The segment is declared, confined on the Pi to AdGuard and answered by the
standby while it holds `${DNS_VIP}`. `make inventory` names it, and
`client-check.sh` run from inside it checks it. Two limits stay open:

- Whether this unit's firmware holds the one-way rules statefully, and a rule to
  the WAN scoped by port, is read from TP-Link's FAQs, not seen. docs/09-iot.md
  §10.2 shows the first, and §10.1's `dig @1.1.1.1` the second.
- That the standby's `.env` names the Pi's `IOT_SUBNET` is checked by neither
  host, as neither reads the other's `.env`. The Pi's `make validate` says so.

### 30. The geoblock has not been through a boot on the Pi

On the Pi, the schedule step's first run built Australia's set, 12,477
prefixes, and `make smoke` found it loaded (docs/records.md, under the
geoblock). Still open:

- The restore unit has not run at a boot. It orders after `basic.target`,
  later than `nftables.service`, so at boot every country is admitted until it
  runs. `systemctl status gateway-geo-restore` after the Pi's next reboot shows
  it.
- `geo_input`'s IPv6 drop has met no packet, as the test kernel had no IPv6.
- What the list gets wrong is DB-IP's to correct, and an Australian address
  placed abroad is refused until it is.
- The router's own country filter (docs/03-security.md) has not been examined.

### 31. security.txt reaches no outside reader

It is served where every route here is, to the LAN and the peers, while the
audience of RFC 9116 is outside (docs/decisions.md). Publishing it is the
operator's: copied to a public site of the domain's, or served by Cloudflare at
the public zone's edge. The second needs a proxied hostname that is not
`WG_HOST` and has not been tried (docs/03-security.md). A copy published
elsewhere is not checked by `make smoke`, so its `Expires` is renewed by hand
when this one is.

### 42. Work-issued devices are LAN members

On the household passphrase an employer's laptop holds every grant of
docs/06-segments.md §1. Among them are the login prompts of sshd and wg-easy's
API while item 10's narrowing is off, every port of every DMZ host, `lan-only`,
the CrowdSec whitelist, `clientTrustedIPs` and Squid. Its endpoint agent may
inventory the household for its employer, and the household's AdGuard logs the
employer's lookups.

docs/10-work-devices.md plans a network of their own, VLAN 40, routed by the
ER7206 and closed in both directions. It resolves through AdGuard, unlogged and
with none of the household's lists, refusing SVLive's reports alone, once
`WORK_SUBNET` names it on the Pi and the standby. Four of its nine decisions
are taken: that network, a work SSID on the household's Omada EAP723, the Omada
switch, which holds both docks, and AdGuard for its DNS. Five are open, and the
network is not built. Until the switch's VLANs are set, the docks are on VLAN 1
like every other port.

### 44. Four security findings stay open on the Pi

- **No service on the Pi has a memory limit.** Every service has a PID limit,
  but a limit under a service's peak is an OOM kill of DNS, Authentik, Postgres
  or a transcode. So each waits for its peak to be read on its own host, at its
  busiest, from cgroup v2's `memory.peak`.
- **Uptime Kuma 2.5.13 bundles jsonata 2.2.0 and protobufjs 7.2.6**, which carry
  CVEs of code execution, with node-tar 6.2.1, by its `package-lock.json`.
  jsonata's expressions are the JSON-query monitors', and every monitor here is
  declared by `uptime-kuma.sh` behind `chain-admin`. Since 2.5.12 each
  expression runs in a sandbox of its own. The image built here changes only the
  status page's files. Kuma's next release should carry the fixes.
- **Twelve of the Pi's 17 images lack fixes upstream has not built.** Trivy
  found them on 2026-12-06, each pin its tag's newest build of the newest
  release, Uptime Kuma's and CrowdSec's among them. None lies on a path from
  outside (docs/records.md, the estate audited). Renovate moves each
  fix in as upstream builds it, and the Renovate VM's weekly scan reports each
  fixable finding that appears after its first (renovate/docs/decisions.md,
  "The estate's images are scanned here weekly").
- **A branch that edits the images workflow** to ask for `packages: write` can
  publish under a reference a reviewed change will compute, and every host would
  pull its bytes. Only `main` publishes, and a branch's own `images.sh` cannot,
  but a push runs the workflow file it carries. It needs a token that may push
  workflows, and the edit stays in the branch's history. Closing it is GitHub's
  settings (item 52): give this repository read access alone in each package's
  Actions settings, and publish with a token that only an environment restricted
  to `main` holds. Or have the hosts build every image.

### 46. The Pi has run with no peer, standby, DMZ host or VM

The whole install has run on the Pi twice: under Docker in October 2026, and
under Podman on 2026-12-11, all 19 steps (docs/records.md, the Pi's install
under Podman). The second proved ACME's issuance, Unbound's recursion, the
blocklists' downloads, the PID limits, the firewall kept with the DMZ's VLAN
made, and every service on arm64. It ran before `wg-easy-config.sh` emptied
wg-easy's hooks and `gateway_nat` masqueraded peers, so the hooks were emptied
by hand. Not run on the Pi yet:

- a WireGuard peer's traffic, out through `gateway_nat`
- keepalived's failover with the standby
- a host on the DMZ's VLAN
- a VM behind its routes

For each, the first `make reload` with it set, then `make smoke`, is the proof.

### 49. Passkeys and qui's sign-in have not run in a browser on the Pi

Passkeys ran through Authentik 2026.11.0's flow executor, driven as a browser
drives it with a software authenticator, and in Chromium's virtual authenticator
(docs/records.md, under Passkeys). qui's sign-in ran end to end against
Authentik 2026.8.7 with the test host's addresses (docs/records.md, under qui),
and an OpenID sign-in against 2026.11.0, the run playing the client's part
(docs/records.md, under OpenID). Not run:

- a browser's own passkey prompt, with a real platform authenticator
- a hardware key over USB or NFC, or a phone's passkey across devices
- either sign-in from the LAN, through the Pi's certificate and the outpost

Signing in by a passkey once on the Pi is the proof of the first, and opening
`qbit.<domain>` after it of the second.

### 50. Sign-in by Apple, Google and GitHub has not met the providers

Each ran in a box, against one HTTPS stand-in answering as each provider at its
own host names: all three at Authentik 2026.8.7, and GitHub again at 2026.11.0,
which left Apple's and Google's sources as they were (docs/records.md, under
Apple, Google and GitHub). It covered a join from an invitation's page and the
refusals without an invitation or with a spent one. Each member returned with
the second factor, and each source was switched off and on again. Not run:

- Apple, Google and GitHub themselves, so neither the set-up at each that
  docs/01-install.md gives nor what each really sends back
- the script the sign-in page's Apple button loads from Apple
- a browser posting Apple's answer back to Authentik, which Apple sends as a
  form from its own site: that request carries Authentik's session only as the
  browser's rules for cross-site cookies allow

The first member to join by each provider in a browser on the LAN, then sign in
by it from the sign-in page, is the proof of all three.

### 51. PurpleCoral's look has been seen only in the sandbox's Chromium

It ran in a box at Authentik 2026.11.0, through a test Traefik with the
gateway's own configuration, drawn in Playwright's Chromium (docs/records.md,
under PurpleCoral). Not seen: Firefox, Safari or a phone's own browser, none of
which the sandbox holds. Nor has a screen reader spoken it, so whether each
browser reads the logo by its name is not known either.

One thing stays as Authentik draws it. The sign-in carries three fields named
only by their `autocomplete`, for a password manager to fill, in a form of their
own placed off the page (`IdentificationStage.ts`). Tab from "Log in" reaches
the first, which sends focus back to the name field, so Tab circles the form and
the list of languages is reached by Shift+Tab. Hidden from the keyboard, the
fields would be hidden from password managers too, so the mend is upstream's:
the fields kept from the keyboard and the accessibility tree alike, as
`tabindex="-1"` and `aria-hidden` would keep them.

The first member to sign in on the LAN from a phone and from a computer, light
and dark, is the proof of the rest.

### 52. GitHub lets an administrator's token past both branches' rules

`main` and `dev`, the branch every host deploys, each take changes by pull
request alone and refuse a force-push or a deletion. But their rulesets name no
check that must pass, and let the repository's administrators past them always.
A token acts for the account that made it, so `RENOVATE_TOKEN`, made by an
administrator, could push to `dev` past its rules, or open a pull request and
merge it, which needs no approval (read from the rulesets, not tried). No host
takes `dev` but at a person's `git pull`, which is what holds. Two settings on
GitHub narrow it:

- **Name CI's jobs as checks `main` requires.** A release that fails them
  waits, though an administrator's token can still overrule it. It is cheap,
  and ../docs/operator-checklist.md, On GitHub, gives the steps.
- **Run Renovate as an account of its own**, a collaborator with the Write
  role, with one approval required on `dev` and `main`. Its token could then
  push its own branches and open pull requests, and merge nothing. It costs an
  account to keep, and an approval on every merge.

### 53. The check of the sources `wg0` takes has run on stand-ins alone

`wg-easy-config.sh --check` read a database built from wg-easy 15.5.0's own
migrations and a stand-in for `wg show`, in 11 cases. The drop of IPv6 from
`wg0` was loaded in a kernel without IPv6, so its seven IPv6 cases did not run
(docs/records.md, under what a WireGuard peer reaches). The first `make smoke`
on the Pi, with the household's peers, is the proof of the check. The drop stays
unproven against a real IPv6 packet, which the Pi, with IPv6 off end to end,
should never see.

### 54. CrowdSec's offline start and enrolment by key have met stand-ins alone

`start.sh` and the enrolment by `CROWDSEC_ENROL_KEY` ran against stand-ins for
the Central API, the console's two calls and `version.crowdsec.net`
(docs/records.md, CrowdSec without the internet, and enrolment by key). The
real console's answers, to a refused key, a held engine and an accepted one, and
its Auto-enroll, have not been seen, nor a Pi rebooted with its WAN down. The
first `make reload` on the Pi with the key set is the proof of the enrolment,
and `make smoke` says whether the console accepted it.

### 56. proxmox-vm.sh and make proxmox-vm have not run on a Proxmox host

`tests/proxmox-vm.sh` booted the script's own cloud-init files on the pinned
image under QEMU, on Proxmox's q35 layout with OVMF and Secure Boot, and logged
in over SSH by the post-quantum host key (docs/records.md, the LAN VMs' script).
Its `qm`, `pvesh` and `pvesm` were stand-ins, so Proxmox VE 9's own `qm create`
with `import-from`, the cloud-init drive it builds from the snippets,
`qm guest exec`, `qm disk resize` and `qm set` attaching the media VM's disk and
card have not been seen taking these arguments. The first VM made on the host is
the proof: the script ends with its host keys and passwords, or names what
failed and leaves the VM to look into (docs/08-proxmox.md §10).

`make proxmox-vm` adds the JSON `qm guest exec` prints, which its test's
stand-in printed in the shape of QEMU's `guest-exec-status`, with `exitcode`
and `out-data`, and a file written to `/etc/pve/firewall` over SSH
(docs/records.md, the LAN VMs made and installed from the Pi). Its first run
from the Pi proves them too: each VM installed, or the step it stopped at
named.

### 57. proxmox-host.sh --firewall has not run on a Proxmox host

`tests/proxmox-host.sh` checked the `cluster.fw` the script writes against the
format in Proxmox's firewall documentation, and its stand-in `pve-firewall`
read nothing (docs/records.md, the Proxmox host's script). Proxmox VE 9's own
parser has not read the file, nor its daemon applied it. The first run on the
host is the proof: `pve-firewall compile >/dev/null` prints nothing about
`cluster.fw`, `pve-firewall localnet` reports `local_network` as user defined,
and the rest of docs/08-proxmox.md §8, step 3, holds.

### 58. The quiet hours have not slept or woken a Proxmox host

`tests/proxmox-host.sh` ran `selfhost-quiet` against stand-ins for the clock's
alarm, `ethtool`, `qm`, `pct`, `ss`, `pgrep`, `curl` and `systemctl`, and
`gateway-wake.path` ran under systemd with a stand-in for `scripts/wake.sh`
(docs/records.md, the Proxmox host's script and the waking page). No host has
been powered off or suspended by the script, booted by its alarm or woken by the
Pi's magic packet, and it has not read Proxmox VE 9's own workers, `ss` or
logind. The first night is the proof, once docs/08-proxmox.md §14, step 4, has
tested the alarm and the packet by hand: `journalctl -u selfhost-quiet` names
each hold or the sleep, and the host answers at the hours' end.

### 59. Password recovery's mail has met a stand-in relay alone

The flow ran at Authentik 2026.11.1 against a stand-in for Cloudflare's relay,
and `tools/email-aliases.py` against a stand-in for its API, each refusing what
Cloudflare's documentation says it refuses (docs/records.md, Password recovery
by email, and the email aliases' routing and sending). Not run:

- Cloudflare's relay and Email Sending themselves, so neither the token's
  permission nor the records Email Sending adds to the domain
- Workers Free's refusal of a recipient not yet verified, which Cloudflare
  documents and the stand-in did not play
- a real mailbox's filters, and a mail scanner opening the link
- the flow in a phone's browser, on the LAN and over WireGuard

`make test-mail` arriving, then a member's own reset from the sign-in page, on
the LAN and away from home over WireGuard, is the proof.

### 60. Steam Link to the Quest is set out, not streamed

docs/11-vr-streaming.md sets the stream out from Valve's FAQs and Australia's
radio rules, and no stream has run here (docs/decisions.md, Steam Link streams
within the LAN). Not run:

- any computer here streaming to the headset, over Wi-Fi or USB
- the access point's radio as §2 of that page sets it, on either access point
- the EAP723's channel list, so whether it offers 149 to 161 in Australia
- the Steam Machine's stream, under Valve's experimental Linux support

That page's §7, run from each computer, is the proof, with the result in
docs/records.md.
