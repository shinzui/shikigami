---
type: Friction Entry
title: "keiro-gate reports durable-wire BREAKING for any unstaged edit under shikigami-core/src"
description: "just keiro-scaffold diffs the whole of shikigami-core/src against the index, so a hand edit to a non-generated module makes just api-baseline report the stable durable-wire surface as BREAKING."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-20T07:04:12Z"
frictionId: FRIC-153
status: "accepted"
impact: slowdown
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
affectedVersion: "unreleased"
plan: "docs/plans/150-regularize-the-local-and-agent-planes-for-routine-agents.md"
workaround: "Stage the hand edits before running the baseline."
tags:
  - "api-baseline"
  - "keiro"
resolution: "The gate covers every path the scaffolder may write, and those paths are interleaved with hand-owned modules under shikigami-core/src; until the scaffolder lists what it wrote, stage hand edits before running just api-baseline."
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-20T07:04:28Z"
    change: "Accepted at plan 150's completion: a narrower diff needs the scaffolder to report its outputs"
---
# keiro-gate reports durable-wire BREAKING for any unstaged edit under shikigami-core/src

## Attempted

Ran just api-baseline after editing shikigami-core/src/Shikigami/App/Cli.hs, before staging it.

## Encountered

durable-wire (stable): BREAKING, because keiro-scaffold said the committed generated layer is out of date; nothing generated had changed.

```text
keiro-scaffold: the committed generated layer is out of date; commit the regeneration
```

## Workaround

Stage the hand edits before running the baseline.
