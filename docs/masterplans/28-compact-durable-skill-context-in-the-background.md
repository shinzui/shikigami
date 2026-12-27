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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T05:18:37Z
      verdict: "changes-requested"
      note: "Plan 157 M3 has passed. Reconcile shared codec, menu, replay and reporting ownership with the completed plans."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T05:23:33Z
      mode: "update"
      note: "Mark Plan 157 M3 accepted and identify owners and controls for prefix replay, worker handoff and operator reads."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T05:25:16Z
      mode: "implement"
      note: "Implement and qualify protected prefix selection and replay."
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

The early trigger and retained boundary in `mori://earendil-works/pi` at `8af3093bee` motivated
this work. A prefix covers the oldest consecutive replaceable groups while preserving the initial
request. The frontier is the first group left verbatim. Adoption means committing the verified
summary and the entire remaining history in a new foreground input. Settlement records the result
and cost of an attempt. These can happen at different times, as described in
[ADR 151](../adr/0151-summary-settlement-and-context-adoption-are-separate-decisions.md).

[ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md) makes a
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
[ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md) keeps repair decisions in
the store. [ADR 150](../adr/0150-model-facing-tool-views-carry-no-authority.md) governs the selected
menu and page notices. [ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md)
governs wait and usage reporting.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Bind reusable summaries to a verified prefix of Skill history | [docs/plans/163-bind-reusable-summaries-to-a-verified-prefix-of-skill-history.md](../plans/163-bind-reusable-summaries-to-a-verified-prefix-of-skill-history.md) | [Plan 157 M3](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) (accepted) | None | Complete |
| 2 | Run speculative summaries alongside foreground Skill work | [docs/plans/164-run-speculative-summaries-alongside-foreground-skill-work.md](../plans/164-run-speculative-summaries-alongside-foreground-skill-work.md) | EP-1 | None | Complete |


## Dependency Graph

[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) M3 is complete.
The protected coverage, repair continuation and pinned limits are in the tree.
EP-2 requires all of EP-1, including the stored-result check against a longer history in M3.
The live graph work can proceed independently.


## Integration Points

EP-1 owns the operator opt-in in `shikigami-core/src/Shikigami/App/Config.hs` and its frozen
representation in `Execution/Policy/Types.hs`, `Execution/Start.hs` and `Execution/Transcript.hs`
under `shikigami-core/src/Shikigami/`. EP-1 passes run eligibility through `Agent/Workflow.hs`.
EP-2 adds optional trigger and wait settings and extends that module's worker entry point.
With background work disabled, prefix mode supplies the synchronous control for EP-2.

In `shikigami-core/src/Shikigami/Execution/`, EP-1 extends the codec and selector in `Policy.hs`,
the replay reader and admission check in `Store.hs`, the driver proposal in `Driver.hs` and dispatch
checks in `Executor.hs`. EP-2 supplies a settled candidate to that verifier and records consumption
in the foreground acceptance transaction. A candidate never occupies an ordinary transcript position.
Test the common path first in
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs`. EP-1 proves the protected
round trip, including [repair](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md),
[menu selection](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md)
and [page continuity](../plans/162-read-bounded-tool-results-without-repeating-the-operation.md).
EP-2 extends that fixture with a real competing producer and a restart.

EP-2 owns candidate admission, queue delivery, capacity, settlement, waits and recovery. Verify the
existing [explanation](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) and
[usage](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) readers against the
held provider. Reuse the restart checks from
[Plan 158](../plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md) for committed
effects and cleanup. The standalone campaign is a regression control. The worker fixture must
demonstrate overlap itself.

EP-1 documents synchronous activation and compatibility in
[durable execution](../operations/durable-execution.md). EP-2 extends it with rollout, wait and
settlement behavior. [ADR 151](../adr/0151-summary-settlement-and-context-adoption-are-separate-decisions.md)
records the evidence for both contracts and the extensions to ADRs 53, 56 and 109.


## Progress

Complete on 2026-12-27. Both child plans passed. A migrated worker run
committed a tool receipt while a summary was held, then reopened and
adopted the result once. With one execution slot the same script used
blocking compaction. All compatibility gates passed.


## Surprises & Discoveries

A settled ordinary turn supplies the next replay base. Its predecessor and full digest can change on
a valid append. A new page notice can also replace the old one. EP-1 must prove continuity of
the underlying groups before EP-2 can safely reuse a result.


A provider authority check can happen more than once for one actual call.
Only the final dispatch fence may spend the accepted attempt. At the other
end of the call, the current wake may belong to a new dependency. The
journal writer must check which operation owns that wait.

## Decision Log

2026-12-26. Separate prefix correctness from concurrency so the same selection can be proven through the
existing synchronous path. Make speculative spending explicit because a run may finish without consuming
the result.

2026-12-27. Keep the two-child order. A blocking producer can exercise the verifier independently.
Only a worker can demonstrate that a paid result remains accounted when foreground admission loses
a race or the run ends.


2026-12-27. Keep background spending disabled by default. Use the same
protected prefix verifier for blocking and concurrent production, with
a separate worker ticket and a single foreground adoption transaction.

## Outcomes & Retrospective

The verified result preserved the same messages as synchronous compaction
at the same frontier. The worker needed no additional summary on the
critical path. The campaign regression matrix passed on rerun. A paid
summary may still be discarded or remain unresolved after cancellation.
Run usage tracks that call independently of adoption.

Deploy migration 0061 and compatible readers and workers before enabling
the [operator settings](../operations/durable-execution.md#optional-background-summaries).
The repository defaults remain unchanged. No initiative-level friction
remained open.

Revision (2026-12-27). Cleared the stale prerequisite and assigned the integration checks against
the completed execution, operator and tool changes in MasterPlans 25–27.
