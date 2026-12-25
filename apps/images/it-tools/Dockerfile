# IT-Tools as the household runs it: upstream's image with My IP's country
# data, which its iplookup.js asks cdn.jsdelivr.net for (TOP_URL at
# 2026.11.22), served by IT-Tools itself at npm/@iplookup/country-extra/
# beside the page. @iplookup/country-extra 1.0.20261224 (MIT), the data
# upstream's address names, is fetched from the npm registry and checked
# against its sha256 before any step runs, so no step here reaches the
# network. The data is a dated snapshot: a newer one is a new tarball and
# sha256 here.
# stacks/tools.yaml builds this as apps-it-tools, tagged with the release
# upstream names: move the two together.
FROM docker.io/sharevb/it-tools:2026.11.22@sha256:bcbb29086ca71f1ff23c7dc061f8c9b6e50f1267b4dc704327bb29ba55a8b87d AS upstream

# The site stage rewrites. The image is upstream's with only the files that
# stage added or changed copied over it.
FROM upstream AS site

ADD --checksum=sha256:cf328105dacc669fd25f61c705b1a0a4a6fcb1a8218a6d678f1b7feb5be59ff0 https://registry.npmjs.org/@iplookup/country-extra/-/country-extra-1.0.20261224.tgz /tmp/npm/country-extra.tgz

# iplookup.js is a module, so its address for the data becomes one beside
# itself. Its service worker keeps each script it has run, by address, for
# 30 days (app-chunks in sw.js), so a browser that ran My IP before would
# run upstream's iplookup.js again: that cache takes a name of its own. The
# build fails if either file is not the shape this was written for, or if a
# file names jsDelivr other than the tools' descriptions, the defaults their
# settings and the image's own copies of Monaco, the ONNX runtime and
# Tesseract override, and the portraits' addresses Data Faker writes out as
# text. Every directory written keeps the owner and mode upstream gave it,
# since the copy below sets both on the directories it lands in.
USER root
RUN set -eu; \
    html=/usr/share/nginx/html; \
    f="$html/iplookup.js"; \
    sw="$html/sw.js"; \
    if [ "$(grep -cF "const TOP_URL = '//cdn.jsdelivr.net/npm/@iplookup/country-extra/';" "$f")" != 1 ] \
        || [ "$(grep -o 'cdn\.jsdelivr\.net' "$f" | wc -l)" != 1 ]; then \
      echo "$f does not ask jsDelivr for its data by that one address: is this the release it was written for?" >&2; exit 1; \
    fi; \
    if [ "$(grep -o 'cacheName:"app-chunks"' "$sw" | wc -l)" != 1 ]; then \
      echo "$sw does not keep scripts in one cache named app-chunks" >&2; exit 1; \
    fi; \
    sed -i "s#const TOP_URL = '//cdn\.jsdelivr\.net/npm/@iplookup/country-extra/';#const TOP_URL = new URL('npm/@iplookup/country-extra/', import.meta.url).href;#" "$f"; \
    sed -i 's#cacheName:"app-chunks"#cacheName:"app-chunks-vm1"#' "$sw"; \
    left="$(grep -rl 'cdn\.jsdelivr\.net' "$html" \
      | grep -vE "^$html/assets/(virtual_intlify-i18n-[0-9]+|i18n\.plugin|ocr-image|transformers-env|worker\.min|c-monaco-editor|currency-converter|data-faker)-[A-Za-z0-9_-]+\.js(\.gz)?$" || true)"; \
    if [ -n "$left" ]; then echo "still naming jsDelivr:" >&2; echo "$left" >&2; exit 1; fi; \
    d="$html/npm/@iplookup/country-extra"; \
    mkdir -p "/out$d"; \
    tar -xzf /tmp/npm/country-extra.tgz -C "/out$d" --strip-components=1; \
    test -s "/out$d/4.idx"; test -s "/out$d/6.idx"; test -s "/out$d/4/_0"; test -s "/out$d/6/_0"; \
    find "/out$html/npm" -type d -exec chmod 0755 {} +; \
    find "/out$html/npm" -type f -exec chmod 0644 {} +; \
    chown -R "$(stat -c %u:%g "$html")" "/out$html/npm"; \
    cp -p "$f" "$sw" "/out$html/"; \
    cd /out; \
    find . -type d | while read -r dir; do \
      o="/${dir#.}"; \
      if [ -d "$o" ]; then chown "$(stat -c %u:%g "$o")" "$dir"; chmod "$(stat -c %a "$o")" "$dir"; fi; \
    done

FROM upstream
COPY --from=site /out/ /
