#!/usr/bin/env bash
# Apply gitops/syncs.yaml to Arcane via its API. Idempotent: creates missing
# repositories and syncs, updates existing ones. Per-sync env (machine-only,
# gitignored) comes from gitops/env/<sync>.env and is sent as envContent.
set -euo pipefail
cd "$(dirname "$0")"
: "${ARCANE_URL:=http://arcane.localhost}"
KEY=${ARCANE_ADMIN_STATIC_API_KEY:-$(grep -s '^ARCANE_ADMIN_STATIC_API_KEY=' ../arcane/.env | cut -d= -f2-)}
[ -n "$KEY" ] || { echo "ARCANE_ADMIN_STATIC_API_KEY missing (arcane/.env)"; exit 1; }
api() { curl -fsS -H "X-API-Key: $KEY" -H 'Content-Type: application/json' -X "$1" "$ARCANE_URL/api$2" ${3:+-d "$3"}; }
ENV_ID=0   # local environment

for row in $(yq -o=json -I=0 '.repositories[]' syncs.yaml); do
  name=$(jq -r .name <<<"$row"); url=$(jq -r .url <<<"$row")
  id=$(api GET "/gitops/repositories?search=$name" | jq -r --arg n "$name" '.data[]|select(.name==$n)|.id' | head -1)
  body=$(jq -nc --arg n "$name" --arg u "$url" '{name:$n,url:$u,authType:"none",enabled:true}')
  if [ -z "$id" ]; then api POST /gitops/repositories "$body" >/dev/null; echo "repo $name: created"
  else api PATCH "/gitops/repositories/$id" "$body" >/dev/null; echo "repo $name: updated"; fi
done

repos=$(api GET "/gitops/repositories?limit=100" | jq -c '[.data[]|{(.name):.id}]|add')
existing=$(api GET "/agents/$ENV_ID/gitops/syncs?limit=100" | jq -c '[.data[]|{(.name):.id}]|add // {}')
defaults=$(yq -o=json -I=0 '.defaults' syncs.yaml)
for row in $(yq -o=json -I=0 '.syncs[]' syncs.yaml); do
  name=$(jq -r .name <<<"$row")
  envc=""; [ -f "env/$name.env" ] && envc=$(cat "env/$name.env")
  body=$(jq -nc --argjson d "$defaults" --argjson s "$row" --argjson r "$repos" --arg e "$envc" '
    ($d + $s) as $x | {name:$x.name, repositoryId:$r[$x.repo], branch:$x.branch, composePath:$x.path,
     autoSync:$x.autoSync, syncInterval:$x.interval, syncDirectory:$x.syncDirectory,
     redeployPolicy:$x.redeployPolicy, projectName:($x.project // $x.name), envContent:$e}')
  id=$(jq -r --arg n "$name" '.[$n] // empty' <<<"$existing")
  if [ -z "$id" ]; then api POST "/agents/$ENV_ID/gitops/syncs" "$body" >/dev/null; echo "sync $name: created"
  else api PATCH "/agents/$ENV_ID/gitops/syncs/$id" "$body" >/dev/null; echo "sync $name: updated"; fi
done
