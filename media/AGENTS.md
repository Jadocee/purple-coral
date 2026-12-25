# AGENTS.md

Briefing for any LLM or engineer picking this project up. Read it before
changing anything. It records what exists and **why**, so that a decision
already argued through is not quietly reverted by a later change optimising
for something else. It follows the conventions of the gateway's AGENTS.md,
which this VM serves.

---

## 1. The goal

The media stack for one Proxmox VM on the LAN, behind the Raspberry Pi that
runs gateway/. The Pi terminates TLS, authenticates and routes. This VM runs
Jellyfin, the \*arr apps and their download side, and Homarr, the
household's dashboard.

The gateway's design assumes two things about the VM that only the VM can
enforce: that it answers the Pi and nothing else, and that its download side
has no path to the internet but a commercial VPN. Both are enforced here,
each twice: the first by the VM's firewall and Proxmox's, the second by
gluetun's kill switch and the VM's firewall.

What has not been proven is in docs/gaps.md, first how far the install has
gone on the VM itself (section 7, item 48).

---

## 2. Architecture

```
Pi (PI_LAN_IP) ──► VM_MEDIA_HOST:<port> ──► table inet media, forward
                                              │ DNAT'd from @pi: accept
                                              │ anything else from LAN_IF: drop
                                              │ any other DNAT'd, a container's: drop
      ┌───────────────────────────────────────┼──────────────────────────┐
      ▼                                       ▼                          ▼
 gluetun (media_vpn + media_apps)       media_direct                media_ingress
 └ namespace: qbittorrent prowlarr      jellyfin seerr              jellystat homarr
   flaresolverr sonarr radarr lidarr    profilarr tdarr aurral      qui dozzle-agent
   bookshelf bazarr autobrr sabnzbd     audiobookshelf              ollama
   slskd dispatcharr dispatcharr-celery
   dispatcharr-db dispatcharr-cache
      │                                       │                          │
      ▼ UDP VPN_ENDPOINT_PORT only            ▼ internet, DNS_SERVERS,   ✗ no egress but Homarr
   the provider                            Jellyfin, Aurral and            and qui to the Pi's 443
                                           Audiobookshelf to the Pi's
                                           443 (nothing else at home)

 media_apps (internal): every service by name but tdarr, audiobookshelf, jellystat-db, ollama,
   config-render and the Dozzle agent and its socket proxy.
 media_db (internal): jellystat and jellystat-db, its Postgres.
 no network: config-render, and dozzle-socket-proxy, the agent's Podman API on a Unix socket.
```

| Network | Bridge | Internal | Egress the firewall allows |
|---|---|---|---|
| `media_vpn` | `media-vpn` | no | the tunnel's UDP to a public address, nothing else |
| `media_direct` | `media-direct` | no | the internet and DNS to `DNS_SERVERS`, with Jellyfin, Aurral and Audiobookshelf to the Pi's 443 for Authentik |
| `media_ingress` | `media-ingress` | no | none but Homarr's and qui's to the Pi's 443, for Authentik: it exists so a container can publish a port, Homarr's, Jellystat's, qui's, Dozzle's agent's and Ollama's |
| `media_apps` | `media-apps` | yes | none |
| `media_db` | `media-db` | yes | none |
| `podman`, Podman's default | `podman0` | no | DNS to `DNS_SERVERS` and the internet, for an ad hoc `podman run`. No container, nothing else at home |

---

## 3. Invariants: do not break these

1. **Every published port binds to `VM_MEDIA_HOST`**, and only the forward
   chain decides who reaches it. `validate.sh` fails a port on any other
   address, and a `VM_MEDIA_HOST` that is not private or is unspecified,
   loopback, link-local or reserved, such as `0.0.0.0`.
2. **A published port is filtered in `forward`, never in `input`.** netavark
   DNATs it before routing, so it never reaches `input`: a rule there reads
   as protection and enforces nothing. This is the gateway's invariant 11.
   After the Pi's accept and the LAN's drop, the chain drops every other
   DNAT'd connection, unconditionally and before anything else accepts. A
   container that opens a port at the VM's own address is DNAT'd and
   forwarded from its bridge like the Pi's, and netavark accepts it from any
   bridge, round the gateway's forward authentication. No service reaches
   another that way: each finds the other by its hosts line, at the address
   the stacks fix for it (docs/03-services.md). `firewall.sh` refuses to
   keep a ruleset without that drop below the Pi's accept. `validate.sh`
   fails it missing or narrowed, ahead of the Pi's accept or behind any
   accept but one of replies alone and the `LAN_IF` rules. `smoke.sh` fails
   a container that opens a published port, on any network with a way out or
   on `podman0`.
3. **Anything that talks to indexers, trackers or providers joins gluetun's
   namespace** (`network_mode: service:gluetun`) and depends on gluetun
   healthy with `restart: true`. It is found at gluetun's fixed address on
   `media_apps`, every consumer's hosts lines naming it there. `validate.sh`
   checks all three. It also checks that the members are exactly the
   services `MEDIA_TUNNELLED` in `scripts/lib.sh` names, so a service taken
   out of the namespace fails rather than dropping out of the check, and
   that every hosts list on `media_apps` is the one the stacks fix.
   `smoke.sh` fails one running outside it.
4. **No resolver outside the tunnel for the namespace.** `DNS_SERVER` on,
   `DNS_UPSTREAM_RESOLVER_TYPE: dot`, and no `FIREWALL_OUTBOUND_SUBNETS`
   entry that is the Pi or a `DNS_SERVERS` address.
5. **Networks are external, declared once** in `MEDIA_NETWORKS` in
   `scripts/lib.sh`, with the bridge names the firewall template names.
   Every service declares its networks or its `network_mode`. The project's
   default network is an undeclared bridge, and is dropped. No network has a
   name service: each service on `media_apps` has a fixed address there,
   below the range Podman hands out (docs/03-services.md).
6. **A published port keeps the Pi's address.** netavark translates each in
   nftables and conmon only holds it open, relaying nothing, and `smoke.sh`
   fails a relay, a `rootlessport` among them. With a relay, a connection
   would arrive from the bridge's address instead of the Pi's, and the one
   accept in the forward chain would stop matching, or, worse, match
   everything if someone "fixed" it by admitting the bridge.
7. **The \*arrs' authentication comes from `.env`**:
   `<APP>__AUTH__METHOD: Forms` and `<APP>__AUTH__REQUIRED: Enabled`. Never
   `DisabledForLocalAddresses` and never `External` (section 5).
8. **`.env` is never committed or archived in plaintext.** It holds plain
   `KEY=value` lines only. `load_env` parses it literally, never by sourcing
   it. With `BACKUP_AGE_RECIPIENT` set, every archive carries it encrypted,
   and `validate.sh` checks the recipient's checksum. A night whose
   recipient age refuses writes the archive with the variable names alone,
   and `backup.sh` fails it.
9. **Never `nft flush ruleset`.** netavark's rules are in a table of its
   own. `firewall.sh` replaces `table inet media` and nothing else, and
   restores only that table on revert. `validate.sh` reads the rendered
   file's statements as nft's scanner does and fails any but
   `table inet media`, `delete table inet media` and then the table. It
   fails any table nft makes of the file beside this one, since a flush, or
   a delete of another table, leaves nothing nft lists.
10. **A check must be able to fail.** Every check in `validate.sh` and
    `smoke.sh` was made to fail on purpose (section 8). A check that cannot
    run says so and does not count as a pass.
11. **Proxmox's firewall around the VM drops by default both ways, ends each
    way in a drop of its own, and lists the internet it grants**, rendered
    from `.env` by `proxmox_firewall` in `scripts/lib.sh`, through
    `tools/vmfirewall.py`, and nowhere else.
    `validate.sh` walks it at the ports and protocols its rules name and a
    fixed set, from and to every address a rule names and a fixed few, at
    its edges and in its own family, IPv6 included. It walks it again with
    both policies read as ACCEPT, and holds its internet to the complement
    of table inet media's private set. `smoke.sh` fails while the host does
    not enforce it (section 5).
12. **table inet media keeps its shape, which `validate.sh` reads** from the
    rendered template as nft lists it in a scratch namespace, where it is
    the only table the file makes (invariant 9). `firewall.sh --check`
    compares the loaded table with whatever the template says, and
    `smoke.sh` cannot see the LAN's side from the VM, so without this check
    an edit that let the LAN or SSH in would pass every other check here and
    meet Proxmox's firewall alone. The shape:
    - The input chain drops by policy. It accepts nothing but replies,
      loopback, the listed ICMP, DHCP's answer, ICMPv6 echo replies and a
      multicast querier's question on `LAN_IF`, and SSH on `LAN_IF` from
      `@ssh_from`, which holds the Pi and `ADMIN_SUBNET` alone. The echo
      replies come ahead of its first drop. Without them or the question,
      `smoke.sh`'s IPv6 check could never fail (the estate's
      docs/decisions.md, A VM's own firewall lets its IPv6 check fail). What
      is left is logged as it is dropped, but for broadcast and multicast.
    - The forward chain accepts the Pi's DNAT'd connections, `@pi` being
      `PI_LAN_IP` alone, then drops everything else from `LAN_IF`, then
      every other DNAT'd connection (invariant 2). No accept ahead of either
      drop could take what it drops.
    - What each declared bridge and `podman0` sends out of `LAN_IF` ends in
      a drop: of every private address from `media_direct` and `podman0`,
      and of everything from the rest. Nothing is accepted ahead of it but
      its network's class (section 2). From `media_vpn` that is the tunnel's
      UDP to a public address on `VPN_ENDPOINT_PORT`. From `media_direct` it
      is the internet, the Pi's 443 and DNS to `@resolvers`, which is
      `DNS_SERVERS`. From `media_ingress` it is the Pi's 443, and from
      `podman0` DNS and the internet.
    - An exception to the Pi's 443 names its sources as plain addresses,
      which the invariants then tie to the services that fix them.
      `@private` is exactly the reserved ranges `proxmox_firewall` leaves
      out of the internet. What `podman0` sends anywhere but `LAN_IF` is
      dropped.
    - Both undeclared-bridge drops name exactly `LAN_IF` and the five
      bridges. Nothing ahead of them hands an undeclared bridge the LAN, or
      it or `podman0` anything new but the Pi's.
    - There is no chain but these two, no jump, goto, queue or verdict map
      and no named set of interfaces, none of which this reads. A network
      `MEDIA_NETWORKS` adds fails until this check gives it a class.

---

## 4. Relationship to the gateway

The gateway routes to each service here, and points at this directory as it
does at `standby/`. It compares what it must agree with from its own
`validate.sh` whenever this directory sits beside it, as in a full clone
(`MEDIA_REPO`, default `../media`).

The contract, all of it:

- `VM_MEDIA_HOST`, `PI_LAN_IP`, `ADMIN_SUBNET` and `DOMAIN` mean the same
  thing in both `.env` files, and the gateway's `MEDIA_PROFILES` is this
  `.env`'s `COMPOSE_PROFILES`, so its Uptime Kuma watches the optional
  services that run here and no others. The gateway's `validate.sh` fails
  when either differs.
- Each port the gateway routes to (8096, 8080, 9696, 8989, 7878, 8686, 8787,
  6767, 7474, 9191, 8085, 5030, 5055, 3000, 6868, 8265, 7575, 7476, 3001,
  11434) is published here on `VM_MEDIA_HOST`. The gateway's `validate.sh`
  checks that against `stacks/*.yaml`.
- Each Uptime Kuma monitor the gateway keeps of this VM is keyed by a
  service's name here and waits for the profile that service runs under. It
  asks a port that service publishes, or the one whose network it shares,
  and the path its healthcheck here asks. The gateway's `validate.sh`
  compares each with `stacks/*.yaml`, and fails one that differs.
- The gateway drops WireGuard peers' traffic to `VM_MEDIA_HOST` on every
  port, SSH included, as to every private address, because from here a peer
  is indistinguishable from Traefik (section 5). A peer reaches the stack
  through Traefik alone.
- `DOMAIN` is the gateway's private zone, published nowhere. The gateway
  publishes nothing to the internet but WireGuard, so every URL in these
  docs works on the LAN or through the tunnel only.
- The Pi answers every LAN host on 80, and its Squid refuses every
  destination at home (the gateway's `internal_dst`). `smoke.sh` proves
  Proxmox's firewall around this VM by the first, the Pi's 80 timing out for
  this VM alone, and that firewall grants the VM 3128 on the strength of the
  second. The gateway's `validate.sh` requires the LAN to reach 80, 443 and
  3128 on the Pi.
- The gateway's recovery tools, Traefik's dashboard, AdGuard and wg-easy,
  answer the LAN with no second factor, and refuse `VM_MEDIA_HOST` by its
  address. Its `recovery-refused` answers 418 at `traefik.`, `dns.` and
  `vpn.${DOMAIN}`, which `smoke.sh` checks from here. The gateway's
  `validate.sh` holds the refusal to the VMs' three addresses,
  `VM_MEDIA_HOST`, `VM_APPS_HOST` and `VM_PERSONAL_HOST`.
- Authentik is at `https://auth.${DOMAIN}`, on `chain-identity`, which
  admits `VM_MEDIA_HOST` as a LAN address: Jellyfin's, Homarr's, qui's,
  Aurral's and Audiobookshelf's code exchanges arrive from there. The
  gateway requires a second
  factor on every Authentik login. This directory relies on it and does not
  repeat it.
- Jellyfin's OpenID client is the gateway's. Its
  `config/static/authentik/blueprints/access.yaml` declares the client ID,
  the redirect URI and the two groups, and `JELLYFIN_SSO_CLIENT_SECRET` here
  is its `JELLYFIN_OIDC_CLIENT_SECRET`. Both sides derive each of the five
  clients' secrets from one seed, `SSO_SEED` here and `MEDIA_SSO_SEED`
  there, the one value copied (docs/02-install.md, section 2). People join
  those groups by its
  `make invite`, never by an account made here. The gateway's `validate.sh`
  compares the ID, the secret and the group names with this `.env`. Its
  `jellyfin-refused` answers `/Startup` and all below it with 418 in any case,
  which its `validate.sh` and `smoke.sh` hold, so `make jellyfin` here is the
  way through Jellyfin's wizard.
- Jellyfin knows a single-sign-on account as `sso-<username>`: the gateway's
  Jellyfin profile scope prefixes `preferred_username`, which the plugin
  reads (`defaultUsernameClaim`), so no username an invitee chooses lands on
  a local account. In return, no local Jellyfin account here may be named
  `sso-` anything, ignoring case. `jellyfin-sso.sh --check` fails one
  (section 5).
- Homarr's OpenID client is the gateway's too. Its `access.yaml` declares
  the client ID `homarr`, the redirect URI
  `https://mediahub.${DOMAIN}/api/auth/callback/oidc` and the two groups the
  client admits, `jellyfin-users` and `gateway-admins`.
  `HOMARR_SSO_CLIENT_SECRET` here is its `HOMARR_OIDC_CLIENT_SECRET`. The
  gateway's `validate.sh` compares the ID, the secret, the issuer's slug and
  the groups `config/static/homarr/dashboard.yaml` declares with what its
  blueprint admits. The route, `mediahub.${DOMAIN}`, is on
  `chain-household`, so every request has passed Authentik before it
  arrives. Homarr's sign-out sends the browser to the outpost's `sign_out`
  there, `AUTH_LOGOUT_REDIRECT_URL`, which the gateway's `validate.sh` holds
  to the host of that redirect URI.
- qui's OpenID client is the gateway's as well. Its `access.yaml` declares
  the client ID `qui`, the one redirect URI
  `https://qbit.${DOMAIN}/api/auth/oidc/callback` and `gateway-admins`
  alone. `QUI_SSO_CLIENT_SECRET` here is its `QUI_OIDC_CLIENT_SECRET`, and
  without it qui signs in with its own password alone. The gateway's
  `validate.sh` compares the ID, the secret, the issuer's slug and the
  return address with this directory's. The route, `qbit.${DOMAIN}`, is on
  `chain-admin`, and the gateway's Traefik serves qBittorrent's own page
  there whenever qui's `/health` does not answer. Its health check names
  `VM_MEDIA_HOST`, so qui's Host allowlist holds that beside
  `qbit.${DOMAIN}`, which `validate.sh` requires.
- Aurral's OpenID client is the gateway's too. Its `access.yaml` declares
  the client ID `aurral`, the one redirect URI
  `https://music.${DOMAIN}/sso/callback` and the groups `jellyfin-users`,
  `jellyfin-admins` and `gateway-admins`. `AURRAL_SSO_CLIENT_SECRET` here is
  its `AURRAL_OIDC_CLIENT_SECRET`, and without it Aurral signs in with its
  own account alone. The gateway's `validate.sh` compares the ID, the
  secret, the issuer's slug, the return address, the sign-out page and the
  groups `stacks/library.yaml` allows and makes administrators with what its
  blueprint admits. The route, `music.${DOMAIN}`, is on `chain-internal`
  with no forward auth, as Jellyfin's, and the gateway's `aurral-refused`
  answers Aurral's onboarding with 418 in any case, which its `validate.sh`
  and `smoke.sh` hold, since this directory completes the onboarding before
  Aurral serves.
- Audiobookshelf's OpenID client is the gateway's too. Its `access.yaml`
  declares the client ID `audiobookshelf` with the redirect URIs
  `https://audiobooks.${DOMAIN}/auth/openid/callback` and
  `https://audiobooks.${DOMAIN}/auth/openid/mobile-redirect`. It binds the
  groups `jellyfin-users`, `jellyfin-admins` and `gateway-admins`, and its
  claim `audiobookshelf_role` gives `admin` to `gateway-admins` and `user`
  to the media groups. `AUDIOBOOKSHELF_SSO_CLIENT_SECRET` here is its
  `AUDIOBOOKSHELF_OIDC_CLIENT_SECRET`, and without it Audiobookshelf signs
  in with its own account alone. `scripts/audiobookshelf.sh` names the
  application's slug and the claim, and the gateway's `validate.sh` compares
  them, the ID, the secret and the return addresses with what its blueprint
  declares. The route, `audiobooks.${DOMAIN}`, is on `chain-internal` with
  no forward auth, as Jellyfin's. The gateway's `audiobookshelf-refused`
  answers `/init` with 418 in any case, which its `validate.sh` and
  `smoke.sh` hold, since this directory makes Audiobookshelf's account
  before it serves. Its `audiobookshelf-token` takes each request with a
  token in its query and writes no access log.
- Dozzle's agent, with `logs` on, is dialled by the gateway's Dozzle at
  `VM_MEDIA_HOST:7007`, which its `DOZZLE_REMOTE_AGENTS` names while its
  `MEDIA_PROFILES` names `logs`. A port monitor keyed `dozzle-agent` watches
  it. Its pair is the gateway's, made by its `scripts/dozzle-pair.sh`:
  `DOZZLE_AGENT_CERT` and `DOZZLE_AGENT_KEY` here are its own, copied. It
  runs the gateway's Dozzle release. 7007 is no route, so the port list
  above leaves it out. The gateway's `validate.sh` holds it to
  `DOZZLE_REMOTE_AGENTS` instead, and compares the pair, the release and the
  monitor. Its `make smoke` asks the agent with the pair.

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
- **Pins** are exact releases. `make check-tags` reports drift, including
  across tag shapes, and dates candidates so a years-old tag in the same
  shape (linuxserver's `qbittorrent:14.3.9`) is not reported as newer. A tag
  that names only a line counts once that line has a release: the personal
  VM's Valkey `9.2-alpine` was a release candidate's alias. Holds live in <!-- not a pin -->
  `HELD` in `check-tags.sh`, beside the pin and in section 5. `validate.sh`
  refuses a tag that names less than a whole release, three version parts or
  Postgres's two, since a shorter one moves with each release. Jellyfin's
  from 12 have two as well, and its pin is linuxserver's
  `version-<release>ubu<Ubuntu release>` tag, which follows one release's
  rebuilds as a plain tag does (section 5). `check-tags.sh --min-age DAYS`
  counts a newer release only once it was published DAYS days ago, reporting
  a pin whose newer releases are all younger as waiting. `--json` prints one
  document, which the Pi's admin dashboard reads as `--json --min-age 3`
  (section 5).
- **Option names** are verified against the pinned release's source, not
  memory. Each section of docs/decisions.md names the file it came from.
- **Secrets** come from `.env` only, never a stack file or template.
- **Optional services** are Compose profiles, never commented out.
- **Scripts**: `setup.sh` is the install order and the only place it exists.
  A script is a step, a unit `schedule.sh` installs or a make target, which
  `validate.sh` checks of every one but `lib.sh` and `render.sh`.
- **A name is matched against a list** in the shell or against a
  here-string, never by `printf` piped into `grep -q` under `pipefail`.
  Bash's `printf` writes a line at a time, and `grep -q` leaving at its
  first match can cost it a SIGPIPE, so the pipeline reads as no match: a
  sound tree fails now and then, or a step that exists is refused.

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
