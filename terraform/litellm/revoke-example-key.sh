#!/usr/bin/env bash
# Deletes the example key. Usage: LITELLM_MASTER_KEY=... LITELLM_URL=... ./revoke-example-key.sh <key-file>
set -eu
umask 077
: "${LITELLM_MASTER_KEY:?}"; : "${LITELLM_URL:?}"
keyfile="${1:?usage: $0 <key-file>}"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
printf 'header = "Authorization: Bearer %s"\n' "$LITELLM_MASTER_KEY" > "$tmp/auth"
jq -n --arg k "$(cat "$keyfile")" '{keys:[$k]}' > "$tmp/body"
curl -fsS -K "$tmp/auth" -H 'Content-Type: application/json' \
  -X POST "$LITELLM_URL/key/delete" --data-binary "@$tmp/body" >/dev/null
rm -f "$keyfile"; echo "key deleted and file removed"
