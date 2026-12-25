# Security

## What the gateway assumes, and where it is enforced

The gateway authenticates on the VM's behalf: `chain-household` gives every
route here to the LAN and to WireGuard, behind an Authentik session with its
second factor. That means something only if the VM cannot be reached around
it, and the gateway's own docs/03-security.md says so: "If
`${VM_APPS_HOST}:8080` answers anyone on the LAN, the authentication is
decorative." It matters more here than anywhere: SearXNG, BentoPDF,
IT-Tools, CyberChef and PrivateBin ask nobody who they are, so on this VM
forward authentication is the lock, not one of two. The Pi cannot enforce
that: LAN traffic to the VM never crosses it. This VM's firewall
does, and this directory declares it.

| Layer | Stops | Proven by |
|---|---|---|
| Proxmox's firewall around the VM, from `make proxmox-firewall` (docs/01-proxmox.md, section 6) | root on the VM, which can rewrite every layer below: anything sent into the LAN but `DNS_SERVERS`' 53 and the Pi's 443 and 3128, anything over IPv6, broadcast or multicast, a packet sent as another address or MAC, and every LAN host but the Pi, `ADMIN_SUBNET`'s SSH and ping, and `OMADA_DEVICES` at the controller's ports, reaching the VM at all | `validate.sh` walks the file over some 5,500 flows, at every port and protocol a rule names as well as a fixed set that includes every published port, from and to every address a rule names, each in its own family, IPv6 included. Smoke test: the Pi's 80, which it answers every LAN host, does not answer the VM while its 443 does, and no IPv6 neighbour answers `ff02::1`, as one can through the VM's own table (the estate's docs/decisions.md, A VM's own firewall lets its IPv6 check fail) |
| Ports bind to `VM_APPS_HOST` | publishing on an address the firewall does not guard | `validate.sh` fails any other binding, and a port with no single number |
| Input chain: the published ports from `@pi` only, where the account's relay listens, and the Omada controller's from `@omada` | every LAN host but the Pi, at every published port, including ports added later, and every host but the Omada devices at the controller's | the check below, from a LAN client. `validate.sh` walks both tables, as the kernel evaluates them, and fails any other source reaching a published port |
| Forward chain: nothing forwarded at all | a LAN host routing to container addresses, which are the account's namespace's alone, or through the VM to another LAN host | the same walk |
| Input chain: drop by default, SSH from `@ssh_from` on `LAN_IF` alone | every LAN host but the Pi and `ADMIN_SUBNET` reaching a service on the VM itself, sshd included | `validate.sh` fails the chain's policy anything but drop, and walks every flow to the VM (TCP, UDP, ICMP of a type the chain does not list, and other protocols) from the LAN over IPv4 and IPv6. The check below tests it too |
| Table inet apps_netns, inside the account's network namespace: drops within each bridge and both ways between the two, ahead of netavark's own chain | one container reaching another, on its network or the other, which Podman has no option against on one network | `validate.sh` requires each drop with no rule ahead of it that could take the traffic first, and its walk fails any flow from one container to another. Each unit with a network applies the table as its container starts, since the namespace, its rules with it, goes with the last container. Smoke test: a probe on each network opens no container's address |
| A published port is no way between containers | a container reaching another through a port at `VM_APPS_HOST`, which pasta answers inside the namespace with its own copy of that address, where nothing listens, and which the VM's output chain refuses the account besides | Smoke test: a probe on each network opens no published port, each first opened from the VM itself |
| `br_netfilter`, with `net.bridge.bridge-nf-call-iptables` at 1 | traffic within a bridge passing the namespace's drops unseen | `host-prep.sh` loads and persists both, and the namespace inherits them. Smoke test reads it in the namespace |
| `apps_direct`: the web alone, in the namespace's table, and again in the VM's output chain by the account's UID | SearXNG's image proxy, changedetection.io or the Omada controller reaching the router at its LAN address, the NAS, Proxmox or the Pi, whatever a result, a redirect or a DNS answer names. Mail, SSH or a tunnel on any other port. DNS to any resolver but `DNS_SERVERS` | `validate.sh` walks both tables against `smoke.sh`'s classes, with the home ranges fixed whatever `@private` says. Smoke test: 1.1.1.1 answers on 443 and not on 53, no answer comes from it directly, names resolve through `DNS_SERVERS` and the Pi's 443 and 80 refuse it. Each refusal is held to the VM itself opening the same target |
| `apps_ingress`: no egress | the static tools, PrivateBin and ConvertX reaching anything at all | the same walk. Smoke test: no internet, no Pi, no resolver, no name |
| Only SearXNG, changedetection.io and the Omada controller on `apps_direct` | a service gaining a way out by joining it | `validate.sh` (`EGRESS`) |
| Undeclared bridges dropped, Podman's own `podman0` among them | a container on a network nobody declared | `validate.sh` compares the stacks, `APPS_NETWORKS` and the template, and its walk fails a stand-in bridge that sends or receives anything |
| The account's own sockets, for an ad hoc `podman run` as the account or a build's steps, which leave through pasta: DNS to `DNS_SERVERS` and the web, nothing at home | a troubleshooting container, or a build step running a package's install script, reaching the router, the NAS, Proxmox, the Pi or a published port here around forward authentication | `validate.sh`'s walk of the output chain, by the account's UID. Root's Podman runs nothing here, and the forward chain gives its `podman0` no way out |
| Read-only, a numeric account other than root's, every capability dropped, `no-new-privileges` | a compromised process rewriting the programs it runs, raw sockets on a bridge, privilege gained after start | `validate.sh`, on both resolved models. The stack, run, showed `CapEff` zero and `touch /` refused in every container |
| `CONFIG_ROOT`'s folders given their owner by file descriptor, never through a link | a process running as the stack's account, a container that escaped among them, putting a link where a folder was, and `make reload` then handing the link's target, `/etc` say, to that account | A link put at `privatebin` as the account stopped the host step, with `/etc` unchanged (docs/records.md, under the trees) |
| The settings that keep each app closed, pinned | ConvertX taking registrations, giving two browsers one identity or losing its cookie's Secure flag. changedetection.io reporting home, reading `file://` or a reserved address. SearXNG's limiter, its public mode, POST or the image proxy off | `validate.sh` (`PINS`, `ABSENT`, and SearXNG's settings). Smoke test: ConvertX gives two visits two identities and its `/register` sends visitors to sign in, changedetection.io's API refuses a request without its key, and SearXNG's limiter is off |
| Secrets in `.env` alone | a key in git, or SearXNG on upstream's published default | `validate.sh` fails a `secret_key` in SearXNG's settings and any secret's value in a stack file or `config/`. Smoke test: SearXNG signs with `.env`'s key, compared by HMAC, never printed |
| Each published port the account's relay alone, `rootlessport`, on `VM_APPS_HOST` | another listener taking a port the Pi is admitted to | Smoke test: every published port is held by the account's relay |
| Firewall compared live and at boot, not by file alone | a rule deleted from the running table reading as correct. A next boot that loads no table, or whose stop flushes the whole ruleset | `firewall.sh --check`. Smoke test |
| Firewall values checked where they are applied | a second Pi, a wide admin range or a Pi or resolver at an unspecified, loopback, link-local or reserved address. `nft -c` accepts each, and `make firewall`, which skips `validate.sh`, would carry it into the ruleset | `firewall.sh` refuses them before it renders, `--check` included, by the rules `validate.sh` applies (`firewall_values` in `scripts/lib.sh`) |
| `.env` readable by its owner alone, mode 600 | every local account reading every secret in it, once a restore decrypted with a redirect, or a copy, has left it at the umask | `validate.sh` fails any other mode. The env step, which `make reload` runs before it, sets 600 again |

Each negative "smoke test" row was made to fail on purpose against stand-ins
for the LAN, the Pi and the internet, but those docs/records.md lists as not
run. docs/decisions.md says what `validate.sh`'s walk of the firewall does
not see.

## Why forward authentication is the lock here

From the VM, the Pi is one address, and it stands for more than Traefik.
wg-easy masquerades every WireGuard peer to `PI_LAN_IP` before it reaches the
LAN, and Podman masquerades the Pi's containers. A peer the gateway let
through could therefore open `http://192.168.0.21:8081` directly, and the VM
would see the same source as a request Traefik forwarded after Authentik
approved it.

The media VM answers that by giving each admin app its own login behind
forward auth. Here most apps have none to give: BentoPDF, IT-Tools and
CyberChef are static pages. SearXNG, PrivateBin and ConvertX ask nobody,
and only changedetection.io asks a password. So the gateway closes the gap
from its side: it
drops WireGuard peers to every private address at home, this VM's included,
so a peer reaches the stack through Traefik and Authentik and nothing else.
What is left is a container on the Pi itself, which still arrives as
`PI_LAN_IP` ("What remains", below).

## Checking it from the LAN

The VM cannot test its own forward chain: it is the destination, and its own
connections are never forwarded. From any LAN machine that is not the Pi:

```bash
nc -vz -w3 192.168.0.21 8080    # SearXNG: must time out
nc -vz -w3 192.168.0.21 8081    # BentoPDF: must time out
nc -vz -w3 192.168.0.21 8085    # ConvertX: must time out
nc -vz -w3 192.168.0.21 22      # SSH: times out unless this machine is in ADMIN_SUBNET
ping -c2 -W2 192.168.0.21       # times out unless this machine is in ADMIN_SUBNET: Proxmox's firewall
curl -sI https://search.${DOMAIN} # through the Pi: 302 to Authentik's sign-in, or 200 with a session
```

From a WireGuard peer all five must time out, SSH and ping included, and
`https://search.${DOMAIN}` must send the browser to Authentik's sign-in.

On the VM itself, an ad hoc `podman run` as the account leaves through
pasta as the account's own sockets, as each step of a build does. The VM's
output chain holds them to DNS through `DNS_SERVERS` and the web, never an
address at home and no container here, which `validate.sh`'s walk holds it
to as well. Root's Podman runs nothing here, and has no way out. Test the
LAN from the VM, then, not from a container on it:

```bash
../tools/stack.sh . podman run --rm docker.io/library/alpine:3.25.1 nc -z -w 5 1.1.1.1 443      # connects: the web
../tools/stack.sh . podman run --rm docker.io/library/alpine:3.25.1 nc -z -w 5 192.168.0.2 443  # must fail: home, the Pi included
```

## What remains

- **Anything on the Pi reaches the stack as the Pi does.** A compromised
  container on the Pi reaches every port here around forward auth, and most
  of these apps then ask nothing. What stands there is the gateway's own
  hardening of its containers.
- **Direct egress is the web.** A compromised SearXNG, changedetection.io
  or Omada controller cannot reach the LAN or leave on another port, and
  can still reach any public address on 80 and 443. With root on the VM it
  would meet Proxmox's firewall, which grants the public internet on any
  port.
- **An ad hoc container reaches the web.** What the account starts outside
  the declared networks, a container run by hand or a build's steps, is
  held to the resolvers and the web, never home, as `apps_direct` is, so a
  build that fetches from another port fails here. Within that, it can
  reach any public address on 80 and 443.
- **Two services fetch on a member's behalf.** SearXNG's image proxy fetches
  an image a result names, from the home's address, and changedetection.io
  any public page a member gives it. Each is held to public addresses by the
  firewall, whatever the URL, a redirect or a DNS answer says. The router's
  own WAN address is public to this firewall and to Proxmox's, so a URL
  naming it reaches the router from inside. What refuses the VM there is
  the router's admin interface answering `ADMIN_SUBNET` alone (the gateway's
  docs/05-router.md, section 11).
- **changedetection.io checks certificates only as built here.** Upstream's
  fetcher takes any certificate at its pin. The image built here checks each
  against the CA bundle it carries, so a page whose certificate fails is
  refused and nothing it served is recorded or sent (images/changedetection,
  docs/decisions.md). Upstream's image run instead would take any
  certificate again. The firewall keeps every fetch off every address at
  home either way.
- **The search engines see the home's address**, and a household is small.
  SearXNG keeps the devices out of it, not the house (docs/decisions.md). A
  search typed with no Authentik session is logged once, on its way to the
  sign-in, by the gateway's `authentik-outpost` router. Its `searxng` router
  logs none, and any copy shipped off the Pi blanks it (the gateway's
  docs/decisions.md).
- **ConvertX trusts the gateway's sign-in alone.** Anything that reaches
  its port converts, as no account is asked. The VM's firewall admits the
  Pi alone, and the gateway's `validate.sh` fails ConvertX's route on any
  chain without forward authentication. Each browser's files are its own,
  under an identity signed with `CONVERTX_JWT_SECRET` and kept for a day, so
  a member on another device does not see them (docs/decisions.md).
- **changedetection.io's password is shared too.** Every member who knows
  `.env`'s may change its watches and its notifications, whose URLs often
  carry a credential of wherever they notify. A member signed in to the
  gateway without it can do neither, and `make smoke` fails a
  changedetection.io that answers without it.
- **The Omada controller holds the network's keys.** Its database and its
  backups hold every SSID's passphrase and the devices' own account, so
  whoever takes it can reconfigure the access point and the switch. Its
  interface is on `chain-admin-sameorigin`, behind its own sign-in, and its
  device ports answer `OMADA_DEVICES` alone. That is an address, which any
  LAN host could take while a device is off, so a stranger posing as a
  device reaches those ports and nothing else: they speak TP-Link's own
  protocol, which adopts nothing the controller was not asked to.
- **Through the Pi's 443 the VM itself is one more LAN client**, Proxmox's
  firewall or not. No container here reaches it. Traefik admits the VM to
  every route a LAN device reaches, each behind Authentik. The gateway's
  recovery tools are the exception: Traefik's dashboard, which has no login,
  and AdGuard and wg-easy, which ask for no second factor, refuse this VM by
  its address with a 418, which `make smoke` checks.
- **Proxmox's firewall is copied by hand.** Nothing on the VM may write to
  the host, so the host's file can lag `.env`. `make smoke` fails a lag that
  moves the Pi, the resolvers or the VM's address. A changed `ADMIN_SUBNET`
  shows as SSH refused.
- **Images come from their publishers.** Every tag is exact, and a pin is
  moved by a decision (`make check-tags` reports drift). A publisher that
  re-pushes a tag is trusted to have pushed what it says.
