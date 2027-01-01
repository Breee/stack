#!/usr/bin/env bash
# Creates the example MCP key via the documented /key/generate call, with the
# MCP filter (object_permission) set in the same request. Writes the key to a
# 0600 file outside git. Master key is read from LITELLM_MASTER_KEY, never argv.
# Usage: LITELLM_MASTER_KEY=... LITELLM_URL=... USER_ID=... ./mint-example-key.sh <out-file>
set -eu
umask 077
: "${LITELLM_MASTER_KEY:?set LITELLM_MASTER_KEY}"
: "${LITELLM_URL:?set LITELLM_URL}"
: "${USER_ID:?set USER_ID (output of tofu, litellm_user.mcp_example.user_id)}"
out="${1:?usage: $0 <out-file>}"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
printf 'header = "Authorization: Bearer %s"\n' "$LITELLM_MASTER_KEY" > "$tmp/auth"
cat > "$tmp/body" <<JSON
{"user_id":"$USER_ID","key_alias":"mcp-example","models":["no-default-models"],
 "allowed_routes":["mcp_routes"],
 "object_permission":{"mcp_servers":["grafana"],
   "mcp_tool_permissions":{"grafana":["search_dashboards","list_datasources"]}}}
JSON
curl -fsS -K "$tmp/auth" -H 'Content-Type: application/json' \
  -X POST "$LITELLM_URL/key/generate" --data-binary "@$tmp/body" \
  | jq -r '.key' > "$out"
echo "key written to $out (0600); not printed"
