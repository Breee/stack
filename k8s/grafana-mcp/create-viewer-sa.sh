#!/usr/bin/env bash
# Creates a Grafana Viewer service account + token for mcp-grafana and stores the
# token (and the MCP caller token) in the out-of-band Secret mcp-grafana-secrets.
# Idempotent. Never prints a token. Requires: GRAFANA_ADMIN_PASSWORD in the env
# (from `make secrets`), kubectl context kind-stack, and a port-forward is opened here.
set -euo pipefail
umask 077
: "${GRAFANA_ADMIN_PASSWORD:?run via make grafana-mcp-sa (sources secrets.env)}"
KUBECTL="kubectl --context kind-stack"
SA_NAME=mcp-grafana-viewer
$KUBECTL -n grafana port-forward svc/grafana 3300:80 >/dev/null 2>&1 & PF=$!
trap 'kill $PF 2>/dev/null || true' EXIT
for _ in $(seq 1 20); do curl -s -o /dev/null localhost:3300/api/health && break; sleep 1; done
AUTH="admin:${GRAFANA_ADMIN_PASSWORD}"
api() { curl -fsS -u "$AUTH" -H 'Content-Type: application/json' "$@"; }
sa_id=$(api "localhost:3300/api/serviceaccounts/search?query=${SA_NAME}" | python3 -c 'import sys,json;r=[a for a in json.load(sys.stdin)["serviceAccounts"] if a["name"]=="'"$SA_NAME"'"];print(r[0]["id"] if r else "")')
if [ -z "$sa_id" ]; then
  sa_id=$(api -X POST localhost:3300/api/serviceaccounts -d "{\"name\":\"$SA_NAME\",\"role\":\"Viewer\"}" | python3 -c 'import sys,json;print(json.load(sys.stdin)["id"])')
fi
# Rotate: delete old tokens, mint one new token. Token value stays in memory only.
for t in $(api "localhost:3300/api/serviceaccounts/${sa_id}/tokens" | python3 -c 'import sys,json;print(" ".join(str(t["id"]) for t in json.load(sys.stdin)))'); do
  api -X DELETE "localhost:3300/api/serviceaccounts/${sa_id}/tokens/${t}" >/dev/null
done
tok=$(api -X POST "localhost:3300/api/serviceaccounts/${sa_id}/tokens" -d "{\"name\":\"mcp-grafana\"}" | python3 -c 'import sys,json;print(json.load(sys.stdin)["key"])')
[ -n "$tok" ] || { echo "no token returned" >&2; exit 1; }
: "${MCP_GRAFANA_SERVER_TOKEN:?missing in secrets.env (make secrets)}"
$KUBECTL -n grafana create secret generic mcp-grafana-secrets \
  --from-literal=GRAFANA_SERVICE_ACCOUNT_TOKEN="$tok" \
  --from-literal=MCP_GRAFANA_SERVER_TOKEN="$MCP_GRAFANA_SERVER_TOKEN" \
  --dry-run=client -o yaml | $KUBECTL apply -f - >/dev/null
unset tok
echo "Viewer SA '$SA_NAME' (role Viewer) and Secret grafana/mcp-grafana-secrets updated (values not printed)"
