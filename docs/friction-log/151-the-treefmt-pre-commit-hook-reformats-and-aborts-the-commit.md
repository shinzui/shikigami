---
type: Friction Entry
title: "The treefmt pre-commit hook reformats and aborts the commit"
description: "The pre-commit hook runs treefmt with --fail-on-change, so a commit that needs formatting is aborted after the files are rewritten and must be staged and committed again."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-20T05:01:24Z"
frictionId: FRIC-151
status: "accepted"
impact: nuisance
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/147-publish-the-dhall-schemas-as-a-pinned-shikigami-schema-repository.md"
workaround: "Re-stage and commit again with the same -F message file"
resolution: "Formatting on commit is intended; re-staging and committing with the same message file costs seconds."
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-20T05:01:36Z"
    change: "Accept: the hook does what it should and the retry is mechanical."
---
# The treefmt pre-commit hook reformats and aborts the commit

## Attempted

Commit milestones 2, 3 and 4

## Encountered

Each commit aborted with 'unexpected changes detected, --fail-on-change is enabled' after treefmt rewrote files

```text
Error: unexpected changes detected, --fail-on-change is enabled
```

## Workaround

Re-stage and commit again with the same -F message file
