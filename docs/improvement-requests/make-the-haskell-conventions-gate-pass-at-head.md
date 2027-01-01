---
title: "Make the Haskell conventions gate pass at HEAD"
type: Improvement Request
description: "just haskell-conventions fails on files no current change touches, so plans cannot use it as an acceptance check."
timestamp: "2026-12-14T17:57:03Z"
generated:
  by: claude-code/claude-opus-5-5
  at: "2026-12-01T20:10:00Z"
requestId: IR-28
status: completed
completedAt: "2026-12-14T17:57:03Z"
resolution: "Plan 145 restored the whole-repository gate and verified that a new lazy field still fails with its file and line."
targetPlan: mori://shinzui/shikigami/plans/145-restore-v1-flow-pack-compatibility-and-the-release-checks
reviews: []
origin: mori://shinzui/shikigami
acceptanceCriteria:
  - id: AC-1
    statement: "just haskell-conventions exits 0 on a clean checkout of master."
    verification: "Run just haskell-conventions on a clean checkout and observe exit status 0 with no findings."
  - id: AC-2
    statement: "A change that violates a convention still fails the gate and names the changed file."
    verification: "Add a lazy record field to a module and observe a strict-field finding naming that file."
links:
  - mori://shinzui/shikigami/okf/friction-log/concepts/FRIC-135
  - mori://shinzui/shikigami/masterplans/21-execute-governed-work-through-enrolled-machine-daemons
---
# Make the Haskell conventions gate pass at HEAD

## Status

[Plan 145](../plans/145-restore-v1-flow-pack-compatibility-and-the-release-checks.md)
resolved the hand-written findings and taught the checker the Keiro 0.26 banner.
Generated files remain unchanged.

Audit note (2027-01-01): the gate fails again at `046a40c0`, with 47 findings in 12 files.
They are convention findings in hand-written modules, and the files reported at submission
are not among them. This is a later regression, so the 2026-12-14 completion stands.
[FRIC-161](../friction-log/161-the-conventions-check-reports-seven-unrelated-findings-on-the-operator-candidate.md)
accepted the first seven findings on 2026-12-27. No open request tracks the rest.

## Context at submission

`just haskell-conventions` runs `tools/style/check_haskell.py` over the whole
repository. On master it reports about 115 lines of findings, all in files that the
current work does not touch:

- strict-field and local-label-orphan findings in
  `shikigami-core/test-postgres/Shikigami/RemoteMcpWorkflowSpec.hs`;
- findings in `shikigami-core/src/Shikigami/Repository/Evidence/Store.hs`;
- generated-firewall findings in the generated `WorkerSessionLookup` and
  `WorkerSessionLifecycle` modules, which lack the exact owner banner.

Plans list the gate as an acceptance check. Plans 119 and 120 of
`mori://shinzui/shikigami/masterplans/21-execute-governed-work-through-enrolled-machine-daemons`
each had to filter its output to the changed files by hand (FRIC-135).

## Requested change

Fix the existing findings, or regenerate the generated modules with their banners,
so that the gate passes on master. Then a failing gate means the change being checked
broke a convention.

## Acceptance

`just haskell-conventions` exits 0 on a clean master. Adding a lazy record field to a
module still fails the gate and names that file.

## Non-goals

Do not weaken a convention, and do not limit the check to changed files: a gate scoped
to a diff would let these findings stay forever.
