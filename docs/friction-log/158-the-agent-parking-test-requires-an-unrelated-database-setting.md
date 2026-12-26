---
type: Friction Entry
title: "The agent parking test requires an unrelated database setting"
description: "CLI configuration failed before the parking test could observe the expected refusal."
generated:
  by: "codex-cli/gpt-6.3-astra"
  at: "2026-12-26T22:32:32Z"
frictionId: FRIC-158
status: "resolved"
impact: detour
kind: environment
origin: "mori://shinzui/shikigami"
affects: "mori://shinzui/shikigami"
plan: "docs/plans/156-verify-declared-outcomes-before-completing-agent-runs.md"
workaround: "Set PG_CONNECTION_STRING=postgresql://localhost:1/shikigami_unused only for this suite. All 121 cases passed."
resolution: "ParkingSpec supplies its own unused connection setting. All 121 agent tests pass without a shell override."
amended:
  - by: "codex-cli/gpt-6.3-astra"
    at: "2026-12-26T22:33:49Z"
    change: "Make the CLI refusal test independent of ambient database configuration."
---
# The agent parking test requires an unrelated database setting

## Attempted

cabal test shikigami-agent-test --test-show-details=direct --test-options=--num-threads=1

## Encountered

The CLI subprocess exited with code 4 before validating --wait. Running the built executable directly confirmed the missing database.connection_string diagnostic.

```text
Expected ExitFailure 1, got ExitFailure 4 in ParkingSpec.hs.
```

## Workaround

Set PG_CONNECTION_STRING=postgresql://localhost:1/shikigami_unused only for this suite. All 121 cases passed.
