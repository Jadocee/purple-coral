# Wallos as the couple run it: upstream's image with its logo search asking
# GitHub, not cdn.jsdelivr.net, for the two icon collections it searches,
# selfh.st's icons and dashboard-icons, and their pictures
# (endpoints/logos/icon_search.php at 6.2.0: the indexes are fetched by
# Wallos, each result's picture by the browser that searched, and the one
# chosen by Wallos again). The same files, from each collection's main
# branch, on GitHub's raw host. From 5.13.0 Wallos lets the catalogues'
# hosts, jsDelivr and GitHub's raw host, skip its own address checks when
# a proxy is set (wallos_catalogue_proxy_dns, includes/http_client.php at
# 6.2.0). No proxy is set here, and jsDelivr leaves that list, as nothing
# asks it. Nothing is fetched to build it.
# stacks/subscriptions.yaml builds this as personal-wallos, tagged with the
# release upstream names: move the two together.
FROM docker.io/bellamy/wallos:6.2.0@sha256:2bafb54e0068af7a7841a4d88769c485ae6d155c4b7fcfcf3f1086dfb6621842 AS upstream

# The site stage rewrites. The image is upstream's with only the files that
# stage changed copied over it.
FROM upstream AS site

# The build fails if the search no longer asks jsDelivr for both
# collections, if the proxy's list no longer names jsDelivr beside GitHub's
# raw host once, or if any file of Wallos's but its tests, which it never
# runs, still names jsDelivr afterwards. Each file and its directories keep
# the owner and mode upstream gave them, since the copy below sets both on
# the directories it lands in.
RUN set -eu; \
    f=/var/www/html/endpoints/logos/icon_search.php; \
    for c in selfhst/icons homarr-labs/dashboard-icons; do \
      if ! grep -qF "https://cdn.jsdelivr.net/gh/$c/" "$f"; then \
        echo "$f no longer asks jsDelivr for $c: is this the release it was written for?" >&2; exit 1; \
      fi; \
    done; \
    sed -i \
      -e 's#https://cdn\.jsdelivr\.net/gh/selfhst/icons/#https://raw.githubusercontent.com/selfhst/icons/main/#g' \
      -e 's#https://cdn\.jsdelivr\.net/gh/homarr-labs/dashboard-icons/#https://raw.githubusercontent.com/homarr-labs/dashboard-icons/main/#g' "$f"; \
    h=/var/www/html/includes/http_client.php; \
    if [ "$(grep -c "\['cdn\.jsdelivr\.net', 'raw\.githubusercontent\.com'\]" "$h")" != 1 ]; then \
      echo "$h no longer lists jsDelivr beside GitHub's raw host once: is this the release it was written for?" >&2; exit 1; \
    fi; \
    sed -i "s#\['cdn\.jsdelivr\.net', 'raw\.githubusercontent\.com'\]#['raw.githubusercontent.com']#" "$h"; \
    left="$(find /var/www/html -path /var/www/html/tests -prune -o -type f -exec grep -l 'cdn\.jsdelivr\.net' {} + || true)"; \
    if [ -n "$left" ]; then echo "still naming jsDelivr:" >&2; echo "$left" >&2; exit 1; fi; \
    for g in "$f" "$h"; do mkdir -p "/out${g%/*}"; cp -p "$g" "/out$g"; done; \
    cd /out; \
    find . -type d | while read -r d; do \
      o="/${d#.}"; \
      if [ -d "$o" ]; then chown "$(stat -c %u:%g "$o")" "$d"; chmod "$(stat -c %a "$o")" "$d"; fi; \
    done

FROM upstream
COPY --from=site /out/ /
