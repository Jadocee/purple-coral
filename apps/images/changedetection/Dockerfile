# changedetection.io as the household runs it: upstream's image with the two
# scripts its diff page takes from cdn.jsdelivr.net, html2canvas 1.4.1 and
# piexifjs 1.0.6, which draw a diff as a picture to save
# (blueprint/ui/templates/diff.html at 0.71.5), served from its own static
# files instead. Each (MIT) is fetched from the npm registry and checked
# against its sha256 before any step runs, so no step here reaches the
# network. piexifjs ships no minified copy, which jsDelivr makes on request,
# so its own piexif.js is served.
#
# Two of upstream's defaults are changed as well (the architecture review's
# F12). Its requests fetcher, the only one here, passes verify=False on each
# request and each redirect it follows (content_fetchers/requests.py, lines
# 108 and 149 at 0.71.5), so whatever answered for a watched site's name was
# recorded and notified as that site. It now checks the certificate against
# the image's own CA bundle, and a page that fails says why. And a fresh
# datastore no longer starts watching news.ycombinator.com and upstream's
# CHANGELOG.txt: include_default_watches, which only a URL given with -u
# turns off (changedetectionio/__init__.py), now starts false.
#
# And its stop is bounded. Its SIGTERM handler stops the workers, then calls
# sys.exit(), after which Python joins every thread still running, a check's
# fetch among them, and a fetch may take 45 seconds a try with six retries
# (sigshutdown_handler in changedetectionio/__init__.py and
# content_fetchers/requests.py at 0.71.5). So a stop during a check waited
# for Podman's kill. The handler now also starts a daemon timer that ends the
# process, with status 0, five seconds after the signal if nothing else has.
# stacks/extras.yaml builds this as apps-changedetection, tagged with the
# release upstream names: move the two together.
FROM docker.io/dgtlmoon/changedetection.io:0.71.5@sha256:ec6510a6f983c9e472f88ab063c2b74b50d498b39ca57d0a1dd9c6051222b9be AS upstream

# The site stage rewrites. The image is upstream's with only the files that
# stage added or changed copied over it.
FROM upstream AS site

ADD --checksum=sha256:542536a762933dadf7605b275ae096a31734ab3cf488069b7d75523c309f5b12 https://registry.npmjs.org/html2canvas/-/html2canvas-1.4.1.tgz /tmp/npm/html2canvas.tgz
ADD --checksum=sha256:dba82d80cd1a5013bebd1d63dc17c9345b884f972f223dbda3bf8371939ad739 https://registry.npmjs.org/piexifjs/-/piexifjs-1.0.6.tgz /tmp/npm/piexifjs.tgz

# Each script tag becomes one for the same file under static/js, which
# static_content() serves with the cache-busting version its other scripts
# carry. The build fails if the page no longer asks jsDelivr for exactly
# those two, or if any template or script of the app still names jsDelivr.
# Every directory written keeps the owner and mode upstream gave it, since
# the copy below sets both on the directories it lands in.
RUN set -eu; \
    app=/app/changedetectionio; \
    t="$app/blueprint/ui/templates/diff.html"; \
    h2c='<script src="https://cdn.jsdelivr.net/npm/html2canvas@1.4.1/dist/html2canvas.min.js"></script>'; \
    pxf='<script src="https://cdn.jsdelivr.net/npm/piexifjs@1.0.6/piexif.min.js"></script>'; \
    if [ "$(grep -cF "$h2c" "$t")" != 1 ] || [ "$(grep -cF "$pxf" "$t")" != 1 ] || [ "$(grep -c 'cdn\.jsdelivr\.net' "$t")" != 2 ]; then \
      echo "$t does not ask jsDelivr for html2canvas 1.4.1 and piexifjs 1.0.6 alone: is this the release it was written for?" >&2; exit 1; \
    fi; \
    sed -i \
      -e "s#https://cdn\.jsdelivr\.net/npm/html2canvas@1\.4\.1/dist/html2canvas\.min\.js#{{url_for('static_content', group='js', filename='html2canvas.min.js')}}#" \
      -e "s#https://cdn\.jsdelivr\.net/npm/piexifjs@1\.0\.6/piexif\.min\.js#{{url_for('static_content', group='js', filename='piexif.js')}}#" "$t"; \
    left="$(grep -rlE 'cdn\.jsdelivr\.net' --include='*.html' --include='*.js' --include='*.css' "$app" || true)"; \
    if [ -n "$left" ]; then echo "still naming jsDelivr:" >&2; echo "$left" >&2; exit 1; fi; \
    r="$app/content_fetchers/requests.py"; \
    if [ "$(grep -c 'verify=False,' "$r")" != 2 ] || \
       [ "$(grep -rl --include='*.py' 'verify=False' "$app" | grep -v '/tests/' | wc -l)" != 1 ]; then \
      echo "verify=False is no longer in $r alone, and twice: is this the release it was written for?" >&2; exit 1; \
    fi; \
    sed -i 's/verify=False,/verify=True,/' "$r"; \
    i="$app/__init__.py"; \
    if [ "$(grep -c '^    include_default_watches = True$' "$i")" != 1 ]; then \
      echo "$i no longer starts include_default_watches true: is this the release it was written for?" >&2; exit 1; \
    fi; \
    sed -i 's/^    include_default_watches = True$/    include_default_watches = False/' "$i"; \
    if ! awk '/^def /{f = ($0 ~ /^def sigshutdown_handler\(/)} /^    sys\.exit\(\)$/{n++; if (f) h++} END{exit !(n == 1 && h == 1)}' "$i"; then \
      echo "$i no longer ends its SIGTERM handler with its one sys.exit(): is this the release it was written for?" >&2; exit 1; \
    fi; \
    sed -i 's/^    sys\.exit()$/    def stop_now():\n        logger.warning("Shutdown: still busy 5 seconds after the signal, so exiting now. A check left unfinished runs again when it is next due.")\n        os._exit(0)\n    stop = threading.Timer(5, stop_now)\n    stop.daemon = True\n    stop.start()\n    sys.exit()/' "$i"; \
    if [ "$(grep -c '^    stop = threading.Timer(5, stop_now)$' "$i")" != 1 ] || \
       ! python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$i"; then \
      echo "the bounded stop did not apply to $i" >&2; exit 1; \
    fi; \
    mkdir -p /tmp/h2c /tmp/pxf; \
    tar -xzf /tmp/npm/html2canvas.tgz -C /tmp/h2c package/dist/html2canvas.min.js; \
    tar -xzf /tmp/npm/piexifjs.tgz -C /tmp/pxf package/piexif.js; \
    mkdir -p "/out$app/static/js" "/out${t%/*}"; \
    install -m 0644 /tmp/h2c/package/dist/html2canvas.min.js "/out$app/static/js/html2canvas.min.js"; \
    install -m 0644 /tmp/pxf/package/piexif.js "/out$app/static/js/piexif.js"; \
    chown "$(stat -c %u:%g "$app/static/js")" "/out$app/static/js/html2canvas.min.js" "/out$app/static/js/piexif.js"; \
    cp -p "$t" "/out$t"; \
    mkdir -p "/out${r%/*}"; \
    cp -p "$r" "/out$r"; \
    cp -p "$i" "/out$i"; \
    cd /out; \
    find . -type d | while read -r d; do \
      o="/${d#.}"; \
      if [ -d "$o" ]; then chown "$(stat -c %u:%g "$o")" "$d"; chmod "$(stat -c %a "$o")" "$d"; fi; \
    done

FROM upstream
COPY --from=site /out/ /
