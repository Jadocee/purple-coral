# The household ledger's job, built on the VM by `make household` and run by
# Compose (stacks/budget.yaml) as the stack's account, with a read-only root.
#
# Node 26 on Alpine, an LTS line from 2026-10-28, held there
# (scripts/check-tags.sh, HELD): the job is built and tested on it, and
# @actual-app/api 26.12.0 and better-sqlite3 13 beneath it ask for 22 or
# later. better-sqlite3, the one native module, carries its prebuilt binary
# for musl in the package npm fetches, built against Node-API 10 and so
# loaded by any Node that offers it: the build reaches npm's registry alone
# and the image carries no compiler. The tag is pinned to a release, as
# every image in the stack is (AGENTS.md section 6).
FROM docker.io/library/node:26.15.1-alpine@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33

WORKDIR /app
ENV NODE_ENV=production

# The lock file pins @actual-app/api to the server's exact version and every
# package beneath it. Npm ci installs exactly that, or fails. .npmrc runs no
# package's install script: without it, npm runs node-gyp over
# better-sqlite3's binding.gyp, which needs a Python this image lacks.
COPY package.json package-lock.json .npmrc ./
RUN npm ci --omit=dev --no-audit --no-fund && npm cache clean --force

COPY src ./src

# Compose runs it as PUID:PGID. node is the image's own unprivileged account,
# for a run without Compose.
USER node
ENTRYPOINT ["node", "/app/src/main.js"]
