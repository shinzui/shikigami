#!/usr/bin/env bash
set -euo pipefail
root=contracts/operations/v1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cabal run -v0 shikigami-operations-openapi > "$work/openapi.json"
cmp "$root/openapi.json" "$work/openapi.json"
jq -e '
  .openapi == "3.1.0" and
  (.paths | keys == ["/v1/shikigami/ops/agents","/v1/shikigami/ops/agents/batch","/v1/shikigami/ops/agents/{agent}","/v1/shikigami/ops/approvals","/v1/shikigami/ops/approvals/batch","/v1/shikigami/ops/approvals/{review}","/v1/shikigami/ops/attention","/v1/shikigami/ops/audit","/v1/shikigami/ops/capabilities","/v1/shikigami/ops/commands","/v1/shikigami/ops/commands/batch","/v1/shikigami/ops/commands/preview","/v1/shikigami/ops/commands/{id}","/v1/shikigami/ops/overview","/v1/shikigami/ops/resources","/v1/shikigami/ops/resources/groups","/v1/shikigami/ops/roots/{root}/resources","/v1/shikigami/ops/runs","/v1/shikigami/ops/runs/batch","/v1/shikigami/ops/runs/{run}","/v1/shikigami/ops/runs/{run}/evidence","/v1/shikigami/ops/runs/{run}/graph","/v1/shikigami/ops/runs/{run}/relations","/v1/shikigami/ops/runs/{run}/timeline","/v1/shikigami/ops/runs/{run}/usage"]) and
  ([.paths[][].operationId] | sort == ["batchGetAgents","batchGetApprovals","batchGetCommands","batchGetRuns","confirmCommand","getAgent","getApproval","getCapabilities","getCommand","getOverview","getResources","getRootResources","getRun","getRunGraph","getUsage","listAgents","listApprovals","listAttention","listAudit","listCommands","listEvidence","listRelations","listRuns","listTimeline","listUsageGroups","previewCommand"]) and
  (.components.schemas.ReviewIds.properties.ids | .minItems == 1 and .maxItems == 100 and .items."$ref" == "#/components/schemas/ReviewReference") and
  (.components.schemas.ApprovalBatch.properties.approvals.items."$ref" == .paths["/v1/shikigami/ops/approvals/{review}"].get.responses["200"].content["application/json"].schema."$ref") and
  (.components.schemas.CommandIds.properties.ids | .minItems == 1 and .maxItems == 100 and .items."$ref" == "#/components/schemas/CommandReference") and
  (.components.schemas.CommandBatch.properties.commands.items."$ref" == .paths["/v1/shikigami/ops/commands/{id}"].get.responses["200"].content["application/json"].schema."$ref") and
  (.components.schemas.AgentIds.properties.ids | .minItems == 1 and .maxItems == 100 and .items."$ref" == "#/components/schemas/AgentReference") and
  (.components.schemas.AgentBatch.properties.agents.items."$ref" == .paths["/v1/shikigami/ops/agents/{agent}"].get.responses["200"].content["application/json"].schema."$ref") and
  (.components.schemas.RunIds.properties.ids | .minItems == 1 and .maxItems == 100 and .items."$ref" == "#/components/schemas/RunReference") and
  (.components.schemas.RunBatch.properties.runs.items."$ref" == .paths["/v1/shikigami/ops/runs/{run}"].get.responses["200"].content["application/json"].schema."$ref") and
  (.paths["/v1/shikigami/ops/runs"].get | ([.parameters[].name] | sort == ["activity","after","agent","before","first","from","last","lifecycle","objective","trigger","until"]) and
    (.responses["200"].headers | keys == ["X-Coverage","X-Observed-At"])) and
  all(.paths[][];
    .security == [{"operator":[]}] and
    ((.operationId == "listRuns" or .operationId == "listCommands" or .operationId == "listAudit" or .operationId == "getOverview") == (.responses | has("422"))) and
    (.responses | del(."422") | keys == ["200","400","401","403","404","409","413","429","500","503"]) and
    (if .operationId == "listRuns" or .operationId == "listCommands" or .operationId == "listAudit" or .operationId == "listAgents" or .operationId == "listRelations" or .operationId == "listEvidence" or .operationId == "listTimeline" or .operationId == "listUsageGroups" or .operationId == "listAttention" or .operationId == "listApprovals" then
       .responses["400"].content["application/json"].schema."$ref" == "#/components/schemas/RelayPageError"
     else .responses["400"].content["application/problem+json"].schema."$ref" == "#/components/schemas/Problem" end) and
    (.responses | del(."200",."400") | all(.[]; .content["application/problem+json"].schema."$ref" == "#/components/schemas/Problem")))
' "$work/openapi.json" >/dev/null
for pair in "CommandPreview preview" "ActivityEvent activity" "CommandReceipt receipt" "AuditEntry audit" "Overview overview" "AgentDetail agent" "RunDetail run" "Connection_RunSummary empty-runs"; do
  read -r schema example <<< "$pair"
  jq --arg name "$schema" '{components, "$ref": ("#/components/schemas/"+$name)}' "$work/openapi.json" > "$work/$schema.json"
  check-jsonschema --schemafile "$work/$schema.json" "$root/$example.json"
done
jq '.observe[2].graph' "$root/socket.json" > "$work/graph.json"
jq '{components, "$ref":"#/components/schemas/RunGraph"}' "$work/openapi.json" > "$work/graph-schema.json"
check-jsonschema --schemafile "$work/graph-schema.json" "$work/graph.json"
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
jq '.observe + .fleet + .overview + .relations + .usage + .resources + .attention + .approvals' "$root/socket.json" > "$work/observe.json"
check-jsonschema --schemafile "$work/sequence.json" "$work/observe.json"
jq '.observe[0] + {subject:"forged"}' "$root/socket.json" > "$work/bad-command.json"
if check-jsonschema --schemafile "$root/socket.schema.json" "$work/bad-command.json" >/dev/null; then
  echo 'Unexpected subscription scope accepted' >&2
  exit 1
fi
cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1 -p operations'
