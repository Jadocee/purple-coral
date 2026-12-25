# What only the operator can do

The scripts set up and check everything they can reach. This page lists what
they cannot: settings outside the repository, values only the operator can
choose or create, and drills that need the hardware. Each item names the page
that gives its steps.

Recheck the network settings after any router firmware update or Omada
re-adoption.

## Outside the repository

| Where | Do | Steps |
|---|---|---|
| Router (ER7206) | Forward only `WG_PORT`/udp to the Pi. Advertise one resolver. Give the router no address in VLAN 20. Route `DMZ_SUBNET` via `PI_LAN_IP`. | gateway/docs/05-router.md §2 to §5 |
| Router | Let its management answer `ADMIN_SUBNET` alone, never `PI_LAN_IP`. Keep `ADMIN_SUBNET` out of the DHCP pool. | gateway/docs/05-router.md §1 and §11 |
| Router | Keep IPv6 off on the LAN: no router advertisements, DHCPv6 or delegated prefix. Block outbound 53 and 853 if the router can, with both resolvers exempt. | gateway/docs/05-router.md §1 and §2 |
| Router | Keep its reboot schedule as `ROUTER_REBOOT` in the Pi's `.env` gives it, Sunday at 04:00 as `.env.example` ships it. | gateway/docs/05-router.md §10 |
| Router and access point | Export both configurations after each change, encrypted, into `BACKUP_DEST/router/`. | gateway/docs/05-router.md §11 |
| Managed switch | Tag VLAN 20 to the Pi and the Proxmox host alone. | gateway/docs/05-router.md §4 |
| Access point | Bridge mode, with DHCP, DNS relay, UPnP and its VPN off. Rotate the passphrase if it is ever shared. | gateway/docs/05-router.md §10 |
| Proxmox host | Give `root@pam` a second factor. Prove its firewall, which `make proxmox-host` turns on from `.env`, from a phone outside `ADMIN_SUBNET`. | gateway/docs/08-proxmox.md §7 and §8 |
| Cloudflare | Keep `WG_HOST` DNS-only, never proxied, and give `DOMAIN` no address records. Make a scoped DNS-01 token, and a separate token for DDNS. | gateway/docs/01-install.md, Bring-up |
| Cloudflare Email Routing, with the aliases on | Make the aliases' own token. Open the link Cloudflare mails `EMAIL_FORWARD_TO`, at the first `make email` and after any change of mailbox. Send a message to an alias and see it arrive. Publish `v=DMARC1; p=reject` at the domain's `_dmarc`. | gateway/docs/01-install.md, "Email aliases" |
| Cloudflare Email Sending, with password recovery on | Make recovery's own token, with `Account:Email Sending:Edit` alone. While the account is on Workers Free, have each member open the link Cloudflare mails their address after `make email`, and each new member too. Run `make test-mail` and see it arrive. | gateway/docs/01-install.md, "Password recovery by email" |
| GitHub | Turn on Dependabot alerts (Settings, Advanced Security). GitHub then mails the owner of a known flaw in what `Cargo.lock` and `package-lock.json` pin, which neither Renovate nor its image scan reads. | renovate/docs/02-install.md, section 2 |
| healthchecks.io | Make a project whose integrations alert outside the house. Put a read-write API key of it in each host's `HEALTHCHECKS_API_KEY`, where setup makes that host's check, then revoke the key. Or make both checks by hand. | gateway/docs/01-install.md, "Being told when the Pi goes quiet" |
| Off-box storage | Make the bucket and its lifecycle rules, and for each host a key that can write but not delete. Keep the age key and the account's way in out of the house. | [backups.md](backups.md) §3 and §6, and gateway/docs/01-install.md, "Copying it off the device" |
| A NAS, if there is one | Let it pull the bucket nightly with a key that can only read, so a lost disk is restored from the house. | [backups.md](backups.md) §4 |

## Values in each host's `.env`

| Value | Hosts | Do |
|---|---|---|
| `ADMIN_SSH_KEYS` | every host | Put your public keys here before the host's next host step. The baseline installs them, and writes the SSH policy only once a key is in place. |
| `TRUSTED_ADMIN_NARROW` | the Pi | Prove a second way in, set it to 1, run `make dmz` and log in afresh from `ADMIN_SUBNET` before typing `keep` (gateway/docs/gaps.md, item 10). |
| `HOST_REBOOT_TIME` | the Pi | Choose the time. A reboot stops ingress, sign-in and the VPN. Empty, as it ships, an upgrade's reboot waits for the weekly reboot or a person, and `make smoke` fails after a week. |
| `ROUTER_REBOOT`, `WEEKLY_REBOOT` | the Pi | Set `ROUTER_REBOOT` to the router's reboot schedule, or empty for none. Keep `WEEKLY_REBOOT` clear of it, as `make validate` holds it, or empty it for no weekly reboot (gateway/docs/decisions.md, The Pi reboots once a week, after the router). |
| `BACKUP_AGE_RECIPIENT` | the Pi, from which each VM takes it | Answer setup's `agekey` step on a terminal, or run `make age-key`: have it make the key pair, or give the public half of your own. Store the private key it shows once in the password manager, and on paper or a USB stick kept out of the house, as nobody can make it again. The personal VM's install stops without the value ([backups.md](backups.md) §6). |
| `BACKUP_OFFBOX_REMOTE` | the Pi and the three service VMs | Set it, with the scoped key above. |
| `GHCR_USER`, `GHCR_TOKEN` | every host that runs an image made here | Leave both empty while the packages are public, as they are with the repository: each host pulls them with no token. Once they are private, give a classic token that can read packages and nothing else, which the gateway setup's `registry` step asks for and checks ([registry.md](registry.md)). |
| `AUTHENTIK_BOOTSTRAP_PASSWORD`, `WG_ADMIN_PASSWORD` | the Pi | Run `make authentik-password` and `make wg-easy-totp` from a terminal, as setup's `accounts` step offers. `make smoke` fails until both have run. Each gives its account a new password, shown once, so neither value opens anything ([secrets.md](secrets.md)). |
| `SSO_SEED` | the media and personal VMs | Pipe the Pi's `make vm-env VM=<the VM>` into the VM's `make env-import`, from the admin machine, as each VM's install page gives. It carries the Pi's `MEDIA_SSO_SEED` or `PERSONAL_SSO_SEED` with the other values the two share. Each VM derives its sign-in secrets from it, and its setup asks for it on a terminal while `.env` lacks it ([secrets.md](secrets.md)). |
| `EMAIL_ALIAS_DOMAIN`, `EMAIL_FORWARD_TO`, `EMAIL_CATCH_ALL` | the Pi | Optional. Choose a zone of the account that takes no mail elsewhere, the mailbox the aliases forward to and what becomes of an address with none. Empty, the aliases are off. |
| `EMAIL_SEND_FROM`, `CF_EMAIL_SEND_TOKEN` | the Pi | Optional, with the aliases on. Choose an address at `EMAIL_ALIAS_DOMAIN` for Authentik's mail, and give recovery's token. Empty, password recovery is off. |
| `CROWDSEC_ENROL_KEY` | the Pi | Give the CrowdSec console's account a second factor, then make the key there. Once the next `make reload` has sent the enrolment, accept the Pi on the console's Security Engines page, unless its Auto-enroll is on. |
| `DAWARICH_ADMIN_EMAIL` | the personal VM | Optional. Agree between the two of you whether Dawarich has an administrator, who can open the other's key and so everywhere they have been. `make places ADMIN=<address>` writes it, after that partner's first sign-in (personal/docs/02-install.md, section 10). Empty, as it ships, nobody is one. |
| `RENOVATE_TOKEN` | the Renovate VM | Make the token, as renovate/docs/02-install.md gives. Nothing runs without it. |

## On GitHub

- Leave `ESTATE_DOMAIN` unset while the repository is public. The hosts build
  the three images that carry the domain themselves ([registry.md](registry.md)).
  If it was ever set as a repository variable, delete it, then delete each
  Images run made since, whose log shows it to anyone.
- Name CI's job as a check that `main` requires. Its ruleset, `protect-main`,
  holds *Require status checks to pass* with no check named, so a release
  candidate can merge with CI failing. Add the check it reports,
  `ShellCheck, the estate's checks and validate.sh`, from GitHub Actions alone,
  so that nothing else can report a pass by that name. A pull request from any
  other branch skips the job, and a skipped job passes the rule. The rule's
  *Require branches to be up to date*, already on, then holds each release
  after the first until `dev` has `main`'s last merge, which the pull request's
  *Update branch* adds. An administrator's token still passes the rules
  ([the gateway's gaps](../gateway/docs/gaps.md), item 52).
- Archive the four repositories the estate came from.
- File the upstream requests in [upstream.md](upstream.md). Each one, once
  accepted, retires a patch.

## Drills and spares

- **Decrypt an off-box copy** with the private key, where it is kept, and
  restore it into a scratch install, quarterly. No host can, since no host
  holds the key (gateway/docs/01-install.md, "Copying it off the device",
  and [backups.md](backups.md) §5).
- **Whole-VM backups.** Provide the storage, a NAS share or a USB disk. Add
  the vzdump job, then run the first restore and record its time
  (gateway/docs/08-proxmox.md §12).
- **A cold spare Pi.** Buy a second Pi of the same model and keep it imaged
  and current. Rehearse the switch once and record the time
  (gateway/docs/01-install.md, "A cold spare").
- **The standby, if wanted.** Build the Zero and run its acceptance drills
  (gateway/docs/07-standby.md §8 and §11).

## Runs only a real host can make

Some changes have run only in the sandbox or against stand-ins. Each
directory's `docs/gaps.md` names them. Run each on its host, then close the
gap with what the run showed.
