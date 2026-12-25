# BentoPDF as the household runs it: upstream's self-hosted image, with every
# file its tools would fetch from cdn.jsdelivr.net served from the image
# instead (AGENTS.md section 5). Each package below is npm's own tarball,
# which Docker fetches and checks against its sha256 before any step runs
# (the sha512 npm publishes for it was checked when the sum was taken), so no
# step here reaches the network. stacks/tools.yaml builds this as
# apps-bentopdf, tagged with the release upstream names: move the two
# together, with the packages that release names. bentopdfteam is the Docker
# Hub account upstream publishes to, with the digests of
# ghcr.io/alam00000/bentopdf-simple. bentopdf/bentopdf-simple stopped at 1.x.
FROM docker.io/bentopdfteam/bentopdf-simple:2.8.12@sha256:f96da8c4a347880b891d66aa2ebfa6b63f76277dafcfcdfa40c8e6b92c59ef44 AS upstream

# The site stage unpacks and rewrites. The image is upstream's with only the
# files that stage added or changed copied over it, so no tarball is a layer.
FROM upstream AS site

# The origin the household reaches BentoPDF at, https://pdf.${DOMAIN}, which
# replaces jsDelivr's in every address its scripts load from.
ARG ORIGIN

# The PDF engines (src/js/utils/wasm-provider.ts at 2.8.12).
ADD --checksum=sha256:cd093f8824761031cae51a5f4f7b47e34030e7a000e09030b7871a11a52e73a0 https://registry.npmjs.org/@bentopdf/pymupdf-wasm/-/pymupdf-wasm-0.11.16.tgz /tmp/npm/@bentopdf/pymupdf-wasm@0.11.16.tgz
ADD --checksum=sha256:b6f60fa98798d422f9eee421134c158bb8840fb705b6f3e1a29bf1f9dcd983f3 https://registry.npmjs.org/@bentopdf/gs-wasm/-/gs-wasm-0.1.1.tgz /tmp/npm/@bentopdf/gs-wasm@0.1.1.tgz
ADD --checksum=sha256:5ab11947165b4e19111931f30593528f73253c09732f5f3deb4608fd524574de https://registry.npmjs.org/coherentpdf/-/coherentpdf-2.5.5.tgz /tmp/npm/coherentpdf@2.5.5.tgz

# OCR: tesseract.js's worker and core where its defaults look, a v before the
# version, and English, the one language served.
ADD --checksum=sha256:9a93bf51c3387f945d10a24bf8b3a4bf2e45c7c7161b8242aafbaf9d3c4b606a https://registry.npmjs.org/tesseract.js/-/tesseract.js-7.0.0.tgz /tmp/npm/tesseract.js@v7.0.0.tgz
ADD --checksum=sha256:ba584355515eaff877552022853c0e71f2cb70466e759d1d6940484929718ee0 https://registry.npmjs.org/tesseract.js-core/-/tesseract.js-core-7.0.0.tgz /tmp/npm/tesseract.js-core@v7.0.0.tgz
ADD --checksum=sha256:c9bddf2e2f0a214ac7918f3f4a3caf45e09ce8674fe26662ae7787ac8927f7bb https://registry.npmjs.org/@tesseract.js-data/eng/-/eng-1.0.0.tgz /tmp/npm/@tesseract.js-data/eng.tgz

# The editor: EmbedPDF's PDFium and the Noto fonts it falls back to, every
# weight of each script (src/js/config/editor-fonts.ts at 2.8.12).
ADD --checksum=sha256:ba712c7734292b0196d3530eac89fc067a38d9604679c0ea0acce84121db7173 https://registry.npmjs.org/@embedpdf/pdfium/-/pdfium-2.9.1.tgz /tmp/npm/@embedpdf/pdfium@2.9.1.tgz
ADD --checksum=sha256:474d091abd00f943422546462277ad3a3f29fdb4f44019a575888d5d8b763f18 https://registry.npmjs.org/@embedpdf/fonts-latin/-/fonts-latin-1.0.0.tgz /tmp/npm/@embedpdf/fonts-latin@1.0.0.tgz
ADD --checksum=sha256:589e6a5f2168430b4ae5a46bfdc4606f1798f5c06be5a2369ab89f75b804a0ad https://registry.npmjs.org/@embedpdf/fonts-sc/-/fonts-sc-1.0.0.tgz /tmp/npm/@embedpdf/fonts-sc@1.0.0.tgz
ADD --checksum=sha256:3627a6a23f0cb07dca9a72db07e2e47afb15b934b850529367458b64b322e8a4 https://registry.npmjs.org/@embedpdf/fonts-tc/-/fonts-tc-1.0.0.tgz /tmp/npm/@embedpdf/fonts-tc@1.0.0.tgz
ADD --checksum=sha256:df8af067c031e5dea31dab7105bf01560cccfe007fe055d7d69b395fc1526b58 https://registry.npmjs.org/@embedpdf/fonts-jp/-/fonts-jp-1.0.0.tgz /tmp/npm/@embedpdf/fonts-jp@1.0.0.tgz
ADD --checksum=sha256:c6e93dac723b37c743af2007fb3e18ac9ce8dce10f65beb100b3c8327571fcec https://registry.npmjs.org/@embedpdf/fonts-kr/-/fonts-kr-1.0.0.tgz /tmp/npm/@embedpdf/fonts-kr@1.0.0.tgz
ADD --checksum=sha256:6877696b89128ba8c488c96456f80dc0a5154d6ea9530148e0ba515fb6b88046 https://registry.npmjs.org/@embedpdf/fonts-arabic/-/fonts-arabic-1.0.0.tgz /tmp/npm/@embedpdf/fonts-arabic@1.0.0.tgz
ADD --checksum=sha256:af0780c63bf2058337fddce3059722811f992137e66537383881a0da3923aac2 https://registry.npmjs.org/@embedpdf/fonts-hebrew/-/fonts-hebrew-1.0.0.tgz /tmp/npm/@embedpdf/fonts-hebrew@1.0.0.tgz

# The Noto fonts its OCR writes a text layer in and its editors draw text
# with, one for each script (assets/font-loader-*.js at 2.8.12), which it
# asks rawcdn.githack.com for at two commits of googlefonts' noto-cjk and
# noto-fonts (SIL Open Font License 1.1). The same files at the same
# commits, from GitHub's raw host, 67 MB.
ADD --checksum=sha256:68a3fc98800b2a27b371f2fb79991daf3633bd89309d4ffaa6946fd587f375b5 https://raw.githubusercontent.com/googlefonts/noto-cjk/f8d157532fbfaeda587e826d4cd5b21a49186f7c/Sans/OTF/Japanese/NotoSansCJKjp-Regular.otf /tmp/gh/googlefonts/noto-cjk/f8d157532fbfaeda587e826d4cd5b21a49186f7c/Sans/OTF/Japanese/NotoSansCJKjp-Regular.otf
ADD --checksum=sha256:6bcb2a0703aa137e874fc2dffa85f6c21ba9a67fa329e81b8c801663af7e992a https://raw.githubusercontent.com/googlefonts/noto-cjk/f8d157532fbfaeda587e826d4cd5b21a49186f7c/Sans/OTF/Korean/NotoSansCJKkr-Regular.otf /tmp/gh/googlefonts/noto-cjk/f8d157532fbfaeda587e826d4cd5b21a49186f7c/Sans/OTF/Korean/NotoSansCJKkr-Regular.otf
ADD --checksum=sha256:2c76254f6fc379fddfce0a7e84fb5385bb135d3e399294f6eeb6680d0365b74b https://raw.githubusercontent.com/googlefonts/noto-cjk/f8d157532fbfaeda587e826d4cd5b21a49186f7c/Sans/OTF/SimplifiedChinese/NotoSansCJKsc-Regular.otf /tmp/gh/googlefonts/noto-cjk/f8d157532fbfaeda587e826d4cd5b21a49186f7c/Sans/OTF/SimplifiedChinese/NotoSansCJKsc-Regular.otf
ADD --checksum=sha256:dce08bd4fd91aa8aa76ed8fea4b694c2dfb8550f67871e326843212ddbeb88b4 https://raw.githubusercontent.com/googlefonts/noto-cjk/f8d157532fbfaeda587e826d4cd5b21a49186f7c/Sans/OTF/TraditionalChinese/NotoSansCJKtc-Regular.otf /tmp/gh/googlefonts/noto-cjk/f8d157532fbfaeda587e826d4cd5b21a49186f7c/Sans/OTF/TraditionalChinese/NotoSansCJKtc-Regular.otf
ADD --checksum=sha256:2f4b88e6ee50fa82c617e2d1d4ba18281cb1c6cd71c3af3ec64970c23995db4b https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoNaskhArabic/NotoNaskhArabic-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoNaskhArabic/NotoNaskhArabic-Regular.ttf
ADD --checksum=sha256:b85c38ecea8a7cfb39c24e395a4007474fa5a4fc864f6ee33309eb4948d232d5 https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSans/NotoSans-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSans/NotoSans-Regular.ttf
ADD --checksum=sha256:c3332abfe298018517d7f5b687a9c0f5c92f163ea9258f23934eaa7a9378f40e https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansArmenian/NotoSansArmenian-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansArmenian/NotoSansArmenian-Regular.ttf
ADD --checksum=sha256:6300c5370cd688b0641343de4c786de6d412bb6c578d129dae75e93a0322dcab https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansBengali/NotoSansBengali-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansBengali/NotoSansBengali-Regular.ttf
ADD --checksum=sha256:b1fc4e947c0647dc79e88a6583c3b50d81d533732cd9be821d4d4999def842cd https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansCherokee/NotoSansCherokee-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansCherokee/NotoSansCherokee-Regular.ttf
ADD --checksum=sha256:e3a81ca66eb6d6b1a50a287c1dba18195541f69e0986f8b49a42658aa592ff0d https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansEthiopic/NotoSansEthiopic-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansEthiopic/NotoSansEthiopic-Regular.ttf
ADD --checksum=sha256:b36ab61cbdd820ffd32f957f704f5bf0c53655e820b7a64001091058919a11a6 https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansGeorgian/NotoSansGeorgian-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansGeorgian/NotoSansGeorgian-Regular.ttf
ADD --checksum=sha256:8d5c22d7b729ef2839e6d1fe2cde77b2d083907be3659bca63676baa76e01fd6 https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansGujarati/NotoSansGujarati-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansGujarati/NotoSansGujarati-Regular.ttf
ADD --checksum=sha256:bbde4d85fdfb998eff6921cb2c7a9a7924a1c95560a6aa9a06172530e4f596da https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansGurmukhi/NotoSansGurmukhi-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansGurmukhi/NotoSansGurmukhi-Regular.ttf
ADD --checksum=sha256:a7fa16fffb27bedb060a0866267c29e9859aeb9c21cc33f5b3aaf6eb062eca85 https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansHebrew/NotoSansHebrew-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansHebrew/NotoSansHebrew-Regular.ttf
ADD --checksum=sha256:5c804033c57f2c2844b1cd425f45b9a78d81d2f71bf358351b24258ebe168aea https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansKannada/NotoSansKannada-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansKannada/NotoSansKannada-Regular.ttf
ADD --checksum=sha256:5c1ec068352f1e1fe8e7a3218230360d054e104d377ef40c0423b17c34c3c259 https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansKhmer/NotoSansKhmer-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansKhmer/NotoSansKhmer-Regular.ttf
ADD --checksum=sha256:4a64d40850990992913d4be44b2e87a93d52f76882c1f0c0755edcb12ec57aa2 https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansLao/NotoSansLao-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansLao/NotoSansLao-Regular.ttf
ADD --checksum=sha256:42eb462ff13e820ebbeaaec4e7b426bd1de145d02cef8b634f5a3efd376b513c https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansMalayalam/NotoSansMalayalam-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansMalayalam/NotoSansMalayalam-Regular.ttf
ADD --checksum=sha256:9dd2bc76a822a974efce803a4b07302d14d01d5c1fa9e33a258d15a9cb513a7d https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansMyanmar/NotoSansMyanmar-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansMyanmar/NotoSansMyanmar-Regular.ttf
ADD --checksum=sha256:b8d8bd784b9d09c0668233437359913c93a3a83bf37d92ecde859e2bc728a0e0 https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansOriya/NotoSansOriya-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansOriya/NotoSansOriya-Regular.ttf
ADD --checksum=sha256:a966549310b2d3046ba25bbeef11985428ff9356fa656fd6118bc90fb82df031 https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansSinhala/NotoSansSinhala-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansSinhala/NotoSansSinhala-Regular.ttf
ADD --checksum=sha256:7e05622602dd5333006807f61b30452a94cca0a0791047a120edff00cf189082 https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansSyriac/NotoSansSyriac-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansSyriac/NotoSansSyriac-Regular.ttf
ADD --checksum=sha256:6532db33b8b264abe3a098a40619feb489b5ddf5ab1d2b46e72b51eeb548001b https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansTamil/NotoSansTamil-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansTamil/NotoSansTamil-Regular.ttf
ADD --checksum=sha256:2c05072e8018a9be1cb0582953d9edf9a0cf129cdfb74e611de763b09c411f7f https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansTelugu/NotoSansTelugu-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansTelugu/NotoSansTelugu-Regular.ttf
ADD --checksum=sha256:404ddfb5ed0aaa6b6ec8a85700d682978992062d67da93903967b56cbd9a4acc https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansThai/NotoSansThai-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSansThai/NotoSansThai-Regular.ttf
ADD --checksum=sha256:3dd3876c670008cef5e29a79392fc8874d9bb9e349fc54755b2861c050c0fd7c https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSerifTibetan/NotoSerifTibetan-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/hinted/ttf/NotoSerifTibetan/NotoSerifTibetan-Regular.ttf
ADD --checksum=sha256:62484c0da3a4e3cbf62ca98c25c92596f640486e154dfbec8b333a6150bbf985 https://raw.githubusercontent.com/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/unhinted/ttf/NotoSansDevanagari/NotoSansDevanagari-Regular.ttf /tmp/gh/googlefonts/noto-fonts/ffebf8c1ee449e544955a7e813c54f9b73848eac/unhinted/ttf/NotoSansDevanagari/NotoSansDevanagari-Regular.ttf

# Each tarball unpacks to /npm/<package>@<version>/, the path jsDelivr serves
# it at, so one rewrite of the origin moves every address: the site's, those
# inside tesseract.js's worker, and the service worker's. The policy then
# drops jsDelivr, so a browser refuses any address the rewrite missed. The
# fonts land at /gh/<owner>/<repo>/<commit>/, the path githack serves them
# at, so one rewrite moves the loader's addresses too, and the policy drops
# githack as well. Its embedded viewer's stylesheet imports Open Sans from
# Google mid-sheet, where a browser ignores an @import, so nothing ever asks
# Google for it (seen in Chromium on 2026-11-05): the dead import goes, and
# the policy drops Google's two font hosts, and upstream's CORS proxy, which
# the signing tools use on bentopdf.com alone. The tools' policy then drops
# the bare https: upstream lets images load from, so it admits no host but
# the site. With nothing loaded from another host, the tools ask for the
# cross-origin isolation LibreOffice's Office conversions need with COEP
# require-corp, which Safari honours, where upstream's credentialless is a
# value Safari ignores. The build fails if any file but
# documentation still names jsDelivr, githack or Google's font hosts, if a
# package here is one no script asks for, or if a font the loader names is
# not here. The service worker's cache takes a name of
# its own, so a browser that kept upstream's files under the same names
# drops them, and for a file it lacks it asks nginx again rather than take
# the browser's copy, which nginx lets it keep for a year.
USER root
RUN set -eu; \
    case "${ORIGIN:-}" in */) bad=1 ;; https://?*|http://?*) bad= ;; *) bad=1 ;; esac; \
    if [ -n "$bad" ]; then echo "ORIGIN must be the site's own origin, no path, not '${ORIGIN:-}'" >&2; exit 1; fi; \
    html=/usr/share/nginx/html; \
    cd /tmp/npm; \
    for t in $(find . -name '*.tgz'); do \
      d="$html/npm/${t#./}"; d="${d%.tgz}"; mkdir -p "$d"; tar -xzf "$t" -C "$d" --strip-components=1; \
    done; \
    find "$html/npm" -type d -exec chmod 0755 {} +; \
    find "$html/npm" -type f -exec chmod 0644 {} +; \
    changed="$(find "$html" -path "$html/docs" -prune -o -type f \( -name '*.js' -o -name '*.mjs' -o -name '*.cjs' -o -name '*.html' -o -name '*.json' \) -print \
      | xargs -r grep -l 'https://cdn\.jsdelivr\.net' || true)"; \
    echo "$changed" | xargs -r sed -i "s#https://cdn\.jsdelivr\.net#${ORIGIN}#g"; \
    sed -i -E 's# https://cdn\.jsdelivr\.net[^ ;"]*##g; s# https://rawcdn\.githack\.com[^ ;"]*##g; s# https://fonts\.(googleapis|gstatic)\.com[^ ;"]*##g; s# https://bentopdf-cors-proxy\.bentopdf\.workers\.dev[^ ;"]*##g' \
      /etc/nginx/security-headers.conf /etc/nginx/security-headers-docs.conf "$html/_headers"; \
    sed -i -E 's#^(add_header Cross-Origin-Embedder-Policy )"credentialless"#\1"require-corp"#; /^add_header Content-Security-Policy/ s#(img-src [^;]*) https:;#\1;#' \
      /etc/nginx/security-headers.conf; \
    sed -i -E 's#^([[:space:]]*Cross-Origin-Embedder-Policy: )credentialless$#\1require-corp#; /wasm-unsafe-eval/ s#(img-src [^;]*) https:;#\1;#' "$html/_headers"; \
    for f in /etc/nginx/security-headers.conf "$html/_headers"; do \
      if grep -q credentialless "$f" || ! grep -q 'Cross-Origin-Embedder-Policy:\{0,1\} "\{0,1\}require-corp' "$f" \
          || ! grep 'wasm-unsafe-eval' "$f" | grep -q "img-src 'self' data: blob:;"; then \
        echo "$f did not take COEP require-corp and images from the site alone" >&2; exit 1; \
      fi; \
    done; \
    mkdir -p "$html/gh"; cp -R /tmp/gh/. "$html/gh/"; \
    find "$html/gh" -type d -exec chmod 0755 {} +; \
    find "$html/gh" -type f -exec chmod 0644 {} +; \
    fonts="$(find "$html" -path "$html/docs" -prune -o -path "$html/gh" -prune -o -type f \( -name '*.js' -o -name '*.mjs' -o -name '*.html' \) -print \
      | xargs -r grep -l 'https://rawcdn\.githack\.com' || true)"; \
    if [ -z "$fonts" ]; then echo "no script asks githack for its fonts: is this the release they were fetched for?" >&2; exit 1; fi; \
    echo "$fonts" | xargs -r sed -i "s#https://rawcdn\.githack\.com/#${ORIGIN}/gh/#g"; \
    gfonts="$(find "$html" -path "$html/docs" -prune -o -type f -name '*.js' -print | xargs -r grep -l 'fonts\.googleapis\.com' || true)"; \
    if [ -z "$gfonts" ]; then echo "no script imports Google's fonts: is this the release that was read?" >&2; exit 1; fi; \
    echo "$gfonts" | xargs -r sed -i -E "s#@import url\\('https://fonts\\.googleapis\\.com/[^']*'\\);##g"; \
    for u in $(cat $fonts | grep -oE "${ORIGIN}/gh/[^\"'\`) ]+" | sort -u); do \
      test -s "$html/gh/${u#"${ORIGIN}/gh/"}" || { echo "no font here for $u" >&2; exit 1; }; \
    done; \
    left="$(find "$html" /etc/nginx -path "$html/docs" -prune -o -path "$html/gh" -prune -o -type f ! -name '*.md' ! -name '*.map' ! -name '*.d.ts' -print \
      | xargs -r grep -lE 'cdn\.jsdelivr\.net|rawcdn\.githack\.com|fonts\.(googleapis|gstatic)\.com' || true)"; \
    if [ -n "$left" ]; then echo "still naming jsDelivr, githack or Google's fonts:" >&2; echo "$left" >&2; exit 1; fi; \
    for p in @bentopdf/pymupdf-wasm@0.11.16 @bentopdf/gs-wasm@0.1.1 coherentpdf@2.5.5 tesseract.js@v @embedpdf/pdfium@2.9.1 @embedpdf/fonts-; do \
      grep -rqF "${ORIGIN}/npm/$p" "$html/assets" || { echo "no script asks for $p" >&2; exit 1; }; \
    done; \
    grep -qF "${ORIGIN}/npm/tesseract.js-core@v" "$html/npm/tesseract.js@v7.0.0/dist/worker.min.js"; \
    grep -qF "${ORIGIN}/npm/@tesseract.js-data/" "$html/npm/tesseract.js@v7.0.0/dist/worker.min.js"; \
    sw="$html/sw.js"; \
    if [ "$(grep -c "^const CACHE_VERSION = 'bentopdf-v[0-9]*';\$" "$sw")" != 1 ] \
        || [ "$(grep -c '^async function cacheFirstStrategyWithDedup' "$sw")" != 1 ]; then \
      echo "$sw is not the shape its cache name and fetch were written for" >&2; exit 1; \
    fi; \
    sed -i -e "s#^const CACHE_VERSION = 'bentopdf-v\([0-9]*\)';\$#const CACHE_VERSION = 'bentopdf-v\\1-vm1';#" \
      -e "/^async function cacheFirstStrategyWithDedup/,/const networkResponse = await fetch(request);/ s#const networkResponse = await fetch(request);#const networkResponse = await fetch(request, { cache: 'no-cache' });#" "$sw"; \
    if [ "$(grep -c "cache: 'no-cache'" "$sw")" != 1 ] || ! grep -q "^const CACHE_VERSION = 'bentopdf-v[0-9]*-vm1';\$" "$sw"; then \
      echo "$sw did not take its cache name and fetch" >&2; exit 1; \
    fi; \
    mkdir -p "/out$html" /out/etc/nginx; \
    mv "$html/npm" "/out$html/npm"; \
    mv "$html/gh" "/out$html/gh"; \
    for f in $changed $fonts $gfonts "$html/_headers" "$sw"; do \
      case "$f" in "$html/npm/"*) continue ;; esac; \
      mkdir -p "/out${f%/*}"; cp -p "$f" "/out$f"; \
    done; \
    cp -p /etc/nginx/security-headers.conf /etc/nginx/security-headers-docs.conf /out/etc/nginx/

FROM upstream
COPY --from=site /out/ /
