GET {{url}}/v1/shikigami/ops/commands?first=1
Authorization: Bearer {{receipts}}
HTTP 200
[Captures]
operation: jsonpath "$.edges[0].node.id"
[Asserts]
header "Content-Type" startsWith "application/json"
header "X-Coverage" == "retained"
jsonpath "$.edges[0].node.id" startsWith "operation_"

GET {{url}}/v1/shikigami/ops/commands/{{operation}}
Authorization: Bearer {{receipts}}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
jsonpath "$.id" == "{{operation}}"
jsonpath "$.kind" == "stop-root"

POST {{url}}/v1/shikigami/ops/commands/batch
Authorization: Bearer {{receipts}}
Content-Type: application/json
{"ids":["{{operation}}","{{operation}}"]}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
jsonpath "$.commands" count == 1
jsonpath "$.commands[0].id" == "{{operation}}"

GET {{url}}/v1/shikigami/ops/audit?first=1
Authorization: Bearer {{auditor}}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
header "X-Coverage" == "retained"
jsonpath "$.edges[0].node.subject" isString

GET {{url}}/v1/shikigami/ops/audit
Authorization: Bearer {{receipts}}
HTTP 404
[Asserts]
header "Content-Type" startsWith "application/problem+json"
jsonpath "$.code" == "not_found"

# The read-only scenario never supplies a write grant or a live preview.
POST {{url}}/v1/shikigami/ops/commands/preview
Authorization: Bearer {{receipts}}
Origin: https://ops.example
Content-Type: application/json
{"kind":"stop-root","target":"root_00000000-0000-0000-0000-000000000003"}
HTTP 404
[Asserts]
header "Content-Type" startsWith "application/problem+json"
jsonpath "$.code" == "not_found"

POST {{url}}/v1/shikigami/ops/commands
Authorization: Bearer {{receipts}}
Origin: https://ops.example
Idempotency-Key: disabled-probe
Content-Type: application/json
{"preview":"disabled","confirm":true,"reason":"disabled control probe"}
HTTP 404
[Asserts]
header "Content-Type" startsWith "application/problem+json"
jsonpath "$.code" == "not_found"
