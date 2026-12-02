---
type: Friction Entry
title: "keiro-gate fails on any unstaged edit under shikigami-core/src"
description: "The keiro-scaffold step of just keiro-gate (and api-baseline's durable-wire surface, which runs it) regenerates and then runs git diff --exit-code over all of shikigami-core/src, so an unstaged hand edit anywhere in the kernel reads as stale generated code."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T02:28:34Z"
frictionId: FRIC-136
status: "accepted"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
affectedVersion: "unreleased"
plan: "docs/plans/119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md"
workaround: "staged the change (git add -A) so git diff without --cached sees only regeneration output, then reran both gates, which passed"
resolution: "Same cause as FRIC-6, accepted: stage reviewed core changes before keiro-gate and api-baseline so the scaffold no-op check compares regeneration to the index."
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-02T03:47:01Z"
    change: "Recurred under plan 120; accepted with FRIC-6's staging rule"
---
# keiro-gate fails on any unstaged edit under shikigami-core/src

## Attempted

just keiro-gate and just api-baseline as Milestone 3 acceptance checks of plan 119, with uncommitted edits to Shikigami/App/Config.hs and Config/Load.hs

## Encountered

both failed; keiro-scaffold printed the hand-written Load.hs diff and said the committed generated layer is out of date, though the regeneration changed nothing

```text
keiro-scaffold: the committed generated layer is out of date; commit the regeneration
```

## Workaround

staged the change (git add -A) so git diff without --cached sees only regeneration output, then reran both gates, which passed
