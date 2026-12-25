# AGENTS.md

Briefing for any LLM or engineer picking this project up. Read it before
changing anything. It records what exists and **why**, so that a decision
already argued through is not quietly reverted by a later change optimising
for something else. It follows the conventions of media/AGENTS.md,
the sibling it is modelled on, and of the gateway's, which both serve.

---

## 1. The goal

The household's utilities for one Proxmox VM on the LAN, behind the Raspberry
Pi that runs gateway/. The Pi terminates TLS, authenticates and
routes. This VM runs SearXNG, BentoPDF, IT-Tools and CyberChef, and,
optionally, PrivateBin, ConvertX, changedetection.io and the Omada
controller for the access point and the switch.

The gateway's design assumes three things about the VM that only the VM can
enforce. It answers the Pi and nothing else, since most of these apps have no
sign-in of their own and forward authentication is then the only lock. The
Omada controller's devices, at its own ports alone, are the one exception.
No container reaches another, since nothing here talks to anything but the
Pi, the web or nothing. Only the services that fetch from the web, SearXNG,
changedetection.io and the controller, reach anything beyond the VM, and
then the web alone. Each is enforced by the VM's
own firewall, in two tables: the VM's own, and one inside the network
namespace of the account the stack runs as, where its bridges are. Proxmox's
firewall around the VM enforces the first again, and the third where it keeps
the LAN out.

What has not been proven is in docs/gaps.md, first how far the install has
gone on the VM itself (section 7, item 17).

---

## 2. Architecture

```
Pi (PI_LAN_IP) ──► VM_APPS_HOST:8080-8086, 8043─┐
OMADA_DEVICES ──► VM_APPS_HOST:8043-8044 and    │
                  29810-29817 ──────────────────┤
                                                ▼ table inet apps, input
                                                │ from @pi to a port it routes to: accept
                                                │ from @omada to the controller's: accept
                                                │ anything else from LAN_IF: drop
                                                ▼ the account's relay, into its namespace,
                                                  where table inet apps_netns decides
                     ┌──────────────────────────┴──────────────────────────┐
                     ▼                                                     ▼
               apps_direct                                           apps_ingress
               searxng changedetection omada                         bentopdf it-tools cyberchef
                                                                     privatebin convertx
                     │       ✗ no container reaches another: within        │
                     │         each bridge, between the two, and           │
                     │         through a published port                    │
                     ▼                                                     ▼
   tcp 80 and 443, udp 443 to the internet,                     ✗ no egress at all
   DNS to DNS_SERVERS, never the LAN
```

| Network | Bridge | Subnet, dynamic range | ICC | Internal | Egress the firewall allows |
|---|---|---|---|---|---|
| `apps_direct` | `apps-direct` | `172.27.1.0/24`, `172.27.1.128/25` | off | no | TCP 80 and 443 and UDP 443 to public addresses, DNS to `DNS_SERVERS`, and nothing at home |
| `apps_ingress` | `apps-ingress` | `172.27.2.0/24`, `172.27.2.128/25` | off | yes | none: it exists so a container can publish a port |

Both lie in `APPS_CONTAINER_RANGE`, `172.27.0.0/16`, which `scripts/lib.sh`
keeps the LAN out of, and both are the account's: their bridges are in its
network namespace, not the VM's. `apps_ingress` is internal, since what runs
on it needs no route out, and its ports are published all the same. Neither
has a name service: no service here calls another, so none needs a name to
reach one by.

An ad hoc `podman run` as the account, and a build's steps, leave through
pasta as the account's own sockets, which the VM's output chain holds to DNS
through `DNS_SERVERS` and the web, never an address at home (section 5).
Root's Podman runs nothing here, and its `podman0` has no route out of the
VM's forward chain.

---

## 3. Invariants: do not break these

1. **Every published port binds to `VM_APPS_HOST`**, and only the input
   chain decides who reaches it. `validate.sh` fails a port on any other
   address or with no single port number. It also fails a `VM_APPS_HOST`
   that is not a private IPv4 address, or is unspecified, loopback,
   link-local or reserved. So does one inside `APPS_CONTAINER_RANGE` or
   `ADMIN_SUBNET`, the Pi's own or one of `DNS_SERVERS`.
2. **A published port is the account's relay, admitted in `input` from the
   Pi alone, the Omada controller's from `OMADA_DEVICES` too.** Each is the
   account's own listener on `VM_APPS_HOST`, which relays it into its
   container inside the account's namespace, so the VM forwards nothing, and
   its forward chain drops everything. This is the rootless form of the
   gateway's invariant 11: on a rootful host the port is DNAT'd and filtered
   in `forward`. `validate.sh` walks the rendered tables (section 5) and
   fails any flow from `LAN_IF`, TCP, UDP, ICMP or another protocol, that
   reaches a published port from any address but the Pi's, or one of the
   controller's from any but the Pi's and its devices', and any the VM would
   route.
3. **No container reaches another.** Both networks are declared with icc
   `false` in `APPS_NETWORKS`, which Podman has no option for, so the
   namespace's table drops what enters and leaves each bridge, and both
   directions between the two. `host-prep.sh` creates each in the account's
   Podman and refuses an existing one whose bridge, subnet, range, internal
   flag or name service differ. A published port is out of a container's
   reach: asked for at `VM_APPS_HOST`, it meets the namespace's own copy of
   that address, where nothing listens. Traffic within a bridge meets the
   lock only through `br_netfilter`, so `host-prep.sh` loads it and persists
   `net.bridge.bridge-nf-call-iptables = 1`, which the namespace inherits,
   and fails when it does not read 1. `validate.sh` fails a network with icc
   false that the template does not drop within, one with icc true that it
   does, any ordered pair of bridges without its drop, and any rule earlier
   in the namespace's forward chain, as nft lists it, that could accept or
   jump that traffic first, and its walk of the tables fails any flow from a
   container to another, on its own bridge or across, a network with icc
   true exempt within itself alone. `smoke.sh` fails a network on another
   bridge, the sysctl at anything but 1 inside the namespace, and any
   container address that a probe on any network opens.
4. **Only SearXNG, changedetection.io and the Omada controller reach beyond
   the VM, and then the web alone.** `apps_direct` may send DNS to
   `DNS_SERVERS`, and TCP 80 and 443 and UDP 443 to addresses outside the
   private set. `apps_ingress` may send nothing. `validate.sh` fails any
   other service on `apps_direct` (`EGRESS` in its invariants), and walks
   the rendered table, holding each declared network to its class in
   `smoke.sh`'s `EGRESS` and failing any flow to the home ranges, of any
   protocol, whatever `@private` holds. `smoke.sh` fails `apps_direct`
   reaching 1.1.1.1's 53 or the Pi's 443 or 80, or getting an answer from
   1.1.1.1 directly. It also fails `apps_ingress` reaching the internet, the
   Pi, the resolvers or a name.
5. **Networks are external, declared once** in `APPS_NETWORKS` in
   `scripts/lib.sh`, with the bridge names the firewall template names.
   Every service declares its networks. The project's default network is an
   undeclared bridge, and the namespace's table drops it both ways, as it
   does Podman's own `podman0` there. What the account starts outside the
   declared networks, an ad hoc `podman run` or a build, leaves as its own
   sockets, which the VM's output chain holds to DNS through `DNS_SERVERS`
   and the web, never an address at home (section 5). `validate.sh` fails a
   network that is not external or not declared, a declared bridge the
   template never names, one it names that nothing declares, and a row
   whose subnet leaves `APPS_CONTAINER_RANGE`, whose range leaves its
   subnet, or that overlaps another. Its walk fails a stand-in undeclared
   bridge that sends or receives anything, and the account's sockets
   reaching beyond the web.
6. **The Pi is admitted before the relay.** The account's relay takes each
   connection to a published port, so its container sees the relay's
   address, never the Pi's, and only the VM's input chain sees who asked.
   So the accept there names `PI_LAN_IP`, and nothing inside the
   namespace may stand in for it: an accept there keyed on a source address
   would match every connection the relay makes. The controller's devices
   are admitted there the same way, by the `@omada` set.
7. **Every service is read-only, runs as a numeric account and group other
   than root's, drops every capability and adds none**, with
   `no-new-privileges`, a restart policy, `container_name: apps-<service>`,
   at most one profile, an exact tag on `docker.io` or `ghcr.io`, and a
   healthcheck asking a port it publishes. `validate.sh` fails each, on the
   model `COMPOSE_FILE` starts and on `compose.yaml` alone, both with every
   profile on, along with privileged mode, a host namespace, a device and an
   unconfined profile. An exception is made in its tables alone (`CAP_ADD`,
   `WRITABLE`, `AS_ROOT`, today all empty) and is recorded in section 5.
8. **State lives in `CONFIG_ROOT/<service>` and nowhere else. Configuration
   comes from `config/static/<service>`, read-only.** `validate.sh` fails a
   named volume, Podman's API socket, a mount of another service's tree or of
   `CONFIG_ROOT` whole, a tree `apps_dirs` does not list or one it lists
   that nothing mounts, a writable mount from `config/static`, and anything
   else bound in. It fails SearXNG's `settings.yml`, PrivateBin's
   `conf.php` and ConvertX's `soffice` when other accounts cannot read them,
   or run the last, when they do not hold what the stack relies on, and when
   any secret's value appears in a stack file or `config/`. `smoke.sh`
   fails a tree its service cannot write as its own account, or one holding
   a file of another owner, and a ConvertX whose `soffice` is not the
   wrapper.
9. **The settings that keep each app closed are pinned in the resolved
   model** (`PINS` and `ABSENT` in `validate.sh`). For SearXNG and
   changedetection.io, that is the bind address. For changedetection.io, it
   is also the version check, `file://` and reserved addresses. For
   ConvertX, it is registration off, an identity for each browser and none
   shared, and no plain HTTP, with no `PUID` or `PGID` given, since its
   entrypoint would stop on them. `validate.sh` fails each other value, and
   the gateway's fails ConvertX's route without forward authentication,
   since it asks no sign-in of its own.
10. **`.env` is never committed and never archived in plaintext**, and holds
    plain `KEY=value` lines only. `load_env` parses it literally, never by
    sourcing it, and `validate.sh` fails a line the stacks and the scripts
    would read differently.
11. **Never `nft flush ruleset`.** netavark's rules are in a table of its
    own, inside the account's namespace beside `table inet apps_netns`.
    `firewall.sh` replaces `table inet apps` and that one, and nothing else,
    restores only the VM's on revert, and installs a drop-in so that
    stopping `nftables.service` deletes that table alone. Each rendered file
    holds its own table and nothing else: `validate.sh` loads each in a
    scratch namespace beside a stand-in for another's table, and fails one
    that defines another table or flushes, deletes or adds to theirs.
12. **A check must be able to fail.** Every check in `validate.sh` and
    `smoke.sh` was made to fail on purpose, but those docs/records.md lists
    as not run. A check that cannot run says so and does not count as a
    pass.
13. **Proxmox's firewall around the VM drops by default both ways, ends each
    way in a drop of its own, and lists the internet it grants**, rendered
    from `.env` by `proxmox_firewall` in `scripts/lib.sh`, which adds this
    VM's own rules to `tools/vmfirewall.py`'s, and nowhere else.
    `validate.sh` walks it, at the ports and protocols its rules name as
    well as a fixed set that includes every published port, from and to
    every address a rule names and a fixed few, IPv6 included. It walks it a
    second time with both policies read as ACCEPT, and holds its internet to
    the complement of table inet apps' private set. `smoke.sh` fails while
    the host does not enforce it (section 5).
14. **The VM's kernel keeps IPv6, and nothing passes over it.** BentoPDF's,
    IT-Tools' and PrivateBin's nginx listen on `[::]:8080` and stop at start
    without it. Proxmox's firewall for the VM accepts no IPv6 either way.
    `host-prep.sh` refuses a kernel without `/proc/sys/net/ipv6`, and
    `smoke.sh` fails when a LAN host answers the VM on `ff02::1`. One can
    answer only because table inet apps passes ICMPv6 echo replies ahead of
    its drop of what conntrack calls invalid, the kernel's neighbour
    advertisements and its side of MLD, each on `LAN_IF` alone (the estate's
    docs/decisions.md, A VM's own firewall lets its IPv6 check fail).
15. **The input chain drops by default, and admits SSH from `@ssh_from`
    alone, on `LAN_IF`**: the Pi and `ADMIN_SUBNET`. Beyond SSH it accepts
    established connections, loopback, the ICMP types it lists and DHCP's
    answer. Nothing else from the LAN, and nothing from a container, reaches
    a service on the VM itself. What is left is logged as it is dropped,
    but for broadcast and multicast. `smoke.sh` cannot see this chain from the
    VM, and `firewall.sh` checks only the Pi's accept, so `validate.sh`
    walks it. It fails a chain policy other than drop. It also fails any
    flow from `LAN_IF` (over IPv4 or IPv6) or from a bridge that reaches the
    VM, other than SSH from those two and the ICMP types the chain lists.
    The walk holds those types fixed, so accepting another ICMP type or
    another protocol fails.

---

## 4. Relationship to the gateway

The gateway routes to each service here, and points at this directory as it
does at media/. It compares what it must agree with from its own
`validate.sh` whenever this directory sits beside it, as in a full clone
(`APPS_REPO`, default `../apps`). An absent directory or `.env` is a note
there, naming what was not compared.

The contract, all of it:

- `VM_APPS_HOST`, `PI_LAN_IP`, `ADMIN_SUBNET` and `DOMAIN` mean the same
  thing in both `.env` files, and `COMPOSE_PROFILES` here is
  `APPS_PROFILES` there. The gateway's `validate.sh` compares all five.
- Each port the gateway routes to is published here on `VM_APPS_HOST`, in
  the short form its `validate.sh` reads in `stacks/*.yaml`
  (`- ${VM_APPS_HOST:?...}:HOST:CONTAINER`): 8080 SearXNG, 8081 BentoPDF,
  8082 IT-Tools, 8083 CyberChef, 8084 PrivateBin, 8085 ConvertX, 8086
  changedetection.io, 8043 the Omada controller. A port written any other
  way reads there as one this VM does not publish. This repository's
  `validate.sh` fails one before the gateway does. The controller's other
  ports, 8044, 29810/udp and 29811 to 29817, are its devices' alone, and
  the gateway's `validate.sh` holds its own copy of them to these.
- Each Compose service name here is the gateway's router, service and Uptime
  Kuma monitor key, and each health path its Traefik health check and
  monitor ask is what the service's healthcheck asks, at the published port:
  `/healthz` for SearXNG, `/healthcheck` for ConvertX, `/api/info` over
  HTTPS for the Omada controller, `/` for the rest. A monitor waits for its
  profile in `APPS_PROFILES`. The gateway's `validate.sh` compares the keys,
  paths, schemes, ports and profiles, and fails a monitor whose port belongs
  to another service.
- SearXNG's `SEARXNG_BASE_URL` and changedetection.io's `BASE_URL` name
  `search.${DOMAIN}` and `watch.${DOMAIN}`, the gateway's routes to them.
  Its `validate.sh` checks each app's own address against its route.
- Every route but the Omada controller's is on `chain-household`: headers,
  `lan-only`, compress and Authentik forward auth, with no rate limit.
  IT-Tools' is on `chain-household-sameorigin`, the same with
  `X-Frame-Options: SAMEORIGIN` for `DENY`, so its subnet calculator may
  frame a page of its own. Each has a forward-auth provider and application
  of its own in the gateway's
  `config/static/authentik/blueprints/access.yaml`, slugs `search`, `pdf`,
  `tools`, `chef`, `paste`, `convert` and `watch`, each bound to no group,
  so anyone who can sign in passes, with the second factor the gateway's
  Authentik requires on every login. No OpenID client returns to this VM.
- The Omada controller's route is on `chain-admin-sameorigin`: headers with
  `X-Frame-Options: SAMEORIGIN` for `DENY`, `admin-only`, compress and
  Authentik forward auth, so its report export may frame a page of its own.
  Its application, slug `omada`, is bound to `gateway-admins`. Traefik
  reaches it over HTTPS, trusting the certificate the controller makes for
  itself, as it reaches Proxmox's interface.
- The `searxng` router writes no access log
  (`observability.accessLogs: false`), since every search is in its URL (the
  gateway's docs/decisions.md).
- The gateway drops WireGuard peers' traffic to every private address,
  `VM_APPS_HOST` included, because from here a peer is indistinguishable
  from Traefik. A peer reaches the stack through Traefik alone.
- `DOMAIN` is the gateway's private zone, published nowhere: AdGuard's
  `*.${DOMAIN}` rewrite answers each name with the Pi. The gateway publishes
  nothing to the internet but WireGuard, so every URL in these docs works on
  the LAN or through the tunnel only.
- The Pi answers every LAN host on 80, and its Squid refuses every
  destination at home (the gateway's `internal_dst`). `smoke.sh` proves
  Proxmox's firewall around this VM by the first, the Pi's 80 timing out
  for this VM alone, with the Pi's 443, which that firewall grants, as the
  control. The firewall grants 3128 on the strength of the second.
- The gateway's recovery tools, Traefik's dashboard, AdGuard and wg-easy,
  answer the LAN with no second factor, and refuse `VM_APPS_HOST` by its
  address: its `recovery-refused` answers 418 at `traefik.`, `dns.` and
  `vpn.${DOMAIN}`, which `smoke.sh` checks from here. Its `input` chain
  drops this VM at the Pi's sshd and wg-easy's API.
- The gateway's Homepage shows one tile for this VM, SearXNG's, under
  Servers, asking what its monitor asks, `:8080/healthz`: SearXNG runs under
  no profile, so its status is the VM's. The controller has no tile.

---

## 5. Decisions already made: do not silently revert

[docs/decisions.md](docs/decisions.md) holds each decision in force, one
section each, so a reference to section 5 reads there. Before changing a
component, search that page for its name and read every section that names
it. A change to behaviour a section describes updates that section in the
same commit.

---

## 6. Conventions

- **Comments** convey intent. No narration of what a line obviously does.
- **Australian English** in prose, with the estate's typography (the root
  AGENTS.md, section 5): no semicolon and no dash between clauses, a spaced
  hyphen included. Write "section N", never a section sign.
- **Pins** are exact releases. `make check-tags` reports drift, a dated
  tag by its date (section 5), the smoke test's probe included, which it
  reads from `scripts/smoke.sh`'s `PROBE=` line. A tag that names only a
  line counts once that line has a release: the personal VM's Valkey
  `9.2-alpine` was a release candidate's alias. Nothing is held today. A <!-- not a pin -->
  hold would live in `check-tags.sh`, as the media VM's do, beside the pin
  and in section 5, and name the release line the pin stays in, so a newer
  release in it is still reported. `check-tags.sh --min-age DAYS` counts
  a release only once it is that old, and `--json` prints one document for
  the Pi's dashboard, which runs both (section 5).
  `validate.sh` refuses a tag that names less than a whole release, three
  version parts, since a shorter one moves with each release.
- **Option names** are verified against the pinned release's source, not
  memory. Each section of docs/decisions.md names the file it came from.
- **Secrets** come from `.env` only, never a stack file, a template or
  `config/static`.
- **Optional services** are Compose profiles, never commented out. A
  service carries one profile at most, which the gateway's monitor waits
  for.
- **Exceptions** are made in `validate.sh`'s tables alone, with a section
  in section 5.
- **Scripts**: `setup.sh` is the install order and the only place it exists.
  A script is a step, a unit `schedule.sh` installs or a make target, which
  `validate.sh` checks of every one but `lib.sh` and `render.sh`.

### Workflow for any change

```bash
make validate     # the gate
make up
make smoke
```

---

## 7. Known gaps

[docs/gaps.md](docs/gaps.md) holds the gaps still open, numbered, so a
reference to an item of section 7 reads there. Read them before changing
what they name.

---

## 8. What was run, and what it showed

[docs/records.md](docs/records.md) holds the latest run of each part that no
automated check repeats, so a reference to section 8 reads there.
