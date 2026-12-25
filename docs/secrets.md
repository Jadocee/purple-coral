# Secrets: where each lives, who can read it and how to rotate it

Every secret starts in a host's `.env`, mode 0600 and never committed. From
there it reaches its consumer in one of two ways.

- **As a file**, wherever the application reads one. `host-prep.sh` writes it
  under `/etc/selfhost-<host>/`, owned by root and readable by the consuming
  container's group alone. The container reads it from `/run/secrets` through
  a setting of its own (`*_FILE`, or Authentik's `file://`). On the Pi,
  `scripts/secret-files.sh` writes these files. The host step runs it, and so
  does everything that starts a consumer: `make up`, `render`, `restart` and
  `update`, the stack step, a restore, a reinstall's backup and each standby
  sync.
- **In the environment**, where the application reads the secret nowhere else,
  or where its row below says why a file is not used. `podman inspect` shows it
  to root, to the stack's account on a rootless VM and to anything that reads
  Podman's socket through a proxy allowing container inspect. On the Pi, that is
  Vector and Dozzle. On the media VM, it is its Dozzle agent. It is also in
  `/proc/<pid>/environ`, readable by root and the container's own user.

A secret below marked *file* is checked. The gateway's `make validate` fails
a service whose environment carries its value, and `make smoke` fails a
running container that does. `make validate` also fails such a value holding
a `$`, since the file holds it as written where the stacks expanded it: give
it a new value, by the procedure its row names. It fails quotes, blanks and
comments around a value in any key.

A stack that does not come up prints the last lines its units logged, with
`[hidden]` in place of each secret `.env` holds and of what looks like one
(`tools/stack-why.py`). `make logs` and `journalctl` hide nothing, so read what
they show before sharing it.

## The Pi (gateway/)

| `.env` key | Read by | How | Rotating it |
|---|---|---|---|
| `AUTHENTIK_SECRET_KEY` | Authentik's server and worker | *file*: `/etc/selfhost-gateway/secrets/authentik/secret_key` | Every session and every token signed with it ends: the household signs in again. [Procedure A](#a-a-file-the-gateway-writes) |
| `PG_PASS` | Authentik's Postgres, once, as it makes the cluster. Authentik's server and worker | *file*: `…/secrets/postgres/pg_pass` and `…/secrets/authentik/pg_pass` | The server keeps the password it was made with, so the role changes first. [Procedure B](#b-a-database-password) |
| `CF_DNS_API_TOKEN` | Traefik, for the ACME DNS challenge | *file*: `…/secrets/traefik/cf_dns_api_token`, through lego's `CF_DNS_API_TOKEN_FILE` | Make the new token in Cloudflare (Zone · Zone · Read and Zone · DNS · Edit, on `DOMAIN`'s zone alone), then Procedure A for `traefik`, then revoke the old one |
| `DOZZLE_AGENT_CERT`, `DOZZLE_AGENT_KEY` | Dozzle | *file*: `/etc/selfhost-gateway/dozzle-pair/` | `scripts/dozzle-pair.sh` makes a new pair. Copy it to each agent's `.env` ([gateway/docs/01-install.md](../gateway/docs/01-install.md)) |
| `CF_DDNS_API_TOKEN` | the DDNS updater and `scripts/wg-record.py`, which holds the record DNS-only | *file*: `…/secrets/ddns/api_token`, through its `CLOUDFLARE_API_TOKEN_FILE`. The script reads `.env` | A token on `WG_HOST`'s zone alone, which can edit that zone and nothing else. New token in Cloudflare, `.env`, `make reload`, revoke the old |
| `ADGUARD_PASSWORD` | The scripts that ask AdGuard anything. adguardhome-sync, while a standby sync runs | `.env`, and *file*: `…/secrets/sync/origin_password`, through its `ORIGIN_PASSWORD_FILE` | AdGuard keeps a hash of it in its own file, which changes first, then `.env` ([gateway/docs/01-install.md](../gateway/docs/01-install.md#post-install), step 1). Each sync writes its file before it runs |
| `STANDBY_ADGUARD_PASSWORD` | The same, for the standby's AdGuard | `.env`, and *file*: `…/secrets/sync/replica1_password`, through its `REPLICA1_PASSWORD_FILE` | [The standby's](#the-standby-standby) `make reload` first, then `.env` here and `make standby-sync` |
| `NTFY_PASSWORD`, `NTFY_READER_PASSWORD` | ntfy, which hashes them at each start: `estate` may only publish, by the first, and `reader` only read, by the second. Every host that sends an alert, since `ALERT_URL` and `HOUSEHOLD_ALERT_URL` carry the first | *file*: `…/secrets/ntfy/estate` and `…/secrets/ntfy/reader` | Empty it in `.env`, `make ntfy`, which makes another and points both URLs at it, then `make reload`. Carry new URLs to each VM by `make vm-env` and to the Proxmox host by `make proxmox-host`. For `reader`, sign each phone in again ([gateway/docs/01-install.md](../gateway/docs/01-install.md#being-told-when-something-fails)) |
| `CF_EMAIL_API_TOKEN` | `tools/email-aliases.py`, in setup's `email` step, `make email`, the alias targets and `make smoke`, which send it in a header | `.env` alone: no container's environment and no command line | A token with Zone · Zone · Read, Zone · Zone Settings · Edit and Zone · Email Routing Rules · Edit on `EMAIL_ALIAS_DOMAIN`'s zone alone, and Account · Email Routing Addresses · Edit on its account. New token in Cloudflare, `.env`, `make email`, revoke the old. The aliases forward throughout, since Cloudflare holds them ([gateway/docs/01-install.md](../gateway/docs/01-install.md#email-aliases)) |
| `CF_EMAIL_SEND_TOKEN` | Authentik's worker, as Cloudflare Email Sending's SMTP password, reading it again for each message it sends. `tools/email-aliases.py`, in setup's `email` step, `make email` and `make smoke`, which send it in a header | *file*: `…/secrets/authentik/email_token`, written empty while `EMAIL_SEND_FROM` is | A token with Account · Email Sending · Edit on `EMAIL_ALIAS_DOMAIN`'s account alone. New token in Cloudflare, `.env`, `make reload`, which writes the file the next message reads, then revoke the old. Recovery mail fails between a revoke and the reload ([gateway/docs/01-install.md](../gateway/docs/01-install.md#password-recovery-by-email)) |
| `CROWDSEC_BOUNCER_KEY`, `CROWDSEC_FIREWALL_BOUNCER_KEY` | CrowdSec (`BOUNCER_KEY_*`), Traefik's plugin, the firewall bouncer | environment | `.env`, `make reload`. CrowdSec registers each bouncer under its key as it starts. A key changed on a running install: `sudo podman exec gw-crowdsec cscli bouncers delete traefik` (or `firewall`), then `make reload` |
| `LOG_REMOTE_TOKEN` | Vector, in the header it sends `LOG_REMOTE_URL` with the logs | config-render's environment, and Vector's `remote.yaml` that it renders, which root alone reads | New token at the service, `.env`, `make reload`, revoke the old |
| `CROWDSEC_ENROL_KEY` | `crowdsec-setup.sh`, which sends it in the enrolment's body | `.env` alone: no container's environment and no command line | Read only to enrol. A new key from the console replaces it, and the enrolment made stays as it is |
| `HEALTHCHECKS_API_KEY` | `tools/healthchecks.py`, in setup's heartbeat step, which sends it in a header | `.env` alone, until the step stores `HEARTBEAT_URL` and empties it | Read once. Revoke it in the healthchecks.io project once the step has run: the check stays, and `HEARTBEAT_URL` is what pings it |
| `PERSONAL_SSO_SEED`, `MEDIA_SSO_SEED` | No container. `tools/sso-secret.py` derives each client secret from its VM's seed, here in the `sso` step and on the VM, which holds the seed as `SSO_SEED` | `.env` alone, here and on its VM | Every secret derived from it changes with it. Empty the seed and its secrets here and `make reload`, then pipe this Pi's `make vm-env` into the VM's `make env-import`, which carries the new seed and secrets, and its `make reload` ([gateway/docs/01-install.md](../gateway/docs/01-install.md)) |
| `*_OIDC_CLIENT_SECRET` | Authentik's worker, for its blueprints' `!Env`. Each VM's application, as its `*_SSO_CLIENT_SECRET` | environment: a blueprint could read a file, but an empty one would leave the client without a secret ([gateway/docs/decisions.md](../gateway/docs/decisions.md)) | Derived from its VM's seed on both sides, so it moves with the seed. To move one alone, set the same value in both `.env` files, which keep a value set: the Pi's `make reload` re-applies the blueprints, then the VM's `make reload` |
| `AUTHENTIK_BOOTSTRAP_PASSWORD` | Authentik's worker, on a database not yet set up | environment | Read once. After setup `make authentik-password` gives `akadmin` a new password, shown once, and puts a random value here, so neither `.env` nor the worker's environment holds a password that works |
| `GOOGLE_CLIENT_SECRET`, `APPLE_PRIVATE_KEY`, `GITHUB_CLIENT_SECRET` | Authentik's worker, for the sign-in with each provider | as the client secrets above | A new one at the provider, `.env`, `make reload`, which applies the blueprints again, then revoke the old |
| `WG_ADMIN_PASSWORD` | wg-easy, as `INIT_PASSWORD`, on its first start | environment | Read once. After setup `make wg-easy-totp` turns on TOTP and gives `admin` a new password, shown once, so this value opens nothing. Leave it: the live password never belongs here, where a reload would put it in the container's environment |
| `UPTIME_KUMA_PASSWORD` | `scripts/uptime-kuma.sh`. The push tokens derive from it | `.env` alone | Change it in Kuma's settings first, or `.env` no longer opens Kuma. Then `.env`, then `make reload`, which moves the push tokens with it |
| `RENOVATE_STATUS_KEY` | `scripts/updates-summary.sh`, which signs in to the Renovate VM with it and can read one document there | `.env` alone | `make renovate-key RENEW=1`, then its public half on the VM ([gateway/docs/04-services.md](../gateway/docs/04-services.md)) |
| `GHCR_TOKEN` | `tools/images.sh`, which hands it to `podman login` on standard input | `.env`, here and on each VM, and Podman's login under `/run` until the next reboot | A new classic token with `read:packages` alone, `make registry`, `make vm-env` to each VM, then revoke the old ([registry.md](registry.md)) |

## The standby (standby/)

Its AdGuard account's password is rendered into AdGuard's configuration, and
`HEARTBEAT_URL`, `ALERT_URL` and `HEALTHCHECKS_API_KEY` are read by host
scripts alone: no container's environment holds a secret. The key is read
once, as on the Pi. Rotating the AdGuard password is the standby's
`make reload`, then the same value in the gateway's `STANDBY_ADGUARD_PASSWORD`
and its `make standby-sync`.

## The VMs (media/, apps/, personal/)

gluetun's WireGuard key and qui's session secret on the media VM are files
(`/etc/selfhost-media/`). Every other secret is read from the environment,
because the application reads it nowhere else. A database server could take its
password from a file (`POSTGRES_PASSWORD_FILE`), but the application beside it
holds the same value in its environment, so that alone would move nothing out of
reach.

What protects them is each VM's firewall, Proxmox's around it and the fact that
only root (or the stack's account on a rootless VM) can inspect the containers.

| Kind | Examples | Rotating it |
|---|---|---|
| A database password | `JELLYSTAT_DB_PASSWORD`, `DISPATCHARR_DB_PASSWORD`, `GHOSTFOLIO_DB_PASSWORD`, `INBOX_ZERO_DB_PASSWORD`, `NAMETAG_DB_PASSWORD`, `OPENNUTRITION_DB_PASSWORD`, `DAWARICH_DB_PASSWORD` | [Procedure B](#b-a-database-password), then the VM's `make reload` |
| A signing key or salt | `JELLYSTAT_JWT_SECRET`, `CONVERTX_JWT_SECRET`, `SEARXNG_SECRET`, `GHOSTFOLIO_JWT_SECRET`, `INBOX_ZERO_AUTH_SECRET`, `NAMETAG_AUTH_SECRET` | `.env`, `make reload`: sessions signed with the old one end |
| A secret two containers share | `INBOX_ZERO_INTERNAL_API_KEY`, `INBOX_ZERO_CRON_SECRET`, `INBOX_ZERO_PUBSUB_TOKEN`, `INBOX_ZERO_KV_TOKEN`, `INBOX_ZERO_CACHE_PASSWORD`, `DISPATCHARR_REDIS_PASSWORD`, `DAWARICH_CACHE_PASSWORD` | Empty it in `.env` and `make reload`, which generates another and restarts each container that holds it |
| A secret one container presents to itself | `NAMETAG_CRON_SECRET`, which the VM's timer sends to Nametag from inside its container | Empty it in `.env` and `make reload`, which generates another and restarts Nametag |
| A key that encrypts stored data | `HOMARR_SECRET_ENCRYPTION_KEY`, `INBOX_ZERO_EMAIL_ENCRYPT_SECRET` and `_SALT`, `DAWARICH_SECRET_KEY_BASE` | Not rotated in place: what it encrypted (Homarr's integration secrets, each mailbox's Google tokens and the keys Dawarich holds for other services) is unreadable under a new one. Export, rotate and re-enter, or for Inbox Zero, link each mailbox again. Dawarich's signs its sessions too |
| A phone's key to Dawarich, which is in its database and not in `.env` | the one under **Account, API access**, 64 hexadecimal characters | **Generate new API key** on the same page, then scan the code again with each phone ([personal/docs/02-install.md](../personal/docs/02-install.md), section 10) |
| A salt users' tokens are checked against | `GHOSTFOLIO_ACCESS_TOKEN_SALT` | Every security token issued under it stops working: sign-in through Authentik is unaffected |
| A password a script signs in with | `AUDIOBOOKSHELF_ADMIN_PASSWORD`, which `make audiobooks` presents at every run | Change it in Audiobookshelf's own settings first, then the same value in `.env`, or `make audiobooks` is refused |
| An application's API key | `SONARR_API_KEY`, `RADARR_API_KEY`, `JELLYFIN_API_KEY`, `SEERR_API_KEY` | Regenerate it in the application's own settings, then the same value in `.env`, and `make reload` for the clients that read it |
| A client secret, and the seed it is derived from | `SSO_SEED`, `HOMARR_SSO_CLIENT_SECRET`, `ACTUAL_SSO_CLIENT_SECRET`, `OPENGYM_SSO_CLIENT_SECRET` | As the Pi's `*_SSO_SEED` and `*_OIDC_CLIENT_SECRET`, above |
| A Google credential | `INBOX_ZERO_GOOGLE_CLIENT_SECRET`, `INBOX_ZERO_PUBSUB_KEY` | The client's secret is reset under its client in the Google Cloud console. The relay's key is deleted under its service account, and `make inbox-google` makes another ([personal/docs/02-install.md](../personal/docs/02-install.md), section 7). Then `.env` and `make reload` |
| A model provider's key | `INBOX_ZERO_LLM_API_KEY` | Revoke it at the provider, make another, `.env`, `make reload` |
| A bank's token | `HOUSEHOLD_A_UP_TOKEN`, `HOUSEHOLD_B_UP_TOKEN` | Revoke it in the Up app, make a new one, `.env`, `make reload` ([personal/docs/06-household.md](../personal/docs/06-household.md)) |

## Renovate's VM (renovate/)

One secret, read from the environment because Renovate reads its token
nowhere else.

| `.env` key | Read by | How | Rotating it |
|---|---|---|---|
| `RENOVATE_TOKEN` | Renovate, for the length of one run | environment, for one run | Before it expires, which `make smoke` fails a week ahead, make a new fine-grained token on this repository alone, with the permissions [renovate/docs/02-install.md](../renovate/docs/02-install.md), section 2, lists. Put it in `.env`, run `make smoke`, then revoke the old one. The fallback workflow's repository secret moves the same way |

Between runs the token is in `.env` alone. For a run, `scripts/run.sh`
exports it and `stack_run` writes the run's environment to a file only the
account can read, for `podman run --env-file`, and removes it after. So the
token is on no command line. During a run, the remote of Renovate's clone
carries it on a tmpfs that goes with the container, so it reaches no disk,
as the VM has no swap. `make smoke` hands it to curl on standard input.

## Procedures

### A. A file the gateway writes

```bash
# on the Pi, in gateway/: the new value in .env, then
sudo ./scripts/secret-files.sh     # rewrites only the files that differ
../tools/stack.sh . restart authentik-server authentik-worker   # or: traefik
make smoke
```

`secret-files.sh` replaces each file by a rename. The containers bind the
directory, not the file, so a restarted container reads the new value.
`make up` also writes the files, and restarts each running unit that binds a
file written since it started (`stack_stale` in tools/podman.sh).

### B. A database password

The server keeps the password the role was made with, since
`POSTGRES_PASSWORD_FILE` and its peers are read only when the cluster is
first made. So change the role first. Pass the password on standard input,
never as an argument, which every local user can read in the process list.

```bash
# Postgres, with the Pi's Authentik as the example and the new value already in .env.
# Read as written, as the scripts read .env: sourcing it runs whatever any
# value holds after a blank. Single quotes are doubled for the SQL.
pg_pass="$(sed -n 's/^PG_PASS=//p' .env | tail -n 1)"
printf "ALTER ROLE authentik PASSWORD '%s';\n" "${pg_pass//\'/\'\'}" |
  sudo podman exec -i gw-authentik-postgres psql -U authentik -d authentik -q
sudo ./scripts/secret-files.sh
../tools/stack.sh . restart authentik-postgres authentik-server authentik-worker
```

On a VM, use the stack's own role, container and clients: Jellystat's,
Dispatcharr's, Ghostfolio's, Inbox Zero's, Nametag's, openNutrition's or
Dawarich's Postgres. Then run `make reload`. Ghostfolio's, Nametag's and
openNutrition's passwords travel in a URL unescaped, so `make validate` takes
only 32 or more lowercase hex characters for them and for Dawarich's, as
`openssl rand -hex 16` makes. When typing the SQL by hand, double any single
quote in the password.
