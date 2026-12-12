# stack

Base container infrastructure for this machine. Each folder is one compose
project, deployable by hand or by [Arcane](https://getarcane.app) Git Sync
(Pull, compose path `<folder>/compose.yaml`, Sync Files on).

| Project | What |
|---|---|
| `arcane/` | [Arcane](https://getarcane.app) UI at `http://arcane.localhost`; deploys the other projects via Git Sync |
| `traefik/` | Reverse proxy on the external `proxy` network for remaining compose apps; LAN HTTPS only |
| `cluster/`, `k8s/` | kind cluster `stack` (`make setup`): its traefik serves `*.localhost` on 127.0.0.1:80/443; Argo CD deploys `k8s/apps` (argocd, dex, traefik, litellm) |

## Bootstrap (once per host)

```bash
docker network create proxy
docker compose -f traefik/compose.yaml up -d
(umask 077; cat > arcane/.env <<EOF
ARCANE_ENCRYPTION_KEY=$(openssl rand -hex 32)
ARCANE_ADMIN_STATIC_API_KEY=arc_$(openssl rand -hex 32)
ARCANE_PROJECTS_DIRECTORY=$HOME/.local/share/arcane/projects
EOF
)
docker compose -f arcane/compose.yaml up -d
gitops/bootstrap.sh
```

First UI login: user `arcane`, password from
`docker compose -f arcane/compose.yaml cp arcane:/app/data/initial-admin-password .`

## GitOps

`gitops/syncs.yaml` declares the git repositories and syncs; `gitops/bootstrap.sh`
applies it through the Arcane API (idempotent, re-run after editing). Arcane then
pulls every 5 minutes and redeploys running projects on change — including
`traefik` and `arcane` itself, so a merged Renovate PR rolls out without manual steps.

Machine-only values (LAN IP, cert paths, API keys) go in `gitops/env/<sync>.env`
(gitignored); bootstrap sends them as the sync's env. Example `gitops/env/traefik.env`:

```
TRAEFIK_LAN_IP=192.168.1.10
TRAEFIK_CERTS_DIR=/home/me/certs
```

All images are pinned by version and digest; Renovate (`renovate.json`) updates them.

## Convention for app stacks

Apps (e.g. the `ai` repo's `docker/compose.yaml`) assume `proxy` exists and
traefik runs. They join `proxy` as an external network and only add labels;
they never define traefik or publish host ports.
