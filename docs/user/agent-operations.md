---
type: Guide
title: "Agent operations"
description: "Find a waiting run, inspect evidence and usage, answer a review and recover a supervision command after a lost reply."
docId: DOC-26
tags: [operations, runs, approvals, recovery]
generated:
  by: process:codex
  at: "2026-12-28T23:15:00Z"
---

# Agent operations

A run can stay `running` while it waits for a person, a child run or a timer.
Start with the interface that issued your identifier.

| What you have | Where to look |
| --- | --- |
| A local run ID and access to its database | [Explain or watch the run](local-operator.md#what-you-granted-and-what-happened) with `shikigami local runs explain RUN-ID` or `shikigami local runs watch RUN-ID` |
| A public acceptance receipt | [Read the lifecycle](http-api.md#follow-status-and-history) with `shikigami api runs show AGENT RUN_ID` |
| A workflow ID and the native inspection read credential | [Watch one run on the server](../operations/inspection.md#watch-one-agent-run-on-the-server) through `/shikigami/runs/{id}/graph` or `/shikigami/ws` |
| An operator session for a deployment | Discover runs and permitted actions through operations v1 below |

## Find a waiting run

Operations v1 is an API for an operator client. This repository supplies
[HTTP](../../contracts/operations/v1/openapi.json) and
[WebSocket](../../contracts/operations/v1/socket.schema.json) contracts.
For browser access, use an authenticated gateway that holds the operator
credential. The server's loopback inspection listener requires
`SHIKIGAMI_INSPECTION` with `operations.reads` enabled. The public API token
and native inspection credentials grant no operations access. See the
[operator setup](../operations/shikigami-ui.md#authority-and-exposure).

Use the following requests through your gateway. Check the expected
`deployment` and `major: 1` in the first response before proceeding. Only
use the operations and feeds it lists. Clear cached state on a target change.

```http
GET /v1/shikigami/ops/capabilities
GET /v1/shikigami/ops/overview?activity=waiting
GET /v1/shikigami/ops/runs?activity=waiting&first=20
```

Waiting runs count as active. Check `X-Observed-At` and `X-Coverage` on the
list. Under `partial` coverage, refresh the first page to continue the scan.
An empty partial page cannot rule out a wait. Use `after` with the last
edge cursor to continue the same selection. Start over after a filter change
or `invalid_cursor`.

Copy `edges[].node.id` into `GET /v1/shikigami/ops/runs/{run}`. This opaque
reference can expire. If a pending HTTP receipt disappears on admission,
refresh the list for the admitted run. A 404 can also mean the run is outside
your scope. Never substitute a workflow ID or a graph node alias.

## Check what is blocking progress

The paths below are relative to `/v1/shikigami/ops`. Each view has its own
permissions. The [example detail](../../contracts/operations/v1/run.json)
shows a waiting run with a graph and no available commands.

| Question | Read | How to interpret it |
| --- | --- | --- |
| What is the run waiting for now? | `GET /runs/{run}/graph` when `graphAvailable` | Follow edges from the waiter to its dependencies. A partial graph can hide a dependency. |
| Who else is involved? | `GET /runs/{run}/relations` | Follow verified delegation links one level at a time. A session or handoff links back to its owner. A null `blocking` leaves the wait unconfirmed. |
| What happened earlier? | `GET /runs/{run}/timeline` and `GET /runs/{run}/evidence` | Compare retained events by `eventId`. A gap marks missing history. A recorded operation may already have finished. |
| Can this work continue within budget? | `GET /runs/{run}/usage`, `GET /resources` and an authorized `GET /roots/{root}/resources` | Run usage covers one assignment. Check measured versus eligible calls. Unknown amounts can still hold reservations. Refresh after completion for late charges. |
| Does someone need to act? | `GET /attention` and `GET /approvals` | Check source coverage and the current inbox. A [watchdog advisory](watchdog.md) or approaching deadline alone cannot authorize a decision. |

For live updates open `/v1/shikigami/ops/ws`. The socket is read-only.
Follow the [subscription examples](../../contracts/operations/v1/socket.json).
Wait for data after the acknowledgement. Replace a panel on a replacement
frame and discard any older continuation pages. For graph updates require
the same stream, the current sequence as `base` and the very next sequence.
After a gap, stale view, resync or disconnect, discard the affected view and
resubscribe for a fresh snapshot. Poll over HTTP while disconnected.

## Review an approval

Open `GET /approvals/{review}` using the inbox entry or the relative link
from a Danwa or Kizashi notification. A notification can arrive before the
wait is ready. Refresh the inbox and check the agent, operation, target,
consequence and deadline. If `canDecide` is false, leave the item read-only.
Keep private ask contents and wake tokens out of requests.

For an actionable review, choose `approve-review` or `reject-review` and
use the returned review reference as the target in the confirmation steps
below. A local answer, another reviewer or the timer can win the race.
After a decision, check the run and the delivery receipt separately.
For a local file-backed ask, follow [local approval and resume](outputs.md#approving-before-delivery).

## Choose the smallest intervention

Use only the controls offered in the current run's `commands`. Check
`disabled` for unavailable actions. Pause, general resume and retry are
unsupported. Keep `operations.mutations` off unless the deployment has
[installed the required grants](cli.md#publishing-operations-grants).

| Command | Effect | What to check afterward |
| --- | --- | --- |
| `stop-root` | Permanently prevents new admissions across the reviewed resource root. | Accepted work may still settle. Check reservations and late results. |
| `cancel-run` | Cancels the verified workflow tree parent first, leaving the resource root open. | Check each target. An already terminal target finished independently. Downstream effects remain unconfirmed. |
| `cancel-worker` | Closes an idle worker session with no active or queued assignment. | Check the session owner. This cannot interrupt an active assignment. |
| `resume-handoff` | Continues a specific retained ownership transfer through its provider. | Verify the successor and workspace fence before using the workspace. |

## Confirm and recover a command

1. Send `POST /commands/preview` with the selected `kind` and opaque
   `target`. For example, a stop uses `{"kind":"stop-root","target":"root_…"}`.
   Use the actual target returned by the server.
2. Inspect the [preview](../../contracts/operations/v1/preview.json).
   Check scope, revision, affected count, consequence and expiry. Keep the
   `operation` reference for recovery. A preview lasts at most 60 seconds.
3. Only after explicit confirmation, send `POST /commands` with one
   `Idempotency-Key` header and a body such as
   `{"preview":"preview_…","confirm":true,"reason":"Stop new work during maintenance"}`.
   Both POSTs require an allowed Origin. Keep credentials out of the reason
   and key. Keep the key and preview out of browser storage.
4. If the response is lost, read `GET /commands/{id}` with the operation
   reference or find your own receipt in `GET /commands`. A missing receipt
   leaves the outcome unknown. Never retry automatically. An authorized
   resubmission with the identical key, preview and reason can advance
   outstanding work. On 409, recheck the receipt and current state before
   reviewing any new action.

[Receipt history](../../contracts/operations/v1/README.md#recover-a-retained-receipt)
and cross-operator audit require separate grants. For deployment limits and
recovery tests see the [stock qualification](../evidence/operations/README.md).
