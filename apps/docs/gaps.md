# 7. Known gaps

The gaps still open on the apps VM. Each keeps its number, so a reference
such as "section 7, item 17" reads here. A gap that closes is removed, and
its fix is described where it now lives. A new gap takes the next number,
35.

### 2. BentoPDF's Office conversions have not run in Safari

Word, Excel, PowerPoint and ODF to PDF run LibreOffice in the browser,
which needs cross-origin isolation. The image asks for it with
`Cross-Origin-Embedder-Policy: require-corp`, which Safari honours, in
place of upstream's `credentialless`, which Safari ignores. Traefik passes
it through. Word to PDF ran isolated in Chromium (docs/records.md,
BentoPDF). It has not been tried in Safari or on an iPhone, where
`window.crossOriginIsolated` would say.

### 8. The three nginx images have not run with their IPv6 listens

The test kernels had no IPv6, so BentoPDF, IT-Tools and PrivateBin ran on
test-only copies of their nginx configurations without `listen [::]:8080`,
never committed. Their own configurations first run on the VM, which keeps
IPv6 (section 3, item 14).

### 17. The install has not finished on the VM

On 2026-12-25 the gateway's `make setup` took the install on the VM, which
it had made on the Proxmox host, through packages, preflight and env.
Validate then stopped it for want of the Omada devices' addresses, which it
now asks for only with the controller on.

The whole install ran in a Debian 13 test host under systemd 257 (item 30).
The health timer fired there on its own, and a failed drill reached
`alert.sh` through `OnFailure=`, which alerted a stand-in for `ALERT_URL`
(docs/records.md). `validate.sh` walks Proxmox's firewall file, whose
renderer prints the media VM's file but for one comment. Still not run:

- the steps from host on, on the VM
- a calendar timer firing at its time
- `nftables.service` loading the file at a boot
- Proxmox's firewall file through pve-firewall's own parser and simulator

### 19. The off-box push has not run against B2

On 2026-12-02 it ran against SeaweedFS's S3 gateway with versioning on, with
rclone and age as Debian 13 ships them, under a key holding the scope
docs/01-proxmox.md, section 4, gives. The first push, a catch-up and a night
with nothing new each passed. The probe's delete was refused, the read-back
passed and each copy decrypted to its archive. A key that could delete
failed the unit (docs/records.md). Not tried: B2 itself, and AWS, whose IAM
SeaweedFS stands in for.

### 25. `smoke.sh`'s IPv6 check has not run on a host with IPv6

The test kernels had no IPv6, so only the branch for an interface with no
IPv6 address ran. The script's side of the ping of `ff02::1`, and both its
failures, ran against stand-ins for `ip` and `ping`. docs/01-proxmox.md,
section 6, step 5, has an install see it fail once.

### 30. The stack has not run whole under Podman

On 2026-11-28 the whole install ran in a Debian 13 test host on Podman,
rootless as here, on the VM's addressing with the Pi on its LAN. The account
and its units came up, each unit applied the namespace's table as its
container started, and changedetection.io, CyberChef and SearXNG were
healthy. Each published port answered the Pi and no other LAN host, a backup
and its drill passed, and so did `make smoke` (docs/records.md). BentoPDF,
IT-Tools and PrivateBin did not run there, since their nginx stops at start
without IPv6 (item 8), and `smoke.sh`'s egress probes want the internet the
test host lacked. On 2026-12-14 it ran whole again in a sandbox box, every
image built in the account's store, the units healthy but those three, and a
backup and its drill passing. `make setup` then `make smoke` on the VM is the
proof.

### 32. The Omada controller has managed no device

It ran alone in a test, from empty to its wizard and through its stops
(docs/records.md). Still not run:

- a device adopted through its Inform URL, and the port profiles and SSIDs
  pushed to it
- the Backup Schedule writing `autobackup`, `backup.sh` archiving it and a
  restore from it
- a firmware fetch from TP-Link and an upgrade pushed to a device, which
  from 6.4 fetches it on 8044. The devices are still admitted to 8043,
  where they fetched it before 6.4, until one has been adopted, managed
  and upgraded without it
- the input chain and Proxmox's firewall with a device behind them
- a stop through its unit, where the kill at the grace period may leave the
  unit failed
- a report exported in a browser through the gateway's route, whose frame of
  the controller's own page was read from its code and not seen to draw

### 33. The Omada controller's Java libraries are behind

Its pin is the newest build of the newest release, and it carries the
libraries TP-Link ships with it: Tomcat 11.0.22, Spring 7.0.8, Netty
4.1.133, Jackson 2.21.4 and 3.1.4 and Bouncy Castle 1.84, with Thymeleaf
and FreeMarker. On 2026-12-18 Trivy 0.77.0 found 10 CRITICAL and 42 HIGH
flaws in them with a fix, where the release before carried 11 and 51 that
day (docs/records.md). Its interface is reached through the
gateway's `chain-admin-sameorigin` alone, so by a member of
`gateway-admins` signed in to Authentik. Its device ports admit the
addresses in `OMADA_DEVICES` alone (section 3, item 2), so a LAN host would
need to take a device's address to reach them. It closes with a controller
release on current libraries, which Renovate moves in.

### 34. The data disk has not run on the host's HDD

`../tools/data-disk.sh` ran on loop disks and on a VM booted from the pinned
image, its data disk a file, and grew `podman` into a loop disk that grew
(docs/records.md, The data disk, by script). Not run: on a thin volume of
storage `hdd` on the host's HDD, or on one grown there by `qm resize`. It
closes with a run on the host.
