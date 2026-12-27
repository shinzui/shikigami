---
type: Friction Entry
title: "Idle CLI cleanup stalled the inspection acceptance suite"
description: "The serial core suite stalled in idle CLI cleanup for a second child plan, requiring another run."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-27T16:38:46Z"
frictionId: FRIC-163
status: "promoted"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md"
workaround: "Stop the stalled test executable by its verified PID and run the serial suite again."
promotedTo: "mori://shinzui/shikigami/okf/improvement-requests/concepts/IR-33"
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-27T16:40:00Z"
    change: "Promoted the recurring idle cleanup stall across both children of MasterPlan 29 to IR-33."
---
# Idle CLI cleanup stalled the inspection acceptance suite

## Attempted

cabal test shikigami-core-test --test-show-details=direct --test-options='--num-threads=1'

## Encountered

The idle case with a one-second limit stopped progressing with a defunct child after the graph tests passed. The same symptom interrupted Plan 165 (FRIC-162) and was observed earlier in FRIC-156.

## Workaround

Stop the stalled test executable by its verified PID and run the serial suite again.
