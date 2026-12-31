---
type: Friction Entry
title: "A conversation turn whose model call fails ends with no reply and no log line"
description: "When the model provider refuses or cannot be reached, the durable execution finishes as Failed and the conversation workflow as completed. The worker logs only worker.conversation.accepted, so an operator sees silence."
generated:
  by: "claude-code/claude-opus-5-6"
  at: "2026-12-31T02:42:36Z"
frictionId: FRIC-171
status: logged
impact: slowdown
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/178-let-agents-hold-bounded-peer-conversations-through-danwa.md"
workaround: "Read shikigami.execution_attempts, or call the provider directly."
---
# A conversation turn whose model call fails ends with no reply and no log line

## Attempted

Ran the planner agent live with an OpenAI key that the provider rejects with 401, and once with an endpoint that refused connections.

## Encountered

No reply, no warning and no error in the worker log. The cause was only in shikigami.execution_attempts, as ExecutionOutputInvalid for the refused connection.

## Workaround

Read shikigami.execution_attempts, or call the provider directly.
