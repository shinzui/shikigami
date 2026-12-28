---
type: Friction Entry
title: "Reviewed generations cannot be held through a resource transaction"
description: "Current workflow point reads cannot protect an application-owned stop from a concurrent generation change."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-27T20:07:15Z"
frictionId: FRIC-166
status: "resolved"
impact: blocked
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/keiro/packages/keiro"
affectedVersion: "0.26.0.0"
plan: "docs/plans/171-control-agent-work-through-attributed-commands-and-durable-receipts.md"
workaround: "Exercise membership with a test-only guard and keep the production submission path unregistered."
promotedTo: "mori://shinzui/keiro/okf/improvement-requests/concepts/IR-76"
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-27T20:07:22Z"
    change: "Requested an owner generation guard composable with application receipt publication."
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-28T19:08:53Z"
    change: "The workflow guard is available. Plan 171 still owns membership, authorization and mounted recovery."
resolution: "The pinned mori://shinzui/keiro/packages/keiro 0.29.0.0 supplies Keiro.Workflow.Guard for incarnation and generation checks through application commit."
---
# Reviewed generations cannot be held through a resource transaction

## Attempted

Verify current instance identities and hold the reviewed generations while committing a stop under the resource root lock.

## Encountered

lookupInstanceSession is an observation. currentGenerationTx reads the maximum retained step generation and defaults to zero. Neither guarantees the reviewed instance survives to application commit.

## Workaround

Exercise membership with a test-only guard and keep the production submission path unregistered.
