---
type: "Guide"
title: "HTTP API — agents and runs"
description: "Authenticate, discover declared agents, request an idempotent run, and follow its lifecycle through the typed client or HTTP."
docId: "DOC-14"
tags: ["http", "agents", "runs"]
generated:
  by: process:codex
  at: "2026-12-28T23:15:00Z"
---

# HTTP API — agents and runs

The public API serves the deployment's declared-agent catalog and durable agent
runs. Use `shikigami api` from another process, or integrate against the
[OpenAPI contract](../api/openapi.json). The server accepts work into PostgreSQL;
`shikigami-worker` executes it independently.

## Start a local server and worker

Follow [Getting Started](getting-started.md) to build and migrate the database.
Server and worker must use the same database and agent directory. Directory
loading is not recursive. Both roles need the execution and authorization
configuration appropriate to the selected agents.

For local bearer authentication, set these in each server/client terminal:

```sh
export SHIKIGAMI_HTTP_AUTH_MODE=bearer
export SHIKIGAMI_HTTP_AUTH_CALLER=local-operator
export SHIKIGAMI_API_TOKEN=local-development-token-change-me
```

Start these roles in separate terminals. The HTTP fixture catalog includes a stock-compatible heartbeat and an intentionally invalid manifest. Use non-strict directory loading for this example.

```sh
cabal run shikigami-server:exe:shikigami-server -- --set agents.directory=tests/hurl/agents
cabal run shikigami-worker -- --agents tests/hurl/agents
```

The default server URL is `http://localhost:8080`. Each client subcommand accepts
`--server URL`. Authentication defaults to disabled; bearer mode requires a
token of at least sixteen characters and applies to every `/agents` route.
Health probes remain public. The client reads `SHIKIGAMI_API_TOKEN`, or accepts
a global `--token TOKEN` before the subcommand. See
[configuration](../operations/configuration.md#inbound-api-authentication).

The configured credential identifies one caller. There are no per-caller agent
permissions in this verifier. Agent lifecycle, execution profiles, sink grants,
and exact-action authorization still apply during admission and execution.

## Discover agents

```sh
shikigami api agents list --first 10
shikigami api agents show heartbeat
```

`GET /agents` returns a Relay connection with `edges` and `pageInfo`.
`GET /agents/{agentName}` returns one agent. Views include description,
enablement, trigger and behavior kinds, `outputs`, delegates, declared principal,
lifecycle and `runnable`. The output list contains the declaration’s explicit kinds. An empty list leaves the choice to the execution composition.

Declarations are loaded at server boot, including disabled manifests; restart
the server to reload edits. Lifecycle comes from the current directory. With
directory checks disabled, the view says `unverified`. `runnable` describes
enablement and lifecycle admission; it does not prove that a provider, profile,
tool lease, or sink will succeed. An unavailable directory returns 503.

Agent pages sort by name ascending. Use `--after CURSOR` with the client or
`?first=10&after=CURSOR` over HTTP. HTTP also supports `last`/`before` for backward
pagination. The default size is 50 and the maximum is 200. Use cursors issued by
the same route; malformed cursors and invalid sizes return 400.

## Request a run

```sh
shikigami api runs request heartbeat \
  --key heartbeat-manual-1 --payload '{"source":"manual"}'
```

The command prints the run ID and its `Location`. The equivalent request is:

```sh
curl -i http://localhost:8080/agents/heartbeat/runs \
  -H "Authorization: Bearer $SHIKIGAMI_API_TOKEN" \
  -H 'Content-Type: application/json' \
  --data '{"idempotencyKey":"heartbeat-manual-1","payload":{"source":"manual"}}'
```

The first acceptance returns **202**, with `runId`, `agentName`,
`idempotencyKey`, `status: "accepted"`, `acceptedAt`, and a `Location` header.
Acceptance and queue send commit together. Use the returned run ID verbatim;
it is also the durable workflow ID.

Keys are scoped to the agent, contain 1–200 characters, and cannot contain control
characters. Repeating a key with the same JSON payload returns **200** and the
original acceptance without another queued job. Reusing it with different payload
returns **409** (`idempotency_key_conflict`). JSON object member order does not
change the payload identity. Replays still undergo current declaration/lifecycle
admission, and their response remains an acceptance receipt; read status separately.

`payload` must be a JSON object whose encoded size is at most 65,536 bytes.
Missing fields or invalid values return 400; an oversized payload returns 413.
Unknown agents return 404, disabled or lifecycle-refused agents return 409, and
unavailable stores/directories return 503. Invalid bearer credentials return
401 with `WWW-Authenticate`. Errors use `application/problem+json`.

An HTTP request addresses the agent directly, independently of its declared
schedule, stream, or event matcher. Acceptance does not establish execution or
sink delivery. A run can stay accepted until a worker drains its queue.

## Follow status and history

Replace `RUN_ID` with the ID returned above:

```sh
shikigami api runs show heartbeat RUN_ID
shikigami api runs wait heartbeat RUN_ID --timeout 600 --interval 5
shikigami api runs list heartbeat --first 10
```

`GET /agents/{agentName}/runs/{runId}` derives status from acceptance, workflow
journals, session state, and admission/dead-letter receipts:

| Status | Meaning |
| --- | --- |
| `accepted` | Durable request exists; no workflow or terminal refusal is visible yet. |
| `running` | Workflow is running or suspended, including a durable human wait. |
| `succeeded` | Workflow completed with a successful `complete` step and any required task outcome. |
| `failed` | Admission refusal, dead letter, behavior failure, or workflow failure. |
| `cancelled` | Workflow was cancelled. |

The response includes available acceptance/start/completion timestamps, session
ID, a bounded successful summary, and structured failure kind/reason. Failure
kinds include `refused`, `dead_lettered`, `behavior_failed` and `workflow_failed`.
New playbook runs report an `outcome` with `mode` set to `playbook` and `format` set to 1.
A stop fails the run with `task_failed`. The outcome names `stoppedBy` (`work` or
`environment`) and `stoppingStep` when a step ran. A successful run can still have
`overriddenGates` when a reviewer approved a failed check. Only gates whose checks
passed contribute to `passedGates`. Missing mandatory evidence prevents success
with `outcome_missing`. Older runs omit the field.

A durable workspace Skill can require a validated commit. Its outcome uses
`mode` of `validated_commit`. The `workspace` object includes the repository,
base and available commit, parent and tree IDs. Each entry in `checks` names
a rule, its exit code when known and whether it passed for that commit. A zero
exit code alone cannot attest a different tree. An exhausted repair fails with
`task_failed` and preserves these facts. Commands, logs and model replies stay
private. The typed client shows the same facts in `runs show` and `runs wait`.

To request this check, add these fields to a Skill on a supervised central
workspace with the named command already approved in its process policy.

```dhall
, capabilityOverlays = [ "workspace.edit", "workspace.exec", "workspace.git" ]
, validatedCommit = Some [ "validate" ]
```

Choose one to sixteen distinct rule names of at most 64 ASCII letters, digits,
dots, underscores or hyphens. Each rule needs read access to the entire tree.
The command sees the candidate at `/workspace` and writes temporary files under
`/scratch`. Validate after the last edit and before creating the commit. An edit
and revert still requires a fresh check. If a requirement is unmet, the Skill
can try again only within its existing `outputRepairs` and model turn limits.
Omitting `validatedCommit` preserves ordinary Skill completion.

A storage failure returns 503; it does not mean the agent failed. A missing run
or a run belonging to another agent returns 404. Status can also find non-HTTP
agent runs once their workflow has journaled ownership, with no HTTP acceptance
timestamp.

`runs wait` polls using seconds for timeout/interval and exits **0** on success,
**1** on failure/cancellation, **2** on timeout, and **3** on a request error.

`GET /agents/{agentName}/runs` lists **HTTP acceptance receipts**, newest first,
with run ID as the tie-breaker. Rows contain the key, accepting caller, acceptance
time, and disposition (`accepted` or `dead_lettered`). This is not a list of all
scheduled, stream, or delegated runs, and disposition is not the workflow's current
status. Use each row's run ID for lifecycle details. Pagination has the same
50-default/200-maximum bounds as the catalog.

## Read usage on a run

In bearer mode the server can add an optional `usage` summary to
`GET /agents/{agentName}/runs/{runId}`. The setting `http.usage_grants` defaults to an
empty list. For example, to permit the verified caller `owner` to inspect its own requests
for the agent `heartbeat`, start the server with this environment setting.

```bash
export SHIKIGAMI_HTTP_USAGE_GRANTS='[["owner","heartbeat"]]'
```

The original HTTP request must name that caller in `requestedBy`. Replaying someone
else's request key does not transfer ownership. Anonymous requests, disabled authentication,
missing grants and runs without original ownership omit the entire field. Each child run
must qualify independently. All counts and coverage describe only the visible runs.

For example, `usage.total` of `{"known":140,"observed":2,"eligible":3}` means that one of
three sent attempts lacks a measured token total. A null `sent` count means the inventory
cannot establish a count. Compare `inventoryComplete`, `uncertain`, `refused` and the
separate cost groups before interpreting totals. See [local usage](local-operator.md#inspect-model-usage)
for units and coverage. Only local operators can page through the attempt records.

## Recover a pre-workflow dead letter

A job can exhaust retries before a workflow exists. A status read reconciles a
retained matching dead letter and persists `failed` / `dead_lettered`. It leaves
the entry available, increments its DLQ read count, and can be delayed by an
operator's inspection lease. Retain that evidence until the terminal receipt is
recorded; archive, redrive, or purge beforehand can erase the only evidence.
History listing alone does not perform this reconciliation.

The [operator runbook](../operations/operator-cli.md) documents the retention and
recovery procedure, including `shikigami admin runs show shikigami.agent-run RUN_ID --json`
before a workflow exists. Workflow state takes precedence if a redrive later
creates a workflow. Sink delivery remains a separate receipt: successful agent
completion is not a remote delivery acknowledgement.

## Operator access

The public `/agents` routes handle discovery, submission and status. For a
waiting run, use [agent operations](agent-operations.md) on the server's
separate inspection listener. That API uses its own grants and opaque run
references for fleet views, review decisions and cancellation. A public
acceptance receipt confers no control. Manifest editing, grant publication
and signed attestations are outside the public API.
