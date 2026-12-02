---
type: Friction Entry
title: "just haskell-conventions fails at HEAD on files outside the change"
description: "tools/style/check_haskell.py reports findings (115 output lines) only in untouched files (RemoteMcpWorkflowSpec strict fields, Repository.Evidence, generated WorkerSession modules), so the check cannot gate a new change."
generated:
  by: "claude-code/claude-opus-5-5"
  at: "2026-12-02T00:49:44Z"
frictionId: FRIC-135
status: "promoted"
impact: slowdown
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
affectedVersion: "unreleased"
plan: "docs/plans/119-enroll-machines-and-hold-outbound-daemon-sessions-with-revocable-identities.md"
workaround: "filtered the findings to the changed files (none) and treated the check as passing for this change"
promotedTo: "mori://shinzui/shikigami/okf/improvement-requests/concepts/IR-28"
amended:
  - by: "claude-code/claude-opus-5-5"
    at: "2026-12-02T03:47:00Z"
    change: "Recurred under plans 119 and 120; promoted to IR-28 so the gate passes at HEAD"
---
# just haskell-conventions fails at HEAD on files outside the change

## Attempted

just haskell-conventions as a Milestone 1 acceptance check of plan 119

## Encountered

exit 1 with findings only in files last changed by b3cb6342 and earlier, none in the machine pack or KernelBoundarySpec

```text
shikigami-core/test-postgres/Shikigami/RemoteMcpWorkflowSpec.hs:168: strict-field: make observations strict (9 such); shikigami-core/src/Shikigami/Repository/Evidence/Store.hs (4); generated WorkerSessionLookup/WorkerSessionLifecycle modules (1 each)
```

## Workaround

filtered the findings to the changed files (none) and treated the check as passing for this change
