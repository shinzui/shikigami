---
title: "Run a budgeted investigation and submit an attributed proposal"
type: Improvement Request
description: "Run bounded authorized investigation and submit a replay-safe proposal."
timestamp: "2026-11-26T14:45:23Z"
generated:
  by: codex-cli/gpt-6.2-astra
  at: "2026-11-26T14:45:23Z"
requestId: IR-27
status: proposed
reviews: []
origin: mori://shinzui/shikigami
dependencies:
  - ref: mori://shinzui/shikumi/okf/improvement-requests/concepts/IR-6
    kind: integration
    reason: Verify the upstream contract against the owner scenario.
  - ref: mori://shinzui/keiei/okf/improvement-requests/concepts/IR-1
    kind: integration
    reason: Verify the upstream contract against the owner scenario.
acceptanceCriteria:
  - id: AC-1
    statement: "Duplicate delivery creates one candidate. Exhausting query budget pauses and produces one attention request."
    verification: "Replay duplicate deliveries, denied evidence and an exhausted query budget. Inspect proof, actor, run identity and the single candidate receipt."
links:
  - mori://shinzui/kikan/docs/estuarine-framework
  - mori://shinzui/kikan/masterplans/5-operationalize-the-estuarine-framework-across-kikan-bounded-contexts
  - mori://shinzui/kikan/okf/use-cases/concepts/UC-44
---

# Run a budgeted investigation and submit an attributed proposal

## Context

Shikigami owns runs and outputs. Kizashi owns signal state. The portfolio identified this behavior under `shikigami-scoped-investigation` in mori://shinzui/kikan/masterplans/5-operationalize-the-estuarine-framework-across-kikan-bounded-contexts.

## Requested change

Bind a Kikan declaration to authorized inputs, a pinned program/model and an output adapter for proposals. Deduplicate an output retry, preserve an independent critique and route budget exhaustion or a material review deadline to a single attention thread.

## Acceptance

Replay duplicate deliveries, denied evidence and an exhausted query budget. Inspect proof, actor, run identity and the single candidate receipt.

## Dependencies

mori://shinzui/shikumi/okf/improvement-requests/concepts/IR-6, mori://shinzui/keiei/okf/improvement-requests/concepts/IR-1.

## Non-goals

Use the distribution to compose owner services. The kernel does not own accepted meaning.

The observer and proposal ledger in `mori://shinzui/shikigami/masterplans/20-propose-unrequested-work-from-observed-activity-under-governed-standing-policies` already govern proposals to start work. Reuse its scoped observation and duplicate handling. This request produces a criticized organizational proposal that can end unexplained, without admitting a work objective.
