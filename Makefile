# Chart versions come from k8s/apps/<app>.yaml (Renovate updates them there).
chart = yq '.spec.sources[] | select(.chart) | $(1)' k8s/apps/$(2).yaml

.PHONY: bootstrap destroy
# One-time: cluster, traefik and Argo CD via helm, then Argo CD takes over from git.
bootstrap:
	kind get clusters | grep -qx stack || kind create cluster --config cluster/kind.yaml
	@for app in traefik argocd; do \
	  repo=$$($(call chart,.repoURL,$$app)); name=$$($(call chart,.chart,$$app)); ver=$$($(call chart,.targetRevision,$$app)); \
	  ns=$$(yq '.spec.destination.namespace' k8s/apps/$$app.yaml); \
	  echo "helm $$app $$name $$ver"; \
	  helm upgrade --install $$app $$name --repo $$repo --version $$ver -n $$ns --create-namespace -f k8s/$$app/values.yaml --wait || exit 1; \
	done
	kubectl apply -f k8s/root.yaml

destroy:
	kind delete cluster --name stack
