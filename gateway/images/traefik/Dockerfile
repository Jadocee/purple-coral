# Traefik as the gateway runs it: upstream's image with the CrowdSec bouncer
# plugin built in, so that no start asks plugins.traefik.io for it
# (docs/decisions.md, The CrowdSec plugin is built into Traefik's image).
# Traefik loads a local plugin from ./plugins-local/src/<module> under its
# working directory, / in upstream's image (localGoPath in
# pkg/plugins/plugins.go at v3.8.3), and builds it from source with Yaegi as
# it would a fetched one. The plugin's archive is the one the catalogue serves
# Traefik, checked against its sha256 before any step runs, so no step here
# reaches the network. stacks/core.yaml builds this as gw-traefik, tagged with
# the release upstream names: move the two together. The plugin's release is
# PLUGIN_VERSION alone, and the checksum moves with it.
#
# Exact, not the floating v3.7: a cached older 3.7 patch would build under it.
# v3.7.13 is the floor for its own fixes (h2c upgrade smuggling, rootless
# request-targets, AGENTS.md §5), and it drops request trailer values
# (CVE-2026-88004), which only a body read ahead of the proxy fills in. Here
# that read is CrowdSec AppSec's, and it runs only for sources lan-only then
# refuses. aliasHeadersStrategy arrived in 3.7.12. Older refuses the static
# configuration outright ("field not found"), which is the failure wanted.
FROM docker.io/library/traefik:v3.8.3@sha256:1b619d8d1a5b81c0669c88bb131d09e8fbf578f5105e6d4bc516121ef7db0a09 AS upstream

# The site stage unpacks. The image is upstream's with only the plugin's
# directory copied over it.
FROM upstream AS site

ARG PLUGIN_VERSION=v1.8.5
ADD --checksum=sha256:f32b440516c63a2e8eec008a400509f1c4951d3ac95594de4a9acde7ef25aa39 https://plugins.traefik.io/public/download/github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin/${PLUGIN_VERSION} /tmp/plugin.zip

# The build fails unless the archive holds one directory whose module, whose
# manifest's import and whose reported version are the ones its address names,
# with the dependencies vendored, since Traefik fetches nothing for a local
# plugin. Every file is root's and read-only to Traefik.
RUN set -eu; \
    module=github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin; \
    want="$PLUGIN_VERSION"; \
    mkdir /tmp/unpacked; \
    unzip -q /tmp/plugin.zip -d /tmp/unpacked; \
    set -- /tmp/unpacked/*; \
    if [ "$#" -ne 1 ] || [ ! -d "$1" ]; then echo "the archive holds more than one directory: is this the catalogue's?" >&2; exit 1; fi; \
    src="$1"; \
    grep -qx "module $module" "$src/go.mod" || { echo "go.mod names another module" >&2; exit 1; }; \
    grep -qx "import: $module" "$src/.traefik.yml" || { echo ".traefik.yml imports another package" >&2; exit 1; }; \
    grep -q "^type: middleware" "$src/.traefik.yml" || { echo ".traefik.yml is not a middleware's" >&2; exit 1; }; \
    grep -q "pluginVersion = \"$want\"" "$src/version.go" || { echo "version.go reports another release than $want" >&2; exit 1; }; \
    test -s "$src/vendor/modules.txt" || { echo "the archive vendors no dependencies" >&2; exit 1; }; \
    dest="/out/plugins-local/src/$module"; \
    mkdir -p "$dest"; \
    cp -R "$src/." "$dest/"; \
    find /out -type d -exec chmod 0755 {} +; \
    find /out -type f -exec chmod 0644 {} +; \
    chown -R 0:0 /out

FROM upstream
COPY --from=site /out/ /
