---
type: Friction Entry
title: "The workers suite still exhausts the PostgreSQL fixture's clients at default parallelism"
description: "shikigami-workers-test at default parallelism failed 22 to 26 cases with 'too many clients already' and timed-out Git cases, all of which pass with -j 1, so every change needs a serial rerun of the failures to rule itself out (recurrence of FRIC-59)."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-03T10:04:35Z"
frictionId: FRIC-145
status: logged
impact: slowdown
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/shikigami-workers"
plan: "docs/plans/122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md"
workaround: "Rerun the failed cases with -j 1 and compare the remainder with FRIC-137."
---
# The workers suite still exhausts the PostgreSQL fixture's clients at default parallelism

## Attempted

Ran shikigami-workers-test after composing worker sites in ConfiguredHost (plan 122 Milestone 4).

## Encountered

26, then 22, failures: ConnectionUsageError 'sorry, too many clients already' and Git provider cases that ran 45 s and observed unfinished state; rerun with -j 1, 20 of the 22 passed and the other two are FRIC-137.

```text
Exception: ConnectionUsageError (OtherConnectionError "... FATAL:  sorry, too many clients already")
```

## Workaround

Rerun the failed cases with -j 1 and compare the remainder with FRIC-137.
