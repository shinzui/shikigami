---
type: Friction Entry
title: "The conventions check reports seven unrelated findings on the operator candidate"
description: "The whole-tree conventions check required a separate comparison to distinguish changes under Plan 160 from existing findings."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-27T02:40:13Z"
frictionId: FRIC-161
status: "accepted"
impact: nuisance
kind: tooling
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/160-report-model-usage-and-cost-by-run-and-conversation.md"
workaround: "Compared the report to the diff, corrected the new record fields and retained the full nonzero result."
resolution: "The seven pre-existing findings are outside the operator work. Preserve the nonzero result and use the required kernel fitness and compatibility gates for this initiative."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-27T02:41:57Z"
    change: "Confirmed both affected files are unchanged from the start of Plan 160."
---
# The conventions check reports seven unrelated findings on the operator candidate

## Attempted

Run just haskell-conventions as an extra check after formatting the operator reads.

## Encountered

The command still exits 1 for policyDigest and six qualified operators in CampaignRecoverySpec. Neither file changed since the pre-implementation commit 3b20e26e.

```text
Execution/Policy.hs line 186 and CampaignRecoverySpec.hs lines 306, 380, 408, 427, 429 and 458.
```

## Workaround

Compared the report to the diff, corrected the new record fields and retained the full nonzero result.
