# Inbox Zero as the couple run it: upstream's image with the settings its
# pages carry written in at build, and two helpers of the estate's own beside
# it, all run as the stack's account on a read-only root.
#
# Upstream builds its pages and its server with a placeholder for each of
# eleven NEXT_PUBLIC_ settings and rewrites them, in place, at every start
# (docker/scripts/start.sh at 2.30.0). A read-only root refuses that, so this
# build runs upstream's own rewrite once, with the origin the household
# reaches it at and the features it uses. The rewrite reaches the server's
# code as well as the pages', so the container's environment cannot change
# any of the eleven, and the stack sets none (make validate). The image holds
# the origin: tools/images.sh builds it on the VM for the domain .env names.
#
# kv.mjs answers the HTTP protocol Inbox Zero's Redis client speaks from the
# stack's Valkey, and relay.mjs pulls Gmail's notifications and makes the
# scheduled calls, so nothing outside reaches the VM. sso.mjs writes the
# household's Authentik client into the database before the server starts,
# and sign-in.html, where /login now leads, signs in through it and goes on
# to connecting a mailbox. Their tests run in the build, so an image whose
# helpers fail them is never made.
# stacks/inbox.yaml builds this as personal-inbox-zero, tagged with the
# release upstream names: move the two together.
FROM ghcr.io/elie222/inbox-zero:2.30.0@sha256:e9970c499a79b8a15bbab21363d1b87ea247c75b2721f036c7cee0e2c78d1fcc AS upstream

# The site stage rewrites. The image is upstream's with only the files that
# stage changed copied over it. Each placeholder is decided here, and the
# build fails on one it does not know, as a new release's would be: what it
# switches must be read first. It fails too when the origin is not an HTTPS
# address, when the pages hold no placeholder, and when one is left after the
# rewrite. Each file and its directories keep the owner and mode upstream
# gave them.
#   BYPASS_PREMIUM_CHECKS     every feature without a subscription, as upstream
#                             means a self-hosted one to be
#   WEBHOOK_ACTION_ENABLED    off: a rule, or the assistant persuaded by a mail
#                             it read, could post mail anywhere on the internet
#   DIGEST_ENABLED            off: only Resend's service sends digests
#   INTEGRATIONS_ENABLED      off: each connector, Notion's and the rest, needs
#                             an OAuth app of its provider's that is not made
#   MEETING_BRIEFS_ENABLED    off: briefs need a linked calendar and a scheduled
#                             call the relay does not make
#   CLEANER_ENABLED           off, upstream's default for a self-hosted one
#   AI_MODEL_SETTINGS_DISABLED  the model is the household's choice in .env:
#                             nobody stores a key or a provider of their own
#   EMAIL_SEND_ENABLED, AUTO_DRAFT_DISABLED, SELF_HOSTED_LOGIN_FOOTER_TEXT
#                             upstream's defaults: replies are sent and drafted
FROM upstream AS site
# The origin the household reaches Inbox Zero at, https://inbox.${DOMAIN}.
ARG ORIGIN
RUN set -eu; \
    case "${ORIGIN}" in https://?*) ;; *) echo "ORIGIN is '${ORIGIN}', not the https address Inbox Zero is reached at" >&2; exit 1 ;; esac; \
    cd /app; \
    grep -rlE 'NEXT_PUBLIC_[A-Z0-9_]+_PLACEHOLDER' apps/web/.next apps/web/public > /tmp/files || true; \
    if [ ! -s /tmp/files ]; then echo "the pages hold no placeholder: is this the release it was written for?" >&2; exit 1; fi; \
    known=" BASE_URL BYPASS_PREMIUM_CHECKS WEBHOOK_ACTION_ENABLED DIGEST_ENABLED INTEGRATIONS_ENABLED MEETING_BRIEFS_ENABLED CLEANER_ENABLED AI_MODEL_SETTINGS_DISABLED EMAIL_SEND_ENABLED AUTO_DRAFT_DISABLED SELF_HOSTED_LOGIN_FOOTER_TEXT "; \
    for name in $(xargs grep -hoE 'NEXT_PUBLIC_[A-Z0-9_]+_PLACEHOLDER' < /tmp/files | sed 's/^NEXT_PUBLIC_//; s/_PLACEHOLDER$//' | sort -u); do \
      case "${known}" in *" ${name} "*) ;; *) echo "NEXT_PUBLIC_${name} is a placeholder this build does not decide: read what it switches first" >&2; exit 1 ;; esac; \
    done; \
    NEXT_PUBLIC_BASE_URL="${ORIGIN}" \
    NEXT_PUBLIC_BYPASS_PREMIUM_CHECKS=true \
    NEXT_PUBLIC_WEBHOOK_ACTION_ENABLED=false \
    NEXT_PUBLIC_DIGEST_ENABLED=false \
    NEXT_PUBLIC_INTEGRATIONS_ENABLED=false \
    NEXT_PUBLIC_MEETING_BRIEFS_ENABLED=false \
    NEXT_PUBLIC_CLEANER_ENABLED=false \
    NEXT_PUBLIC_AI_MODEL_SETTINGS_DISABLED=true \
      sh docker/scripts/replace-next-public-placeholders.sh > /dev/null; \
    left="$(grep -rlE 'NEXT_PUBLIC_[A-Z0-9_]+_PLACEHOLDER' apps/web/.next apps/web/public || true)"; \
    if [ -n "${left}" ]; then echo "placeholders left after the rewrite:" >&2; echo "${left}" >&2; exit 1; fi; \
    while IFS= read -r f; do mkdir -p "/out/app/${f%/*}"; cp -p "${f}" "/out/app/${f}"; done < /tmp/files; \
    cd /out; \
    find . -type d | while IFS= read -r d; do \
      o="/${d#.}"; \
      if [ -d "${o}" ]; then chown "$(stat -c %u:%g "${o}")" "${d}"; chmod "$(stat -c %a "${o}")" "${d}"; fi; \
    done

# /login leads to the household's sign-in page, served from public/ beside
# upstream's own files, unless it carries an error, so a failed sign-in
# still shows upstream's page with Google's button. So does / without a
# session, where upstream shows its landing page, and where Authentik's
# library sends each of you. The redirects join the others Next.js reads
# from routes-manifest.json at every request: /login's after its own
# internal ones, and /'s after upstream's two for a session. The build fails
# where upstream already redirects /login or the manifest has no list of
# redirects.
FROM site AS sign-in
COPY sign-in.html sign-in.js /tmp/estate/
RUN set -eu; \
    f=/app/apps/web/.next/routes-manifest.json; \
    node -e ' \
      const fs = require("fs"); const f = process.argv[1]; \
      const m = JSON.parse(fs.readFileSync(f, "utf8")); \
      if (!Array.isArray(m.redirects)) { console.error(f + " holds no redirects: is this the release it was written for?"); process.exit(1); } \
      if (m.redirects.some((r) => r.source === "/login")) { console.error("upstream redirects /login itself: read it first"); process.exit(1); } \
      const at = m.redirects.findIndex((r) => !r.internal); \
      m.redirects.splice(at < 0 ? m.redirects.length : at, 0, { source: "/login", destination: "/estate/sign-in.html", \
        missing: [{ type: "query", key: "error" }], statusCode: 307, regex: "^(?!/_next)/login(?:/)?$" }); \
      const root = m.redirects.map((r) => r.source).lastIndexOf("/"); \
      m.redirects.splice(root < 0 ? m.redirects.findIndex((r) => r.source === "/login") + 1 : root + 1, 0, { source: "/", \
        destination: "/estate/sign-in.html", missing: [{ type: "cookie", key: "__Secure-better-auth.session_token" }], \
        statusCode: 307, regex: "^(?!/_next)/(?:/)?$" }); \
      fs.writeFileSync(f, JSON.stringify(m));' "${f}"; \
    mkdir -p "/out/app/apps/web/.next" /out/app/apps/web/public/estate; \
    cp -p "${f}" "/out${f}"; \
    install -m 0644 /tmp/estate/sign-in.html /tmp/estate/sign-in.js /out/app/apps/web/public/estate/

# The helpers' tests, on the Node, the ioredis and the pg this image
# carries. The build fails if any has moved. The origin is sso.mjs's, which
# holds the return address its environment names to the one Better Auth
# builds from it.
FROM upstream AS helpers
ARG ORIGIN
COPY kv.mjs relay.mjs sso.mjs /opt/estate/
COPY test /opt/estate/test
RUN set -eu; \
    node -e 'require("module").createRequire("/app/apps/worker/package.json")("ioredis")'; \
    node --input-type=module -e 'import { PG } from "/opt/estate/sso.mjs"; (await import("node:module")).createRequire(PG)("pg");'; \
    node --test /opt/estate/test/*.test.mjs > /tmp/test.log 2>&1 || { cat /tmp/test.log >&2; exit 1; }; \
    printf '%s\n' "${ORIGIN}" > /opt/estate/origin

FROM upstream
COPY --from=sign-in /out/ /
COPY --from=helpers /opt/estate/kv.mjs /opt/estate/relay.mjs /opt/estate/sso.mjs /opt/estate/origin /opt/estate/
# The server starts once every migration has applied, and the sign-in
# through Authentik is written over them. Upstream's start goes on without
# them (docker/scripts/start.sh at 2.30.0), and would serve a schema older
# than its code.
CMD ["sh", "-c", "/app/docker/scripts/migrate.sh && node /opt/estate/sso.mjs && exec node apps/web/server.js"]
