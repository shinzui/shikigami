---
type: Friction Entry
title: "Parallel core tests time out their decision-provider fixtures beside a Nix build"
description: "The standard shikigami-core suite failed 18 of 900 cases with 'decision provider attempt timed out' while a Nix build loaded the machine; the same cases pass with -j1, a recurrence of FRIC-130."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-20T05:01:20Z"
frictionId: FRIC-149
status: logged
impact: detour
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/shikigami-core"
plan: "docs/plans/147-publish-the-dhall-schemas-as-a-pinned-shikigami-schema-repository.md"
workaround: "Rerun the 18 failing cases with -j1: all 18 passed in 3.11s at load average 16"
---
# Parallel core tests time out their decision-provider fixtures beside a Nix build

## Attempted

Run the full shikigami-core suite as milestone evidence for the schema loader

## Encountered

18 provider-fixture cases in TypeSafeDecisionSpec failed by timeout at load average 15; an earlier run hung past 27 minutes and was stopped

```text
Exception: TransientBehaviorFailure {detail = "decision provider attempt timed out"}
```

## Workaround

Rerun the 18 failing cases with -j1: all 18 passed in 3.11s at load average 16
