---
type: Capability
title: "Recoverable Skill execution"
description: "Retain protected model and tool operations, compose bounded harness policies and recover accepted durable work."
capabilityId: CAP-28
provider: mori://shinzui/shikigami
status: shipped
stability: experimental
since: unreleased
packages: ["shikigami-core", "shikigami-agent", "shikigami-workers", "shikigami-server", "shikigami-migrations"]
interface: ["Shikigami.Execution.Start", "Shikigami.Execution.Store", "shikigami admin executions inspect"]
tags: [recoverable-skill-execution]
generated:
  by: process:codex
  at: "2026-12-28T23:15:00Z"
requires: [CAP-1]
evidence:
  - kind: module
    resource: "shikigami-core/src/Shikigami/Execution/Executor.hs"
    proves: "Fenced submit/observe dispatch with retained accepted input and attempt settlement."
  - kind: test
    resource: "shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs"
    proves: "Protected replay, tool discovery, cursor recovery and background summary settlement."
---

# Recoverable Skill execution

## Provides

New leaf Skills and conversation turns freeze instructions, input, model binding, tool catalog and policy before the execution child starts. Accepted operations and actual attempts have separate identities. Safe recovery, output repair, compaction, summaries and human permission requirements compose under operator ceilings.

With [tool discovery and result paging](../user/declared-tools.md#discover-tools-and-read-retained-output),
each request retains its offered menu. Reading a retained page checks the
original grant again and never reruns the command. Optional [background summaries](../operations/durable-execution.md#optional-background-summaries)
let a worker summarize an earlier history prefix during an ordinary turn.
Adoption requires a matching prefix and a request that still fits. A sent
summary counts toward usage even if discarded.

## Adopt

Follow [durable execution policies](../operations/durable-execution.md). Inspect bounded metadata with `shikigami admin executions inspect EXECUTION --json`.

Builds on [CAP-1: Typed agent declarations](typed-agent-declarations.md).

## Evidence

- [Executor.hs](../../shikigami-core/src/Shikigami/Execution/Executor.hs): Fenced submit/observe dispatch with retained accepted input and attempt settlement.
- [ExecutionTranscriptSpec.hs](../../shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs) covers replay, menu and cursor recovery, summary redelivery and late receipts.

## Limits

The no-database behavior command uses an ephemeral recording. Unknown unsafe effects require reconciliation; a retry does not erase the earlier reservation. Protected transcript bodies are excluded from inspection. Repository mutation requires a configured workspace provider. [Adaptive delivery](../user/adaptive-delivery.md) composes continuing workers at the objective level.

This implementation is experimental and unreleased; no released compatibility promise is asserted.
