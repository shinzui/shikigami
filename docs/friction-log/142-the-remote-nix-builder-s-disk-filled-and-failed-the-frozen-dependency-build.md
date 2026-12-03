---
type: Friction Entry
title: "The remote Nix builder's disk filled and failed the frozen dependency build"
description: "nix-gcp-builder reached 98% of its 197 GB disk with dead store paths, so the frozen qualification dependency build failed with 'No space left on device' after hours of compilation; nothing collects garbage on it automatically."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T21:06:46Z"
frictionId: FRIC-142
status: "accepted"
impact: detour
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md"
workaround: "With the user's approval, ran nix store gc on the builder, then rebuilt from cold."
resolution: "Ran nix store gc on the remote builder with the operator's approval, freeing 171.6 GiB; the builder has no scheduled collection, so a full disk can recur and is an operator task."
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-02T23:43:29Z"
    change: "Status set to accepted."
---
# The remote Nix builder's disk filled and failed the frozen dependency build

## Attempted

Built packages.x86_64-linux.shikigami-workspace-prototype for the Milestone 2 container runs.

## Encountered

rei-api-contract failed to compile: ghc_tmp_24_0.s: hClose: resource exhausted (No space left on device); df showed 4.5 GB free.

```text
6766 store paths deleted, 171.6 GiB freed
```

## Workaround

With the user's approval, ran nix store gc on the builder, then rebuilt from cold.
