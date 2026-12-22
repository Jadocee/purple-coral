# Audiobookshelf as the household runs it: upstream's image with its web
# client built for the root of its own host, so that nothing in the image is
# written at start and its root can be read-only.
# At every start, version 3 rewrites its client's build in place for the
# base path it serves under, ROUTER_BASE_PATH, keeping a copy of each file it
# changes, unless a state file says the build already carries that path
# (scripts/rewriteBuildBasePath.mjs in /app/client-react at v3.0.0). On a
# read-only root that rewrite stops the server. bake-base-path.mjs runs the
# same rewrite here, once, for the empty path this image serves under,
# removes the copy, and fails the build unless a second run, which is what
# every start does, would write nothing, and no file the rewrite reads still
# holds the placeholder.
# Nothing is fetched to build it. stacks/library.yaml builds this as
# media-audiobookshelf, tagged with the release upstream names: move the two
# together.
FROM ghcr.io/advplyr/audiobookshelf:3.0.0@sha256:fa87af8f53744247b52ccefbfa7a99e825eb561acad2012e41fe562387db97ef AS upstream

FROM upstream
ENV ROUTER_BASE_PATH=""
COPY bake-base-path.mjs /tmp/bake-base-path.mjs
RUN set -eu; \
    node /tmp/bake-base-path.mjs /app/client-react; \
    rm -f /tmp/bake-base-path.mjs
