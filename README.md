# docker-smtprelay-redsocks

Docker container that wraps [grafana/smtprelay](https://github.com/grafana/smtprelay) with [redsocks](https://github.com/darkk/redsocks), redirecting all outbound SMTP traffic (ports 25, 465, 587) through a SOCKS or HTTP proxy.

Useful when your SMTP relay must egress from a specific IP or network that is only reachable via a proxy.

## Quick start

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

The image is published to both [Docker Hub](https://hub.docker.com/r/psaintelligence/smtprelay-redsocks) and [GHCR](https://github.com/psaintelligence/docker-smtprelay-redsocks/pkgs/container/smtprelay-redsocks):

```
psaintelligence/smtprelay-redsocks:latest
ghcr.io/psaintelligence/smtprelay-redsocks:latest
```

> **`--cap-add=NET_ADMIN` is required.** The entrypoint installs iptables NAT rules that redirect outbound SMTP traffic to redsocks. Without this capability the container will refuse to start with a clear error. The container does not need `--privileged`.

## How it works

```
┌─────────────────────────────────────────────┐
│ container                                   │
│                                             │
│  smtprelay ──► :25/465/587 ──► iptables    │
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

1. `smtprelay` accepts inbound mail and connects to the upstream SMTP server on port 25/465/587.
2. `iptables` NAT rules in the `OUTPUT` chain redirect those connections to local port 1080.
3. `redsocks` listens on `:1080` and tunnels the connection to your configured proxy.
4. The proxy delivers the traffic to the upstream SMTP server.

The iptables rules are installed idempotently, so re-running the entrypoint (e.g. `docker restart`) does not duplicate them.

## Configuration

### smtprelay

All `smtprelay` configuration is passed through as CLI arguments or environment variables. Refer to the [grafana/smtprelay docs](https://github.com/grafana/smtprelay) for the full reference. Anything after the entrypoint is forwarded to `smtprelay`:

```bash
docker run ... ghcr.io/psaintelligence/smtprelay-redsocks:latest -listen :25 -allowed-hosts smtp.example.com
```

### Redsocks

| Variable | Default | Description |
| --- | --- | --- |
| `REDSOCKS_TARGET_IP` | `socks-proxy` | Address of the upstream proxy that SMTP traffic is redirected to. |
| `REDSOCKS_TARGET_PORT` | `1080` | Port of the upstream proxy. |
| `REDSOCKS_TARGET_TYPE` | `socks5` | Proxy type. One of `socks4`, `socks5`, `connect` (HTTPS), or `http-relay`. |
| `REDSOCKS_TARGET_USER` | _(none)_ | Optional username for proxy authentication. |
| `REDSOCKS_TARGET_PASS` | _(none)_ | Optional password for proxy authentication. Auth is enabled only when **both** `USER` and `PASS` are set. |

### Preflight checks

On startup the entrypoint performs two checks and exits with a non-zero code on failure:

1. **Proxy reachability** — the target host must respond to ICMP ping (`ping -c 1 -W 5`). If your proxy blocks ICMP, this check will fail even though the proxy itself is healthy; provide a hostname that resolves and responds to ping, or containerize on a network where it does.
2. **NET_ADMIN capability** — a transient `dummy` network interface is created and removed. Failure means `--cap-add=NET_ADMIN` was not granted.

## Tags

| Tag | Meaning |
| --- | --- |
| `latest` | Most recent `v*` release tag. |
| `v2.5.3` | Pinned to a release (`v<smtprelay-version>`). |
| `dev-<sha>` | Build from the `dev` branch, suffixed with the commit SHA. |

The smtprelay version is set by the `COMMIT_TAG` build arg in the `Dockerfile` and tracks an upstream [grafana/smtprelay](https://github.com/grafana/smtprelay) release tag.

## Sources

- Container source — https://github.com/psaintelligence/docker-smtprelay-redsocks
- Docker Hub — https://hub.docker.com/r/psaintelligence/smtprelay-redsocks
- GHCR — https://github.com/psaintelligence/docker-smtprelay-redsocks/pkgs/container/smtprelay-redsocks
- Upstream smtprelay — https://github.com/grafana/smtprelay
- Upstream redsocks — https://github.com/darkk/redsocks

## License

MIT — see [LICENSE](LICENSE).
