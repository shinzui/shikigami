---
type: Friction Entry
title: "Parallel decision fixtures time out during campaign recovery testing"
description: "The default core test run timed out in 19 HTTP fixture cases alongside campaign qualification and needed a serial rerun."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-27T00:24:54Z"
frictionId: FRIC-160
status: "accepted"
impact: slowdown
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/shikigami-core"
plan: "docs/plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md"
workaround: "Run the same suite with --test-options=--num-threads=1 and unchanged fixture deadlines."
resolution: "Serial execution passed all 983 cases with the same deadlines. Keep the prescribed single-thread setting for qualification."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-27T00:25:31Z"
    change: "Use serial qualification while fixtures contend for local execution time."
---
# Parallel decision fixtures time out during campaign recovery testing

## Attempted

cabal test shikigami-core-test --test-show-details=direct alongside the campaign matrix

## Encountered

19 of 983 tests failed, including decision provider deadlines and no observed request in the HTTP cancellation case. This recurs after FRIC-149.

```text
TransientBehaviorFailure {detail = "decision provider attempt timed out"}
```

## Workaround

Run the same suite with --test-options=--num-threads=1 and unchanged fixture deadlines.
