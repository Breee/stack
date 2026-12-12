SHELL := bash
# Chart versions come from k8s/apps/<app>.yaml (Renovate updates them there).
chart = yq '.spec.sources[] | select(.chart) | $(1)' k8s/apps/$(2).yaml
KUBECTL := kubectl --context kind-stack
# Machine-only secrets (never in git), mode 600. The admin password is stored only as a bcrypt hash.
SECRETS := $(HOME)/.config/stack/secrets.env
HASH := uv run -q --with bcrypt python -c 'import bcrypt,sys;print(bcrypt.hashpw(sys.stdin.buffer.read(),bcrypt.gensalt(10)).decode())'

.PHONY: setup secrets password destroy
# One-time: cluster, secrets, traefik and Argo CD via helm, then Argo CD takes over from git.
setup:
	kind get clusters | grep -qx stack || kind create cluster --config cluster/kind.yaml
	$(MAKE) secrets
	@for app in traefik argocd; do \
	  repo=$$($(call chart,.repoURL,$$app)); name=$$($(call chart,.chart,$$app)); ver=$$($(call chart,.targetRevision,$$app)); \
	  ns=$$(yq '.spec.destination.namespace' k8s/apps/$$app.yaml); \
	  echo "helm $$app $$name $$ver"; \
	  helm upgrade --install $$app $$name --repo $$repo --version $$ver -n $$ns --create-namespace -f k8s/$$app/values.yaml --wait || exit 1; \
	done
	$(KUBECTL) apply -f k8s/root.yaml

# First run: asks for the Dex admin password and generates the client secrets. Then applies the cluster Secrets.
secrets:
	@if [ ! -f $(SECRETS) ]; then \
	  mkdir -p $(dir $(SECRETS)); umask 077; \
	  { echo "ARGOCD_CLIENT_SECRET='$$(openssl rand -hex 24)'"; \
	    echo "TRAEFIK_CLIENT_SECRET='$$(openssl rand -hex 24)'"; \
	    echo "TRAEFIK_SESSION_SECRET='$$(openssl rand -hex 16)'"; } > $(SECRETS); \
	  $(MAKE) -s password APPLY=0 || { rm -f $(SECRETS); exit 1; }; \
	fi
	@# Appended when missing, so older secrets files gain new entries. The LiteLLM master key
	@# also encrypts stored credentials: never change it once the database holds data.
	@umask 077; grep -q '^LITELLM_MASTER_KEY=' $(SECRETS) || echo "LITELLM_MASTER_KEY='sk-$$(openssl rand -hex 24)'" >> $(SECRETS); \
	grep -q '^LITELLM_DB_PASSWORD=' $(SECRETS) || echo "LITELLM_DB_PASSWORD='$$(openssl rand -hex 24)'" >> $(SECRETS); \
	grep -q '^OPENROUTER_API_KEY=' $(SECRETS) || { [ -n "$$OPENROUTER_API_KEY" ] || { echo "export OPENROUTER_API_KEY once for make secrets" >&2; exit 1; }; \
	  echo "OPENROUTER_API_KEY='$$OPENROUTER_API_KEY'" >> $(SECRETS); }
	@set -a; . $(SECRETS); set +a; \
	for ns in dex argocd traefik litellm; do $(KUBECTL) create ns $$ns 2>/dev/null || true; done; \
	$(KUBECTL) -n dex create secret generic dex-secrets --from-literal=ADMIN_PASSWORD_HASH="$$ADMIN_PASSWORD_HASH" \
	  --from-literal=ARGOCD_CLIENT_SECRET="$$ARGOCD_CLIENT_SECRET" --from-literal=TRAEFIK_CLIENT_SECRET="$$TRAEFIK_CLIENT_SECRET" \
	  --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n argocd create secret generic argocd-oidc --from-literal=clientSecret="$$ARGOCD_CLIENT_SECRET" \
	  --dry-run=client -o yaml | $(KUBECTL) label --local -f - app.kubernetes.io/part-of=argocd -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n traefik create secret generic traefik-oidc --from-literal=clientSecret="$$TRAEFIK_CLIENT_SECRET" \
	  --from-literal=sessionSecret="$$TRAEFIK_SESSION_SECRET" --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n litellm create secret generic litellm-master-key-secret --from-literal=master-key="$$LITELLM_MASTER_KEY" \
	  --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n litellm create secret generic litellm-writer-secret --from-literal=username=litellm \
	  --from-literal=password="$$LITELLM_DB_PASSWORD" --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	$(KUBECTL) -n litellm create secret generic litellm-env --from-literal=OPENROUTER_API_KEY="$$OPENROUTER_API_KEY" \
	  --dry-run=client -o yaml | $(KUBECTL) apply -f - >/dev/null; \
	echo "secrets applied"

# Sets the Dex admin@localhost password (prompted, stored hashed only). Re-run anytime to change it.
APPLY ?= 1
password:
	@read -rsp "Dex password for admin@localhost: " p1; echo; read -rsp "Repeat: " p2; echo; \
	[ -n "$$p1" ] || { echo "empty password" >&2; exit 1; }; \
	[ "$$p1" = "$$p2" ] || { echo "passwords differ" >&2; exit 1; }; \
	h=$$(printf %s "$$p1" | $(HASH)) || exit 1; unset p1 p2; \
	umask 077; touch $(SECRETS); sed -i '/^ADMIN_PASSWORD/d' $(SECRETS); echo "ADMIN_PASSWORD_HASH='$$h'" >> $(SECRETS); \
	echo "password hash stored in $(SECRETS)"
	@if [ "$(APPLY)" = 1 ]; then $(MAKE) -s secrets && $(KUBECTL) -n dex rollout restart deploy/dex >/dev/null && echo "dex restarted"; fi

destroy:
	kind delete cluster --name stack
