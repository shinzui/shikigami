GET {{url}}/v1/shikigami/ops/capabilities
Authorization: Bearer {{operator}}
HTTP 200
[Asserts]
header "Content-Type" startsWith "application/json"
header "X-Request-Id" exists
header "Cache-Control" == "no-store"
jsonpath "$.major" == 1
jsonpath "$.deployment" isString
jsonpath "$.operations" contains "capabilities"
jsonpath "$.limits.frameBytes" > 0

GET {{url}}/v1/shikigami/ops/capabilities
HTTP 401
[Asserts]
header "Content-Type" == "application/problem+json"
jsonpath "$.type" == "about:blank"
jsonpath "$.status" == 401
jsonpath "$.code" == "unauthorized"
jsonpath "$.retryable" == false
