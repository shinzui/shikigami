---
type: Friction Entry
title: "The frozen Nix cohort omitted the Kikan binding the workspace fixture links, so run-apple could not build"
description: "nix/qualification/cohort.json covered only the seven application packages after the Kikan-En authority moved into packs/kikan-shikigami-binding on 2026-11-16, and the Nix project kept a retired allow-newer, so every run-apple.sh mode failed in Cabal's solver before any case ran."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T20:03:32Z"
frictionId: FRIC-141
status: "resolved"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/121-host-workspace-operations-on-the-machine-with-local-deadlines-and-retained-receipts.md"
workaround: "Mirrored cabal.project's allow-newer in nix/qualification-package.nix, taught export-cohort.py to root the closure at the fixture and stage the binding pack as a local package, admitted the pack to the flake's runtime source, and regenerated the cohort (17 packages added, none changed)."
resolution: "The frozen cohort and the Nix project now carry the Kikan binding and the kioku-core allow-newer, and run-apple.sh builds every mode (8df85a91)."
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-03T09:29:21Z"
    change: "Resolved at plan 121's completion: --prototype, --git, --workspace-gates and --machine all built and passed on 2026-12-03."
---
# The frozen Nix cohort omitted the Kikan binding the workspace fixture links, so run-apple could not build

## Attempted

Ran bash tests/workspace/run-apple.sh --prototype for plan 121 Milestone 2.

## Encountered

The script exited 1 with no output (its cleanup removes the build log). Building its Nix attribute directly showed kioku-core rejecting baikai 0.11 (the Nix project lacked cabal.project's kioku-core allow-newer), then 'unknown package: kikan-shikigami-binding (dependency of workspace-linux-fixture)'.

```text
[__1] unknown package: kikan-shikigami-binding (dependency of workspace-linux-fixture)
```

## Workaround

Mirrored cabal.project's allow-newer in nix/qualification-package.nix, taught export-cohort.py to root the closure at the fixture and stage the binding pack as a local package, admitted the pack to the flake's runtime source, and regenerated the cohort (17 packages added, none changed).
