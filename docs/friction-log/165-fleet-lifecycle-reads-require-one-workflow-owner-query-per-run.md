---
type: Friction Entry
title: "Fleet lifecycle reads require one workflow owner query per run"
description: "The released workflow owner lacks an exact multi-run read of instance generations and journal evidence, preventing a fully set-based operator detail batch."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-27T19:06:46Z"
frictionId: FRIC-165
status: "resolved"
impact: blocked
kind: interface
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/keiro/packages/keiro"
affectedVersion: "0.26.0.0"
plan: "docs/plans/168-discover-agents-and-follow-authorized-runs-across-the-deployment.md"
workaround: "Batch Shikigami admissions and pending receipts and use the existing read-only workflow API for each distinct candidate. Keep set-based qualification open."
promotedTo: "mori://shinzui/keiro/okf/improvement-requests/concepts/IR-75"
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-27T20:04:36Z"
    change: "Requested a bounded multi-key owner read for current headers and selected steps."
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-28T19:08:51Z"
    change: "The workflow batch API is available. Plan 168 still owns integration and query counts."
resolution: "The pinned mori://shinzui/keiro/packages/keiro 0.29.0.0 supplies lookupCurrentWorkflowsSession for up to 100 keys and eight labels in one statement."
---
# Fleet lifecycle reads require one workflow owner query per run

## Attempted

Implement batchGetRuns over verified first admissions and current workflow generations. Checked the selected release and the 0.28.0.0 tag.

## Encountered

lookupInstance and lookupStepResult each take one run. listWorkflowInstances cannot return the requested set of journal facts. Direct queries of the private workflow schema violate mori://shinzui/keiro/okf/adrs/concepts/ADR-28.

## Workaround

Batch Shikigami admissions and pending receipts and use the existing read-only workflow API for each distinct candidate. Keep set-based qualification open.
