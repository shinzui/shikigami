---
type: Friction Entry
title: "Keiro scaffold reports unstaged handwritten source as generated drift"
description: "The API baseline reported a durable-wire break because the scaffold check included a handwritten status module in its generated-layer diff."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-12-16T12:41:27Z"
frictionId: FRIC-147
status: "accepted"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/146-index-every-admitted-agent-run-for-the-local-operator.md"
workaround: "Inspect the diff, stage the intended handwritten source files, then rerun the full baseline."
resolution: "Staging the inspected handwritten source changes lets the gate detect fresh generator output without mistaking application changes for drift."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-12-16T12:45:35Z"
    change: "Recorded the staging requirement beside this plan's baseline command."
---
# Keiro scaffold reports unstaged handwritten source as generated drift

## Attempted

Run just api-baseline before re-pinning core-exposed-modules.

## Encountered

The scaffold completed with unchanged outputs, but its path-wide unstaged diff included Shikigami.AgentRun.Status.

```text
keiro-scaffold: the committed generated layer is out of date; commit the regeneration
```

## Workaround

Inspect the diff, stage the intended handwritten source files, then rerun the full baseline.
