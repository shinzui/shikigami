---
type: Friction Entry
title: "The workspace prototype's Adaptive.hs no longer compiles, so cabal build all fails"
description: "tests/workspace/prototype/Adaptive.hs builds AgentRunDeps positionally with fewer fields than the record now has, so cabal build all fails on exe:shikigami-workspace-prototype and a change must be checked with --keep-going to see its own breakage."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T04:54:55Z"
frictionId: FRIC-138
status: "resolved"
impact: slowdown
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami/packages/workspace-linux-fixture"
affectedVersion: "unreleased"
plan: "docs/plans/122-place-assignments-on-machines-and-relay-durable-commands-with-absence-and-partition-fencing.md"
tags:
  - "build"
resolution: "tests/workspace/prototype/Adaptive.hs passes Nothing for the repositoryEvidence field AgentRunDeps gained; cabal build all builds the prototype again (plan 121 Milestone 2)."
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-02T23:43:28Z"
    change: "Status set to resolved."
---
# The workspace prototype's Adaptive.hs no longer compiles, so cabal build all fails

## Attempted

Ran cabal build all, then cabal build all --keep-going, for plan 122 Milestone 1 after updating every configuredWorkspaceHost caller.

## Encountered

Only exe:shikigami-workspace-prototype failed: 30 type errors at Adaptive.hs:377, every one an AgentRunDeps argument in the wrong position (EvidenceHost given a CoordinationHost, and so on). The milestone did not change AgentRunDeps.

```text
Adaptive.hs:377:274: error: [GHC-83865]
    • Couldn't match expected type 'Shikigami.Repository.Evidence.Runtime.EvidenceHost'
                  with actual type 'Workers.CoordinationHost'
Failed to build exe:shikigami-workspace-prototype from workspace-linux-fixture-0.1.0.0.
```
