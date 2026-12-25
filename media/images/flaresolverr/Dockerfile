# FlareSolverr as the household runs it: upstream's image with Debian's
# current packages over it, Chromium among them, and its browser checking
# certificates (docs/decisions.md, FlareSolverr rebuilt here). Upstream
# built v3.5.2 on 2026-09-12 with Chromium 152, and FlareSolverr loads
# indexers' pages, untrusted content, inside gluetun's namespace. The
# packages come from Debian's archive at build, which apt checks against
# Debian's signed index. The build fails if Chromium is older than
# CHROMIUM_FLOOR or ChromeDriver is another release of it. check-tags.sh
# reports when Debian's security archive moves past the floor, and moving
# the floor rebuilds the image. stacks/vpn.yaml builds this as
# media-flaresolverr, tagged with the release upstream names: move the two
# together.
FROM ghcr.io/flaresolverr/flaresolverr:v3.5.2@sha256:c80ae007ce2ccdcd217a12426e4f039ef763ff90738c808d38810c3e59323767 AS upstream

FROM upstream
ARG CHROMIUM_FLOOR=156.0.8078.159-1~deb12u1

# Upstream's Dockerfile moves ChromeDriver to /app and deletes the Intel
# media libraries. Both are done again over the new packages. Upstream also
# starts Chromium with certificate errors ignored, so whoever is on the
# tunnel's path could answer for any page or script it loads. Prowlarr makes
# each request itself first, its certificate checked, and asks FlareSolverr
# only when the answer is a Cloudflare challenge
# (src/NzbDrone.Core/IndexerProxies/FlareSolverr/FlareSolverr.cs at
# v3.1.0.5799), so the two switches go. The build fails if utils.py no
# longer gives them as written, or any of FlareSolverr's Python still does.
USER root
RUN set -eu; \
    export DEBIAN_FRONTEND=noninteractive; \
    apt-get update; \
    apt-get -y upgrade; \
    apt-get -y install --no-install-recommends chromium chromium-common chromium-driver; \
    mv -f /usr/bin/chromedriver /app/chromedriver; \
    chown flaresolverr:flaresolverr /app/chromedriver; \
    rm -f /usr/lib/x86_64-linux-gnu/libmfxhw* /usr/lib/x86_64-linux-gnu/mfx/*; \
    rm -rf /var/lib/apt/lists/*; \
    v="$(dpkg-query -W -f='${Version}' chromium)"; \
    if ! dpkg --compare-versions "$v" ge "$CHROMIUM_FLOOR"; then echo "Debian's Chromium is $v, older than $CHROMIUM_FLOOR" >&2; exit 1; fi; \
    browser="$(chromium --version | grep -oE '[0-9]+(\.[0-9]+){3}' | head -n1)"; \
    driver="$(/app/chromedriver --version | grep -oE '[0-9]+(\.[0-9]+){3}' | head -n1)"; \
    if [ -z "$browser" ] || [ "$browser" != "$driver" ]; then echo "Chromium is '$browser' and ChromeDriver '$driver'" >&2; exit 1; fi; \
    f=/app/utils.py; \
    for flag in ignore-certificate-errors ignore-ssl-errors; do \
      line="    options.add_argument('--$flag')"; \
      if ! grep -qxF "$line" "$f"; then echo "$f no longer gives --$flag as written: is this the release it was written for?" >&2; exit 1; fi; \
      grep -vxF "$line" "$f" >"$f.new"; \
      cat "$f.new" >"$f"; \
      rm "$f.new"; \
    done; \
    left="$(grep -rnE --include='*.py' 'ignore-(certificate|ssl)-errors' /app || true)"; \
    if [ -n "$left" ]; then echo "still ignoring certificate errors:" >&2; echo "$left" >&2; exit 1; fi; \
    echo "chromium $v, chromedriver $driver"
USER flaresolverr
