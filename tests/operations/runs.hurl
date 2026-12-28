GET {{url}}/v1/shikigami/ops/runs?first=1
Authorization: Bearer {{operator}}
HTTP 200
[Captures]
run: jsonpath "$.edges[0].node.id"
[Asserts]
header "Content-Type" startsWith "application/json"
header "X-Coverage" exists
header "X-Observed-At" exists
jsonpath "$.edges" count == 1
jsonpath "$.edges[0].node.id" startsWith "run_"

GET {{url}}/v1/shikigami/ops/runs/{{run}}
Authorization: Bearer {{operator}}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
jsonpath "$.run.id" == "{{run}}"
jsonpath "$.commands" count == 0
jsonpath "$.disabled[?(@.operation == 'retry')].reason" == "unsupported"
jsonpath "$.disabled[?(@.operation == 'resume-handoff')].reason" == "unavailable"

POST {{url}}/v1/shikigami/ops/runs/batch
Authorization: Bearer {{operator}}
Content-Type: application/json
{"ids":["{{run}}","{{run}}"]}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
jsonpath "$.runs" count == 1
jsonpath "$.runs[0].run.id" == "{{run}}"
jsonpath "$.missing" count == 0

GET {{url}}/v1/shikigami/ops/runs?first=101
Authorization: Bearer {{operator}}
HTTP 400
[Asserts]
header "Content-Type" startsWith "application/json"
jsonpath "$.retryable" == false

GET {{url}}/v1/shikigami/ops/overview?activity=waiting
Authorization: Bearer {{operator}}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
jsonpath "$.coverage" isString
jsonpath "$.active" isInteger
jsonpath "$.waiting" isInteger

GET {{url}}/v1/shikigami/ops/runs?activity=unsupported
Authorization: Bearer {{operator}}
HTTP 422
[Asserts]
header "Content-Type" startsWith "application/problem+json"
jsonpath "$.code" == "invalid_filter"
