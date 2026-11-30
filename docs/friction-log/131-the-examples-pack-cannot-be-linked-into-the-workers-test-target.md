---
type: Friction Entry
title: "The examples pack cannot be linked into the workers test target"
description: "Cabal rejects a worker qualification fixture that imports the examples pack because the binding package already depends on the worker package."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-30T21:38:19Z"
frictionId: FRIC-131
status: "accepted"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/shikigami-workers"
plan: "docs/plans/138-read-pinned-allowlisted-repository-evidence-in-durable-runs.md"
workaround: "Keep the scheduler fixture on the same kernel SDK and worker composition with a small fixture Flow, and exercise the teaching Flow in its owning examples suite."
resolution: "Keep the worker fixture below the package dependency boundary and exercise the real examples pack in the distribution suite."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-11-30T21:53:50Z"
    change: "Accepted the solver boundary because the tests can use their owning worker, pack, and distribution suites."
---
# The examples pack cannot be linked into the workers test target

## Attempted

Run the scheduled restart fixture using the registered examples pack in shikigami-workers-test.

## Encountered

Cabal's package-level dependency solver sees a cycle through kikan-shikigami-binding.

```text
Cabal-7107: rejecting shikigami-workers:*test (cyclic dependencies; conflict set: flow-pack-examples, kikan-shikigami-binding, shikigami-workers)
```

## Workaround

Keep the scheduler fixture on the same kernel SDK and worker composition with a small fixture Flow, and exercise the teaching Flow in its owning examples suite.
