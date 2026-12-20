# SearXNG as the household runs it: upstream's image with the ClearURLs rules
# its tracker remover loads asked first of GitHub, where ClearURLs publishes
# them, not of cdn.jsdelivr.net, which mirrors that same file
# (searx/data/tracker_patterns.py, CLEAR_LIST_URL, at 2026.12.18-d370bd309:
# the first of three addresses that answers is used, ClearURLs' own two
# hosts stay second and third).
# The three engines whose data comes from jsDelivr, devicons, lucide and
# selfhst icons, are removed in config/static/searxng/settings.yml, not
# here. Nothing is fetched to build it.
# stacks/search.yaml builds this as apps-searxng, tagged with the release
# upstream names: move the two together.
FROM docker.io/searxng/searxng:2026.12.18-d370bd309@sha256:bade17a7edf206091d44fa6230705e3710a99c72c8a050bfa6d9e9c3abbb14a5 AS upstream

# The site stage rewrites. The image is upstream's with only the files that
# stage changed copied over it.
FROM upstream AS site

# The jsDelivr address becomes GitHub's for the same file, and the module's
# compiled copy is made again, in the mode upstream compiled it, so Python
# never runs the old one. The build fails if the list no longer holds that
# address, or if any file of SearXNG's but those three engines still names
# jsDelivr.
# Every directory written keeps the owner and mode upstream gave it, since
# the copy below sets both on the directories it lands in.
RUN set -eu; \
    src=/usr/local/searxng/searx; \
    f="$src/data/tracker_patterns.py"; \
    if [ "$(grep -c 'cdn\.jsdelivr\.net/gh/clearurls/rules' "$f")" != 1 ]; then \
      echo "$f does not name jsDelivr's ClearURLs rules once: is this the release it was written for?" >&2; exit 1; \
    fi; \
    sed -i 's#https://cdn\.jsdelivr\.net/gh/clearurls/rules@refs/heads/gh-pages/data\.minify\.json#https://raw.githubusercontent.com/ClearURLs/Rules/refs/heads/gh-pages/data.minify.json#' "$f"; \
    if [ "$(grep -c 'raw\.githubusercontent\.com/ClearURLs/Rules/refs/heads/gh-pages/data\.minify\.json' "$f")" != 1 ]; then \
      echo "$f did not take GitHub's address for the rules" >&2; exit 1; \
    fi; \
    pyc="$(python3 -c 'import importlib.util, sys; print(importlib.util.cache_from_source(sys.argv[1]))' "$f")"; \
    if [ -f "$pyc" ]; then \
      python3 -c 'import py_compile as p, sys; f, c = sys.argv[1:3]; flags = int.from_bytes(open(c, "rb").read()[4:8], "little"); mode = {0: p.PycInvalidationMode.TIMESTAMP, 1: p.PycInvalidationMode.CHECKED_HASH, 3: p.PycInvalidationMode.UNCHECKED_HASH}[flags]; p.compile(f, cfile=c, doraise=True, invalidation_mode=mode)' "$f" "$pyc"; \
    fi; \
    left="$(grep -rl 'cdn\.jsdelivr\.net' "$src" | grep -vE '/engines/(__pycache__/)?(devicons|lucide|selfhst)(\.[^/]*)?\.py[c]?$' || true)"; \
    if [ -n "$left" ]; then echo "still naming jsDelivr:" >&2; echo "$left" >&2; exit 1; fi; \
    mkdir -p "/out${f%/*}"; cp -p "$f" "/out$f"; \
    if [ -f "$pyc" ]; then mkdir -p "/out${pyc%/*}"; cp -p "$pyc" "/out$pyc"; fi; \
    cd /out; \
    find . -type d | while read -r d; do \
      o="/${d#.}"; \
      if [ -d "$o" ]; then chown "$(stat -c %u:%g "$o")" "$d"; chmod "$(stat -c %a "$o")" "$d"; fi; \
    done

FROM upstream
COPY --from=site /out/ /
