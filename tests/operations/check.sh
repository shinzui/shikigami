#!/usr/bin/env bash
set -euo pipefail
root=contracts/operations/v1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cabal run -v0 shikigami-operations-openapi > "$work/openapi.json"
cmp "$root/openapi.json" "$work/openapi.json"
jq -e '
  .openapi == "3.1.0" and
  (.paths | keys == ["/v1/shikigami/ops/capabilities","/v1/shikigami/ops/runs/{run}/graph"]) and
  ([.paths[].get.operationId] | sort == ["getCapabilities","getRunGraph"]) and
  all(.paths[].get;
    .security == [{"operator":[]}] and
    (.responses | keys == ["200","400","401","403","404","409","413","429","500","503"]) and
    (.responses | del(."200") | all(.[]; .content["application/problem+json"].schema."$ref" == "#/components/schemas/Problem")))
' "$work/openapi.json" >/dev/null
for code in 200 401; do
  jq --arg code "$code" '
    {components, "$ref": (.paths["/v1/shikigami/ops/capabilities"].get.responses[$code].content | first(.[]).schema."$ref")}
  ' "$work/openapi.json" > "$work/$code.json"
done
check-jsonschema --schemafile "$work/200.json" "$root/capabilities.json"
check-jsonschema --schemafile "$work/401.json" "$root/unauthorized.json"
jq 'del(.limits)' "$root/capabilities.json" > "$work/invalid.json"
if check-jsonschema --schemafile "$work/200.json" "$work/invalid.json" >/dev/null; then
  echo 'Missing limits accepted' >&2
  exit 1
fi
jq '{ "$defs": ."$defs", type: "array", items: {oneOf} }' "$root/socket.schema.json" > "$work/sequence.json"
jq '.observe' "$root/socket.json" > "$work/observe.json"
check-jsonschema --schemafile "$work/sequence.json" "$work/observe.json"
jq '.observe[0] + {subject:"forged"}' "$root/socket.json" > "$work/bad-command.json"
if check-jsonschema --schemafile "$root/socket.schema.json" "$work/bad-command.json" >/dev/null; then
  echo 'Unexpected subscription scope accepted' >&2
  exit 1
fi
cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1 -p operations'
