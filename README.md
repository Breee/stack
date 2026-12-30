# stack

Base infrastructure for a dev machine: a local [kind](https://kind.sigs.k8s.io)
cluster where [Argo CD](https://argo-cd.readthedocs.io) deploys everything from git.

| Service | URL | What |
|---|---|---|
| Homepage | `https://services.localhost` | Dashboard; discovers annotated Ingresses and Traefik IngressRoutes |
| traefik | `https://traefik.localhost` | Ingress on 127.0.0.1:80/443, with the [traefik-oidc-auth](https://github.com/sevensolutions/traefik-oidc-auth) plugin |
| Argo CD | `https://argocd.localhost` | GitOps; syncs `k8s/apps` (app of apps) |
| Pocket ID | `https://id.localhost` | YubiKey/passkey-only OIDC provider; enrollment before SSO cutover |
| Grafana | `https://grafana.localhost` | Pocket ID SSO test instance (generic_oauth UI login, `[auth.jwt]` for API/MCP clients); no datasource wired in |
| LiteLLM | `https://litellm.localhost` | LLM gateway with Pocket ID UI SSO; `/v1` remains API-key protected |
| Paperclip | `https://paperclip.localhost` | Agent orchestration; OpenCode routes through LiteLLM |
| OpenHands | `https://openhands.localhost/canvas` | OpenCode control center and automations through LiteLLM |
| KubeVirt | — | Disposable local VMs; use `scripts/vm`, no web UI |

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

`docker`, `kind`, `kubectl`, `helm`, `yq`, `uv`, `openssl`, `mkcert`.
Disposable VMs also require `/dev/kvm`, OpenSSH and the
[`virtctl` Krew plugin](https://kubevirt.io/user-guide/user_workloads/virtctl_client_tool/#install-virtctl-with-krew)
(`kubectl krew install virt`). The shared inotify instance limit must be at least
1024; otherwise KubeVirt's handler cannot start alongside the other local services:

```bash
echo 'fs.inotify.max_user_instances = 1024' | sudo tee /etc/sysctl.d/90-stack-inotify.conf
sudo sysctl --system
```

To retain a stricter limit, increase it only for this host; no KubeVirt emulation is enabled.

`make setup` also checks this requirement and stops with the command above when
it is too low.

## Setup (new machine)

```bash
git clone https://github.com/Breee/stack.git && cd stack
export OPENROUTER_API_KEY=...   # once; stored in the secrets file
make setup
```

`make setup` does, idempotently:

1. Creates the kind cluster `stack` (`cluster/kind.yaml`).
2. `make secrets`: generates client, session, Pocket ID and LiteLLM secrets into
   `~/.config/stack/secrets.env` (mode 600), then applies them as cluster Secrets.
3. `make tls`: creates a local mkcert CA and certificate for the service names,
   then installs the certificate and CA into cluster Secrets. Private keys stay
   outside git under `~/.config/stack/tls` and `~/.local/share/mkcert`.
4. Installs Argo CD with helm, using the chart version and values from
   `k8s/apps/argocd.yaml` (no versions in the Makefile).
5. Applies `k8s/root.yaml`. Argo CD then installs and manages everything,
   including traefik and itself.
6. `make pocket-id-config`: once Pocket ID is running, provisions the `admins`
   group and Argo CD/Traefik OIDC clients from the existing machine secrets.
   Before initial enrollment it prints the setup URL instead; rerun `make setup`
   afterward. Group changes preserve other members.

Run `make trust` once (prompts for sudo) to install the CA in the system and
browser trust stores. Sign in to services with your Pocket ID YubiKey.

### Pocket ID

Pocket ID at `https://id.localhost` is the only login provider. Initial admin
creation and YubiKey enrollment are interactive; public signups are disabled. Then
`make pocket-id-config` selects the initial admin, provisions the `admins` group
and Argo CD/Traefik/LiteLLM clients. Only members of `admins` can use them; the
initial admin is added automatically. The deployment requires trusted HTTPS,
restricts authenticators to security keys, and uses its own PostgreSQL database.

Rerun `make pocket-id-config` after adding a new protected hostname so Traefik's
callback list stays current. The local CA is valid only on this machine; moving
to a real domain later can replace mkcert with publicly trusted certificates.

### Grafana

Grafana (`k8s/apps/grafana.yaml`, chart `10.5.15`) is a Pocket ID SSO test
instance: no datasource is wired in yet. The browser UI signs in through
`generic_oauth` against the confidential `grafana` client
(`GRAFANA_CLIENT_SECRET`, `make secrets`); only the `admins` group gets the
`Admin` role, everyone else gets `Viewer` (`role_attribute_path`). `[auth.jwt]`
additionally trusts Pocket ID's JWKS for API/MCP clients that present a Pocket
ID ID token in the `Authorization: Bearer <token>` header, pinning both the
issuer and the audience (`expect_claims`) to the public PKCE client
`grafana-cli` (`http://localhost/callback`, port-agnostic per Pocket ID's
loopback match, no client secret) that native tools such as `gcx login --web`
use and send the ID token this way. (mcp-grafana instead uses
`--require-user-credentials` with a separate `X-JWT-Assertion` header, which
is not what this instance is configured for.) Both clients
are provisioned by `scripts/configure-pocket-id.py`; `grafana-cli` is not
group-restricted, so any Pocket ID account can obtain a token for it, but the
role mapping still applies.

### Paperclip

Paperclip stores its embedded database, uploads, and agent workspaces on the
host-backed `paperclip` volume, which survives local cluster recreation. In an
OpenCode agent, choose a LiteLLM model such as `litellm/balanced` or
`litellm/auto`. The gateway credentials and signing secrets are generated by
`make secrets`; no provider key is stored in git.

### OpenHands

OpenHands is deployed by Argo CD from the `v1.57.0` chart. Its UI is protected
by the existing Pocket ID middleware; the OSS edition has no native user accounts
or OIDC. The browser also asks for its session API key, available without printing
secrets with:

```bash
kubectl --context kind-stack -n openhands get secret openhands-secrets \
  -o jsonpath='{.data.SESSION_API_KEY}' | base64 -d
```

Choose **OpenCode** during onboarding. The managed configuration supplies
LiteLLM credentials and defaults to `litellm/auto`. Conversations, workspaces,
OpenCode configuration and credentials persist on the host-backed `openhands`
volume. Agents run in this single pod; it has no Kubernetes API token or RBAC.

### GitLab (scaled to zero)

The GitLab test instance (`gitlab.localhost`) is scaled to zero replicas in
`k8s/gitlab/gitlab.yaml` to save memory and CPU. Its PVC, secrets and config are
kept. No runners or other apps depend on it. To start it again, either:

```bash
# Temporary (Argo CD self-heal reverts this on the next sync):
kubectl --context kind-stack -n gitlab scale deploy/gitlab --replicas=1
# Persistent: set `replicas: 1` in k8s/gitlab/gitlab.yaml, commit and push.
```

Stop it with `kubectl --context kind-stack -n gitlab scale deploy/gitlab --replicas=0`
only after setting replicas to 0 in git, or Argo CD will restart it.

### Moving to a new machine

Copy `~/.config/stack/secrets.env` over before `make setup` to keep the same
OIDC client credentials and the LiteLLM master key (it encrypts credentials stored in the
database; never change it once the database holds data). Without it, setup
generates new secrets. Database contents are not migrated.

## Day to day

| Command | What |
|---|---|
| `make secrets` | Re-apply Secrets from the secrets file |
| `make tls` | Regenerate the local service certificate and cluster TLS Secret |
| `make pocket-id-config` | Provision Pocket ID admin group and OIDC clients |
| `make trust` | Trust the local CA in system/browser stores (interactive sudo) |
| `make recreate` | Snapshot etcd, first-migrate PVC data, then recreate kind preserving databases |
| `make destroy` | Delete the cluster (secrets, CA, certificate and host database files stay) |

The cluster survives reboots (docker restarts the kind node).

### Local persistence and recreation

The kind node mounts `~/.local/state/stack` at `/var/lib/stack`. Pocket ID and
LiteLLM use fixed `Retain` host-path volumes; their users, passkeys, OIDC clients
and database contents survive cluster deletion. The local-path provisioner puts
dynamic claims under `/var/lib/stack/local-path`, also with `Retain`. These files
are local-only, not a backup against host disk failure.

For the first migration, wait until tests and database writes have stopped, then
run `make recreate`. It takes a verified etcd snapshot into
`~/.local/state/stack/backups`, disables application auto-sync, stops both
PostgreSQL instances, copies their existing PVC data to the host, and recreates
kind with `make setup`. The commit must already be pushed because Argo CD reads
the storage definitions from GitHub. The etcd snapshot is disaster-recovery
material; it is deliberately not restored over the freshly reconciled cluster.
Do not run the first migration concurrently with workloads. Subsequent
recreations reuse the host data without copying it again.

## Disposable VMs

KubeVirt runs hardware-virtualized Ubuntu 24.04 VMs in the `vms` namespace.
These are short-lived development and test machines, not managed zero sandboxes.
`virtctl` supplies VM creation and console access; SSH uses a loopback-only
port-forward, so no ingress or public port is created. The root disk is an ephemeral
container disk. A sparse 20 GiB empty disk provides `/home`, `/opt`, `/usr/local`,
apt data, `/var/tmp` and container storage. **Deleting a VM deletes both disks, installed packages, files and SSH
key**. Store anything you want to keep elsewhere. There is no persistent volume,
backup or software-emulation fallback.

Install the client plugin once, then create a VM (2 CPUs and 4 GiB RAM by default,
the minimum for zero plus OpenShell and a small development workload):

```bash
kubectl krew install virt
scripts/vm create testvm
scripts/vm ssh testvm
```

The first command generates a dedicated SSH keypair and a VM manifest under
`~/.local/state/stack/vms/testvm/` (override the parent state directory with
`XDG_STATE_HOME`). Only the public key is passed to cloud-init. Log in as `ubuntu`;
the key is required and no password is configured. Each VM's known-hosts file is
separate, so recreating a name does not reuse trust in the previous machine.

Useful commands:

```bash
scripts/vm ssh testvm 'uname -a'               # run a command without a shell
scripts/vm console testvm                   # serial console; Ctrl-] exits
scripts/vm list                             # all VMs, including externally created ones
scripts/vm delete testvm                    # irreversible: deletes VM, disk and local key
```

Size a VM before creation:

```bash
VM_CPUS=4 VM_MEMORY=8Gi VM_DISK=40Gi scripts/vm create bigvm
```

The default cluster context is `kind-stack`; set `KUBECTL_CONTEXT` to use another
KubeVirt-enabled cluster. The Ubuntu container-disk image is pinned by digest in
`scripts/vm`. KubeVirt itself is pinned in `k8s/kubevirt/` and deployed by Argo CD.

`ssh` accepts a command after the VM name. Quote a command containing spaces or
shell syntax so it reaches the guest as one argument. KubeVirt tunnels it through
the API server directly to the guest; no listener, ingress or public port is
created.

## Updates

Everything is pinned: charts in `k8s/apps/*.yaml`, the node image in
`cluster/kind.yaml` (tag + digest), compose images by digest. Renovate
(`renovate.json`) opens PRs and automerges minor, patch and digest updates;
majors need review. Argo CD picks up merged changes automatically.

## Adding an app

1. Add `k8s/apps/<app>.yaml` (see `k8s/apps/traefik.yaml`) and `k8s/<app>/values.yaml`.
2. Expose it with an Ingress on `<app>.localhost` and add its hostname to
   `TLS_HOSTS` in the Makefile, then run `make tls`.
3. For SSO, add the middleware `traefik-oidc@kubernetescrd` and add
   `https://<app>.localhost/oidc/callback` to the `traefik` client in Pocket ID.

In-cluster, CoreDNS resolves `*.localhost` to traefik, so the same URLs work
inside and outside the cluster.

## Warden (warden.localhost)

Warden is exposed through Traefik by `k8s/warden/warden.yaml` (Ingress, `ingressClassName: traefik`, Service `warden` port 8400). Traefik terminates TLS (`localhost-tls`, from `make tls`); Warden itself serves plain HTTP inside the cluster (`tls.disable: true` in `k8s/warden/values.yaml`), using the fork chart pinned in `k8s/apps/warden.yaml`. PebbleDB, single replica, no Postgres.

Manual secret (not in git, the chart mounts it before the pod starts):

```
kubectl --context kind-stack -n warden create secret generic warden-seal \
  --from-file=current_key=<path-to-seal-key-bytes>
```

Health: `https://warden.localhost/v1/sys/health`. Expect 501 until the cluster is initialized: `bootstrap.hcl` is empty, so init is manual (see the PR).
