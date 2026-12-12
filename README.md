# stack

Base infrastructure for a dev machine: a local [kind](https://kind.sigs.k8s.io)
cluster where [Argo CD](https://argo-cd.readthedocs.io) deploys everything from git.

| Service | URL | What |
|---|---|---|
| traefik | `http://traefik.localhost` | Ingress on 127.0.0.1:80/443, with the [traefik-oidc-auth](https://github.com/sevensolutions/traefik-oidc-auth) plugin |
| Argo CD | `http://argocd.localhost` | GitOps; syncs `k8s/apps` (app of apps) |
| Dex | `http://dex.localhost` | SSO for Argo CD and traefik; one admin user `admin@stack.localhost` |
| LiteLLM | `http://litellm.localhost` | From the [ai repo](https://github.com/Breee/ai) (`k8s/litellm/`) |

## Layout

| Path | What |
|---|---|
| `cluster/kind.yaml` | kind cluster `stack` (node image pinned) |
| `k8s/root.yaml` | Root Argo CD Application for `k8s/apps` |
| `k8s/apps/<app>.yaml` | One Application per app: chart + version + values source |
| `k8s/<app>/values.yaml` | Helm values |
| `k8s/<app>/extra-manifests/` | Extra manifests deployed with the app |
| `traefik/` | Docker compose traefik for remaining compose apps; LAN HTTPS only |
| `Makefile` | Bootstrap and secrets |

## Requirements

`docker`, `kind`, `kubectl`, `helm`, `yq`, `uv`, `openssl`.

## Setup (new machine)

```bash
git clone https://github.com/Breee/stack.git && cd stack
export OPENROUTER_API_KEY=...   # once; stored in the secrets file
make setup
```

`make setup` does, idempotently:

1. Creates the kind cluster `stack` (`cluster/kind.yaml`).
2. `make secrets`: on first run asks for the Dex admin password (stored only as a
   bcrypt hash) and generates client, session and LiteLLM secrets into
   `~/.config/stack/secrets.env` (mode 600). Then applies them as cluster Secrets.
3. Installs traefik and Argo CD with helm, using the chart versions and values
   from `k8s/apps/` (no versions in the Makefile).
4. Applies `k8s/root.yaml`. From then on Argo CD manages everything, including
   traefik and itself.

Log in at `http://argocd.localhost` as `admin@stack.localhost`.

### Moving to a new machine

Copy `~/.config/stack/secrets.env` over before `make setup` to keep the same
password and the LiteLLM master key (it encrypts credentials stored in the
database; never change it once the database holds data). Without it, setup
generates new secrets. Database contents are not migrated.

## Day to day

| Command | What |
|---|---|
| `make password` | Change the Dex admin password (restarts Dex) |
| `make secrets` | Re-apply Secrets from the secrets file |
| `make destroy` | Delete the cluster (secrets file stays) |

The cluster survives reboots (docker restarts the kind node).

## Updates

Everything is pinned: charts in `k8s/apps/*.yaml`, the node image in
`cluster/kind.yaml` (tag + digest), compose images by digest. Renovate
(`renovate.json`) opens PRs and automerges minor, patch and digest updates;
majors need review. Argo CD picks up merged changes automatically.

## Adding an app

1. Add `k8s/apps/<app>.yaml` (see `k8s/apps/dex.yaml`) and `k8s/<app>/values.yaml`.
2. Expose it with an Ingress on `<app>.localhost`.
3. For SSO, add the middleware `traefik-oidc@kubernetescrd` and add
   `http://<app>.localhost/oidc/callback` to the `traefik` client in
   `k8s/dex/values.yaml`.

In-cluster, CoreDNS resolves `*.localhost` to traefik, so the same URLs work
inside and outside the cluster.
