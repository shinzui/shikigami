---
type: Friction Entry
title: "The worker inspection tests hang before their listener starts, also at HEAD"
description: "Both cases in shikigami-workers' Inspection.ConsumerSpec never log inspection.listening, so every workers-suite run reports two failures and each change must be checked against HEAD to rule itself out."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T04:49:24Z"
frictionId: FRIC-137
status: logged
impact: slowdown
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/shikigami-workers"
affectedVersion: "unreleased"
plan: "docs/plans/122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md"
tags:
  - "test-fixture"
  - "inspection"
---
# The worker inspection tests hang before their listener starts, also at HEAD

## Attempted

Ran shikigami-workers-test for plan 122 Milestone 1, then -p '/worker inspection/' alone, with a 60 s wait, and on HEAD 8be60b56 with the change stashed.

## Encountered

Both cases fail with 'worker inspection listener ready timed out' in every run, including on HEAD; the fixture logger receives no line at all, so startup blocks before Ops.withOpsHttpServer (after the pgmq runtime and feed handle are opened).

```text
test/Shikigami/Inspection/ConsumerSpec.hs:146:
worker inspection listener ready timed out
2 out of 2 tests failed (7.36s)
```
