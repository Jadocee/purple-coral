# Tdarr as the household runs it: upstream's image with Monaco, the code
# editor its plugin and flow pages open, served from Tdarr's own public
# folder at /monaco/vs instead of cdn.jsdelivr.net (AGENTS.md section 5).
# The page asks for monaco-editor 0.36.1 (@monaco-editor/loader's default
# in static/js/main.*.js at 3.14.00, with no copy of its own). That release
# (MIT) is fetched from the npm registry and checked against its sha256
# before any step runs, so no step here reaches the network.
# stacks/automation.yaml builds this as media-tdarr, tagged with the
# release upstream names: move the two together.
FROM ghcr.io/haveagitgat/tdarr:3.14.00@sha256:ed671e45a30d3d28ea0d29358953db17a61c7174990202015ee84f68dcbcdc34 AS upstream

# The site stage rewrites. The image is upstream's with only the files that
# stage added or changed copied over it.
FROM upstream AS site

ADD --checksum=sha256:0ffa1c42ef6939339031a1e9c72af6cc863773febe992b85a746dc24a6e07251 https://registry.npmjs.org/monaco-editor/-/monaco-editor-0.36.1.tgz /tmp/npm/monaco-editor.tgz

# The server's page and the node's copy of it each ask for Monaco by one
# address, which becomes /monaco/vs on whichever serves the page. The build
# fails if a page asks jsDelivr for anything else, for another release of
# Monaco, or still names jsDelivr afterwards. Every directory written keeps
# the owner and mode upstream gave it, since the copy below sets both on
# the directories it lands in, and Tdarr runs as abc.
RUN set -eu; \
    want='https://cdn\.jsdelivr\.net/npm/monaco-editor@0\.36\.1/min/vs'; \
    pubs='/app/Tdarr_Server/public /app/Tdarr_Node/public'; \
    changed="$(grep -rl 'cdn\.jsdelivr\.net' $pubs || true)"; \
    if [ -z "$changed" ]; then echo "no page names jsDelivr: is this the release Monaco was fetched for?" >&2; exit 1; fi; \
    for f in $changed; do \
      if grep -o 'cdn\.jsdelivr\.net[^"`'"'"' ]*' "$f" | grep -qv '^cdn\.jsdelivr\.net/npm/monaco-editor@0\.36\.1/min/vs$'; then \
        echo "$f asks jsDelivr for more than Monaco 0.36.1:" >&2; grep -o 'cdn\.jsdelivr\.net[^"`'"'"' ]*' "$f" | sort -u >&2; exit 1; \
      fi; \
    done; \
    echo "$changed" | xargs sed -i "s#${want}#/monaco/vs#g"; \
    left="$(grep -rl 'cdn\.jsdelivr\.net' $pubs || true)"; \
    if [ -n "$left" ]; then echo "still naming jsDelivr:" >&2; echo "$left" >&2; exit 1; fi; \
    mkdir -p /tmp/monaco; \
    tar -xzf /tmp/npm/monaco-editor.tgz -C /tmp/monaco package/min/vs package/LICENSE; \
    test -s /tmp/monaco/package/min/vs/loader.js; \
    test -s /tmp/monaco/package/min/vs/editor/editor.main.js; \
    for pub in $pubs; do \
      mkdir -p "/out$pub/monaco"; \
      cp -R /tmp/monaco/package/min/vs "/out$pub/monaco/vs"; \
      cp /tmp/monaco/package/LICENSE "/out$pub/monaco/LICENSE"; \
      find "/out$pub/monaco" -type d -exec chmod 0755 {} +; \
      find "/out$pub/monaco" -type f -exec chmod 0644 {} +; \
      chown -R "$(stat -c %u:%g "$pub")" "/out$pub/monaco"; \
    done; \
    for f in $changed; do mkdir -p "/out${f%/*}"; cp -p "$f" "/out$f"; done; \
    cd /out; \
    find . -type d | while read -r d; do \
      o="/${d#.}"; \
      if [ -d "$o" ]; then chown "$(stat -c %u:%g "$o")" "$d"; chmod "$(stat -c %a "$o")" "$d"; fi; \
    done

FROM upstream
COPY --from=site /out/ /
