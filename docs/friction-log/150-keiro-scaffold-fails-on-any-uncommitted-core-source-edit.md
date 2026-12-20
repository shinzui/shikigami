---
type: Friction Entry
title: "keiro-scaffold fails on any uncommitted core source edit"
description: "just keiro-gate runs git diff --exit-code over shikigami-core/src, so it reports drift for hand-written, uncommitted Schema modules unrelated to keiro generation, a recurrence of FRIC-6."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-20T05:01:22Z"
frictionId: FRIC-150
status: "accepted"
impact: nuisance
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/147-publish-the-dhall-schemas-as-a-pinned-shikigami-schema-repository.md"
workaround: "Commit first, then run just keiro-gate: conformance PASS"
resolution: "Committing before running just keiro-gate is a cheap, known order; the check's scope belongs to FRIC-6."
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-20T05:01:35Z"
    change: "Accept: the workaround costs one reordering and FRIC-6 already tracks the cause."
---
# keiro-scaffold fails on any uncommitted core source edit

## Attempted

Run just keiro-gate before committing the embedded-schema loader

## Encountered

keiro-scaffold failed on the uncommitted Shikigami.Schema modules

## Workaround

Commit first, then run just keiro-gate: conformance PASS
