---
type: Friction Entry
title: "A skill turn spends five one-second resume passes besides its model call"
description: "The durable skill execution advances one phase for each pass of the resume worker, so a conversation turn takes about seven seconds when the model answers at once."
generated:
  by: "claude-code/claude-opus-5-6"
  at: "2026-12-31T03:49:57Z"
frictionId: FRIC-173
status: "promoted"
impact: slowdown
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/shikigami-core"
plan: "docs/plans/178-let-agents-hold-bounded-peer-conversations-through-danwa.md"
promotedTo: "mori://shinzui/shikigami/plans/181-resume-a-workflow-as-soon-as-it-has-work-instead-of-once-a-second"
amended:
  - by: "claude-code/claude-fable-5-2"
    at: "2026-12-31T04:26:25Z"
    change: "Promoted to plan 181, which replaces the fixed one-second resume sleep with a loop that follows work and wakes on store notifications."
---
# A skill turn spends five one-second resume passes besides its model call

## Attempted

Timed each journaled step of a two-agent exchange whose model answers at once.

## Encountered

One hop takes 7.1 seconds. The child execution workflow records one advance-execution step a second and needs five, and the conversation workflow resumes a second after it ends. The path through Danwa, Kafka and the run queue takes about two seconds of it.
