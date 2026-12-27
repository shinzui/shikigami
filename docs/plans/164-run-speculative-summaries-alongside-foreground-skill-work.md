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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T05:18:37Z
      verdict: "changes-requested"
      note: "Separate foreground submission from optional admission and specify capacity priority, wait recovery and candidate attribution in existing readers."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T05:23:33Z
      mode: "update"
      note: "Define post-submission admission, separate candidate fences, bounded recovery, usage joins and migration checks."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T05:43:20Z
      mode: "implement"
      note: "Implement optional summary admission, worker settlement and foreground adoption."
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

- [x] M1. An eligible worker run accepts one candidate without occupying the foreground slot.
- [x] M2. A real worker settles a tool-free summary while ordinary work can complete independently.
- [x] M3. The next turn adopts once or reaches a bounded safe outcome after failure and restart.


2026-12-27. Migration 0061 passed schema isolation and both migration suites
after regenerating the expected schema. The two-replica capacity case passed.
The migrated execution fixture observed one winner from concurrent proposals.
A deliberately failing SQL enqueue rolled back the payload, usage, revision and
ticket. The original reference still executed. The local driver launched no
candidate. The disabled and one-slot worker controls used blocking compaction.

2026-12-27. All 14 focused PostgreSQL cases passed. Provider barriers showed
both calls in flight, a foreground receipt and a committed tool operation
before summary release. The summary had no tools. The opposite settlement
order also passed. Duplicate and wrong-owner deliveries caused no extra
send. The stopped-worker case retained the unknown charge across success,
blocked root release, then reconciled the original receipt after termination.
The capacity reduction produced one refusal and zero summary sends.
Assignment concurrency, root capacity and repair headroom each have separate
controls. A worker integration case read both jobs from the generated PGMQ
queue, dispatched them through the agent worker entry points, rejected a
different identity and redelivered the same candidate without resampling.

The M3 cases compare the protected messages with blocking selection at the
same frontier. Two proposers produced one consumption. The usage reader saw
two sent calls before adoption, the same report after adoption and three
sends after the final answer. Only one was a summary. A held call exposed
the matching wait in the run explanation. Wake replacement preserved the
deadline. A real timer stopped an unresolved foreground request and its
stale redelivery did nothing. Cancellation cleared the wait. Replaying
an old foreground delivery left the summary wake pending. The discovery
fixture prepared the summary before search and consumed it after a page
read, with the advanced cursor and the current menu.

## Surprises & Discoveries

The driver accepts a foreground operation and submits its attempt in different generations.
Only submission reserves a selection call. The local foreground runner also invokes the same
workflow. Entering the driver alone proves neither spare budget nor worker availability.

The usage query falls back to `ModelTurn` for a selection call without a transcript operation.
A candidate needs an explicit purpose mapping or a discarded summary looks like an answer.


The prepared provider adapter checks authority twice. Crossing the one-use
dispatch fence on the first check caused the second check to refuse the
request. The adapter now invokes a separate fence after the final receipt,
authority, root and cutoff checks.

The ordinary receipt publisher follows the execution's latest wake. During
a summary join, redelivery of an earlier operation could therefore signal a
different dependency. Publication now checks the wait owner under the
execution lock in the same transaction as the journal append.

## Decision Log

2026-12-26. Add one protected candidate per execution with its own attempt identity. Foreground commits
advance the only ordinary cursor. Candidate settlement records evidence even if the run has moved on.
Default the feature off because even unused calls can cost money.


2026-12-27. Deploy the storage, policy, capacity and adapter support before
turning on the worker route. The producer, settlement, recovery and adoption
paths ship together. Use the existing migrated transcript fixture for the
barriers so the worker calls, usage reader, wait explanation and replay reader
all see one execution. The worker suite owns routing and cross-replica capacity.

2026-12-27. A claimed but undispatched attempt retains the two-minute
delivery deadline even when its executor lease is longer. After dispatch,
recovery observes the dispatch lease. Superseded claims can still settle,
but cannot create waits for an unrelated context.

## Outcomes & Retrospective

Completed 2026-12-27. The two-slot script sent one foreground call,
one tool-free summary and one final answer. Its accepted transcript held
two ordinary model operations and a tool operation. The disabled and
single-slot controls also sent three calls, with a blocking summary
between the tool and answer. The improvement is the removal of that
blocking call when the prepared result fits. There is no guaranteed
latency or cost reduction. All provider tests used controlled adapters.

Migration schema isolation and both migration suites passed. The
qualification runs passed 988 core tests, 314 worker tests and 640
PostgreSQL tests. A separate run with the full campaign matrix enabled
passed 807 tests before the final wake guard and extra paging case.
One coding-effect restart had failed on the first serial campaign pass.
It passed in isolation and in the full rerun. The final guard also passed
the 14 serial summary cases and 27 worker routing, inspection and
capacity checks. A direct core rerun stalled in the CLI idle-session
fixture. Running the complete suite through Cabal passed.

On the committed implementation, kernel fitness, the workflow gate
and all 24 enforcing API surfaces passed without baseline changes.
The declared observation await still carries the V1 three-identity
reference. The existing advance step records the new wait action.
No durable step name, order or await payload changed in either workflow.
No workflow patch is needed. The friction review found no open entries.


## Context and Orientation

Complete [Plan 163](../plans/163-bind-reusable-summaries-to-a-verified-prefix-of-skill-history.md)
before starting. Its planner returns a protected description of the oldest complete groups,
including the first retained group (the frontier). Its verifier checks the chain of accepted
inputs, the unchanged groups and the current request budget. Use it with a settled candidate
in place of the blocking result. In `shikigami-core/src/Shikigami/Execution/Store.hs` an ordinary
operation owns the execution's active slot and its id derives from the cursor. A candidate is
separate accepted summary work with its own identity and protected payload. A claim authorizes
one worker generation to execute that work. Settlement records what happened. Adoption consumes
its result in a later ordinary input under
[ADR 151](../adr/0151-summary-settlement-and-context-adoption-are-separate-decisions.md).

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

[ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md) reserves repair and
completion decisions for the execution owner. [ADR 150](../adr/0150-model-facing-tool-views-carry-no-authority.md)
keeps the selected menu and latest page notices separate from generated text.
[ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) requires positive
evidence for waits and usage. The readers from
[Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) and
[Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) are available.
Test them through the same persisted execution as the worker.


## Plan of Work

### M1. An eligible worker run accepts one candidate without occupying the foreground slot.

Extend `harnessSetting` in `shikigami-core/src/Shikigami/App/Config.hs` with optional
`backgroundSummary` settings. Require Plan 163's prefix switch and a summary output limit.
Check positive lead bytes, minimum net bytes saved and wait seconds. Bound byte settings by
the context ceiling and cap the wait at any earlier assignment or root cutoff. Freeze the
narrowed policy in
`shikigami-core/src/Shikigami/Execution/Policy/Types.hs`,
`shikigami-core/src/Shikigami/Execution/Start.hs` and
`shikigami-core/src/Shikigami/Execution/Transcript.hs`. Absence disables speculation.
Require explicit worker support in the execution runtime. Disable new launches in
`shikigami-core/src/Shikigami/Execution/Foreground.hs`, conversation admissions, ephemeral
execution and replay. Verify a stateless binding through `resolvePinnedEnv` in
`shikigami-core/src/Shikigami/Execution/SelectionRuntime.hs`. Skip CLI sessions and bindings
whose concurrent use is unknown. Recheck support at dispatch.

In `shikigami-core/src/Shikigami/Execution/Driver.hs` use the successful fresh `submit` of an
ordinary `ModelTurn` as the trigger. The earlier `admitModel` only accepts an operation.
After `submitExecutionAttemptWith` commits, try a separate short transaction. Require the
same live foreground operation, attempt and accepted input with full coverage and no omissions,
repair or compaction. Skip if it has already advanced. Compute remaining bytes under the
smaller of the context and pinned model allowances after the actual menu, framing and response
reserve. Trigger below the lead margin only if the shared planner finds the required saving.
An optional refusal or failed enqueue must leave the original observation and delivery intact.
A crash between transactions simply misses this opportunity.

Add candidate storage under `shikigami-migrations/sql-migrations/`. In `Store.hs`, give the
logical summary a distinct `OperationId` derived from execution and source proof. Keep that id
stable across delivery and recovery. Allocate a separate `AttemptId` for each actual attempt and
fence claims by owner and generation. Keep candidates out of `execution_transcript_operations`,
which has a unique execution and position pair. Under the execution lock enforce one outstanding
candidate including ready and uncertain work. Retain a record of the last attempted frontier
so duplicates and discarded results cannot launch another call for the same coverage. Require
a strictly later frontier for new work.

Define a versioned, opaque candidate reference beside `JobReference` in
`shikigami-core/src/Shikigami/Execution/Attempt.hs`. Carry only execution, operation and attempt
identities and a distinct version tag. Keep the producer inactive outside fixtures until the worker
and recovery paths are ready. Check global capacity before spending. At capacity one skip admission
entirely, even if the single slot is idle.

Atomically persist the protected request, debit one model turn, reserve the prepared call with
`reserveSelectionCallTx` in `shikigami-core/src/Shikigami/Execution/SelectionStore.hs`, register
the capacity ticket and enqueue the opaque reference. That reservation already calls
`shikigami-core/src/Shikigami/Execution/ResourcesStore.hs` for a bound root. Never reserve it
twice. Lock the root first when present and advance the execution revision for the turn debit.
If the foreground claim wins the revision race, skip optional admission. If it loses, reload and
retry its existing reference. Leave the cursor, active operation,
input, continuation and repair count unchanged. Allow for at least the next answer and remaining
repair allowance under model turns, assignment limits and any finite root limits. Skip if that
headroom cannot be established. Test assignment and root concurrency separately from runtime slots.

In `shikigami-core/src/Shikigami/Execution/Capacity.hs` distinguish optional tickets in the
existing global control. Prioritize waiting ordinary tickets across roots before choosing optional
work. Preserve least-recently-admitted root and oldest ticket ordering within each class. Under the
control lock at claim, count active permits across replicas and keep at least one slot for
ordinary work. With two slots a running foreground call already occupies that reserved slot,
so one candidate can overlap. A second candidate cannot take both slots. Test a reduction after
enqueue. Withdraw ineligible unsent work under its dispatch fence with a refused receipt and
release its exact ticket. Preserve the accepted turn debit.

In `shikigami-core/test-postgres/Shikigami/ExecutionResourcesSpec.hs` race producers and inject
an enqueue failure after reservation. Check one committed candidate and debit for the winner,
zero partial writes on rollback and a usable foreground reference in both cases. Verify no launch
at capacity one, for a disabled policy, local drive, unsupported binding or insufficient budget.
Extend `shikigami-workers/test/Shikigami/ExecutionCapacitySpec.hs` with a waiting ordinary root
and two replicas. Prove an optional ticket cannot block the ordinary claim.


### M2. A real worker settles a tool-free summary while ordinary work can complete independently.

Route the M1 reference through the existing `ExecutionOperationRoute`
in `shikigami-core/src/Shikigami/Agent/RunJob.hs`. Decode at
`shikigami-workers/src/Shikigami/Agent/RunJob/Worker.hs` and follow `executeAcceptedOperation`
in `shikigami-core/src/Shikigami/Agent/Workflow.hs` to
`shikigami-core/src/Shikigami/Execution/Executor.hs`. Preserve the V1 ordinary path and reject
unknown or ambiguous references. Verify identity, accepted source, generation and owner in the
store. Ordinary claim and settlement currently require `activeOperation` equality. Give candidates
their own checks without relaxing those guards.

Reuse the pinned request builder, bound checks, fresh authorization, dispatch fence, lease,
receipt validation and tool-free summary path. Recheck cancellation, cutoff and eligibility
before dispatch. Perform provider I/O outside locks. Give accepted candidates a bounded delivery
deadline and a worker recovery pass independent of the foreground driver. Republish only the
same undispatched reference, withdraw it on expiry and mark expired dispatches uncertain.
Test loss of queue delivery with no foreground wait.

In one transaction settle the exact candidate attempt, protected result or refusal, selection and
root accounting and permit. Use `validateSummary` before marking a result ready.
A malformed reply still counts as a sent call. Preserve uncertain
usage and reclaim only provably stopped permits, including candidate tickets in
`reclaimStoppedPermits`. Duplicate delivery observes the same attempt. Recover an undispatched
claim only under its prior fence. Never resend an uncertain dispatch as delivery repair.

Foreground completion invalidates adoption and withdraws unsent work. Keep dispatched work
reconcilable after terminal state. In `Store.hs` check `rootExecutionsSettledTx` against outstanding
candidate receipts before releasing a root. Keep this separate from the ordinary
`pendingReceipts` check that gates completion. Retain protected payloads and ownership until
settlement. Test a late receipt after termination with no change to the foreground verdict.

Extend `usageSql` in `shikigami-core/src/Shikigami/AgentRun/Usage.hs` to identify `ModelSummary`
from a unique candidate mapping for the same assignment, operation and attempt. Preserve ordinary
and decision attribution, visibility and pagination. Reject conflicting ownership. Use the existing
selection observation transaction in `shikigami-core/src/Shikigami/Execution/Usage.hs`. Check
`readRunUsage` with the `usageOwner` and `recordUsageOwner` fixtures. A discarded send contributes
one sent summary, an unsent withdrawal contributes zero sends and a refusal, and a late receipt
can replace uncertainty without adding an attempt.

In `shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs` hold the foreground
provider until the summary has entered its own barrier. Release only the foreground call and drive
its tool exchange to a committed receipt before releasing the summary. Inspect the request, cursor and
ledger from a second connection. Repeat with summary first, duplicate delivery and a stopped
worker. In `shikigami-workers/test/Shikigami/Agent/RunJob/WorkerSpec.hs` drive the accepted
reference through real worker dispatch, including a legacy job and a wrong-owner refusal.
Use observed events to demonstrate overlap. Elapsed time alone cannot prove it.


### M3. The next turn adopts once or reaches a bounded safe outcome after failure and restart.

At `NeedModel`, continue unchanged while the full request fits. At pressure, have the driver
propose the ready reference. Under the foreground admission lock, reload current history, enforce
Plan 163's proof and budget and commit consumption with the new input. Losing proposals reload.
Replay of the accepted input incurs no further call. Discard stale or oversized candidates and
invalidate on repair, another compaction, cancellation or terminal state. A ready result on its
own cannot change the cursor, continuation or workflow generation.

For matching work still in flight at pressure, record a wait tied to the candidate, execution
revision, generation and protected wake token. Register and recheck readiness atomically to avoid
losing a concurrent completion. In `shikigami-core/src/Shikigami/Execution/Timer.hs` preserve
ordinary observation behavior. Keep the existing V1 `JobReference` wake payload by using the
candidate's three ids for notification only. Distinguish the wait in the driver's recorded action
and verify it against the stored candidate. Never route that wake as an ordinary queue job.
The ordinary timer fires 60 seconds after arming. Persist the candidate's absolute deadline on
first join, capped by applicable cutoffs. Rotation may replace the wake token but must preserve
the deadline. Completion and timeout race to notify only that wait.
Recheck the durable result and deadline on every resume. Release the wait on consumption,
invalidation or timeout. Hold no executor slot while waiting.

Before fallback fence any undispatched matching work. Allow ordinary blocking selection only
when no matching dispatch remains outstanding or uncertain and a separate safe call fits the
remaining allowances. Apply ordinary retry limits after a definitive refusal. At expiry with an
unresolved dispatch, refuse the foreground request explicitly and retain accounting authority
for reconciliation alone. Late delivery cannot resurrect adoption or dispatch an over-limit input.

Publish bounded counts of starts, skips, hits, waits and discards and reason codes through
`shikigami-core/src/Shikigami/Execution/Observation.hs`. In
`shikigami-core/src/Shikigami/AgentRun/Explanation.hs` verify the active wait and generation in
`traceWait`. Show a dependency only while that wait holds up progress. Report no dependency for
a running or ready candidate by itself. Keep payloads, wake tokens and digests private.

Extend `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` with restart before
dispatch, during overlap, after readiness and after adoption. Race adoption, timeout, cancellation
and rotation, including completion just before wait registration, a lost notification and a stale
timer. Verify one winner, the original deadline, no stale edge and no extra debit. Include a
changed retained group, malformed reply, new search menu and advanced page cursor. Use
`shikigami-core/test-postgres/Shikigami/CampaignRecoverySpec.hs` from
[Plan 158](../plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md) as the
regression control for ordinary effects and cleanup. Document controls and recovery in
[durable execution](../operations/durable-execution.md) and add evidence to
[ADR 151](../adr/0151-summary-settlement-and-context-adoption-are-separate-decisions.md)
before changing its status.


## Concrete Steps

From the repository root, initialize the schema if empty, enter the development shell and
scaffold the migration once. On resume reuse the existing manifest entry.

```bash
git submodule update --init
nix develop
just new-migration background-skill-summaries
```

Qualify new objects with `shikigami`. Preserve old rows as having no candidate. Include the
candidate uniqueness constraint and an index for outstanding work. Append the new SQL file's
SHA-256 checksum, two spaces and filename to `shikigami-migrations/sql-migrations/migrations.lock`.
Refresh `shikigami-migrations/expected-schema.txt` once, review only the intended changes and
rebuild before rerunning without the flag. The refresh can fail against the previous embedded
snapshot. The unflagged run must pass.

```bash
SHIKIGAMI_REGENERATE_EXPECTED_SCHEMA=1 cabal test shikigami-migrations-smoke --test-show-details=direct
just migration-schema-isolation
cabal test shikigami-migrations-test shikigami-migrations-smoke --test-show-details=direct --test-options='--num-threads=1'
```

Run the three suites after each milestone. Register any new modules in the owning Cabal stanza
and test Main. Use disposable databases with `withShikigamiMigratedSuite` from
`shikigami-migrations/test-support/Shikigami/Migrations/TestSupport.hs`. Run the full campaign
control and compatibility gates for final acceptance.

```bash
cabal test shikigami-core-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-workers-test --test-show-details=direct --test-options='--num-threads=1'
SHIKIGAMI_CAMPAIGN_FULL=1 cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1 -p CampaignRecovery'
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Record passing suites, barrier order, usage before and after adoption and the timeout outcome.
Apply [workflow versioning](../workflow-versioning.md) to the driver and Agent workflow.
Check the declared observation await and action codec in `domain/shikigami/execution-driver.keiro`.
Declare a permanent patch in `domain/shikigami` for changed step shapes, retain the old branch and test
a suspended pre-change journal alongside a fresh run. Preserve absent-field encoding and old result
readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.


## Validation and Acceptance

Keep prefix summaries enabled. Compare the same script with background work off, with one slot,
and with two slots and enough allowance for the summary, foreground turn and continuation.
The first two use only blocking compaction. In the third observe summary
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
bindings. Keep activation operator-only. Deploy the additive schema and compatible queue, replay,
timer and reporting readers before enabling any producer.

Revision (2026-12-27). Moved the trigger to committed foreground submission and added checks for
capacity, generation deadlines, root settlement and usage attribution against the existing readers.
