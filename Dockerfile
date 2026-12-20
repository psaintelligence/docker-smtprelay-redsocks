# syntax=docker/dockerfile:1

# https://stackoverflow.com/questions/70971310/how-to-make-docker-container-connect-everything-through-proxy
# https://github.com/grafana/smtprelay/blob/main/Dockerfile

# https://hub.docker.com/r/alpine/git/tags
FROM docker.io/alpine/git:2.56.1@sha256:af4922c521d27bb75cb34e3c88c763134fec1d454a8e1f857a17558f5ea52fb1 AS source

# https://github.com/grafana/smtprelay/tags
# v2.4.0 = 2026-01-29
# v2.5.3 = 2026-06-20
# v2.5.4 = 2026-12-17
ARG COMMIT_TAG="v2.5.4"
ARG SOURCE_REPO="https://github.com/grafana/smtprelay.git"

WORKDIR /clone

RUN set -eux && \
    SOURCE_COMMIT_ID="${COMMIT_TAG#*+}" && \
    SOURCE_TAG_BRANCH="${COMMIT_TAG%%+*}" && \
    git clone --config advice.detachedHead=false --depth 1 --branch "${SOURCE_TAG_BRANCH}" "${SOURCE_REPO}" /clone && \
    if [ "${SOURCE_COMMIT_ID}" != "${COMMIT_TAG}" ] && [ -n "${SOURCE_COMMIT_ID}" ]; then \
        git reset --hard "${SOURCE_COMMIT_ID}"; \
    fi && \
    git log -n 1

# https://hub.docker.com/_/golang/tags
FROM docker.io/library/golang:1.27-trixie@sha256:9e90ede802d84ae4c908cea5ebd9751386bd5c925d94e51c45b38844341e4e50 AS builder

# hadolint ignore=DL3008
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    rm -f /etc/apt/apt.conf.d/docker-clean && \
    export DEBIAN_FRONTEND=noninteractive && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
      ca-certificates \
      make \
      git && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /go/src/github.com/grafana/smtprelay
COPY --from=source /clone/. ./

ARG TARGETOS
ARG TARGETARCH
ARG TARGETVARIANT

ENV CGO_ENABLED=0
ENV GOOS=${TARGETOS} GOARCH=${TARGETARCH} GOARM=${TARGETVARIANT}

RUN go mod download && \
    make build && \
    bin/smtprelay --version

# https://hub.docker.com/_/debian/tags
FROM docker.io/library/debian:trixie-slim@sha256:353279db7fe205451ab3aaf24621c31ce51c344b72fc8a1e9e8003dc03833747 AS production

# hadolint ignore=DL3008
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    rm -f /etc/apt/apt.conf.d/docker-clean && \
    export DEBIAN_FRONTEND=noninteractive && \
    apt-get update && \
    apt-get upgrade -y --no-install-recommends && \
    apt-get install -y --no-install-recommends \
      ca-certificates \
      iptables \
      iproute2 \
      iputils-ping \
      gettext-base \
      redsocks && \
    apt-get autoremove -y && \
    rm -rf /var/lib/apt/lists/*

COPY --from=builder /go/src/github.com/grafana/smtprelay/bin/smtprelay /usr/local/bin/smtprelay
COPY redsocks-template.conf /etc/redsocks-template.conf
COPY --chmod=0755 entrypoint.sh /entrypoint.sh

# Build metadata for OCI labels (placed late to preserve layer cache)
ARG COMMIT_REF="unknown"
ARG COMMIT_HASH="unknown"
ARG BUILD_DATE="unknown"

LABEL org.opencontainers.image.title="Docker smtprelay with redsocks" \
      org.opencontainers.image.description="Wraps grafana/smtprelay with redsocks to redirect outbound SMTP traffic through a SOCKS or HTTP proxy" \
      org.opencontainers.image.authors="Nicholas de Jong <ndejong@psaintelligence.com>" \
      org.opencontainers.image.vendor="PSA Intelligence" \
      org.opencontainers.image.source="https://github.com/psaintelligence/docker-smtprelay-redsocks" \
      org.opencontainers.image.url="https://github.com/psaintelligence/docker-smtprelay-redsocks" \
      org.opencontainers.image.documentation="https://github.com/psaintelligence/docker-smtprelay-redsocks#readme" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.version="${COMMIT_REF}" \
      org.opencontainers.image.revision="${COMMIT_HASH}" \
      org.opencontainers.image.created="${BUILD_DATE}"

ENTRYPOINT ["/entrypoint.sh"]
