---
type: Friction Entry
title: "Current schema fixtures still name the previous published commit"
description: "Four core checks failed because the current-import fixtures lagged the embedded schema."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-26T21:39:20Z"
frictionId: FRIC-157
status: "resolved"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/155-record-denied-tool-calls-as-refused-before-dispatch.md"
workaround: "Verified Agent and Routine hashes and updated only the three current imports. Retained the older-pin cases."
resolution: "The current imports now match the embedded commit and the old imports still exercise upgrades."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-26T21:40:10Z"
    change: "Verified the semantic hashes and refreshed the three stale current pins."
---
# Current schema fixtures still name the previous published commit

## Attempted

cabal test shikigami-core-test --test-show-details=direct --test-options='--num-threads=1'

## Encountered

The three current-pin fixtures still requested f6651118 after the published Playbook change to 0e69a1b1.

## Workaround

Verified Agent and Routine hashes and updated only the three current imports. Retained the older-pin cases.
