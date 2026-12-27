GET {{url}}/v1/shikigami/ops/commands?first=1
Authorization: Bearer {{receipts}}
HTTP 200
[Captures]
operation: jsonpath "$.edges[0].node.id"
[Asserts]
header "X-Coverage" == "retained"
jsonpath "$.edges[0].node.id" startsWith "operation_"

GET {{url}}/v1/shikigami/ops/commands/{{operation}}
Authorization: Bearer {{receipts}}
HTTP 200
[Asserts]
jsonpath "$.id" == "{{operation}}"
jsonpath "$.kind" == "stop-root"

POST {{url}}/v1/shikigami/ops/commands/batch
Authorization: Bearer {{receipts}}
Content-Type: application/json
{"ids":["{{operation}}","{{operation}}"]}
HTTP 200
[Asserts]
jsonpath "$.commands" count == 1
jsonpath "$.commands[0].id" == "{{operation}}"

GET {{url}}/v1/shikigami/ops/audit?first=1
Authorization: Bearer {{auditor}}
HTTP 200
[Asserts]
header "X-Coverage" == "retained"
jsonpath "$.edges[0].node.subject" isString

GET {{url}}/v1/shikigami/ops/audit
Authorization: Bearer {{receipts}}
HTTP 404
[Asserts]
jsonpath "$.code" == "not_found"
