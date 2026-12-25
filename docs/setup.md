# Setting up the estate

The order to set the machines up in, from nothing, and what each step needs
before it. Each step is a page of its own, named here, and this page holds
none of their detail. Only the Pi is required: the Proxmox host, each VM and
the standby can come later, one at a time ([decisions.md](decisions.md), The
Proxmox host is optional, and each of its guests).

```mermaid
flowchart LR
  A["1. the router's<br/>addresses"] --> B["2. the Pi"]
  B --> C["3. the router's<br/>DNS and forward"]
  C --> D["4. WireGuard<br/>from away"]
  D --> E["5. Authentik"]
  E --> F["6. the Proxmox host"]
  F --> G["7. each VM"]
  E --> H["8. the standby"]
  G --> I["9. backups and drills"]
  H --> I
```

## What to have first

| What | For | Where |
|---|---|---|
| A machine to administer from, with an SSH key, at an address inside `ADMIN_SUBNET` | every host admits SSH from that range alone | [gateway/docs/05-router.md](../gateway/docs/05-router.md) §1 |
| A checkout of this repository on that machine | the scripts that travel over SSH to the Proxmox host | [README.md](../README.md), Checkouts |
| A Raspberry Pi 4, and Raspberry Pi OS Lite (64-bit) on its disk | the gateway | [gateway/docs/01-install.md](../gateway/docs/01-install.md), Bring-up |
| A zone on Cloudflare for `DOMAIN`, private, and another for `WG_HOST` | the certificate by DNS-01, and the one public record | [gateway/docs/01-install.md](../gateway/docs/01-install.md), Post-install, steps 5 and 6 |
| A connection whose router holds a public IPv4 address | WireGuard from away. `make wan` on the Pi says whether it does | [gateway/docs/02-networking.md](../gateway/docs/02-networking.md#the-endpoint-from-away) |
| Values only you choose: an alert topic, an off-box bucket | alerts and copies out of the house | [operator-checklist.md](operator-checklist.md) |
| A password manager, and paper or a USB stick kept out of the house | the private key that opens the backups, which the Pi's setup makes and shows once | [backups.md](backups.md) §6 |

## 1. The router's addresses

Reserve the Pi's address, and those the Proxmox host and its VMs will take,
outside the DHCP pool, and keep `ADMIN_SUBNET` out of it as well. The router
goes on advertising its own resolver until step 3.
[gateway/docs/05-router.md](../gateway/docs/05-router.md) §1, with
[gateway/docs/08-proxmox.md](../gateway/docs/08-proxmox.md) §1 for the plan's
addresses.

## 2. The Pi

Flash it, clone the estate to `/opt/selfhost` and run `make setup` in
`gateway/`. Its `env` step asks for `DOMAIN`, `ACME_EMAIL`,
`CF_DNS_API_TOKEN`, `WG_HOST` and `SECURITY_CONTACT`. Its `agekey` step makes
the key pair every host's backups are encrypted to, or takes the public half of
yours. `make wan` runs before setup as well, and finds the WAN address
`WG_HOST` will point at.
[gateway/docs/01-install.md](../gateway/docs/01-install.md), Bring-up. The
install ends by listing what is left, the steps below among it.

## 3. The router's DNS and forward

Once `make smoke` shows AdGuard answering: the Pi as the only resolver the
router advertises, VLAN 20, the static route to the DMZ and the one forward,
UDP `WG_PORT` to the Pi.
[gateway/docs/05-router.md](../gateway/docs/05-router.md) §2 to §5.

## 4. WireGuard from away

`make wan`, the A record for `WG_HOST` and a first peer tested on mobile data,
then `make wg-easy-totp`, unless setup's `accounts` step ran it.
[gateway/docs/02-networking.md](../gateway/docs/02-networking.md#the-endpoint-from-away),
and [gateway/docs/01-install.md](../gateway/docs/01-install.md), Post-install,
step 3.

## 5. Authentik

`make authentik-password`, unless setup's `accounts` step ran it, then sign in
at `https://auth.<domain>` as `akadmin` and enrol a second factor.
`make invite` adds each member of the household.
[gateway/docs/01-install.md](../gateway/docs/01-install.md), Post-install,
step 4.

## 6. The Proxmox host

Its page gives the order in short, from the firmware to whole-VM backups. The
Pi's `make setup` sets the host up over SSH once `PROXMOX_HOST` is set there,
and `make proxmox-host` on the Pi does the same later.
[gateway/docs/08-proxmox.md](../gateway/docs/08-proxmox.md), and §13 for the
Pi's side.

## 7. Each VM

The Pi's `make setup` offers to make and install each VM once the host is set
up, and `make proxmox-vm VM=<the VM>` on the Pi does so later, or takes a
stopped one's steps again
([gateway/docs/08-proxmox.md](../gateway/docs/08-proxmox.md) §10). That leaves
the reservation of its address on the router and its first run, app by app (its
`docs/02-install.md`, section 4).

By hand instead, one at a time and in any order. The apps VM is the smallest,
and the quickest proof of the path from the Pi to a guest. For Renovate's, run
the Pi's `make renovate-key` first, so its key reaches the VM with the rest. The
personal VM needs the Pi's `BACKUP_AGE_RECIPIENT`, which `make age-key` there
sets if setup's `agekey` step was passed over. For each:

1. Make it from the admin machine's checkout with `scripts/proxmox-vm.sh`
   ([gateway/docs/08-proxmox.md](../gateway/docs/08-proxmox.md) §10).
2. Set its `VM_*_HOST` in the Pi's `.env`, and `make reload` there.
3. Clone its directory and `tools/` on it (its `docs/02-install.md`,
   section 3).
4. From the admin machine, pipe the Pi's `make vm-env VM=<the VM>` into the
   VM's `make env-import`, which writes every value the two share
   ([decisions.md](decisions.md), A VM's shared values come from the Pi,
   through a pipe).
5. Fill in what is the VM's own, then `make setup` on it, and its first run
   app by app (its `docs/02-install.md`, sections 3 and 4).
6. Where its `COMPOSE_PROFILES` differs from the Pi's copy, set that copy and
   `make reload` on the Pi.

| VM | Its install |
|---|---|
| apps | [apps/docs/02-install.md](../apps/docs/02-install.md) |
| media | [media/docs/02-install.md](../media/docs/02-install.md), with its card handed over first ([media/docs/01-proxmox.md](../media/docs/01-proxmox.md), section 3) |
| personal | [personal/docs/02-install.md](../personal/docs/02-install.md) |
| renovate | [renovate/docs/02-install.md](../renovate/docs/02-install.md) |

## 8. The standby

Optional. Build `standby/` on a Pi Zero 2 W, then set `DNS_VIP` and
`STANDBY_LAN_IP` on the Pi and `make reload`.
[gateway/docs/07-standby.md](../gateway/docs/07-standby.md) §8.

## 9. Backups and drills

The off-box copies, the whole-VM backups and the first restore of each, timed.
[backups.md](backups.md), and the drills in
[operator-checklist.md](operator-checklist.md), which also lists what only you
can do outside the repository.

## Then

Each host runs `make smoke` daily and reports to `ALERT_URL`. Uptime Kuma, at
`https://status.<domain>`, shows every route, service and scheduled job.
Changing `.env` later is the gateway's
[01-install.md](../gateway/docs/01-install.md), "Changing `.env` after the
install", and on a VM, its `make reload`, with `make env-import` again where
a value it shares with the Pi changed.
