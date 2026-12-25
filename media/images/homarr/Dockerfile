# Homarr as the household runs it: upstream's image, with every address its
# code gives cdn.jsdelivr.net moved to /icons/ on Homarr's own origin, and
# the icons the boards show served from there (AGENTS.md section 5). Each
# icon is fetched from one commit of homarr-labs/dashboard-icons (Apache
# 2.0) and checked against its sha256 before any step runs, so no step here
# reaches the network. An icon not fetched has no file, so the browser asks
# Homarr for it and is answered 404, never sent to jsDelivr.
# Its cache is Valkey's, not Redis's: upstream copies Redis 8.8.4's server
# and client in from the redis image (Dockerfile at v2.17.1), and this build
# puts Valkey's in their place, built for Debian 13 as Homarr's image is.
# stacks/dashboard.yaml builds this as media-homarr, tagged with the release
# upstream names: move the two together.
FROM ghcr.io/homarr-labs/homarr:v2.17.1@sha256:b0b3ce2b5c025331b78c899938eefc56e073bfe973cb387a0d44957cf60ef33a AS upstream

FROM docker.io/valkey/valkey:9.2.2-trixie@sha256:4f4df4329a2987d49cc51196136f523cbba2f8bd331cca23a7d85ca058e2d28d AS valkey

# The site stage rewrites. The image is upstream's with only the files that
# stage added or changed copied over it.
FROM upstream AS site

# The origin the household reaches Homarr at, https://mediahub.${DOMAIN}:
# absolute, as Homarr's seed refuses a widget icon that is not an HTTP or
# HTTPS address and stops at start (seedDefaultCustomWidgetsAsync at
# v2.17.1).
ARG ORIGIN

# The icon of each integration the boards use (packages/definitions/src/
# integration.ts at v2.17.1), of each app config/static/homarr/dashboard.yaml
# declares, and Homarr's own logo, the sign-in page's wordmark and the
# language menu's live translation.
ADD --checksum=sha256:7f53cf083dbb3119ec8c5acbd8049c5033227617e461540f70591ac109124306 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/jellyfin.svg /tmp/icons/dashboard-icons/svg/jellyfin.svg
ADD --checksum=sha256:b12e5dfd641d961cfb68360da33fe28873b95ea9b64c23233d5b87a37cbfa4c4 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/seerr.svg /tmp/icons/dashboard-icons/svg/seerr.svg
ADD --checksum=sha256:dc6a5e20879ad37b6e9367ccc9143fdf90351f40eb08c200cd7d003ff1b1c275 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/qbittorrent.svg /tmp/icons/dashboard-icons/svg/qbittorrent.svg
ADD --checksum=sha256:cd7736bcef6550ad853e59d4d7205f96e9db8ae44be957ca5b7eae7046f5bc67 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/prowlarr.svg /tmp/icons/dashboard-icons/svg/prowlarr.svg
ADD --checksum=sha256:a5debe565281eb16b746d75b9ce72e22f2fb15c19b4f55428fdf62b84be79306 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/sonarr.svg /tmp/icons/dashboard-icons/svg/sonarr.svg
ADD --checksum=sha256:c3d07ecdfab432ca97f26cf01fe06dbfc0993b5cb6093827b3de1c7421a6fb95 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/radarr.svg /tmp/icons/dashboard-icons/svg/radarr.svg
ADD --checksum=sha256:2f55f69450a0ca03621e87550e81ec0f6798c4a578b54e4b988a9a7234a83647 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/lidarr.svg /tmp/icons/dashboard-icons/svg/lidarr.svg
ADD --checksum=sha256:b42777ee622ddf85ace15dbe9a70d471a2ca364e745c73ea467da3a0a7586162 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/bazarr.svg /tmp/icons/dashboard-icons/svg/bazarr.svg
ADD --checksum=sha256:99d03561d1610161a29605886725f480e7703e52d5ab208a22f9617b83e92c41 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/autobrr.svg /tmp/icons/dashboard-icons/svg/autobrr.svg
ADD --checksum=sha256:1253fd62e310f2c7c436002a7864b8135654a20d36b2177e3900542fcf8497b0 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/sabnzbd.svg /tmp/icons/dashboard-icons/svg/sabnzbd.svg
ADD --checksum=sha256:163133ab1baef9d6088d8a451bc7fd95ac03bdbb1d0ec2c3b089420cf3cd029a https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/slskd.svg /tmp/icons/dashboard-icons/svg/slskd.svg
ADD --checksum=sha256:bff6a76e69fd7bdd528b20c16627c7f4aade8a0bfd4a3d05862785e166e3b7ad https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/profilarr.svg /tmp/icons/dashboard-icons/svg/profilarr.svg
ADD --checksum=sha256:d088d685964572913496c327b84b9208a972f81b673d2cfde31cbadc244d4f70 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/dispatcharr.svg /tmp/icons/dashboard-icons/svg/dispatcharr.svg
ADD --checksum=sha256:6f940e9e8384533b000b04ffbbe66e39978255cdacbdd17a8d5f5db15399d371 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/jellystat.svg /tmp/icons/dashboard-icons/svg/jellystat.svg
ADD --checksum=sha256:ac03fec3171199a9868382f279dad27a027c561c4cae03477cf221bc95665350 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/aurral.svg /tmp/icons/dashboard-icons/svg/aurral.svg
ADD --checksum=sha256:48a539c267b88e3898f8e127dacef04e6625a5e99f8d334c392a8aa65668a8e8 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/audiobookshelf.svg /tmp/icons/dashboard-icons/svg/audiobookshelf.svg
ADD --checksum=sha256:b96541cd6d3f9ce30f5b4b8f3beb8f01e73d1054bbb015271f0a899394c9e3a0 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/png/readarr.png /tmp/icons/dashboard-icons/png/readarr.png
ADD --checksum=sha256:5830b04ccda6e08cf627b1dd9f4c5ba846fc42873a5e6c70717dfa7434903c5c https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/png/tdarr.png /tmp/icons/dashboard-icons/png/tdarr.png
ADD --checksum=sha256:e0f4c72fe58055043d04446350e7d3e6a25105e507519b1ceacffd5b9aa89593 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/searxng.svg /tmp/icons/dashboard-icons/svg/searxng.svg
ADD --checksum=sha256:7a87d12034df59510f51d4570b8f0cdd43839446bd9d751c76db981e9c0fd3f3 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/bentopdf.svg /tmp/icons/dashboard-icons/svg/bentopdf.svg
ADD --checksum=sha256:f29068eb90c8f43d68517e98259cd1a0a63eab74bbeb92ad47d62ba47dd81930 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/it-tools.svg /tmp/icons/dashboard-icons/svg/it-tools.svg
ADD --checksum=sha256:da06efa560ad89168d676df525f63d66ceee64dfbdfacbd59ee1d8c55026896e https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/cyberchef.svg /tmp/icons/dashboard-icons/svg/cyberchef.svg
ADD --checksum=sha256:62784b99734ec548d14153040806df24ba395c5741d8a70e1666cefc12380deb https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/privatebin.svg /tmp/icons/dashboard-icons/svg/privatebin.svg
ADD --checksum=sha256:481307186e148e3ce33bccc391ac5909f94de3439d362798459095e9244b8e99 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/png/convertx.png /tmp/icons/dashboard-icons/png/convertx.png
ADD --checksum=sha256:dcf826ff17a505c00fe8c256a5781679c8b22b761d6ecc85ae8fc244adf77561 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/changedetection.svg /tmp/icons/dashboard-icons/svg/changedetection.svg
ADD --checksum=sha256:6ec6621a8d0b69f622ff10d7f957a229f959d94d4bc8c5e3586aebe71c922407 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/actual-budget.svg /tmp/icons/dashboard-icons/svg/actual-budget.svg
ADD --checksum=sha256:9d48139ef4232c0e779d1f666214ba1fb298afc9c64814af05e7b5ba6a133175 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/ghostfolio.svg /tmp/icons/dashboard-icons/svg/ghostfolio.svg
ADD --checksum=sha256:fce23736b8905228094db01de16e5c2d3e0a4b4e556f9f28818ade1b1502ecac https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/png/wallos.png /tmp/icons/dashboard-icons/png/wallos.png
ADD --checksum=sha256:cdea23c8696a18ee6ff8899bcfb94f1c063ad8af48c3390ee3c840463d449792 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/linkding.svg /tmp/icons/dashboard-icons/svg/linkding.svg
ADD --checksum=sha256:16575c2c68fc06839cc5ef45eebe9a972c5b33a91fa6213406356ca87a309d43 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/dawarich.svg /tmp/icons/dashboard-icons/svg/dawarich.svg
ADD --checksum=sha256:8de597a0eb1cf186a0bc2f274ea4f15055bd25dadceabb81e0ab1b08cfabc73a https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/homarr.svg /tmp/icons/dashboard-icons/svg/homarr.svg
ADD --checksum=sha256:980f35d2f58fd7d944cbb6851cc43cdf7a159e48791f07da12c7e39d3ff428a5 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/homarr-wordmark-light.svg /tmp/icons/dashboard-icons/svg/homarr-wordmark-light.svg
ADD --checksum=sha256:fab2b7dbaf523522e46b51810ab6f1567bb2fa9bb66cca6ceaa530e91369da10 https://raw.githubusercontent.com/homarr-labs/dashboard-icons/83f32e08257b66fbd971ac8d7645f5b38d52e85d/svg/crowdin.svg /tmp/icons/dashboard-icons/svg/crowdin.svg

# Homarr's nginx template gains a one-time emptying of each browser's cache
# of Homarr (clear-site-data.*.conf), checked with nginx -t as Homarr's
# start renders it, each of the five placeholders scripts/run.sh fills
# emptied or given a stand-in (v2.15.0 added NGINX_PROXY_TEMP_DIRECTIVE).
COPY clear-site-data.http.conf clear-site-data.location.conf /tmp/nginx/

# Valkey's server and client, and the configuration run.sh is pointed at,
# whose dump has a name of its own (valkey.conf).
COPY --from=valkey /usr/local/bin/valkey-server /usr/local/bin/valkey-cli /tmp/valkey/
COPY valkey.conf /tmp/valkey/

# Every variant of dashboard-icons' address, with a branch or none, becomes
# ORIGIN's /icons/dashboard-icons/, and every other jsDelivr address its
# /icons/jsdelivr/, which holds nothing. The build fails if a file outside
# node_modules and the source's tests still names jsDelivr. Every directory
# written keeps the owner and mode upstream gave it, since the copy below
# sets both on the directories it lands in.
RUN set -eu; \
    case "${ORIGIN:-}" in */) bad=1 ;; https://?*|http://?*) bad= ;; *) bad=1 ;; esac; \
    if [ -n "$bad" ]; then echo "ORIGIN must be the site's own origin, no path, not '${ORIGIN:-}'" >&2; exit 1; fi; \
    pub=/app/apps/nextjs/public; \
    scan() { find /app -name node_modules -prune -o -path /app/apps/nextjs/src -prune -o -type f -print; }; \
    changed="$(scan | xargs -r grep -l 'cdn\.jsdelivr\.net' || true)"; \
    if [ -z "$changed" ]; then echo "no file names jsDelivr: is this the release the icons were chosen for?" >&2; exit 1; fi; \
    echo "$changed" | xargs -r sed -E -i \
      -e "s#https://cdn\.jsdelivr\.net/gh/(homarr-labs|walkxcode)/dashboard-icons(@[A-Za-z0-9._-]+)?/#${ORIGIN}/icons/dashboard-icons/#g" \
      -e "s#https://cdn\.jsdelivr\.net/#${ORIGIN}/icons/jsdelivr/#g"; \
    left="$(scan | xargs -r grep -l 'cdn\.jsdelivr\.net' || true)"; \
    if [ -n "$left" ]; then echo "still naming jsDelivr:" >&2; echo "$left" >&2; exit 1; fi; \
    mkdir -p "/out$pub"; \
    cp -R /tmp/icons "/out$pub/icons"; \
    find "/out$pub/icons" -type d -exec chmod 0755 {} +; \
    find "/out$pub/icons" -type f -exec chmod 0644 {} +; \
    for f in $changed; do mkdir -p "/out${f%/*}"; cp -p "$f" "/out$f"; done; \
    t=/etc/nginx/templates/nginx.conf; \
    if [ "$(grep -c '^http {$' "$t")" != 1 ] || [ "$(grep -c '^        location / {$' "$t")" != 1 ]; then \
      echo "$t is not the shape the cache clearing was written for" >&2; exit 1; \
    fi; \
    sed -i -e '/^http {$/r /tmp/nginx/clear-site-data.http.conf' \
      -e '/^        location \/ {$/r /tmp/nginx/clear-site-data.location.conf' "$t"; \
    sed -e 's/[$]{NGINX_USER}//; s/[$]{NGINX_TRUSTED_PROXIES}//; s/[$]{NGINX_LISTEN_IPV6}//; s/[$]{NGINX_PROXY_TEMP_DIRECTIVE}//; s/[$]{HOMARR_REQUEST_IDENTITY_SECRET}/x/' \
      "$t" > /tmp/nginx/rendered.conf; \
    nginx -t -q -c /tmp/nginx/rendered.conf; \
    mkdir -p /out/etc/nginx/templates; \
    cp -p "$t" /out/etc/nginx/templates/nginx.conf; \
    r=/app/run.sh; \
    start='    redis-server /app/redis.conf --protected-mode yes &'; \
    if [ "$(grep -cxF "$start" "$r")" != 1 ]; then \
      echo "$r does not start Redis the way Valkey's swap was written for" >&2; exit 1; \
    fi; \
    mkdir -p /out/app /out/usr/local/bin; \
    sed -e 's#^    redis-server /app/redis.conf --protected-mode yes &$#    valkey-server /app/valkey.conf --protected-mode yes \&#' \
      -e 's/Starting internal Redis server/Starting internal Valkey server/' "$r" > /out/app/run.sh; \
    chown --reference="$r" /out/app/run.sh; chmod --reference="$r" /out/app/run.sh; \
    grep -qxF '    valkey-server /app/valkey.conf --protected-mode yes &' /out/app/run.sh; \
    install -m 0644 /tmp/valkey/valkey.conf /out/app/valkey.conf; \
    install -m 0755 /tmp/valkey/valkey-server /tmp/valkey/valkey-cli /out/usr/local/bin/; \
    ln -s valkey-server /out/usr/local/bin/redis-server; \
    ln -s valkey-cli /out/usr/local/bin/redis-cli; \
    if ldd /out/usr/local/bin/valkey-server /out/usr/local/bin/valkey-cli | grep -F 'not found' >&2; then \
      echo "Valkey needs a library Homarr's image lacks" >&2; exit 1; \
    fi; \
    /out/usr/local/bin/valkey-server --version; \
    cd /out; \
    find . -type d | while read -r d; do \
      o="/${d#.}"; \
      if [ -d "$o" ]; then chown "$(stat -c %u:%g "$o")" "$d"; chmod "$(stat -c %a "$o")" "$d"; fi; \
    done

FROM upstream
COPY --from=site /out/ /
