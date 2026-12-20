# Docker smtprelay with redsocks

[![Container Build & Publish](https://github.com/psaintelligence/docker-smtprelay-redsocks/actions/workflows/docker-publish.yml/badge.svg)](https://github.com/psaintelligence/docker-smtprelay-redsocks/actions/workflows/docker-publish.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://github.com/psaintelligence/docker-smtprelay-redsocks/blob/main/LICENSE)

Maintained by **[PSA Intelligence](https://github.com/psaintelligence)**.

Docker container wrapping [grafana/smtprelay](https://github.com/grafana/smtprelay) with [redsocks](https://github.com/darkk/redsocks) to transparently redirect outbound SMTP traffic (ports `25`, `465`, `587`) through a SOCKS or HTTP proxy.

## Features

- Multi-stage Go 1.27 build compiling `grafana/smtprelay` from a pinned upstream tag into a minimal `debian:trixie-slim` runtime image.
- Idempotent `iptables` NAT `OUTPUT` redirection for outbound SMTP ports (`25`, `465`, `587`) to `redsocks` (`127.0.0.1:1080`).
- Runs the entrypoint as `root` with `--cap-add=NET_ADMIN` (required to configure `iptables` NAT rules; `redsocks` drops privileges to the `redsocks` user, and `--privileged` is not needed).
- Clean signal propagation (`SIGTERM`/`SIGINT`) and child process supervision.

## Quick Start

**GitHub Container Registry (Primary):** `ghcr.io/psaintelligence/smtprelay-redsocks:latest`
**Docker Hub (Secondary Mirror):** `psaintelligence/smtprelay-redsocks:latest`

| Registry | Package Page | Pull Command |
| --- | --- | --- |
| **GitHub Container Registry (Primary)** | https://github.com/psaintelligence/docker-smtprelay-redsocks/pkgs/container/smtprelay-redsocks | `docker pull ghcr.io/psaintelligence/smtprelay-redsocks:latest` |
| **Docker Hub (Secondary)** | https://hub.docker.com/r/psaintelligence/smtprelay-redsocks | `docker pull psaintelligence/smtprelay-redsocks:latest` |

```bash
docker run -d \
  --name smtprelay \
  --cap-add=NET_ADMIN \
  -p 25:25 \
  -e REDSOCKS_TARGET_IP=socks-proxy \
  -e REDSOCKS_TARGET_PORT=1080 \
  -e REDSOCKS_TARGET_TYPE=socks5 \
  -e SMTPRELAY_LISTEN=:25 \
  -e SMTPRELAY_ALLOWED_HOSTS=smtp.example.com \
  ghcr.io/psaintelligence/smtprelay-redsocks:latest
```

### Docker Compose

See [`examples/docker-compose.yml`](examples/docker-compose.yml):

```yaml
services:
  smtprelay:
    image: ghcr.io/psaintelligence/smtprelay-redsocks:latest
    cap_add:
      - NET_ADMIN
    ports:
      - "25:25"
    environment:
      REDSOCKS_TARGET_IP: socks-proxy
      REDSOCKS_TARGET_PORT: "1080"
      REDSOCKS_TARGET_TYPE: socks5
      SMTPRELAY_LISTEN: ":25"
      SMTPRELAY_ALLOWED_HOSTS: smtp.example.com
    restart: unless-stopped
```

> **`--cap-add=NET_ADMIN` is required.** The entrypoint configures `iptables` NAT rules to redirect outbound SMTP traffic to `redsocks`. Without `NET_ADMIN`, the container exits immediately with a clear error.

## How It Works

```text
┌─────────────────────────────────────────────┐
│ container                                   │
│                                             │
│  smtprelay ──► :25/465/587 ──► iptables     │
│                                   │         │
│                                   ▼ REDIRECT│
│                                :1080        │
│                                   │         │
│                                   ▼         │
│                               redsocks      │
│                                   │         │
└───────────────────────────────────┼─────────┘
                                    ▼
                          SOCKS5 / HTTP proxy
                                    │
                                    ▼
                              upstream SMTP
```

## Configuration

### `smtprelay`

All `smtprelay` options can be supplied via environment variables or CLI arguments passed after the image name (see the [grafana/smtprelay docs](https://github.com/grafana/smtprelay)):

```bash
docker run --cap-add=NET_ADMIN ... ghcr.io/psaintelligence/smtprelay-redsocks:latest \
  -listen :25 -allowed-hosts smtp.example.com
```

### `redsocks` Environment Variables

| Variable | Default | Description |
| --- | --- | --- |
| `REDSOCKS_TARGET_IP` | `socks-proxy` | Hostname or IP address of the upstream proxy |
| `REDSOCKS_TARGET_PORT` | `1080` | Port of the upstream proxy |
| `REDSOCKS_TARGET_TYPE` | `socks5` | Proxy type: `socks4`, `socks5`, `http-connect` (HTTPS), or `http-relay` |
| `REDSOCKS_TARGET_USER` | *(none)* | Optional proxy username |
| `REDSOCKS_TARGET_PASS` | *(none)* | Optional proxy password (auth is enabled only when both `USER` and `PASS` are set) |
| `REDSOCKS_SKIP_PREFLIGHT` | `0` | Set to `1` to skip the startup TCP reachability check |

### Preflight Checks

On startup the entrypoint verifies:
1. **`NET_ADMIN` capability** — creates and deletes a transient dummy interface before applying `iptables` rules.
2. **Proxy TCP reachability** — connects to `${REDSOCKS_TARGET_IP}:${REDSOCKS_TARGET_PORT}` (unless `REDSOCKS_SKIP_PREFLIGHT=1`).

## Security & Verification

All `v*` release images are scanned with Trivy, signed with keyless Sigstore Cosign (GitHub Actions OIDC), and published with GitHub Artifact Attestations (SLSA provenance and CycloneDX SBOM) on GHCR.

```bash
# Verify GitHub SLSA build provenance (GHCR)
gh attestation verify oci://ghcr.io/psaintelligence/smtprelay-redsocks:latest \
  --owner psaintelligence

# Verify GitHub CycloneDX SBOM attestation (GHCR)
gh attestation verify oci://ghcr.io/psaintelligence/smtprelay-redsocks:latest \
  --owner psaintelligence \
  --predicate-type https://cyclonedx.org/bom

# Verify Sigstore Cosign keyless signature (GHCR or Docker Hub)
cosign verify ghcr.io/psaintelligence/smtprelay-redsocks:latest \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp '^https://github\.com/psaintelligence/github-workflows-public/\.github/workflows/container-publish\.yml@'
```

## Building from Source & Local Testing

| Build `ARG` | Default | Description |
| --- | --- | --- |
| `COMMIT_TAG` | `v2.5.4` | Upstream `grafana/smtprelay` tag (optionally `<tag>+<commit>`) |
| `SOURCE_REPO` | `https://github.com/grafana/smtprelay.git` | Upstream Git repository URL |
| `COMMIT_REF` | `unknown` | OCI `org.opencontainers.image.version` label |
| `COMMIT_HASH` | `unknown` | OCI `org.opencontainers.image.revision` label |
| `BUILD_DATE` | `unknown` | OCI `org.opencontainers.image.created` label |

```bash
make build  # Build local image with Git/date OCI labels
make lint   # Run Hadolint, ShellCheck, compose, and README checks
make test   # Run container smoke tests (./tests/run.sh)
make scan   # Run Trivy vulnerability scan (HIGH,CRITICAL)
make check  # Run lint, test, and scan
```

Or run directly:

```bash
docker build -t ghcr.io/psaintelligence/smtprelay-redsocks:local .

# Run container smoke tests
./tests/run.sh
```

## Credits & License

- **Upstream `smtprelay`** — [grafana/smtprelay](https://github.com/grafana/smtprelay)
- **Upstream `redsocks`** — [darkk/redsocks](https://github.com/darkk/redsocks)
- **License** — MIT License — see [LICENSE](LICENSE).
