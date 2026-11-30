---
type: Friction Entry
title: "Parallel qualification suites exhausted the shared PostgreSQL fixture"
description: "Running all role suites with Cabal and each Tasty suite at their default concurrency exhausted local PostgreSQL connections and affected unrelated timing checks."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-30T21:56:06Z"
frictionId: FRIC-132
status: "accepted"
impact: detour
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/keiro/packages/keiro-test-support"
plan: "docs/plans/138-read-pinned-allowlisted-repository-evidence-in-durable-runs.md"
workaround: "Run suites sequentially with capped Tasty threads and GHC capabilities, then rerun the release gates."
resolution: "Run native qualification with one active suite and two Tasty threads to stay within the test fixture's connection budget."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-11-30T22:04:05Z"
    change: "The bounded run cleared connection exhaustion across the core PostgreSQL suite."
---
# Parallel qualification suites exhausted the shared PostgreSQL fixture

## Attempted

Run all Plan 138 full suites in one default-concurrency Cabal invocation.

## Encountered

Suites share the same local PostgreSQL fixture substrate and exceeded its connection ceiling.

```text
FATAL: sorry, too many clients already
```

## Workaround

Run suites sequentially with capped Tasty threads and GHC capabilities, then rerun the release gates.
