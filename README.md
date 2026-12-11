# stack

Base container infrastructure for this machine. Each folder is one compose
project, deployable by hand or by [Arcane](https://getarcane.app) Git Sync
(Pull, compose path `<folder>/compose.yaml`, Sync Files on).

| Project | What |
|---|---|
| `traefik/` | Shared reverse proxy on the external `proxy` network; routes `*.localhost` via docker labels |

## Setup

```bash
docker network create proxy            # once per host
docker compose -f traefik/compose.yaml up -d
```

Variables: `TRAEFIK_LAN_IP` (bind 443 on the LAN address, default 127.0.0.1),
`TRAEFIK_CERTS_DIR` (TLS certs, default `../../kellerkind/local/certs`).

## Convention for app stacks

Apps (e.g. the `ai` repo's `docker/compose.yaml`) assume `proxy` exists and
traefik runs. They join `proxy` as an external network and only add labels;
they never define traefik or publish host ports.
