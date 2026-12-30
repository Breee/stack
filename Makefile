SHELL := bash
# Chart versions come from k8s/apps/<app>.yaml (Renovate updates them there).
chart = yq '.spec.sources[] | select(.chart) | $(1)' k8s/apps/$(2).yaml
KUBECTL := kubectl --context kind-stack
# Machine-only secrets (never in git), mode 600.
SECRETS := $(HOME)/.config/stack/secrets.env
CAROOT ?= $(HOME)/.local/share/mkcert
TLS_DIR := $(HOME)/.config/stack/tls
TLS_CERT := $(TLS_DIR)/localhost.pem
TLS_KEY := $(TLS_DIR)/localhost-key.pem
TLS_HOSTS := services.localhost traefik.localhost argocd.localhost id.localhost litellm.localhost kellerkind.localhost paperclip.localhost openhands.localhost gitlab.localhost warden.localhost grafana.localhost
MKCERT := $(shell command -v mkcert 2>/dev/null || echo $(HOME)/.local/bin/mkcert)

.PHONY: setup secrets tls trust pocket-id-config recreate destroy
# One-time: cluster, secrets, local TLS and Argo CD, then Argo CD takes over from git.
setup:
	@test "$$(cat /proc/sys/fs/inotify/max_user_instances)" -ge 1024 || { echo "KubeVirt requires fs.inotify.max_user_instances=1024; run: echo 'fs.inotify.max_user_instances = 1024' | sudo tee /etc/sysctl.d/90-stack-inotify.conf && sudo sysctl --system" >&2; exit 1; }
	kind get clusters | grep -qx stack || kind create cluster --config cluster/kind.yaml
	$(MAKE) secrets tls
	@helm status argocd -n argocd >/dev/null 2>&1 && exit 0; \
	for app in argocd; do \
	  repo=$$($(call chart,.repoURL,$$app)); name=$$($(call chart,.chart,$$app)); ver=$$($(call chart,.targetRevision,$$app)); \
	  ns=$$(yq '.spec.destination.namespace' k8s/apps/$$app.yaml); \
	  echo "helm $$app $$name $$ver"; \
	  helm upgrade --install $$app $$name --repo $$repo --version $$ver -n $$ns --create-namespace -f k8s/$$app/values.yaml --wait || exit 1; \
	done
	$(KUBECTL) apply -f k8s/root.yaml
	$(MAKE) secrets
	$(MAKE) pocket-id-config

# Safe before enrollment: prints the enrollment URL; rerun after creating the admin.
pocket-id-config:
	@$(KUBECTL) -n pocket-id wait --for=condition=Available deployment/pocket-id --timeout=5m
	@set -a; . $(SECRETS); set +a; POCKET_ID_CA=$(CAROOT)/rootCA.pem uv run --no-project scripts/configure-pocket-id.py

# Generates machine secrets on first run, then applies the cluster Secrets.
secrets:
	@if [ ! -f $(SECRETS) ]; then \
	  mkdir -p $(dir $(SECRETS)); umask 077; \
	  { echo "ARGOCD_CLIENT_SECRET='$$(openssl rand -hex 24)'"; \
	    echo "TRAEFIK_CLIENT_SECRET='$$(openssl rand -hex 24)'"; \
	    echo "TRAEFIK_SESSION_SECRET='$$(openssl rand -hex 16)'"; } > $(SECRETS); \
	fi
	@umask 077; grep -q '^GITLAB_POCKET_ID_CLIENT_SECRET=' $(SECRETS) || echo "GITLAB_POCKET_ID_CLIENT_SECRET='$$(openssl rand -hex 24)'" >> $(SECRETS)
	@umask 077; grep -q '^WARDEN_POCKET_ID_CLIENT_SECRET=' $(SECRETS) || echo "WARDEN_POCKET_ID_CLIENT_SECRET='$$(openssl rand -hex 24)'" >> $(SECRETS)
	@# Appended when missing, so older secrets files gain new entries. The LiteLLM master key
	@# also encrypts stored credentials: never change it once the database holds data.
	@umask 077; grep -q '^LITELLM_MASTER_KEY=' $(SECRETS) || echo "LITELLM_MASTER_KEY='sk-$$(openssl rand -hex 24)'" >> $(SECRETS); \
	grep -q '^LITELLM_DB_PASSWORD=' $(SECRETS) || echo "LITELLM_DB_PASSWORD='$$(openssl rand -hex 24)'" >> $(SECRETS); \
	grep -q '^LITELLM_CLIENT_SECRET=' $(SECRETS) || echo "LITELLM_CLIENT_SECRET='$$(openssl rand -hex 24)'" >> $(SECRETS); \
	grep -q '^POCKET_ID_ENCRYPTION_KEY=' $(SECRETS) || echo "POCKET_ID_ENCRYPTION_KEY='$$(openssl rand -base64 32)'" >> $(SECRETS); \
	grep -q '^POCKET_ID_DB_PASSWORD=' $(SECRETS) || echo "POCKET_ID_DB_PASSWORD='$$(openssl rand -hex 24)'" >> $(SECRETS); \
	grep -q '^POCKET_ID_API_KEY=' $(SECRETS) || echo "POCKET_ID_API_KEY='$$(openssl rand -hex 24)'" >> $(SECRETS); \
	grep -q '^PAPERCLIP_AUTH_SECRET=' $(SECRETS) || echo "PAPERCLIP_AUTH_SECRET='$$(openssl rand -hex 32)'" >> $(SECRETS); \
	grep -q '^PAPERCLIP_SIGNING_SECRET=' $(SECRETS) || echo "PAPERCLIP_SIGNING_SECRET='$$(openssl rand -hex 32)'" >> $(SECRETS); \
	grep -q '^GRAFANA_CLIENT_SECRET=' $(SECRETS) || echo "GRAFANA_CLIENT_SECRET='$$(openssl rand -hex 24)'" >> $(SECRETS); \
	grep -q '^GRAFANA_ADMIN_PASSWORD=' $(SECRETS) || echo "GRAFANA_ADMIN_PASSWORD='$$(openssl rand -hex 16)'" >> $(SECRETS); \
	grep -q '^OPENROUTER_API_KEY=' $(SECRETS) || { [ -n "$$OPENROUTER_API_KEY" ] || { echo "export OPENROUTER_API_KEY once for make secrets" >&2; exit 1; }; \
	  echo "OPENROUTER_API_KEY='$$OPENROUTER_API_KEY'" >> $(SECRETS); }
	@set -a; . $(SECRETS); set +a; \
	for ns in argocd traefik litellm pocket-id paperclip openhands gitlab warden grafana; do $(KUBECTL) create ns $$ns 2>/dev/null || true; done; \
	$(KUBECTL) -n argocd create secret generic argocd-oidc --from-literal=clientSecret="$$ARGOCD_CLIENT_SECRET" \
	  --dry-run=client -o yaml | $(KUBECTL) label --local -f - app.kubernetes.io/part-of=argocd -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n traefik create secret generic traefik-oidc --from-literal=clientSecret="$$TRAEFIK_CLIENT_SECRET" \
	  --from-literal=sessionSecret="$$TRAEFIK_SESSION_SECRET" --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n litellm create secret generic litellm-master-key-secret --from-literal=master-key="$$LITELLM_MASTER_KEY" \
	  --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n litellm create secret generic litellm-writer-secret --from-literal=username=litellm \
	  --from-literal=password="$$LITELLM_DB_PASSWORD" --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n litellm create secret generic litellm-env --from-literal=OPENROUTER_API_KEY="$$OPENROUTER_API_KEY" \
	  --from-literal=GENERIC_CLIENT_SECRET="$$LITELLM_CLIENT_SECRET" \
	  --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n pocket-id create secret generic pocket-id-secrets \
	  --from-literal=ENCRYPTION_KEY="$$POCKET_ID_ENCRYPTION_KEY" \
	  --from-literal=DB_CONNECTION_STRING="postgresql://pocket-id:$$POCKET_ID_DB_PASSWORD@pocket-id-postgres:5432/pocket-id?sslmode=disable" \
	  --from-literal=POSTGRES_USER=pocket-id --from-literal=POSTGRES_PASSWORD="$$POCKET_ID_DB_PASSWORD" \
	  --from-literal=STATIC_API_KEY="$$POCKET_ID_API_KEY" --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n warden create secret generic warden-oidc --from-literal=client_secret="$$WARDEN_POCKET_ID_CLIENT_SECRET" \
	  --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n gitlab create secret generic gitlab-pocket-id --from-literal=clientSecret="$$GITLAB_POCKET_ID_CLIENT_SECRET" \
	  --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n paperclip create secret generic paperclip-secrets \
	  --from-literal=BETTER_AUTH_SECRET="$$PAPERCLIP_AUTH_SECRET" \
	  --from-literal=PAPERCLIP_TOOL_ACTION_SIGNING_SECRET="$$PAPERCLIP_SIGNING_SECRET" \
	  --from-literal=PAPERCLIP_OPENCODE_PROVIDERS="{\"litellm\":{\"npm\":\"@ai-sdk/openai-compatible\",\"name\":\"LiteLLM\",\"options\":{\"baseURL\":\"https://litellm.localhost/v1\",\"apiKey\":\"{env:LITELLM_MASTER_KEY}\"},\"models\":{\"economy\":{},\"balanced\":{},\"strong\":{},\"expert\":{},\"auto\":{}}}}" \
	  --from-literal=LITELLM_MASTER_KEY="$$LITELLM_MASTER_KEY" --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n grafana create secret generic grafana-oidc --from-literal=clientSecret="$$GRAFANA_CLIENT_SECRET" \
	  --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n grafana create secret generic grafana-admin --from-literal=admin-user=admin \
	  --from-literal=admin-password="$$GRAFANA_ADMIN_PASSWORD" --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	echo "secrets applied"

# Local mkcert CA and certificate for the service hostnames. Run `make trust` once for browsers.
tls:
	@command -v $(MKCERT) >/dev/null || { echo "mkcert is required (uniget install mkcert)" >&2; exit 1; }
	@mkdir -p $(TLS_DIR); chmod 700 $(TLS_DIR)
	@CAROOT=$(CAROOT) $(MKCERT) -cert-file $(TLS_CERT) -key-file $(TLS_KEY) $(TLS_HOSTS) >/dev/null
	@$(KUBECTL) -n traefik create secret tls localhost-tls --cert=$(TLS_CERT) --key=$(TLS_KEY) --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null
	@$(KUBECTL) -n traefik create secret generic local-oidc-ca --from-file=ca.pem=$(CAROOT)/rootCA.pem --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null
	@$(KUBECTL) -n argocd create secret generic argocd-oidc-ca --from-file=oidcRootCA=$(CAROOT)/rootCA.pem --dry-run=client -o yaml | $(KUBECTL) label --local -f - app.kubernetes.io/part-of=argocd -o yaml | $(KUBECTL) apply -f - >/dev/null
	@$(KUBECTL) -n litellm create configmap local-oidc-ca --from-file=ca.pem=$(CAROOT)/rootCA.pem --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null
	@$(KUBECTL) -n paperclip create secret generic local-oidc-ca --from-file=ca.pem=$(CAROOT)/rootCA.pem --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null
	@$(KUBECTL) -n warden create configmap local-oidc-ca --from-file=ca.pem=$(CAROOT)/rootCA.pem --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null
	@$(KUBECTL) -n gitlab create configmap local-oidc-ca --from-file=ca.pem=$(CAROOT)/rootCA.pem --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null
	@$(KUBECTL) -n grafana create secret generic local-oidc-ca --from-file=ca.pem=$(CAROOT)/rootCA.pem --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null
	@echo "local certificate installed; run 'make trust' once if your browser does not trust it"

trust:
	CAROOT=$(CAROOT) sudo --preserve-env=CAROOT $(MKCERT) -install
	@# Chromium >=146 uses a newer NSS path than mkcert v1.4.4 searches.
	@for db in $(HOME)/.pki/nssdb $(HOME)/.local/share/pki/nssdb; do \
	  [ -f "$$db/cert9.db" ] || continue; \
	  certutil -d sql:$$db -A -t C,, -n mkcert -i $(CAROOT)/rootCA.pem || exit 1; \
	  echo "local CA trusted by Chromium/Brave ($$db)"; \
	done


recreate:
	scripts/recreate

destroy:
	kind delete cluster --name stack
