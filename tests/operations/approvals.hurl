GET {{url}}/v1/shikigami/ops/approvals?last=1
Authorization: Bearer {{reviewer}}
HTTP 200
[Captures]
review: jsonpath "$.edges[0].node.id"
run: jsonpath "$.edges[0].node.run"
[Asserts]
header "Content-Type" startsWith "application/json"
header "X-Coverage" == "complete"
jsonpath "$.edges" count == 1
jsonpath "$.edges[0].node.id" startsWith "review_"
jsonpath "$.edges[0].node.canDecide" == false

GET {{url}}/v1/shikigami/ops/approvals/{{review}}
Authorization: Bearer {{reviewer}}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
jsonpath "$.id" == "{{review}}"
jsonpath "$.run" == "{{run}}"
jsonpath "$.operation" == "deliver-output"

POST {{url}}/v1/shikigami/ops/approvals/batch
Authorization: Bearer {{reviewer}}
Content-Type: application/json
{"ids":["{{review}}","{{review}}"]}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
jsonpath "$.approvals" count == 1
jsonpath "$.approvals[0].id" == "{{review}}"

GET {{url}}/v1/shikigami/ops/approvals/{{review}}
Authorization: Bearer {{operator}}
HTTP 404
[Asserts]
header "Content-Type" startsWith "application/problem+json"
jsonpath "$.code" == "not_found"

POST {{url}}/v1/shikigami/ops/commands/preview
Authorization: Bearer {{reviewer}}
Origin: https://ops.example
Content-Type: application/json
{"kind":"approve-review","target":"{{review}}"}
HTTP 404
[Asserts]
header "Content-Type" startsWith "application/problem+json"
jsonpath "$.code" == "not_found"

POST {{url}}/v1/shikigami/ops/commands/preview
Authorization: Bearer {{reviewer}}
Origin: https://ops.example
Content-Type: application/json
{"kind":"cancel-worker","target":"{{run}}"}
HTTP 404
[Asserts]
header "Content-Type" startsWith "application/problem+json"
jsonpath "$.code" == "not_found"

POST {{url}}/v1/shikigami/ops/commands/preview
Authorization: Bearer {{reviewer}}
Origin: https://ops.example
Content-Type: application/json
{"kind":"resume-handoff","target":"{{run}}"}
HTTP 404
[Asserts]
header "Content-Type" startsWith "application/problem+json"
jsonpath "$.code" == "not_found"

POST {{url}}/v1/shikigami/ops/commands/preview
Authorization: Bearer {{reviewer}}
Origin: https://ops.example
Content-Type: application/json
{"kind":"cancel-run","target":"{{run}}"}
HTTP 404
[Asserts]
header "Content-Type" startsWith "application/problem+json"
jsonpath "$.code" == "not_found"
