# Up's feed, up-fetch (stacks/budget.yaml): each fed partner's settled Up
# transactions, read with their own token and written to
# CONFIG_ROOT/household/feeds for the household job to import. Built on the
# VM by `make household`, or pulled where CI built it from the same files
# (../../../tools/images.sh).
#
# Rust on Alpine, which builds one static binary against musl. Cargo.lock
# pins every crate by its checksum, and up-banking, Up's client, by the
# commit Cargo.toml names, so the build reaches crates.io and GitHub alone.
# The unit tests run before the binary is made, so a build that fails them
# makes no image. The image is the binary and nothing else: no shell, no
# package manager and no certificate store. The Web PKI's roots and the time
# zone database are compiled into the binary, so the client needs no store
# and TZ no /usr/share/zoneinfo. The tag is pinned to a release, as every
# image in the stack is (AGENTS.md section 6).
FROM docker.io/library/rust:1.100.1-alpine@sha256:1906bb6dd3d6de828a5b0707f06fb35c1f1de4e79c3bceb0193df54e7caa6d32 AS build

WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src ./src
RUN cargo test --release --locked && \
    cargo build --release --locked && \
    install -D -m 0555 target/release/up-fetch /out/up-fetch

FROM scratch
COPY --from=build /out/ /
# Compose runs it as PUID:PGID. 65534 is nobody, for a run without Compose.
USER 65534:65534
ENTRYPOINT ["/up-fetch"]
