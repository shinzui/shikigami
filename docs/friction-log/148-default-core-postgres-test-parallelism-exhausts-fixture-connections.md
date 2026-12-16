---
type: Friction Entry
title: "Default core Postgres test parallelism exhausts fixture connections"
description: "The core PostgreSQL test command failed with too many clients on the private suite server at default test concurrency."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-12-16T12:42:55Z"
frictionId: FRIC-148
status: "accepted"
impact: detour
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/146-index-every-admitted-agent-run-for-the-local-operator.md"
workaround: "Run the suite with --num-threads=4 +RTS -N4 -RTS."
resolution: "Four test workers kept PostgreSQL within fixture connection capacity and passed all 573 tests."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-12-16T12:45:36Z"
    change: "Recorded the bounded invocation in the plan so the full suite remains reproducible."
---
# Default core Postgres test parallelism exhausts fixture connections

## Attempted

Run cabal test shikigami-core-postgres-test with the default test concurrency.

## Encountered

The PostgreSQL fixture refused connections during ExecutionSelectionWorkflow.

```text
FATAL: sorry, too many clients already
```

## Workaround

Run the suite with --num-threads=4 +RTS -N4 -RTS.
