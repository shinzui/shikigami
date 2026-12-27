---
type: Friction Entry
title: "Local workflow instance fields differ from the released cohort"
description: "The registered Keiro checkout exposed a workflow field absent from the project cohort, requiring a lookup at the release tag."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-27T18:39:18Z"
frictionId: FRIC-164
status: "accepted"
impact: detour
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/keiro/packages/keiro"
affectedVersion: "0.26.0.0"
plan: "docs/plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md"
workaround: "Inspect the selected tag and verify the journaled identity, first admission, creation time and generation through the released owner API."
resolution: "Use the exact released tag to inspect workflow fields when the registered checkout is ahead."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-27T18:53:30Z"
    change: "Recorded the release-specific lookup for the pinned workflow owner API."
---
# Local workflow instance fields differ from the released cohort

## Attempted

Compile the owner resolver using the registered WorkflowInstanceRow definition.

## Encountered

The local checkout has streamShare. The selected 0.26.0.0 release does not.

```text
GHC-39999 No instance for HasField streamShare WorkflowInstanceRow
```

## Workaround

Inspect the selected tag and verify the journaled identity, first admission, creation time and generation through the released owner API.
