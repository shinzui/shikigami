---
id: 30
slug: expose-agent-operations-for-shikigami-ui-from-observation-through-production-supervision
title: "Expose agent operations for shikigami-ui from observation through production supervision"
kind: master-plan
created_at: 2026-12-27T16:08:10Z
intention: "intention_01maw431bfe4v8z1j2hrvzff6f"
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
      note: "Apply the shared HTTP standards across the operations contract and release gate."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      mode: "update"
      note: "Coordinate early fixtures, verified delegation evidence and cross-feature checks before qualification."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T18:29:05Z
      mode: "implement"
      note: "Start the scoped operations host and independent contract checks in Plan 167 M1."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:04:36Z
      mode: "implement"
      note: "Track four upstream workflow requests and the remaining observation and supervision gates."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T19:09:41Z
      mode: "update"
      note: "Map four completed Keiro requests to Shikigami integration and release checks."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T19:18:51Z
      mode: "implement"
      note: "Qualify fleet batches and shared refreshes and begin verified delegation reads."
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      verdict: "approved"
      note: "Verified seven child registrations, milestone order, ownership and mounted release gates."
---

# Expose agent operations for shikigami-ui from observation through production supervision

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

Give a dedicated `shikigami-ui` enough information and authority to operate a deployment
without database access or knowledge of workflow internals. An operator can find a delayed
run, follow its children, see the time and budget consumed, decide a pending review or stop
eligible work, and later verify who acted and what actually happened.

Shikigami owns the backend, permissions, versioned HTTP and WebSocket contracts, examples,
consumer tests and deployment guidance. The future UI owns screens and navigation. Leave
the generic runtime console at `mori://shinzui/keiro-ui` independent. No changes there, shared
frontend dependency, new browser application, live deployment or replacement of existing
operator tools belong to this plan.

The first handoff to the UI team is a standalone HTTP schema, socket schema, example
messages and a working client. A reader selects a deployment, discovers capabilities,
pages the fleet, opens one run and subscribes only to visible panels. A supervisor uses
a separate preview and confirmation request, then follows the receipt to the owner's
outcome. Every screen can recover through a fresh read.


## Decomposition Strategy

Start with one authenticated client reading its available capabilities. Bring the
[Plan 29 graph](29-subscribe-to-live-agent-task-graphs.md) across that boundary as the first live
example. Separate fleet discovery, investigation and resource reporting because they have
different data owners, pagination rules and costs. Establish command receipts with a real
stop operation before using them for approvals. Approval expiry and competing decisions
need a separate proof. Test the combined product through the deployed interface last.

**Observe.** EP-1 to EP-4 cover the overview, agents, runs, live execution, retained history,
resource use and advisory attention. [ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md) and [ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) separate lifecycle from evidence.
A current wait, a delegated child and a historical event answer different questions.

**Supervise.** EP-5 and EP-6 add attributed controls, an approver inbox and operation history.
Keep review authority separate under [ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md). Require fresh exact permission and a recorded
decision under [ADR 66](../adr/0066-worker-commands-require-retained-scopes-and-fresh-exact-authority.md) and [ADR 123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md). An advisory finding cannot authorize an action.

**Operate in production.** EP-7 exercises a real gateway, mixed clients, upgrade, rollback,
revocation, audit, failover and capacity limits. [ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) protects ordinary workflows from
inspection load. [ADR 153](../adr/0153-shikigami-owns-a-dedicated-agent-operations-contract.md)
records the dedicated contract. Follow `mori://shinzui/keiro/okf/adrs/concepts/ADR-28`
for supported owner operations and `mori://shinzui/keiro/okf/adrs/concepts/ADR-56` for bounded
live reads. A stream of runtime events would expose internals and miss retained evidence.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Serve a versioned operator contract and scoped live graphs | [docs/plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) | None for M1. [Plan 166](../plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md) accepted for M2 | None | Complete |
| 2 | Discover agents and follow authorized runs across the deployment | [docs/plans/168-discover-agents-and-follow-authorized-runs-across-the-deployment.md](../plans/168-discover-agents-and-follow-authorized-runs-across-the-deployment.md) | EP-1 M1 | None | Complete |
| 3 | Trace delegated work and inspect retained execution timelines | [docs/plans/169-trace-delegated-work-and-inspect-retained-execution-timelines.md](../plans/169-trace-delegated-work-and-inspect-retained-execution-timelines.md) | EP-2 M1 | None | Complete |
| 4 | Report live resource use and surface work needing attention | [docs/plans/170-report-live-resource-use-and-surface-work-needing-attention.md](../plans/170-report-live-resource-use-and-surface-work-needing-attention.md) | EP-2 M1 | EP-3 | Complete |
| 5 | Control agent work through attributed commands and durable receipts | [docs/plans/171-control-agent-work-through-attributed-commands-and-durable-receipts.md](../plans/171-control-agent-work-through-attributed-commands-and-durable-receipts.md) | EP-1 M1 for M1. EP-3 M1 also required for M2 | EP-2 discovery | Complete |
| 6 | List and resolve pending agent approvals under operator authority | [docs/plans/172-list-and-resolve-pending-agent-approvals-under-operator-authority.md](../plans/172-list-and-resolve-pending-agent-approvals-under-operator-authority.md) | EP-5 M1 | EP-4 | Complete |
| 7 | Qualify the shikigami-ui contract and production operating limits | [docs/plans/173-qualify-the-shikigami-ui-contract-and-production-operating-limits.md](../plans/173-qualify-the-shikigami-ui-contract-and-production-operating-limits.md) | EP-1 through EP-6 complete | None | Complete |


## Dependency Graph

Begin with EP-1 M1. Its verifier, policy, scoped route registration, contract and loopback
client are independently testable. [Plan 166](../plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md)
delivered the authenticated listener and resource limits. EP-1 M2 binds the operations routes
to that listener and proves graph recovery.

EP-2 and EP-5 can start after EP-1 M1 using the same test host. EP-2 M1 provides verified
run lookup and bounded selection for EP-3 and EP-4, which can then proceed independently.
EP-4 can use EP-3 links when present. EP-5 M1 uses owner coordinates directly and benefits from
EP-2's discovery examples. EP-5 M1 supplies preview, admission, audit and receipt lookup for
EP-6, including recovery after interrupted dispatch. EP-6 can test its own list before
integrating with EP-4's attention view. EP-5 M2 also needs EP-3 M1's verified parent and
child generations. EP-6 can proceed even if cancellation is blocked.

Prefer completing Observe first, then Supervise. Use the EP-1 M1 host for eligible owner work
while EP-1 M2 integrates the listener. Prove all registered routes on the production mount
before declaring either release ready. EP-1 M2 runs the accumulated checks on the
listener. Each feature accepted later repeats its checks there. The last participant
to land runs each paired check below. EP-7 requires all six children complete and owns
the combined production rehearsal. Keep any real managed deployment a separately evidenced decision.


## Integration Points

Use a leading major version on every new operations HTTP path and WebSocket upgrade.
There is no previous deployment of this contract to support. Publish only the version-first
paths in the gateway, examples, generated clients and conformance tests.

**Contract and host.** EP-1 owns `/v1/shikigami/ops`, operator identity and grant revisions,
opaque references, cursors, limits, safe errors, capability discovery, socket framing and
the test client. It integrates `shikigami-core/inspection/Shikigami/Inspection/Runtime.hs`,
`shikigami-server/src/Shikigami/Inspection/Server.hs` and server boot. Other children supply
typed handlers and feature-specific examples in `contracts/operations/v1/`. EP-1 assembles
their schemas and examples into a standalone release artifact, inventories it in
`api-baseline/surfaces.dhall` under [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) and owns compatibility checks. EP-7 verifies the
artifact from outside the process. No generic inspection credential reaches the new routes.

EP-1 M1 creates `tests/operations/`, the contract recipe in `justfile`, the independent
client and the shared fixture in `shikigami-server/test/`. Each feature extends the typed
tree, client and HTTP cases together. EP-1 M2 adds separate HTTP and socket baseline
checks. EP-7 adds the gateway runner and qualification recipe, then reuses the same cases.

Apply `mori://shinzui/haskell-jitsurei/docs/api-overview` across EP-1 through EP-7.
Generate OpenAPI 3.1 from the served Servant records. EP-1 supplies the common HTTP
rules for every child. Require Relay connections for growing lists, matching batch
lookups and typed problem responses with the documented Relay 400 exception.
EP-5 adds a scoped history of the caller's own receipts so a reload after submission
does not require a second command. EP-7 verifies these contracts on the wire.

**Read models.** EP-1 defines resource reference types and exact access checks. EP-2 owns fleet
selection and agent summaries. EP-3 owns related-work edges,
timeline and evidence references. EP-4 owns usage projections and the attention feed.
EP-6 contributes authorized review rows and EP-5 contributes command outcomes through
registered providers. EP-1 owns the provider interface and shared registrations in Cabal
and test entry points. Keep optional pack implementations in their packs under [ADR 143](../adr/0143-keep-the-v1-flow-pack-constructor-stable.md).
EP-1 M1 owns the optional observation service in `shikigami-core/src/Shikigami/Flow/Pack.hs`
and passes registrations, catalog and directory from server boot at M2. EP-3 supplies machine
observations and EP-4 supplies watchdog observations. EP-2 follows a parked run from list
to detail. EP-3 compares execution and approval waits with EP-1's graph. EP-4 verifies
that a hidden child cannot change visible counts or costs. Test EP-4 with EP-5 and EP-6
providers for removal, expired grants and unavailable sources.

EP-3 M1 owns verified delegation links in `shikigami-core/src/Shikigami/AgentRun/Relations.hs`.
EP-5 M2 consumes the owner evidence before display filtering and adds the guard against new
children at commit. Test that a hidden affected child prevents cancellation without
disclosing its identity.

**Writes.** EP-5 owns the command protocol and receipt storage. EP-6 owns review-specific
evidence, decision races and notification deduplication. EP-5 verifies a lost reply after
a committed root stop before EP-6 attempts the same recovery with a parked review. Each
owner adds its own migration once. EP-5 coordinates manifest, lock and expected schema
merges in `shikigami-migrations/`. Earlier plans can land independent migrations first.
Allocate each number against the latest manifest and regenerate on the merged schema.
Follow [workflow versioning](../workflow-versioning.md) for any changed durable step.
Never edit published migrations or a running journal.

EP-5 owns the command target links supplied through EP-1's provider interface. EP-2
includes eligible root and run targets in admitted detail, EP-3 includes worker targets
in authorized relations and EP-6 supplies its own review targets. Test navigation from
a real detail response to preview without guessing identifiers. Recheck the full scope
on confirmation.

**Workflow ownership.** The [pinned Keiro 0.29.0.0 release](../dependency-cohort.md)
provides all four requested operations in `mori://shinzui/keiro/packages/keiro`.
Use [ADR 155](../adr/0155-one-module-builds-every-workflow-id.md) for workflow identities.
Each consumer must demonstrate the following behavior on Shikigami's migrated fixtures.

| Completed Keiro request | Consumer | Shikigami acceptance |
|---|---|---|
| `mori://shinzui/keiro/okf/improvement-requests/concepts/IR-75` | EP-2 M1 uses `lookupCurrentWorkflowsSession` | Read headers and eight selected steps in one statement per bounded batch. Verify admission, visibility, lifecycle and query counts before releasing selection to EP-3 and EP-4. |
| `mori://shinzui/keiro/okf/improvement-requests/concepts/IR-76` | EP-5 M1 uses `lockWorkflowInstancesTx` and `withExpectedWorkflowsTx` | Hold every reviewed incarnation and generation through the root stop, audit and receipt commit. Serialize grants and membership changes locally. |
| `mori://shinzui/keiro/okf/improvement-requests/concepts/IR-77` | EP-5 M2 uses `previewWorkflowCancellation` and `cancelReviewedWorkflow` | Fence new children, authorize every affected target and recover each exact owner receipt without touching a successor. |
| `mori://shinzui/keiro/okf/improvement-requests/concepts/IR-78` | EP-6 uses `reviewAwakeable` in M1 and `prepareGuardedAwakeableSignal` in M2 | Bind a suspended review privately. Race remote, local and timer decisions and confirm one committed winner before reporting success. |

Follow the [0.29 rollout](../operations/keiro-0.29-rollout.md) before enabling writes.
EP-7 verifies the upgrade through migration `0037` with matching writers and collectors
and restores the receipts with their owners. Keep unqualified controls disabled.
EP-6 owns the decision check for a cancelled approval.
Whichever of EP-5 M2 and EP-6 M2 lands second races cancellation and resolution
against the same wait and verifies both receipts against the owner. General retry,
pause and resume are outside the initial command set.

**Release evidence.** EP-7 owns the operating guide, compatibility matrix and integrated
trial. Observe requires a restricted account to find and follow its own work after a lost
frame. Supervise requires another operator to decide a review once, see it leave the inbox
and verify the resulting workflow and audit trail. Test a refused action alongside success.
Production requires the same sequence through the gateway under load and across restart,
without relying on either UI repository.


## Progress

2026-12-28. All seven children are complete for the stock profile.
The [handoff](../operations/shikigami-ui.md) and
[release evidence](../evidence/operations/README.md) cover observation,
supervision, load, upgrade and recovery. No managed rollout was made.
The optional workspace transfer path requires its own qualification.

## Surprises & Discoveries

The operations prefix branches outside the native router. Enforce
the same Host check before authentication and upgrade on that branch.
The load gate also found a view left behind when two subscribers
disconnected during shutdown. Finalize every subscription even if
an earlier sampler join is interrupted.

The same worker session can serve a later assignment within one epoch.
Keep the prior result visible without transferring control over its
successor. A worker relation directs the client back to its owning
run to discover candidate operations. Recheck on preview and admission.


[FRIC-165](../friction-log/165-fleet-lifecycle-reads-require-one-workflow-owner-query-per-run.md)
and [FRIC-166](../friction-log/166-reviewed-generations-cannot-be-held-through-a-resource-transaction.md)
both exposed missing workflow operations in the previous release. The new fleet
read gives a consistent observation. A stop needs a separate guard that also
detects deletion and recreation at generation zero. Neither operation proves
that Shikigami found every affected child.

Keiro can recover a cancellation receipt by resubmitting the exact request.
That call can also execute a first cancellation. EP-5 must keep recovery after
a lost dispatch claim separate from permission to issue a new effect.

The [HTTP history](../capabilities/http-agent-run-lifecycle.md) lists request acceptances.
It omits non-HTTP work and some status reads can reconcile dead letters. The fleet therefore
needs an explicitly read-only admission path. The [watchdog](../capabilities/active-work-watchdog.md)
ships with a distribution. Its absence must remain distinguishable from an empty inbox.

The locked resource root records its revision and reservations. Its origin
identifies the first workflow. A reservation alone cannot prove admission.
A file grant checked at request entry also cannot establish authorization
inside an independently committing database transaction. Keep the receipt
reader independent of submission.

## Decision Log

2026-12-27. Build one dedicated consumer contract for `shikigami-ui` and leave the generic
runtime UI independent. A contract client can validate the backend before the browser exists.

2026-12-27. Split read authority, evidence access and action permission. A graph viewer may
see that a run needs review without discovering the private request or gaining authority
to decide it. Only advertise recovery operations their owners can fence and reconcile.

2026-12-27. Share verified delegation facts between investigation and cancellation.
The command owner must account for hidden and newly admitted children even when the
operator can see only one page. Keep root stop and approvals independent of that gate.

2026-12-28. Retain the milestone order. Keiro supplies the workflow checks.
Shikigami still owns membership, authorization, attribution and recovery.
Require the first mounted consumer proof at each handoff.


## Outcomes & Retrospective

The [versioned contract](../../contracts/operations/v1/README.md)
can be consumed independently of either UI. The same packaged
scenario passed through the gateway and from the kit outside the
checkout. The stock profile sustained two operators with four views.
It recovered command history, the original decision and cancellation
evidence across restart and a populated restore. Qualify other packs
and higher limits before enabling them. [ADR 153](../adr/0153-shikigami-owns-a-dedicated-agent-operations-contract.md)
records the authority, listener, recovery and release boundaries.

The recurring workflow ownership friction in FRIC-165 and FRIC-166
was resolved through the four upstream operations listed above.
The watchdog fixture ownership issue in FRIC-167 is resolved.
The two environment issues in FRIC-168 and FRIC-169 have bounded
workarounds in Plan 173. Recreate an affected guest and use the
headless browser shell. Neither workaround relaxes verification.

Revision 2026-12-27. Apply the shared HTTP standards across the operations contract and release gate. This keeps the UI and server on one HTTP contract.

Revision 2026-12-27. Move shared fixtures to the first consumer and make delegation proof
an explicit cancellation prerequisite so each milestone has a runnable acceptance path.

Revision 2026-12-28. Replace four upstream waits with consumer checks and
update the production rehearsal for the pinned Keiro release.
