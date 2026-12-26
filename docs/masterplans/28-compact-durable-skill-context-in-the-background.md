---
id: 28
slug: compact-durable-skill-context-in-the-background
title: "Compact durable Skill context in the background"
kind: master-plan
created_at: 2026-12-26T21:25:22Z
intention: "intention_01mat3wvsdemrv34pz9wtcc4t3"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T21:25:22Z
---

# Compact durable Skill context in the background

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

A long-running Skill can prepare a summary of older history while its foreground work continues. When
space is needed the next model turn can use the finished summary immediately, keeping newer messages
intact. Operators can see whether the work saved a wait, was skipped or was discarded, and what it
consumed.

Start with explicit opt-in on newly admitted durable Skills served by workers with spare capacity and a
stateless model binding. Keep synchronous compaction for ordinary runs, old snapshots, ephemeral
execution, session-bound providers and installations with one slot. Conversation compaction, editing
history, summarizing repair feedback and changing model selection are outside this initiative.


## Decomposition Strategy

The reusable part of a summary needs a correctness proof before paying for concurrent work. EP-1
exercises that proof through real blocking compaction. EP-2 adds a durable producer and consumes exactly
the same proof. Simply ignoring a changed input digest could lose new tool results. Using the foreground
operation slot for both calls could advance the driver twice.

The early trigger and retained boundary in `mori://earendil-works/pi` at `8af3093bee` motivate the
feature. [ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md) makes a
summary an accepted model operation.
[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) binds replay
data to lifecycle changes and
[ADR 59](../adr/0059-harness-policy-is-frozen-at-admission-and-shared-with-ephemeral-execution.md)
freezes policy at admission.
[ADR 54](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md) and
[ADR 55](../adr/0055-execution-drivers-rotate-around-accepted-work.md) protect attempt ownership and
driver rotation.
[ADR 51](../adr/0051-resource-roots-own-conservative-reservations-and-actual-attempts.md),
[ADR 52](../adr/0052-assignments-pin-whole-run-selection-and-account-every-provider-attempt.md),
[ADR 60](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md) and
[ADR 109](../adr/0109-runtime-capacity-admission-shares-accepted-attempt-fences.md) require accounted,
fenced calls under shared capacity even when the answer becomes useless.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Bind reusable summaries to a verified prefix of Skill history | [docs/plans/163-bind-reusable-summaries-to-a-verified-prefix-of-skill-history.md](../plans/163-bind-reusable-summaries-to-a-verified-prefix-of-skill-history.md) | None | None | Not Started |
| 2 | Run speculative summaries alongside foreground Skill work | [docs/plans/164-run-speculative-summaries-alongside-foreground-skill-work.md](../plans/164-run-speculative-summaries-alongside-foreground-skill-work.md) | EP-1 | None | Not Started |


## Dependency Graph

EP-1 has an external prerequisite. Wait for
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) through M3 to
establish complete coverage, repair handling and frozen size limits. Then finish EP-1 before starting
EP-2. Its accepted prefix format and restart proof are the contract for concurrent production. No
changes in [Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) or
[Plan 161](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md) are
prerequisites. Run their repair and menu fixtures when available. The live graph work has no dependency
on this initiative.


## Integration Points

EP-1 owns the protected prefix descriptor, history partition, policy version and adoption check in
`shikigami-core/src/Shikigami/Execution/Policy.hs`,
`shikigami-core/src/Shikigami/Execution/Transcript.hs` and
`shikigami-core/src/Shikigami/Execution/Store.hs`. Its integration tests must round-trip a real summary
through PostgreSQL and apply it to a longer history with an intact tool exchange. EP-2 plugs a separate
producer into that exact consumer. Only the foreground admission transaction may record adoption.

EP-2 owns side work, recovery, eligibility and settlement in the execution store, worker and capacity
paths. Reuse the resource root and provider attempt ledger. Verify that
[Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) includes these calls
once when its usage reader is available. Extend the restart scenarios from
[Plan 158](../plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md) when available.
Neither reporting nor the campaign suite gates the core race tests.

EP-1 records the accepted extension to
[ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md) and its migration
boundary in an ADR. EP-2 records the distinction between settling a paid attempt and consuming a
summary, how it survives rotation, and why the ordinary cursor still has one owner. Resolve changes to
[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) or
[ADR 109](../adr/0109-runtime-capacity-admission-shares-accepted-attempt-fences.md) before enabling the
new path.


## Progress

Both children are planned. EP-1 awaits the coverage and sizing work. Final acceptance requires a blocked
summary concurrent with observable foreground progress, restart and single adoption without another
blocking call, plus a one-slot control with identical synchronous behavior.


## Surprises & Discoveries


## Decision Log

2026-12-26. Separate prefix correctness from concurrency so the same selection can be proven through the
existing synchronous path. Make speculative spending explicit because a run may finish without consuming
the result.


## Outcomes & Retrospective
