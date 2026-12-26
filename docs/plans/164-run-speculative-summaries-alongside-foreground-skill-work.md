---
id: 164
slug: run-speculative-summaries-alongside-foreground-skill-work
title: "Run speculative summaries alongside foreground Skill work"
kind: exec-plan
created_at: 2026-12-26T21:25:22Z
intention: "intention_01mat3wvsdemrv34pz9wtcc4t3"
master_plan: "docs/masterplans/28-compact-durable-skill-context-in-the-background.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T21:25:22Z
---

# Run speculative summaries alongside foreground Skill work

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

An opted-in durable Skill can finish useful work while a model summarizes older history. If the next
turn needs less context, the driver uses a ready, verified result without a second summary call.
Operators can distinguish useful work, wasted work and outstanding charges.


## Progress

- [ ] M1. An eligible worker run accepts one candidate without occupying the foreground slot.
- [ ] M2. A real worker settles a tool-free summary while ordinary work can complete independently.
- [ ] M3. The next turn adopts once or reaches a bounded safe outcome after failure and restart.


## Surprises & Discoveries


## Decision Log

2026-12-26. Add one protected candidate per execution with its own attempt identity. Foreground commits
advance the only ordinary cursor. Candidate settlement records evidence even if the run has moved on.
Default the feature off because even unused calls can cost money.


## Outcomes & Retrospective


## Context and Orientation

Complete [Plan 163](../plans/163-bind-reusable-summaries-to-a-verified-prefix-of-skill-history.md)
before starting. Its frontier is the first group retained verbatim and its verifier proves whether a
later history still contains the summarized prefix. In `shikigami-core/src/Shikigami/Execution/Store.hs`
an ordinary operation requires an active execution with no active operation. Its id derives from the
cursor. Settlement clears that slot and advances the continuation. Two ordinary operations at this
position cannot overlap safely.

[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) and
[ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md) require protected,
accepted and accounted model work.
[ADR 54](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md) fences dispatch and
wakes by generation. [ADR 55](../adr/0055-execution-drivers-rotate-around-accepted-work.md) allows a
driver to rotate while work is outstanding.
[ADR 59](../adr/0059-harness-policy-is-frozen-at-admission-and-shared-with-ephemeral-execution.md)
freezes policy at admission.
[ADR 51](../adr/0051-resource-roots-own-conservative-reservations-and-actual-attempts.md),
[ADR 52](../adr/0052-assignments-pin-whole-run-selection-and-account-every-provider-attempt.md) and
[ADR 60](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md) separate
reservations, actual calls and unresolved outcomes.
[ADR 109](../adr/0109-runtime-capacity-admission-shares-accepted-attempt-fences.md) imposes fair global
capacity and [ADR 132](../adr/0132-a-stopped-process-instance-releases-its-runtime-permits.md)
distinguishes stop acknowledgement from usage settlement. Read
[execution resources](../operations/execution-resources.md) before changing those transactions.


Expose the held-provider fixture to
[Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) and
[Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md). When available, assert
that only a recorded foreground wait for the matching generation produces a blocking edge. A pending
candidate alone has none. Check that the summary attempt carries its purpose and execution identity. A
discarded dispatch counts once, a withdrawn unsent candidate counts zero and adoption adds no call. A
late receipt may improve usage coverage without changing terminal status.

## Plan of Work

### M1. An eligible worker run accepts one candidate without occupying the foreground slot.

Define a disabled default and an opt-in policy with a checked lead margin, minimum newly coverable
history and bounded wait. Freeze it in `shikigami-core/src/Shikigami/Execution/Start.hs` alongside the
budget in `shikigami-core/src/Shikigami/Execution/Transcript.hs`. In
`shikigami-core/src/Shikigami/Execution/Driver.hs` evaluate at a stable pre-dispatch boundary after
choosing the foreground input and reserving its needs. Trigger while the full request still fits but
remaining headroom falls below the margin in a pinned unit. Respect independent byte and model limits,
output reserve and menu cost. Use
[Plan 163](../plans/163-bind-reusable-summaries-to-a-verified-prefix-of-skill-history.md) to find a
productive prefix. Require a newer frontier before trying again after rejection or waste. Never launch
from replay, a repair, an ephemeral loop, `shikigami-core/src/Shikigami/Execution/Foreground.hs` or a
binding with shared session state.

In `shikigami-core/src/Shikigami/Execution/Store.hs` add a separate durable candidate record and
protected payload. Use an identity distinct from `operationIdFor`, scoped to execution, source proof and
attempt generation. Under the current cursor and source fence, atomically accept the work, reserve the
model turn and root budget, retain its capacity ticket and publish the opaque job reference. Keep this
optional admission independent so a losing or unavailable candidate cannot roll back foreground work.
Recheck the foreground state if it committed in between. Enforce a single unresolved candidate across
replicas and prevent reissue for the same frontier. Add an additive migration under
`shikigami-migrations` with old rows representing no candidate.

Use `shikigami-core/src/Shikigami/Execution/ResourcesStore.hs`,
`shikigami-core/src/Shikigami/Execution/SelectionStore.hs` and
`shikigami-core/src/Shikigami/Execution/Capacity.hs` to require spare room after reserving foreground
continuation and repair allowances. Skip at capacity one. Recheck spare capacity under the global lock
at claim, preserve ready-root fairness, and prevent a waiting speculative ticket from blocking ordinary
work. Expire optional undispatched work safely if headroom disappears. Test two racing producers, a
waiting ordinary ticket, disabled policy and insufficient budget in
`shikigami-core/test-postgres/Shikigami/ExecutionResourcesSpec.hs`. Assert one or zero candidates as
appropriate and unchanged ordinary cursor, input and continuation.

### M2. A real worker settles a tool-free summary while ordinary work can complete independently.

Extend `shikigami-core/src/Shikigami/Execution/Attempt.hs` and
`shikigami-core/src/Shikigami/Agent/RunJob.hs` with a versioned opaque reference routed through
`ExecutionOperationRoute`. Preserve old job decoding. Update
`shikigami-workers/src/Shikigami/Agent/RunJob/Worker.hs` and
`shikigami-core/src/Shikigami/Execution/Executor.hs` to load trusted input by reference. Use the same
claim, generation, permission, selection, dispatch, lease, validation and receipt rules as the blocking
model path. Authorize only the accepted tool-free summary with its pinned model. Do no external I/O
under database locks. Before dispatch recheck cancellation, candidate generation and execution
eligibility.

Settle by candidate identity and exact owner, without depending on an unchanged ordinary cursor. Commit
protected result or refusal, actual attempt accounting and capacity settlement together. A ready result
alone cannot advance the execution, replace an input, cancel a wait or wake an unrelated generation.
Reclaim only provably stopped permits. Keep unknown usage held. Support delivery repair and
reconciliation even after the foreground run terminates. Retain sufficient protected data and root
identity until settlement. Terminal cleanup invalidates adoption and withdraws undispatched work under
its fence.

In `shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs` hold the summary provider
at a barrier. Drive an ordinary tool exchange to a committed receipt before releasing the barrier.
Inspect the actual request, operation cursor and ledger from another connection. Repeat with summary
first, duplicate delivery and a stopped worker. Cover queue decoding and routing through the worker
suite. No timing sleeps can substitute for the observed overlap.

### M3. The next turn adopts once or reaches a bounded safe outcome after failure and restart.

At the next model boundary use current history and
[Plan 163](../plans/163-bind-reusable-summaries-to-a-verified-prefix-of-skill-history.md) in the
foreground admission transaction. Continue unmodified while it fits. When compaction is needed, consume
a valid ready result with the accepted input, preserving the entire suffix. Mark stale results unusable.
Respect repair boundaries. A hard limit with matching work in flight joins that work through a durable
wait with an absolute deadline and generation-specific notification in
`shikigami-core/src/Shikigami/Execution/Timer.hs` and the driver. Register and recheck atomically to
handle completion just before waiting. Repeat the readiness check on timeout or rotation. The wait holds
no executor slot.

When no eligible result exists, use normal blocking selection only if an independent safe call fits the
remaining allowance and no matching dispatch is outstanding or uncertain. A definitive refusal can
follow normal retry policy. At the deadline fence any undispatched attempt. Return a bounded pending
reconciliation or explicit refusal for an unresolved dispatch. Never send an over-limit request or
charge twice for the same delivery. Accept late receipts for accounting alone when authority to adopt
has expired.

Extend `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` with restart before dispatch,
during overlap, after readiness and after adoption. Exercise cancellation, changed history, rotation,
malformed result, terminal cleanup, deadline and late settlement. Publish bounded reason codes, counts
of starts, skips, hits, waits and discards, and attributable attempt usage through
`shikigami-core/src/Shikigami/Execution/Observation.hs`. Keep text and digests private. Document
controls and recovery in [durable execution](../operations/durable-execution.md) and capture the
settlement and cursor boundaries in an ADR.


## Concrete Steps

From the repository root, initialize the schema if empty and enter the development shell. Run the
relevant suite after each milestone and all suites below for acceptance. Register new test modules in
their suite’s Cabal stanza and Main module. The PostgreSQL suite uses `withShikigamiMigratedSuite` in
`shikigami-migrations/test-support/Shikigami/Migrations/TestSupport.hs` for an isolated database per
example. Use the test fixture and disposable inputs throughout.

```bash
git submodule update --init
nix develop
cabal test shikigami-core-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-workers-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Run the core and database suites for M1 and add the workers suite from M2. Expect `PASS` for all three
suites and successful gates. Record the event order of the held-call fixture and before/after accounting
in this plan. Follow [workflow versioning](../workflow-versioning.md) for changes under Agent or Flow.
Declare a permanent patch in `domain/shikigami` for changed step shapes, retain the old branch and test
a suspended pre-change journal alongside a fresh run. Preserve absent-field encoding and old result
readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.


## Validation and Acceptance

Compare the same scripted history with the option off, with one slot, and with two available slots and
budget for both calls. The first two use only blocking compaction. In the third observe summary
dispatch, foreground receipt, summary readiness, restart, then one accepted smaller input retaining that
receipt. Count one paid summary and zero additional summary calls on the critical path. Compare the
resulting messages with synchronous selection at the same frontier. A separate test with the provider
still blocked at the hard limit must reach the documented deadline outcome. A discarded paid result
still counts once and an uncertain call keeps its hold. Verify no ready tickets, leaked permits or
orphaned waits after definitive settlement.


## Idempotence and Recovery

Use disposable migrated databases. Rerun interrupted fixtures from their recorded barriers and retry
only the same accepted reference. To disable rollout, stop new opt-ins, keep compatible workers draining
accepted references and reconcile ambiguous outcomes through the existing owner path. Never release a
hold because a lease elapsed, delete a candidate to force another call or remove readers while journals
or jobs still depend on them.


## Interfaces and Dependencies

EP-2 depends on all of
[Plan 163](../plans/163-bind-reusable-summaries-to-a-verified-prefix-of-skill-history.md). Its protected
proof and verifier are the only adoption path. Own the new candidate state, opaque job variant and
bounded policy in Shikigami. Use the installed model adapter and durable queue. Check supported provider
capabilities in `shikigami-core/src/Shikigami/Execution/SelectionRuntime.hs` and skip unsupported
bindings. Publish declaration changes through
[schema publication](../architecture/schema-publication.md) when applicable. Coordinate attempt totals
with [Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) without depending
on its renderer.
