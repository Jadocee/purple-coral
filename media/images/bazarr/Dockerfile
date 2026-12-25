# Bazarr as the household runs it: upstream's image with its announcements,
# fetched every six hours, asked of GitHub instead of cdn.jsdelivr.net
# (AGENTS.md section 5). Bazarr already falls back to the same file on
# GitHub when jsDelivr fails (bazarr/app/announcements.py at v1.6.3), so the
# fallback becomes the first address. Nothing is fetched to build it.
# stacks/vpn.yaml builds this as media-bazarr, tagged with the release
# upstream names: move the two together.
FROM ghcr.io/linuxserver/bazarr:1.6.3@sha256:80949d78aac6b9b1fb7a242b480e74b0370a80be966fc14bdd2133ecd93098fa AS upstream

# The site stage rewrites. The image is upstream's with only the file that
# stage changed copied over it.
FROM upstream AS site

# Its log line for a failed fetch, which names jsDelivr, names GitHub.
# The build fails if the announcements no longer come from jsDelivr by that
# address, or if a line of Python here, a comment aside, still names
# jsDelivr afterwards (one comment does, where a list of user agents was
# copied from: custom_libs/subliminal_patch/providers/_agent_list.py).
# The copied file and its directories keep the owner and mode upstream gave
# them, since the copy below sets both on the directories it lands in.
RUN set -eu; \
    f=/app/bazarr/bin/bazarr/app/announcements.py; \
    from='https://cdn\.jsdelivr\.net/gh/morpheus65535/bazarr-binaries@latest/announcements\.json'; \
    to='https://raw.githubusercontent.com/morpheus65535/bazarr-binaries/refs/heads/master/announcements.json'; \
    if ! grep -q "$from" "$f"; then echo "$f no longer asks jsDelivr by that address: is this the release it was written for?" >&2; exit 1; fi; \
    sed -i -e "s#${from}#${to}#" \
      -e 's#from jsdelivr\.net, falling back to Github\.#from GitHub, trying once more.#' "$f"; \
    left="$(find /app/bazarr/bin -name '*.py' -print0 | xargs -0 grep -Hn 'cdn\.jsdelivr\.net' | grep -Ev '^[^:]+:[0-9]+:[[:space:]]*#' || true)"; \
    if [ -n "$left" ]; then echo "still naming jsDelivr:" >&2; echo "$left" >&2; exit 1; fi; \
    mkdir -p "/out${f%/*}"; \
    cp -p "$f" "/out$f"; \
    cd /out; \
    find . -type d | while read -r d; do \
      o="/${d#.}"; \
      if [ -d "$o" ]; then chown "$(stat -c %u:%g "$o")" "$d"; chmod "$(stat -c %a "$o")" "$d"; fi; \
    done

FROM upstream
COPY --from=site /out/ /
