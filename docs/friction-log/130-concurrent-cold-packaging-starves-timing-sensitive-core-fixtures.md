---
type: Friction Entry
title: "Concurrent cold packaging starves timing-sensitive core fixtures"
description: "The standard Cabal suite exceeded the local decision-provider fixture deadlines during a cold role build and had to be rerun with bounded test concurrency."
generated:
  by: "codex-cli/gpt-6.2-sol"
  at: "2026-11-28T22:06:34Z"
frictionId: FRIC-130
status: "accepted"
impact: detour
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/shikigami-core"
plan: "docs/plans/140-qualify-the-released-keiro-pg-migrate-and-settei-cohort.md"
workaround: "Run the same core test executable with --num-threads=2 +RTS -N4 -RTS. All 817 core tests passed."
resolution: "The same binary passed all 817 cases with two test workers and four RTS capabilities during the cold build."
amended:
  - by: "codex-cli/gpt-6.2-sol"
    at: "2026-11-28T22:07:43Z"
    change: "Accept bounded validation concurrency for the cold packaging rehearsal."
---
# Concurrent cold packaging starves timing-sensitive core fixtures

## Attempted

cabal test all -j1 --test-show-details=direct while Nix was rebuilding the frozen runtime closure.

## Encountered

The suite stopped after local TypeSafe decision fixtures timed out before their loopback request reached the server.

```text
TransientBehaviorFailure {detail = "decision provider attempt timed out"}
```

## Workaround

Run the same core test executable with --num-threads=2 +RTS -N4 -RTS. All 817 core tests passed.
