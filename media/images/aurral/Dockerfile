# Aurral as the household runs it: upstream's image without cloudflared, and
# with a limit on wrong passwords at its Subsonic API.
# For a listen link with files, a friend's grant or a lounge, Aurral starts
# a Cloudflare quick tunnel to its own port (backend/services/shareLinks/
# tunnel.ts at v3.5.2), which would reach Aurral from the internet past the
# gateway, its sign-in and its LAN rule. Without the program, Aurral marks
# the tunnel unavailable and runs on. The build fails if upstream no longer
# puts cloudflared where it is removed from, or if any other copy is still
# on PATH.
# Aurral allows ten failed sign-ins a quarter hour at /api/auth/login, but
# its Subsonic API answers a wrong password with 200 and an error in the
# body, under no limit but the 5000 requests a quarter hour it allows an
# address (backend/routes/subsonic.ts, backend/app.ts and
# backend/middleware/rateLimit.ts at v3.5.2).
# patch-subsonic.mjs sends that API's one call of its authentication through
# subsonic-guard.mjs, which answers 429 to an address after ten wrong
# passwords, tokens or API keys in a quarter hour, keyed as Aurral keys its
# own limit. The build fails unless the call is found exactly once, in the
# function that answers with Subsonic's errors 40, 41 and 44, and the
# patched file parses.
# Nothing is fetched to build it. stacks/library.yaml builds this as
# media-aurral, tagged with the release upstream names: move the two
# together.
FROM ghcr.io/lklynet/aurral:3.5.2@sha256:3d00eb6d6d83842a39e511586b8bc292b46baabc1d55b2f998625e23354851ef AS upstream

FROM upstream
COPY subsonic-guard.mjs /app/backend/dist/estate-subsonic-guard.mjs
COPY patch-subsonic.mjs /tmp/patch-subsonic.mjs
RUN set -eu; \
    f=/usr/local/bin/cloudflared; \
    if [ ! -x "$f" ]; then echo "$f is missing: is this the release it was written for?" >&2; exit 1; fi; \
    rm -f "$f"; \
    if command -v cloudflared >/dev/null 2>&1; then echo "cloudflared is still on PATH at $(command -v cloudflared)" >&2; exit 1; fi; \
    node /tmp/patch-subsonic.mjs /app/backend/dist; \
    rm -f /tmp/patch-subsonic.mjs; \
    for m in /app/backend/dist/*.mjs; do node --check "$m"; done; \
    cd /app/backend/dist && node --input-type=module -e 'await import("./estate-subsonic-guard.mjs")'
