---
type: Friction Entry
title: "Translated authorization intermittently refuses a fixture process before launch"
description: "Two workspace qualification runs stopped at different process reservations and required reruns of the multi-minute gate."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-26T23:27:13Z"
frictionId: FRIC-159
status: "accepted"
impact: slowdown
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/en"
plan: "docs/plans/156-verify-declared-outcomes-before-completing-agent-runs.md"
workaround: "Rerun in a fresh guest with the same production proof checks. Compare the independent focused qualification."
duplicateOf: "FRIC-143"
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-26T23:27:19Z"
    change: "Recurrence of FRIC-143 in the translated controller. Preserve the verifier and rerun the complete gate."
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-26T23:27:31Z"
    change: "Corrected duplicate triage because this recurrence cost a different plan two runs."
resolution: "A new occurrence under Plan 156 merits a separate entry. As for FRIC-143 the translated controller must satisfy the real verifier. Requalify in a fresh guest until a native controller or upstream change is available."
---
# Translated authorization intermittently refuses a fixture process before launch

## Attempted

bash tests/workspace/run-apple.sh --workspace-gates with the configured x86_64-linux controller in a disposable arm64 guest

## Encountered

The git-denial validation and then the denials probe failed. Each supervisor log reported a single proof_rejected with reason restriction failed. The second reservation was ProcessRefused with no launch or receipt. This matches FRIC-143.

## Workaround

Rerun in a fresh guest with the same production proof checks. Compare the independent focused qualification.
