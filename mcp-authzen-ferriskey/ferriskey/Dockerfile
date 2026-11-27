# Bootstrap image: ferris-ctl plus curl/jq for the steps ferris-ctl has no
# command for.

# Temporary: ferris-ctl is built from the main branch of a fork carrying the
# client_credentials fix (token responses without a refresh_token).
FROM rust:1.95-bookworm AS ferris-ctl
ARG FERRIS_CTL_REPO=https://github.com/embesozzi/ferriskey-cli.git
ARG FERRIS_CTL_REF=main
RUN git clone "$FERRIS_CTL_REPO" /src && \
    cd /src && git checkout "$FERRIS_CTL_REF" && \
    cargo build --release

# Original, to restore once the fix is released upstream:
# FROM ghcr.io/ferriskey/ferris-ctl:latest AS ferris-ctl

FROM debian:bookworm-slim

RUN apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates curl jq libssl3 && \
    rm -rf /var/lib/apt/lists/*

COPY --from=ferris-ctl /src/target/release/ferris-ctl /usr/local/bin/ferris-ctl
# Original (official image):
# COPY --from=ferris-ctl /usr/local/bin/ferris-ctl /usr/local/bin/ferris-ctl

ENTRYPOINT ["/opt/ferriskey/bootstrap-authzen.sh"]
