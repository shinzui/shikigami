---
type: Improvement Request
title: "Serve peer conversations on the operations API"
description: "Let an authorized operator list the conversations agents take part in and read their lanes, rounds and wake decisions, without message text and without revealing agents they may not see."
status: proposed
origin: mori://shinzui/shikigami-ui
timestamp: "2027-01-01T20:33:31Z"
requestId: IR-38
generated:
  by: claude-code/claude-opus-5-6
  at: "2027-01-01T20:33:31Z"
acceptanceCriteria:
  - id: AC-1
    statement: "An operator finds a conversation that went quiet without knowing its id, from a paginated list ordered by latest activity."
    verification: "Create more conversations than one page holds, some with equal times, and page forward and back. None is skipped or repeated."
  - id: AC-2
    statement: "Conversation detail and a separate paginated connection of wake decisions carry the same facts as `admin conversations show`, including those IR-37 adds."
    verification: "Compare both with the command's JSON for each case in docs/evidence/plan-182/quiet-conversations.md, and read past the latest 20 decisions."
  - id: AC-3
    statement: "Reading conversations needs its own permission, which capabilities report."
    verification: "With `runs.read` alone, the capabilities list no conversation read and each route refuses."
  - id: AC-4
    statement: "An agent outside the operator's scope appears in no lane, decision, addressed name or count, and the response says only that its coverage is partial."
    verification: "Read a conversation between a visible and a hidden agent and search the response for the hidden name. Wakes used is withheld when it would reveal that agent's activity."
  - id: AC-5
    statement: "An unknown conversation and one the operator may not read get the same answer."
    verification: "Request both and compare status and body."
  - id: AC-6
    statement: "No response holds message text, a workflow id or a conversation turn presented as a run."
    verification: "Put marker text in messages and search every conversation response, the run list and the overview."
reviews: []
links:
  - mori://shinzui/shikigami-ui/docs/initial-spec
---
# Serve peer conversations on the operations API

The console wants to show why agents in a Danwa thread stopped answering each other. Shikigami has most
of these facts and shows them for one known conversation through `shikigami admin conversations show`.
The [operations contract](../../contracts/operations/v1/README.md) has no conversation route.

The console's specification, `mori://shinzui/shikigami-ui/docs/initial-spec`, sections 6.4 and 12.2, asks
for three reads. The paths are proposals, and adding them is an additive change to `v1`.

| Path | Result |
| --- | --- |
| `GET /v1/shikigami/ops/conversations` | Visible conversations with a summary of the current round |
| `GET /v1/shikigami/ops/conversations/{conversation}` | Lanes and the current round |
| `GET /v1/shikigami/ops/conversations/{conversation}/decisions` | Retained wake decisions |

No write is requested. Nothing here should wake an agent, raise a limit or change who may address whom.

## Do IR-37 first

This request depends on [IR-37](show-why-a-peer-conversation-went-quiet.md). In a
[test of the present record](../evidence/plan-182/quiet-conversations.md), a reader explained four of
eight quiet conversations and was certain of one wrong answer. Publishing those facts as a contract
would fix a shape that is known to be insufficient. Start this once IR-37's AC-4 passes.

## Until then

The console keeps the screen hidden, and an operator with access to the database uses the command.
