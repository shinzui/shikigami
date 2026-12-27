---
type: Friction Entry
title: "Idle CLI session test stalled during live graph qualification"
description: "The serial core suite needed a retry after the idle CLI session test stopped progressing."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-27T16:13:12Z"
frictionId: FRIC-162
status: "promoted"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md"
workaround: "Stop only the stalled test PID and rerun the serial suite."
resolution: "The unchanged idle case passed on retry. FRIC-156 tracks the same underlying fixture race outside graph ownership."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-27T16:15:10Z"
    change: "Accepted the existing CLI fixture flake after the serial retry passed the idle check."
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-27T16:39:58Z"
    change: "Promoted the recurring idle cleanup stall across both children of MasterPlan 29 to IR-33."
promotedTo: "mori://shinzui/shikigami/okf/improvement-requests/concepts/IR-33"
---
# Idle CLI session test stalled during live graph qualification

## Attempted

cabal test shikigami-core-test --test-show-details=direct --test-options='--num-threads=1'

## Encountered

The idle session cleanup test stopped with a defunct child for over two minutes after all watch tests passed. This recurs from FRIC-156.

## Workaround

Stop only the stalled test PID and rerun the serial suite.
