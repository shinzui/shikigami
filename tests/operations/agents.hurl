GET {{url}}/v1/shikigami/ops/agents?first=1
Authorization: Bearer {{operator}}
HTTP 200
[Captures]
agent: jsonpath "$.edges[0].node.id"
[Asserts]
header "Content-Type" startsWith "application/json"
header "X-Coverage" == "catalog"
jsonpath "$.edges[0].node.id" startsWith "catalog_"

GET {{url}}/v1/shikigami/ops/agents/{{agent}}
Authorization: Bearer {{operator}}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
jsonpath "$.id" == "{{agent}}"
jsonpath "$.name" isString
jsonpath "$.admissionAvailable" isBoolean

POST {{url}}/v1/shikigami/ops/agents/batch
Authorization: Bearer {{operator}}
Content-Type: application/json
{"ids":["{{agent}}","{{agent}}","catalog_00000000-0000-0000-0000-000000000000"]}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
jsonpath "$.agents" count == 1
jsonpath "$.agents[0].id" == "{{agent}}"
jsonpath "$.missing" count == 1
