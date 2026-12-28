---
id: 171
slug: control-agent-work-through-attributed-commands-and-durable-receipts
title: "Control agent work through attributed commands and durable receipts"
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
      note: "Add receipt recovery after reload, batch receipt reads and paginated audit."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      mode: "update"
      note: "Bind confirmations and guard cancellation and worker recovery against changed owners."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T19:09:48Z
      mode: "implement"
      note: "Prepare the locked root control transaction and durable operation receipts with writes disabled."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:07:14Z
      mode: "implement"
      note: "Lock exact revocable root grants and check the delegation inventory before stop confirmation."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T19:09:41Z
      mode: "update"
      note: "Apply the released workflow guard and reviewed cancellation with safe recovery."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T20:18:09Z
      mode: "implement"
      note: "Fence root confirmation with Keiro incarnation evidence and recheck admission writers."
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      verdict: "approved"
      note: "Checked single-use preview, owner evidence and disabled controls pending generation and transfer proofs."
---

# Control agent work through attributed commands and durable receipts

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

An operator can preview the consequences of stopping work, confirm a specific action once,
and recover its result after a lost reply. An investigator can see who acted and which
effects are still unresolved.


## Progress

- [x] 2026-12-28. M1. One confirmed root stop has a recoverable, attributed outcome even after response loss.
- [x] 2026-12-28. M2. A run and its eligible descendants can be cancelled without touching a successor.
- [x] 2026-12-28. M3. Eligible worker recovery and disabled controls are distinguishable to clients.


2026-12-27. M1 is in progress. The owner transaction commits a final
receipt, audit entry and root stop together. All 34 ExecutionResources
PostgreSQL tests passed, including two competing keys, replay after preview
cleanup, stale membership, redacted denial, failed audit, late settlement
and a lost external dispatch claim. The synthetic owner uses a committed
intent and a controlled authorization callback. The migration isolation
check, 12 migration tests and 11 smoke cases passed after regenerating the
schema snapshot for migration 0062.

The transaction requires a trusted complete impact check under the root
lock. The current test supplies it. Keep command routes disabled until a
production owner can supply it, recheck the current grant and record any
required kernel decision. The mounted preview, confirmation, authority
races and attention integration remain open.

2026-12-27. Both hosts now serve the caller's retained stop-root receipts,
including a set-based batch, and a separately granted deployment audit.
All 16 Hurl checks and three operations scenarios passed on migrated
databases. The history fixtures seed outcomes directly. They verify tied
times and bidirectional pagination, a removed record between pages,
another subject and deployment, duplicate and invisible references,
missing audit permission and redaction. These tests do not qualify live
submission, a retention job or recovery from a lost HTTP confirmation.

2026-12-27. M3 owner work progressed independently. The new guarded
entry includes the reviewed session, revision, epoch and original transfer
in exact command authorization. It checks the current intent and proof
under the session lock before fencing and publication. Only newly accepted
transitions advance the expected revision. All 23 handoff and capability
PostgreSQL cases passed, including stale coordinates, revocation, duplicate
execution and a replaced transfer. The old review did not invoke the
workspace for the replacement. The complete workflow gate against
`api-baseline-v1` passed after staging the hand-written changes before
the scaffold comparison. Keep reconciliation disabled until end-to-end
command, publication-race and recovery qualification.

2026-12-27. Migration 0063 adds revocable, expiring root grants. Migration
isolation, all 12 migration checks and 11 smoke cases passed. All 37
ExecutionResources PostgreSQL cases passed, including simultaneous identical
confirmation, revoked and expired grants, an unfilled reservation, a hidden
child and a membership change at the same root revision. The owner test
uses real admissions and ingest steps with a simulated generation guard.

[RootImpact](../../shikigami-core/src/Shikigami/Inspection/RootImpact.hs)
reviews up to 100 ordinary enrolled agent runs at generation zero, including
their delegation chains. It checks origin, budget, reservation, operation,
first admission and ingest under the resource lock. Incomplete or unsupported
scope is ineligible. Before mounting submission, prove that every applicable
writer participates in the locked admission protocol, wire a trusted policy
publisher and kernel decisions where required, and hold each workflow
incarnation through commit. Keep preview and confirmation unregistered
until those conditions hold.

2026-12-27. Two PostgreSQL handoff races passed. Replacing the transfer
while the fence reply is pending prevents the reviewed caller from
publishing ownership. If the checkpoint already committed, a delayed
acknowledgement replays the original receipt. Both cases leave the new
transfer pending at its original revision with exactly one owner change.
The mounted command, receipt and recovery tests remain open.

2026-12-27. The full worker and server runs passed 314 and 120 tests.
All 11 kernel boundary checks passed. The final contract run passed all
three scenarios with 16 Hurl requests per host. The full API comparison
passed across 27 surfaces. The broader PostgreSQL suite passed 644 tests
before the guarded recovery addition. The focused 23-case owner run
covers that addition. The Haskell style command still reports 31 findings
in unchanged files.

2026-12-27. The combined RunIndex, ExecutionResources, WorkerSessionHandoff
and WorkerSessionCapability run passed all 74 PostgreSQL cases. Both
listeners passed all 16 Hurl requests. All three operations scenarios,
1,001 core tests, 38 API tests, 120 server tests, 314 worker tests and
11 kernel boundary checks passed. The workflow gate passed against
`api-baseline-v1`. The API comparison found all 27 surfaces clean.

2026-12-28. Resume M1 with the real guard. The trusted grant publisher,
admission and authority checks across writers, mounted confirmation and
recovery tests remain open. M2 still requires Plan 169 M1.

2026-12-28. The owner now holds the Keiro workflow incarnation through
commit. All 62 focused PostgreSQL cases passed for RunIndex, Record,
Delegation and ExecutionResources. The two-connection test paused after
publication, verified that neither workflow nor root was available for
update, then retrieved the receipt after commit. Rotation, collection,
recreation with matching timestamps, contention and a version-one
preview all refused without a success receipt. Old receipts still decode.
Both hosts passed the root control trial. M2 and M3 remain open.
The current stop is a local admission control. It leaves effects already
in flight available for settlement.

2026-12-28. M2 is in progress. The private owner reads every branch twice,
checks parent delivery and persists distinct cancellation requests before
dispatch. Migration 0065 couples the barriers to the operation. The direct
agent-run child writers now reserve before spawning under the same workflow
guard. A reservation absent from the reviewed tree rolls back admission,
and a committed barrier refuses a later reservation. Never infer a spawn
from the reservation alone.

The 52-case Delegate and ExecutionResources run exercised a parked
supervisor with two specialists, a hidden child, rotation, an interrupted
dispatch, loss after commit, stale claim publication, conflicting keys and
a parent that withheld both child deliveries. The fixture supplies the
authorization and initial command intent. Keep cancellation unmounted
until the real policy, per-target owner eligibility, receipt recovery,
nested approvals and mounted controls pass. The 1,007 core tests and
Keiro conformance passed. The gate classified the change as replay-neutral.
All 659 PostgreSQL tests and all 314 worker tests passed. The next
cancellation case needs Plan 172 to bind a nested approval wait.

2026-12-28. Both serving compositions passed the paired Plan 172 race
and a deterministic cancellation. The unauthorized caller could not
preview. The winning operation retained three results in order. The
run was cancelled, the nested approval withheld its parent delivery
and the completed driver remained already terminal. The decision loser
had no receipt. A second confirmation returned the same receipt. All
three operations tests passed with 18 Hurl requests per host.

M3 now uses the retained worker owner through the same command authority
as the CLI. Require an exact run grant, an idle empty session for close
or a pending transfer for recovery. Recheck before dispatch. The session
owner verifies revision, epoch and retained transfer identity. Recover
only from its keyed close or the exact transfer proof and ownership
receipt. Never call a workspace provider from a recovery read. The
52 focused PostgreSQL cases include stale and repeated closes, unrelated
keys, replaced handoffs and lost publication responses. The HTTP fixture
does not configure a qualified workspace provider. Keep all production
claims pending the regression, boundary checks and combined rehearsal.

2026-12-28. The listening fixture now verifies disabled retry and
handoff labels and refuses direct worker, handoff and cancellation
previews for a viewer. Both hosts passed 26 Hurl requests each in
the 121-test server run. Run two Hurl files at a time. The fifth
concurrent file correctly encountered the host's read limit.
Measure overload separately in Plan 173.

The 100-child fixture registers the supervisor before spawning and
accounts for every visible entry on its first 99-child owner page.
The second page contains only the hidden specialist. Its cursor
forces partial coverage on the first page. The preview refused and
the specialist remained running.

## Surprises & Discoveries

2026-12-28. Closing an idle session needs the retained child result.
A later assignment may share its epoch. Never offer progress or handoff
authority through the prior result once the next assignment starts.
Verify the active assignment separately and keep the old settlement.
Worker and handoff relations now link to the owning run detail, where
the provider and command grant determine which previews to offer.


2026-12-28. A real portable Skill completed its execution driver on
generation three before parking for output. Requiring generation zero
for every child incorrectly refused this scope. Keep the agent and
approval checks and require the driver header to match the exact
reviewed generation, retained execution, caller result and terminal
child facts. This test also exposed a reused fixture credential. Issue
fresh tokens on every revision as the verifier requires.

The action record append previously published an enrolled admission
without taking the root lock. It now locks the named root in the same
statement. A legacy seed could open a new unbound budget for an enrolled
origin. Enrollment and legacy seeding now serialize on the workflow id.
The legacy path refuses an enrolled origin or a bound ledger.

The enrolled delegation path locks the root before its budget. The
execution and worker writers call `checkedLockRoot` and `validateRoot`
before insertion. Allocation also holds the root. An initiative funds a
new objective-associated workflow before publishing its first admission.
An absent admission, an objective job or a funded initiative each
independently disqualify that root. Roll out all these writers together
before granting authority.

[FRIC-166](../friction-log/166-reviewed-generations-cannot-be-held-through-a-resource-transaction.md)
led to the completed `mori://shinzui/keiro/okf/improvement-requests/concepts/IR-76`.
The maximum retained step generation can be zero even for missing history.
Keiro 0.29.0.0 guards the incarnation UUID as well as the generation.
The current `RootImpact.Guard` only returns creation time and generation.

`setRootControl` refuses a transition back from `StopWork`. Ordinary
`cancelWorkflow` can follow rotation. The completed
`mori://shinzui/keiro/okf/improvement-requests/concepts/IR-77` supplies
per-target reviewed cancellation. Its recovery call can execute the
request if no receipt exists. The worker owner also distinguishes
`CancelWorker`, which carries a revision and ownership epoch, from
`ReconcileWorker`, which names only a session.


## Decision Log

2026-12-28. Accept the provisional HTTP baseline change to the target
of PreviewRequest and CommandPreview. The root-only schema cannot
represent run and review controls. ControlReference now accepts exactly
one of three distinct opaque string formats. Existing root values are
unchanged. Regenerate clients to handle all target kinds and the new
receipt and disabled-control fields. The ABI comparison labels the
property type change breaking. Pin the tested contract before release.


2026-12-27. Make an irreversible root stop, workflow cancellation and worker control distinct
commands. A recorded request proves intent. The owning service determines the actual result.


2026-12-27. Keep the receipt independent of preview cleanup. Serialize the
deployment, actor and key before locking the preview. An expired external
claim permits reconciliation only. A matching owner receipt must identify
the original operation before a replacement claimant can settle it.

2026-12-27. Keep receipt and audit reads independent of submission.
Until the owner can reconstruct historical resource membership, require
deployment-wide read grants and filter receipts by verified subject even
then. Freeze at most 1,024 keys per time interval and recheck retained
membership on each page. The comparator classified the new history
operations as compatible. Refresh the HTTP pin with the new examples.
All four HTTP and socket comparisons passed.

2026-12-27. Keep the existing journaled worker command shape unchanged.
The reviewed owner entry passes its evidence through the same capability
and authority boundary. Revalidate the intent even on owner receipt
replay because a duplicate mutation can return before locking the session.

2026-12-27. Hold a separate database write grant through receipt publication
and root control. A trusted publisher must revoke the old database revision
before retiring its file policy. An early revocation also prevents delayed
installation. Grant installation never occurs on request. The earlier of
credential and grant expiry bounds the preview. Exact receipt replay still
requires current read authority and cannot issue another stop.

2026-12-28. Treat root admission control as a local resource transaction.
It does not invoke a capability, emit output or launch a coding agent.
Record the exact operator decision in the same transaction. Worker tools
still require their separate recorded capability decisions. Keep old
receipts readable and reject previews lacking version-two incarnation
evidence. No workflow body or durable step changed.

2026-12-28. Publish all exact root grants for a deployment in one trusted
administrative transaction before changing the credential file. Migration
0064 retains the last revision even when no subjects are authorized. Fail
closed on overlap, rollback, expired authority and duplicate grants. An
administrator may have to resume an interrupted file switch. Keep request
credentials and grant publication separate. Limit the first provider to
unrestricted run, command and receipt scopes with an explicit per-root
grant. Add two dedicated control connections and use the configured mutation
deadline. The existing read-only batch and socket retain their budgets.
The HTTP and admin help additions were compatible and were re-pinned.

2026-12-28. Preserve the existing durable spawn names, order and results.
The writer adds idempotent database metadata outside the journal. A
replayed spawn reuses its reservation. A tree with missing reservations
cannot qualify. No old journal needs a new step or a new result codec.
The guard covers the incoming result recipient as well as the target
subtree. Never use a generic claim to retry a cancellation. Check fresh
authority on a separate claim for the exact outstanding owner request.
Keep the original marker and delivery even when a replay supplies them.

## Outcomes & Retrospective

M1 passed the migrated loopback and server-mounted scenarios. Each ran
18 Hurl requests. The independent client discovered the authorized target,
reviewed a real admission and discarded concurrent confirmation replies.
A new receipt lookup found the reserved operation. Exactly one root
revision was spent. Another subject, a missing Origin, duplicate key headers,
forged actor, negative decision and a second key could not spend the preview.
The live old credential could not use a revoked database grant. The
administrator could not restore that revision after publishing an empty
policy. A fresh receipt-only login recovered the decision after restart
with writes disabled. The real attention feed exposed one personal result
and withheld it without receipt access. Earlier owner tests cover audit
failure, expiry, late settlement and interrupted external claims.

Migration isolation, the 12 migration tests and 11 smoke cases passed
after reviewing and rebuilding the embedded schema. The HTTP, socket and
CLI comparisons, 11 kernel checks and Keiro conformance against
`api-baseline-v1` passed. The full server suite caught the missing admin inventory entry. After adding
that entry and checking both required private file arguments, all 121
server tests passed. The trials used disposable databases and private
temporary credentials. No deployment or gateway was changed.


M2 and M3 passed on the migrated development profile. The full
PostgreSQL run passed 661 cases. The additional boundary test
verified refusal at 100 children. The final 143 focused cases passed. Worker follow-up checks
retained the old result without allowing the prior run to control a
new assignment. An authorized worker or handoff edge links back to
run detail for capability discovery. The regression runs passed
1,007 core, 314 worker and 121 server tests. The HTTP, socket and
CLI comparisons, 11 kernel checks and Keiro conformance passed.

[FRIC-166](../friction-log/166-reviewed-generations-cannot-be-held-through-a-resource-transaction.md)
is resolved by the pinned workflow guard. Keep the owner receipt
and the request separate even after recovery. A confirmed workflow
stop cannot establish settlement of another owner's work. Worker
mutations were exercised at the owner boundary. The listening
fixture exercises refusal without a qualified provider. Production
enablement still requires the appropriate provider and Plan 173.

## Context and Orientation

Start after [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) M1 supplies operator scope, isolated route and provider registration and
a real test client. [Plan 168](../plans/168-discover-agents-and-follow-authorized-runs-across-the-deployment.md) discovery links improve navigation but the first proof uses an
owner-provided target fixture. No target may be inferred from client-provided scope.
M2 additionally requires [Plan 169](169-trace-delegated-work-and-inspect-retained-execution-timelines.md)
M1's verified delegation links, paired generations and coverage. M1 releases the command
protocol to approvals independently of this dependency.

`shikigami-core/src/Shikigami/Execution/ResourcesStore.hs` checks an expected root revision under lock.
[ADR 82](../adr/0082-root-control-decisions-and-execution-termination-have-distinct-types.md) distinguishes stopping admission from termination and [ADR 51](../adr/0051-resource-roots-own-conservative-reservations-and-actual-attempts.md) preserves settlement.
`shikigami-core/src/Shikigami/WorkerSession/Capability.hs` exports `executeCommand`. Follow the trusted scope
resolution used in `shikigami-server/src/Shikigami/Server/Command/Workers.hs` under [ADR 66](../adr/0066-worker-commands-require-retained-scopes-and-fresh-exact-authority.md).
[ADR 123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md) requires the authority decision to be recorded before an effect. [ADR 60](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md) rules out
turning incomplete evidence into a fresh attempt. Respect the supported operation boundary
in `mori://shinzui/keiro/okf/adrs/concepts/ADR-28`.

[ADR 153](../adr/0153-shikigami-owns-a-dedicated-agent-operations-contract.md) proposes an opt-in, server-only API for the future `shikigami-ui`. Paths below are
relative to `/v1/shikigami/ops`. [ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) keeps its pool and listener separate from the public
agent API. The browser never receives upstream credentials. A scope is the verified operator,
deployment, grant revision and permitted resources. Recheck it before returning protected data.


## Plan of Work

### M1. One confirmed root stop has a recoverable, attributed outcome even after response loss.

Extend [Command.hs](../../shikigami-core/src/Shikigami/Inspection/Command.hs)
and the handlers under `shikigami-core/inspection/Shikigami/Inspection/Operations/`.
Default writes off. Supply the host's target provider with authorized root and run
references from admitted run detail, adding worker targets for relations at M3.
Exercise the provider directly until those views land. Follow a real link to preview
as soon as both sides exist. Check grants again even if the target came from a link.
Publish `POST /commands/preview`, `POST /commands`,
`GET /commands/{id}` and scoped `GET /audit`. Define a closed set of command kinds.
The preview has no domain effect. Resolve the actor, target, current revision, ownership,
affected descendants and irreversible consequences server-side. Return a short-lived
reference bound to subject, deployment, authorization revision, normalized arguments,
target generation and impact. Refuse incomplete affected scope. Confirmation requires
that reference, an explicit decision, bounded reason and `Idempotency-Key` header.

Use Plan 167's HTTP rules. Add `GET /commands` as the caller's own Relay receipt
history under current receipt permission. Include a safe server-issued operation
reference reserved at preview and carried through confirmation to the receipt.
Allow exact lookup after a lost reply using that reference. A missing receipt cannot
prove rejection. A fresh session can inspect recent receipts without retaining a
preview or idempotency key in browser storage. Test reload after commit without
audit access and after grant loss. Keep `GET /audit` independently paginated.
Pair receipt lookup with `POST /commands/batch` (`batchGetCommands`). Test that
`preview` and `batch` reach separate handlers and a batch never executes a command.

Enforce uniqueness on both the preview's operation reference and the tuple of deployment,
caller and key. Bind the reviewed target, arguments, decision and reason to that pair.
Lock the preview on first confirmation. A second key cannot spend the same preview again.
Retain the request fingerprint with the receipt so replay can compare inputs after
preview cleanup. Test concurrent submissions with the same key and with different keys.
A replay with identical input and current receipt permission
returns the same operation, including after the preview expires. Changed input conflicts.
On initial execution recheck grant, expiry, exact resource and owner revision at commitment.
Keep the operator grant distinct from any required kernel action decision. Use the recorded
authority in `shikigami-core/src/Shikigami/Authority.hs` for those actions and retain its
decision reference. An operator receipt alone cannot bypass a denied owner action.
Reserve the key, record the authorized decision and fail closed on audit failure. Record
denials safely without exposing target existence. Keep request, actor, time, policy revision,
redacted target, owner operation key and outcome. Give audit data an independent read grant,
retention policy and cursor. Exclude credentials, protected inputs and unbounded reason text.

For `stop-root`, extend `previewStopTx`, `confirmStopTx` and
[RootImpact.reviewTx](../../shikigami-core/src/Shikigami/Inspection/RootImpact.hs).
Use `Keiro.Workflow.Guard` from `mori://shinzui/keiro/packages/keiro` 0.29.0.0
after migration `0036` and the [writer and collector upgrade](../operations/keiro-0.29-rollout.md).
Run preview and confirmation in separate read-write Read Committed
transactions on the primary. Take contended application locks first,
including the exact grant and root, then enumerate the complete membership.
Verify that every reservation and admission writer takes the same root lock.
Refuse unsupported owners, missing admissions and sets outside 1–100 distinct
members. Never split one stop across guards.

At preview call `lockWorkflowInstancesTx` once. Read each ingest through
`lookupReviewedStepTx` and retain the generation-zero, creation-time,
delegation and permission checks. Persist each `WorkflowExpectation`
(name, id, generation and incarnation UUID) with the private impact digest.
Version the preview encoding and expire old previews lacking that proof.
Preserve lookup of committed receipts. At confirmation compare the locked
member set and root revision, then pass the saved expectations to
`withExpectedWorkflowsTx` once. Recheck ingest, impact, permissions and
expiry under the guard. Publish the receipt, audit and `setRootControlTx`
together, preserving the active limit. Keep the callback free of external
effects, workflow mutations and further contended locks.

A guard refusal skips its callback but leaves earlier writes in the
transaction. Roll back provisional work and retain only intended denial
evidence. Verify commit from a fresh receipt read after a lost response.
Race rotation, same-generation recreation, collection, a busy member,
revocation and a hidden child on a shared root. Prove a refused stop
leaves the root unchanged and publishes no success receipt. With two
connections show that a writer cannot replace a guarded member before commit.

Use bounded mutation capacity separate from inspection reads and worker
dispatch. After a simulated lost reply, retry the same request
and observe a single revision increase. Prove accepted work can still settle and fresh
admission fails. No command is allowed through the WebSocket.

For effects owned by another transaction persist a recoverable intent and stable owner
operation key before dispatch. Claim with a fenced owner, check authority again before
any new dispatch and reconcile through the owner's retained receipt after restart.
Return accepted, refused, in progress, unresolved or final outcomes with a lookup link.
Never infer failure from timeout or success from a matching state alone. Exercise a
synthetic interrupted owner in the real receipt store before releasing this adapter to [Plan 172](../plans/172-list-and-resolve-pending-agent-approvals-under-operator-authority.md).

### M2. A run and its eligible descendants can be cancelled without touching a successor.

Add `cancel-run`. Read the owner facts from `shikigami-core/src/Shikigami/AgentRun/Relations.hs`
before display filtering. Resolve generation, verified children, worker sessions, root sharing
and accepted operations. Test a hidden child beyond the first page and a child admitted
after preview. In both cases refuse the changed or unauthorized set before any effect
without returning hidden identities, counts or reasons.
Reject unsupported owners, stale or partial evidence and missing
descendant grants before issuing cancellation. Never stop a shared root implicitly.

Use `Keiro.Workflow.previewWorkflowCancellation` for each eligible target.
Check the reviewed target and any parent and result step against verified
delegation evidence. Bind both incarnation and generation. Persist the full
`CancellationRequest` with a distinct stable UUID per target, safe
attribution and the enclosing command reference before dispatch. Call
`cancelReviewedWorkflow` only under authorized dispatch. It cancels one
workflow. Shikigami owns descendant enumeration and orchestration.
Never substitute `cancelWorkflow` or update framework tables directly.

Require a matching `CancellationAccepted` or `CancellationReplayed` receipt
before attributing a stop. Store the original marker and parent delivery
outcome, including withheld delivery. Test parent and target rotation,
collection and reuse, already-terminal targets and conflicting UUIDs.
Stale reviews require a fresh preview and confirmation. Never retarget.

Test response loss both before and after owner commit. Exact request
replay can recover the original receipt, but can also perform the first
dispatch. Keep `mayDispatchTx` closed on expired claims. Treat any retry
as a potential write. Require a separate dispatch fence, fresh authority
and the identical saved request. Settle only from the matching owner
receipt. Revoke authority before recovery with no receipt and verify
the operation stays unresolved without cancelling work. Keep M2 open
until safe recovery is demonstrated.

Serialize cancellation against new child admission. In
`shikigami-core/src/Shikigami/Agent/Delegate.hs` test the gap between reserving a slot,
spawning the child and admitting input. Require each racing spawn to be rejected or
covered by freshly reviewed scope. A reservation alone is insufficient proof of a child.
If [Plan 172](172-list-and-resolve-pending-agent-approvals-under-operator-authority.md)
M2 has landed, race a review decision against cancellation and verify both receipts
against the same wait. Otherwise register that scenario for the review owner.

Record per-target outcomes including
already completed and unconfirmed downstream effects. Reconcile partial completion instead
of issuing a new blanket cancellation. Test direct, delegated and nested approval waits,
completion racing cancellation, restart midway and an accepted external effect whose
receipt arrives later. Follow [workflow versioning](../workflow-versioning.md) for any
durable body or journal change and test both sides of each required patch.

### M3. Eligible worker recovery and disabled controls are distinguishable to clients.

Route `CancelWorker` through the existing revision and owner epoch checks.
For handoff recovery, `resumeHandoff` in
`shikigami-core/src/Shikigami/WorkerSession/Handoff.hs` loads the current transfer.
Add a guarded owner entry through the same command authority. Bind the preview to the
session, revision, owner epoch and retained transfer operation id. Check these inside
the owner's transition before any new fencing or publication. Retain the existing
transfer identity through recovery. Race a replacement handoff after preview and require
no effect on the successor. Keep reconciliation disabled and M3 open until this passes.
Verify fresh, stale and duplicate cases in `shikigami-core/test-postgres/Shikigami/WorkerSessionSpec.hs`.
Publish safe receipts through the attention provider when installed. Test an operator with
audit access but no command rights and another with the opposite permissions.

For each target return eligibility and a safe disabled reason for unsupported pause,
resume, retry or reconciliation. Do not present root stop as pause, replay an uncertain
tool call or mark an effect settled without a retained owner receipt. Broader lifecycle
operations need their own owner semantics and tests before they can be enabled.


## Concrete Steps

Work from the repository root. Initialize an empty schema checkout and run the remaining
commands in the development shell.

```bash
git submodule update --init
nix develop
```

Migrations `0062` and `0063` already provide receipts and root grants.
Check `shikigami-migrations/sql-migrations/manifest` and reuse the existing
reviewed JSON where possible. If new storage is needed, scaffold a separate
additive migration with a new name and leave published SQL unchanged.

Qualify objects with `shikigami`. Append the final SQL file's SHA-256 checksum, two spaces
and basename to `shikigami-migrations/sql-migrations/migrations.lock`. Review the regenerated
`shikigami-migrations/expected-schema.txt`. The first run can report the old embedded snapshot.
The rebuilt unflagged checks must pass. Test both empty and populated databases.

```bash
SHIKIGAMI_REGENERATE_EXPECTED_SCHEMA=1 cabal test shikigami-migrations-smoke --test-show-details=direct
just migration-schema-isolation
cabal test shikigami-migrations-test shikigami-migrations-smoke --test-show-details=direct --test-options='--num-threads=1'
```

Register `shikigami-server/test/Shikigami/OperationsControlSpec.hs` in `shikigami-server/shikigami-server.cabal`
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
cabal test shikigami-workers-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-migrations-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
just keiro-gate api-baseline-v1
```

Expect PASS from each suite and a successful boundary check. Record the observable results
and any outstanding limitations here. Use only disposable credentials and migrated fixtures.


## Validation and Acceptance

Use the listening fixture and migrated store for M1, then rerun on the production mount
when available. Include read-only receipt cases and isolated command cases in
`tests/operations/`. Test that the attention provider withholds receipts without current
receipt access, using the combined feed once installed. Test wrong principal,
cross-deployment replay, stale revision, expiry, missing confirmation, conflicting reuse,
revocation after preview, audit-store failure and simultaneous submissions. Interrupt before
and after owner commit. Require one effect, a recoverable id and correct attribution.
Confirm a late settlement remains visible after cancellation and no ordinary workflow is
starved. Disabled controls must refuse direct requests as well as report unavailability.


## Idempotence and Recovery

Close new writes first. Keep receipt lookup and safe reconciliation available. Resume
interrupted operations by their stored identity. Never refund a held amount, clear a receipt
or unstop a root as a rollback. Retain old decoders and test disabling the new service
against the additive schema.


## Interfaces and Dependencies

Own the command state machine, audit and preview storage, mutation limits, receipt provider,
and shared migration coordination. [Plan 172](../plans/172-list-and-resolve-pending-agent-approvals-under-operator-authority.md) owns the review-specific guard and decision. Register
it through the same closed dispatch boundary. Document support and rejection cases in
[operator procedures](../operations/operator-cli.md) and the operations contract.

Use the server route and capability registry in `shikigami-core/inspection/Shikigami/Inspection/Operations.hs`
from [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) M1. Add the feature's HTTP schemas, live messages where applicable and sanitized
examples to `contracts/operations/v1/` in the same change. Exercise them through the standalone
client. Preserve earlier v1 consumers under [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md). Run against the isolated
host first. If the M2 production mount is already present, repeat there before acceptance.
Otherwise register the same checks for the host's M2 integration run. Keep console code and UI dependencies outside the server.

Revision 2026-12-27. Add receipt recovery after reload, batch receipt reads and paginated audit. This keeps the UI and server on one HTTP contract.

Revision 2026-12-27. Bind confirmation to one preview and require owner checks for
delegation and handoff changes. The existing session-only recovery can select a successor.

Revision 2026-12-28. Bind root stops and cancellations to Keiro 0.29
incarnations and test recovery without granting a lost claim fresh authority.
