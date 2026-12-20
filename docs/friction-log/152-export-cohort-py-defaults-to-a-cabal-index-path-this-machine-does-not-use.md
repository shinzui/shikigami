---
type: Friction Entry
title: "export-cohort.py defaults to a Cabal index path this machine does not use"
description: "tools/qualification/export-cohort.py reads ~/.cabal/packages/hackage.haskell.org/01-index.tar by default, but Cabal here keeps its index under ~/.cache/cabal (XDG layout), so the export fails until --index is passed."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-20T06:13:22Z"
frictionId: FRIC-152
status: "resolved"
impact: slowdown
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/148-add-the-shikigami-front-door-that-routes-planes-and-keeps-the-pinned-admin-spellings.md"
workaround: "python3 tools/qualification/export-cohort.py --plan dist-newstyle/cache/plan.json --index ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar --output <dir>"
resolution: "export-cohort.py now defaults --index to ~/.cache/cabal when that index exists, else ~/.cabal"
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-20T06:25:27Z"
    change: "Status set to resolved."
---
# export-cohort.py defaults to a Cabal index path this machine does not use

## Attempted

Regenerating nix/qualification/cohort.json after renaming exe:shikigami to exe:shikigami-admin and adding exe:shikigami to shikigami-agent

## Encountered

FileNotFoundError: /Users/…/.cabal/packages/hackage.haskell.org/01-index.tar

```text
FileNotFoundError: [Errno 2] No such file or directory: '~/.cabal/packages/hackage.haskell.org/01-index.tar'
```

## Workaround

python3 tools/qualification/export-cohort.py --plan dist-newstyle/cache/plan.json --index ~/.cache/cabal/packages/hackage.haskell.org/01-index.tar --output <dir>
