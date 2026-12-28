---
id: 172
slug: list-and-resolve-pending-agent-approvals-under-operator-authority
title: "List and resolve pending agent approvals under operator authority"
kind: exec-plan
created_at: 2026-12-27T16:08:10Z
intention: "intention_01maw431bfe4v8z1j2hrvzff6f"
master_plan: "docs/masterplans/30-expose-agent-operations-for-shikigami-ui-from-observation-through-production-supervision.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-27T16:08:10Z
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T16:29:29Z
      mode: "update"
      note: "Require Relay inbox pages and scope-preserving review batch reads."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      mode: "update"
      note: "Separate review eligibility from decision admission and guard all resolution paths."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T19:09:41Z
      mode: "update"
      note: "Bind approval, CLI and timer decisions to one guarded wake and verified receipt."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T20:50:44Z
      mode: "implement"
      note: "Bind new approval admissions to the reviewed workflow owners for the inbox and cancellation checks."
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      verdict: "approved"
      note: "Checked timer and CLI races, legacy waits, replay checks and the single-winner gate."
---

# List and resolve pending agent approvals under operator authority

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Let a verified approver find pending decisions, inspect exactly what needs approval,
approve or reject once and follow the affected run. A viewer with only graph access
cannot list requests, see protected context or submit decisions.


## Progress

- [x] 2026-12-28. M1. Only the right approver sees a current request and its notification.
- [x] 2026-12-28. M2. Approval, rejection, timeout and retries converge on one attributable owner outcome.


2026-12-28. M1 owner and contract checkpoint. Migration 0066 retains a
random public reference, both Keiro incarnations, a typed subject and a
digest of the exact journal input. The existing ingest object carries an
additive review version. Old decoders ignore it and no step changes its
name, result meaning or position. Only an exact original legacy shape can
replay without a binding. Do not backfill one from an ask.

The 12 migration tests and 11 smoke checks passed after regenerating the
embedded snapshot. Twenty focused PostgreSQL tests passed. The real output
fixture observes no review inside the successful notifier, then one after
parking and the same reference across restart. The nested tool fixture
refuses a decision at the earlier permission expiry. Read-only projections
keep the complete Keiro review private. Persist it on a write path before
a decision, since polling and feeds must never write. The shared operations
fixture checks both hosts, including batch, socket, attention and removal
before worker resumption. All three operations contract tests passed,
including 18 Hurl requests on each host. Decisions remain disabled.

2026-12-28. M2 checkpoint. Migration 0067 mirrors expiry and the
published decision revision. A stale credential file cannot resurrect
a withdrawn grant. Keep command admission off unless the host has a
dedicated control pool. For a versioned child, CLI, timeout and HTTP
now converge through a single guarded wake. The receipt records actor,
operation, answer digest, fresh attempt and owner event. The completion
query checks both unique keys on the primary. A timer can acknowledge
the actual winner even if it lost its first response. Human delivery is
strictly before expiry. Source time is the database clock.

Both operations hosts passed the 18-request contract and the real
approver race. A publication revoking a grant before activation of its
replacement disabled confirmation. Competing approve and reject previews
produced one success, one retrievable receipt and no actionable wait.
Identical retries recover the receipt and a changed reason conflicts.
The 54 PostgreSQL checks include veto rollback, early timeout, incorrect
timer identity, acknowledgement loss and child cleanup. All 23 migration
checks, 120 initiative tests and 91 Kikan binding tests passed. Watchdog
requalification and the cancellation race are still open. Keep both
milestones open through pagination, notification linkage, the additional
owner races and full regression.

2026-12-28. All 115 watchdog tests passed. The watchdog fixture now
journals its parent input before the spawn, as an actual agent does.
The guard correctly refused the former unregistered synthetic parent.

2026-12-28. A retry of the same Danwa ask now carries the same operator
detail path. Derive a separate navigation UUID from the canonical review
commitment when admitting a new wait. Existing private allocations and
stored references remain unchanged. The request can precede suspension
and never grants access. All four binding notification tests passed.
The listening fixture verifies the actual path against the parked item.
A gated Skill now exercises both decisions. The wait disappears before
resumption and rejection executes the protected tool zero times. The
approval path invokes it once. All 52 focused PostgreSQL tests passed,
including the worker owner and delegation cases.

2026-12-28. The two mounted inboxes passed bidirectional Relay
conformance with a hidden agent between the two visible waits.
Detail and batch agreed before and after local resolution. The
owner test fixes a common deadline, varies encounter order and
checks the UUID tie break and expired item exclusion. Both mounts
raced a real administrative CLI against a remote rejection. Only a
remote winner produced a successful operator receipt. The timer
case races a guarded remote decision, local resolution and an actual
due timeout. The fixture retains the original attempt evidence.

A socket can report a stale read while awaiting a ping response.
The independent client now discards that view and checks a complete
replacement and the pong in either order. All 121 server tests
passed. Each host exercised 26 Hurl requests including the private
review fixture and a denied preview.

## Surprises & Discoveries

2026-12-28. The scheduler's claimed time can be synthetic in a test.
Use short actual deadlines for expiry fixtures. Moving the scheduler
clock must never advance an approval against the primary clock.
[FRIC-167](../friction-log/167-the-watchdog-suite-recompiles-core-fixtures-outside-their-package.md)
records why the watchdog test now imports kernel-compiled fixtures.

2026-12-28. Tool replay recalculates a relative duration. Verify the
original duration against the retained digest and the unchanged absolute
permission expiry. Replacing the input on retry would extend a wait.

A retained approval association lacks the parent generation. A sent ask precedes timer
arming and may outlive resolution. The existing Boolean signal result cannot attribute a
decision after a lost response or identify a competing winner.

2026-12-28. Keiro 0.29.0.0 completes
`mori://shinzui/keiro/okf/improvement-requests/concepts/IR-78`.
It can commit a wake and an application receipt together. Shikigami
still calls `signalAwakeable` on both resolution paths. Plan 171 M1
remains a prerequisite for this work.


## Decision Log

2026-12-28. Publish the additive approvals socket example and refresh
the provisional socket baseline after testing reconnection. The shared
HTTP target now includes review references. The compatibility decision
is recorded in [Plan 171](171-control-agent-work-through-attributed-commands-and-durable-receipts.md).


2026-12-27. Resolve through one approval owner with a private binding to the committed wait.
Keep the public review reference, decision receipt and private wake token distinct.


## Outcomes & Retrospective


Both milestones passed on disposable migrated databases. Each
listener passed the contract check, including the review inbox,
batch and scoped denial. A parked review disappeared immediately
after its decision. Only the winning remote operation had an
operator receipt. Local resolution and timeout retained their
owner outcomes. The paired cancellation trial left no actionable
wait. A protected Skill ran once after approval and never after
rejection. A retried notification used the same link.

Regression passed 661 PostgreSQL, 1,007 core, 314 worker, 127 agent,
121 server, 91 Kikan and 115 watchdog tests. All 11 kernel checks
and Keiro conformance passed. [FRIC-167](../friction-log/167-the-watchdog-suite-recompiles-core-fixtures-outside-their-package.md)
is resolved by sharing core's compiled fixtures. Neither notification
transport delivery guarantees nor an external identity provider or
UI deployment were tested. Plan 173 owns the gateway trial.

## Context and Orientation

Require [Plan 171](../plans/171-control-agent-work-through-attributed-commands-and-durable-receipts.md) M1, including the [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) M1 scoped host, preview binding, command key,
transactional receipts, fail-closed audit and interrupted-owner reconciliation.
[Plan 170](../plans/170-report-live-resource-use-and-surface-work-needing-attention.md) is an integration partner.
Publish eligible rows through the registered source
interface even when the combined attention view is absent. M1 proves eligibility
and a notification that opens the current review. Advertise decision submission only
after M2 proves the owner guard and only when mutations are enabled.

`shikigami-core/src/Shikigami/Agent/Approval/Workflow.hs` admits through `requestBoundApproval` and journals
ingestion, notification and a decision. The awakeable is a one-use promise that wakes the
waiting child. `shikigami-core/src/Shikigami/Agent/Approval.hs` owns `resolveApproval` and `approvalTimeoutFireAction`.
`shikigami-core/src/Shikigami/Approval/Observation.hs` maps a review to a parent. [ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md) protects wake authority.
[ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) requires current evidence, including the earlier of the permission and approval
deadlines. [ADR 123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md) requires recorded authorization. Keep [ADR 131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md) distribution adapters optional.

Follow [IR-30](../improvement-requests/serve-durable-approval-requests-and-resolution.md)
and the approval filtering case of [IR-31](../improvement-requests/verify-shomei-callers-on-the-agent-and-approval-api.md).
Preserve a replaceable verifier. This does not complete a separate public issuer integration
or external conformance run.

[ADR 153](../adr/0153-shikigami-owns-a-dedicated-agent-operations-contract.md) proposes an opt-in, server-only API for the future `shikigami-ui`. Paths below are
relative to `/v1/shikigami/ops`. [ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) keeps its pool and listener separate from the public
agent API. The browser never receives upstream credentials. A scope is the verified operator,
deployment, grant revision and permitted resources. Recheck it before returning protected data.


## Plan of Work

### M1. Only the right approver sees a current request and its notification.

Add `shikigami-core/src/Shikigami/Approval/Review.hs` and `shikigami-core/inspection/Shikigami/Inspection/Operations/Approvals.hs`.
Publish `GET /approvals`, `GET /approvals/{review}` and the `approvals` feed.
Resolve entitled approvers from trusted policy and retained ownership. Check review rights
before selection, count, pagination, display, subscriptions and detail lookup.
Use opaque stable references for approved scopes. Document a finite cursor page with
exclusive continuation. Omit hidden records without leaking a gap count.

Use Plan 167's Relay contract for the inbox and release `POST /approvals/batch`
(`batchGetApprovals`) beside detail. Prove single and batch visibility agree during
revocation and deadline changes. Test backward traversal across tied deadlines.
Neither batch reads nor previews resolve a review.

Extend the transaction in `requestBoundApproval` that pairs `recordApprovalAssociationTx`
with the child's ingest journal entry. Bind the exact parent and child generations,
permission or output identity and immutable input for new reviews. Verify the stored
input on `JournalAlreadyPresent`. Roll back a mismatch. The decision wait is created
later. After the [0.29 rollout](../operations/keiro-0.29-rollout.md)
through migration `0037`, use `Keiro.Workflow.Awakeable.reviewAwakeable`
from `mori://shinzui/keiro/packages/keiro` with the approval child's name,
id, generation, `StepName "decision"` and private awakeable id. Match the
bound incarnation and save the complete `ReviewedAwakeable` privately.
Review succeeds only at the matching suspension. Retry an early observation
after parking. Never refresh a submitted target. Require a matching live timer
before listing the item. Check the earlier of the permission and decision deadlines
again before delivery. Pause between notification and timer arming to prove the ask
alone cannot produce an actionable row. Apply [workflow versioning](../workflow-versioning.md)
from M1 for any changed step and test replay with an existing parked child.

Fail closed on older ambiguous records. Reuse the path checks in
`shikigami-core/src/Shikigami/AgentRun/Explanation.hs` and the private timer check `inspectDecisionTimer`.
Do not require a local inbox. Return the safe operation, requesting agent, target,
consequences, current deadline and bounded context sufficient to decide. When the
authorized context is insufficient, disable the decision. No raw tool parameters,
prompt, local path or token belongs in these responses.

In `shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs` park a real output approval, restart and redeliver
notification. Observe one item linking to current detail through the client. Page past a hidden review
between two visible ones. Project the same episode into attention only for a viewer with both
grants. Test the provider directly until the combined feed exists. Losing review access
must remove the row even if the viewer retains attention access. Preserve existing adapters in
`packs/kikan-shikigami-binding/src/Kikan/Shikigami/Binding/Approval.hs`. Verify the logical
notification identity across retries in
`packs/kikan-shikigami-binding/test/Kikan/Shikigami/Binding/ApprovalNotificationSpec.hs`.
Avoid claiming exactly-once transport delivery.

### M2. Approval, rejection, timeout and retries converge on one attributable owner outcome.

Register `approve-review` and `reject-review` with `POST /commands/preview` and
`POST /commands`. Use the caller's exact reviewed target, expected generation, fixed
decision, checked reason and idempotency key. Never accept arbitrary approval payloads
or a browser-supplied awakeable. Under the owner guard revalidate current eligibility,
the active operation, unresolved permission, deadline and caller authority. Reserve the
command identity and record the authorization before acting.

Both `shikigami-agent/src/Shikigami/Agent/Command/Local.hs` and
`shikigami-server/src/Shikigami/Server/Command/ResolveApproval.hs` call `resolveApproval`.
The scheduler in `shikigami-workers/src/Shikigami/Trigger/Scheduler.hs` dispatches
`approvalTimeoutFireAction` independently. Route both functions in `Agent/Approval.hs`
through the same guard for bound waits. Test the local inbox and administrative CLI.
Preserve the timer's event id contract. Use a recorded workflow version or patch
to identify legacy waits. Missing data on a new wait must never select that path.

Use `prepareGuardedAwakeableSignal` once per call for the saved review and
answer. Give each operation a stable key and each call a fresh attempt UUID
outside transaction retries. In a Read Committed transaction on the primary,
lock the application decision and authority rows and check receipts by
operation and by target (incarnation, generation, awakeable id). Enforce
uniqueness on both. For fresh work run the prepared transaction without
holding a workflow row lock. Keiro checks the exact suspension and wakes
the workflow. Never write its tables directly.

In `reserve`, match the candidate to the private binding and recheck authority,
eligibility and time after lock waits using `clock_timestamp()`. Bind actor,
immutable inputs, answer, attempt and candidate event id to the winning
receipt. Use `finalCheck` to veto an expired decision before commit. Both
callbacks use only short, retry-safe SQL. Test rollback after reservation
and require neither receipt nor wake to survive. In a fresh primary
transaction recheck read access and confirm the same receipt by both keys
before reporting success or notifying. Only a matching attempt won this
call. Another attempt with the same operation and inputs is a replay.
Changed inputs conflict. A different operation for the same wait lost.
Equal answers and deterministic event ids alone cannot identify the winner.

Race the remote command, CLI and real timeout. Check the claimed timer's
id, owner, deadline and private payload. Use a stable timeout key. Admit
human decisions before the effective deadline and timeouts only once due.
For bound waits replace the existing signal and journal append with the
guarded path. Return the confirmed winner's event id even after a lost
timer acknowledgement, or `Nothing` for early or unconfirmed delivery.
Test timer cleanup racing acknowledgement and require no duplicate append.
After uncertain commit, retry delivery only after a successful read finds
no receipt and the same wait still qualifies. Never use ordinary signaling
for a failed binding read or an unverified new wait.
Preserve only explicitly proven legacy behavior under
[workflow versioning](../workflow-versioning.md).

Test expiry before timer firing, child rotation or cancellation, a lost reply after
commit, an identical retry, changed input on the same key and two competing approvers.
Repeat with the parked tool in `shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs`. Resolve
through the owner, observe removal before the worker resumes, then prove rejection
dispatches no protected action. Approval still requires fresh downstream authorization.
Use `GET /commands/{id}` to distinguish a decision from eventual parent completion.
When Plan 171 M2 is present, race cancellation against approval and compare both receipts
to the winning owner transition. A cancelled wait cannot accept a later decision.
If cancellation is pending, leave this paired test registered for that milestone.


## Concrete Steps

Work from the repository root. Initialize an empty schema checkout and run the remaining
commands in the development shell.

```bash
git submodule update --init
nix develop
```

Scaffold the additive migration once.
Check `shikigami-migrations/sql-migrations/manifest` first and reuse the entry on resume.

```bash
just new-migration operator-review-decisions
```

Qualify objects with `shikigami`. Append the final SQL file's SHA-256 checksum, two spaces
and basename to `shikigami-migrations/sql-migrations/migrations.lock`. Review the regenerated
`shikigami-migrations/expected-schema.txt`. The first run can report the old embedded snapshot.
The rebuilt unflagged checks must pass. Test both empty and populated databases.

```bash
SHIKIGAMI_REGENERATE_EXPECTED_SCHEMA=1 cabal test shikigami-migrations-smoke --test-show-details=direct
just migration-schema-isolation
cabal test shikigami-migrations-test shikigami-migrations-smoke --test-show-details=direct --test-options='--num-threads=1'
```

Register `shikigami-server/test/Shikigami/OperationsApprovalsSpec.hs` in `shikigami-server/shikigami-server.cabal`
and `shikigami-server/test/Main.hs`. Use `shikigami-server/test/Shikigami/OperationsFixture.hs` with a fresh
migrated database and the independent `shikigami-server/test/OperationsClient.hs`. Register
new domain modules in `shikigami-core/shikigami-core.cabal` under `internal` and transport
modules under `inspection`. Run server and PostgreSQL cases after each milestone and the
following full checks at acceptance.

```bash
just operations-contract
cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-core-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-agent-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-workers-test --test-show-details=direct --test-options='--num-threads=1'
cabal test kikan-shikigami-binding-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
just keiro-gate api-baseline-v1
```

Expect PASS from each suite and a successful boundary check. Record the observable results
and any outstanding limitations here. Use only disposable credentials and migrated fixtures.


## Validation and Acceptance

Test a graph-only viewer, an entitled approver and an operator whose grant is revoked
between preview and confirmation. Compare GET, socket and attention results after restart.
Require one attributed decision receipt for the winner, no second wake, no action after
expiry and no secret in frames, errors, logs or audit. Verify existing CLI and notification
paths still complete normal approvals. Record separately any unrun external consumer check.


## Idempotence and Recovery

Disable new decision admission first and drain already accepted intents by their stored
identities. Preserve old notification, timer and resolution behavior for retained workflows.
When ownership cannot be proven, report unavailable or unresolved and keep the decision
disabled. Never resend an effect because the browser lost a reply.


## Interfaces and Dependencies

Own approval eligibility, review reference mapping, private decision binding and the
approved context projection. Reuse `shikigami-core/src/Shikigami/Inspection/Command.hs` for operation identity and
audit. Extend the attention view through the provider registration in the operations host.
Use `shikigami-core/test-postgres/Shikigami/ApprovalObservationSpec.hs` to test association limits and corrupt evidence.

Use the server route and capability registry in `shikigami-core/inspection/Shikigami/Inspection/Operations.hs`
from [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) M1. Add the feature's HTTP schemas, live messages where applicable and sanitized
examples to `contracts/operations/v1/` in the same change. Exercise them through the standalone
client. Preserve earlier v1 consumers under [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md). Run against the isolated
host first. If the M2 production mount is already present, repeat there before acceptance.
Otherwise register the same checks for the host's M2 integration run. Keep console code and UI dependencies outside the server.

Revision 2026-12-27. Require Relay inbox pages and scope-preserving review batch reads. This keeps the UI and server on one HTTP contract.

Revision 2026-12-27. Distinguish notification, committed wait and enabled decision.
Include local and timer resolvers in the same race and preserve legacy replay.

Revision 2026-12-28. Use Keiro's reviewed suspension and atomic signal
so every resolver can verify the same committed winner after response loss.
