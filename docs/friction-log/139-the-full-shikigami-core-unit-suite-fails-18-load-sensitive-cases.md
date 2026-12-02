---
type: Friction Entry
title: "The full shikigami-core unit suite fails 18 load-sensitive cases"
description: "A full run of shikigami-core-test reports 18 failures (TypeSafe judgments and one process-attempt case) that pass when run alone, so every change must be checked against an exclusion run to rule itself out."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T08:28:40Z"
frictionId: FRIC-139
status: logged
impact: slowdown
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/shikigami-core"
plan: "docs/plans/144-run-claude-code-and-codex-as-governed-skill-model-providers-through-a-per-run-mcp-bridge.md"
workaround: "Compared the failure count with the new cases excluded, and ran the failing cases alone."
---
# The full shikigami-core unit suite fails 18 load-sensitive cases

## Attempted

Ran the full shikigami-core-test after adding the cli session cases for plan 144 Milestone 2.

## Encountered

19 of 871 failed; with -p '!/cli session/' 18 of 859 still failed, and the failing cases pass when selected alone (about 2 s HTTP and launch timeouts under parallel load).

```text
18 out of 859 tests failed (7.14s)
```

## Workaround

Compared the failure count with the new cases excluded, and ran the failing cases alone.
