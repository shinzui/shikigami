---
id: 169
slug: trace-delegated-work-and-inspect-retained-execution-timelines
title: "Trace delegated work and inspect retained execution timelines"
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
      note: "Specify paginated relationships, history and evidence with scoped drill-downs."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      mode: "update"
      note: "Expose verified owner links for cancellation and separate parallel waits from foreground graphs."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T19:20:08Z
      mode: "implement"
      note: "Separate current delegation evidence from the recorded blocking step."
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      verdict: "approved"
      note: "Checked delegation evidence, scope filtering, bounded history and the cancellation handoff."
---

# Trace delegated work and inspect retained execution timelines

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Follow a coordinator into parallel child agents, distinguish actual blockers from other
work and reconstruct an incident after reconnect or restart. Operators with evidence
access can verify a result without opening protected model or tool content.


## Progress

- [x] 2026-12-28. Verified direct delegation, traced waits and rotation against the
  owner. Tested the relations page and replacement stream on both hosts.
- [x] 2026-12-28. Added assignment, worker, checkpoint, handoff, resource,
  process and optional enrolled-machine relations. Tested owner projections,
  machine dispatch bindings and request budgets.
- [x] 2026-12-28. M1. A live relationship view separates delegated work, assignments and current waits.
- [x] 2026-12-28. History and evidence routes passed both host fixtures with
  restart, tied records, changing authority and garbage collection.
- [x] 2026-12-28. M2. A retained timeline survives restart and explains verified outcomes and gaps.


## Surprises & Discoveries

The foreground explanation is a path of at most three nodes. Execution observations
have limited operations and attempts. A parked approval can have a recorded
model operation on the same page. Compare only the confirmed wait edges.
The execution owner retains a position and a phase for many operations but
no timestamp of the effect. The worker result has a cursor. Neither a lease
expiry nor the current read time can fill those gaps. An old worker result
can outlive its session’s active assignment. A missing item can reflect paging or retention.


## Decision Log

2026-12-27. Add a separate relationship view and a retained activity history. Keep the
small current-wait graph and its wire format intact.

2026-12-28. Use a single-hop projection with at most 99 edges plus the root.
Recheck the selection on continuation. Reject a changed inventory, and require
a recorded step for parallel children even if one is still running. Keep the
unfiltered owner inventory independent of display and command authority.
Reviewed the compatible HTTP addition and new relations socket example.
Refreshed both provisional baselines and verified both clean.

2026-12-28. Bind the optional execution site reader to the inspection
transaction. Under [ADR 143](../adr/0143-keep-the-v1-flow-pack-constructor-stable.md)
the added service preserves both existing pack constructors. Reviewed and
pinned the additive SDK export and seven new HTTP relation kinds. Both
SDKs and both operations baselines passed. No workflow steps changed.

2026-12-28. Require both run and evidence grants to open history. Require
review permission for recorded permission transitions. Bind the evidence
lookup to workflow and admitted key, and suppress the aggregate verdict if
any call cannot be included. Keep event ids stable across host restart and
freeze membership on append. Recheck for mutation or loss on every page.
Reviewed the two compatible HTTP additions and pinned the new schema.
Both operations surfaces checked clean.


## Outcomes & Retrospective

Two proof supervisor scenarios and 14 RunIndex tests passed together. Both
hosts passed the contract tests, including tied child pagination, a hidden sibling,
alias refusal, invalidation on trace loss and live approval resolution. The 99-row request for five candidates used five batched workflow reads and
20 journal presence checks on loopback, with zero on the mounted writer pool.
The inventory checks two steps twice per candidate, at most 396 checks. It
never recurses. Each execution samples at most 32 operations, and at most four
site providers see at most 32 verified dispatches each. A missing provider or
a restricted scope cannot imply complete coverage. Native byte and deadline
limits apply to the host. All 150 machine tests and the 58 focused PostgreSQL
tests passed. No command provider is mounted. The mounted and loopback
fixtures also rejected a self-link and recovered the retained timeline after
a host restart with fresh credentials. The final focused run passed 156 cases.

The standalone client walked tied actions and 109 calls both ways, continued
an older page after an append and rejected a cursor after child reclassification.
Collection returned a gap. Pages contain at most 100 history items. In addition
to two authorization reads, evidence uses two metadata statements with a
257-row lookahead bound. History reads 257 action headers, at most 32 operation
headers, 101 attempts, 101 summaries and one validation decision, with optional
worker metadata. A truncated source yields a gap. Reuse the evidence and
current-state reads independently. The full suites passed with 655 PostgreSQL, 1,007 core,
120 server and 150 machine tests. Kernel fitness passed. The scaffold gate
initially saw unstaged changes to ordinary source files. After commit,
`just keiro-gate api-baseline-v1` passed with unchanged generated files,
a replay-neutral diff and passing conformance. No migration was needed.
The read inventory supplies candidate links for Plan 171. Confirmation still
needs a fresh locked comparison of workflow and membership evidence.


## Context and Orientation

Start after [Plan 168](../plans/168-discover-agents-and-follow-authorized-runs-across-the-deployment.md) M1 provides exact, authorized run references and bounded selection
on the [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) M1 host. Use its scope, contract client, cursors and subscription limits.

`shikigami-core/src/Shikigami/Agent/Delegate.hs` owns child creation and waiting. [ADR 23](../adr/0023-delegation-is-governed-at-the-child-spawn-boundary.md) and [ADR 86](../adr/0086-versioned-structured-coordinates-identify-delegated-and-http-runs.md) explain
the proof for delegated coordinates. `shikigami-core/src/Shikigami/AgentRun/Explanation.hs` supplies current waits.
`shikigami-core/src/Shikigami/Execution/Observation.hs` exposes bounded activity with completeness flags.
[ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) and [ADR 151](../adr/0151-summary-settlement-and-context-adoption-are-separate-decisions.md) distinguish a confirmed wait from background activity.
[ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md) governs outcomes and [ADR 10](../adr/0010-run-evidence-lifecycle-and-payloads-have-one-atomic-boundary.md) limits reconstruction of missing payloads.
Use supported owner reads under `mori://shinzui/keiro/okf/adrs/concepts/ADR-28`.

[ADR 153](../adr/0153-shikigami-owns-a-dedicated-agent-operations-contract.md) proposes an opt-in, server-only API for the future `shikigami-ui`. Paths below are
relative to `/v1/shikigami/ops`. [ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) keeps its pool and listener separate from the public
agent API. The browser never receives upstream credentials. A scope is the verified operator,
deployment, grant revision and permitted resources. Recheck it before returning protected data.


## Plan of Work

### M1. A live relationship view separates delegated work, assignments and current waits.

Add `shikigami-core/src/Shikigami/AgentRun/Relations.hs` and `shikigami-core/inspection/Shikigami/Inspection/Operations/Relations.hs`.
Expose `GET /runs/{run}/relations` and a `relations` subscription. Test one admitted
coordinator with two children in `shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs`. Confirm both
delegations from retained spawn and child records. With one awaited child, report only
the confirmed blocking edge. In `Relations.hs` return verified owner links, parent and
child generations and coverage separately from display rows. Use the paged child
inventory, current-generation spawn and result checks and instance rechecks from
`traceWait` in `AgentRun/Explanation.hs`. For parallel children require the parent's
recorded awaited step to select a unique unresolved child. With no unique proof, show
the delegations and an unknown wait. Test both cases and a child rotating during a read.
[Plan 171](171-control-agent-work-through-attributed-commands-and-durable-receipts.md)
M2 needs these facts even for branches omitted from display. If current links cannot
be proved with existing reads, add and test the required owner bindings in M1.
Never treat a parent id, deterministic candidate key or shared root as proof of waiting.
When the host command provider is installed, attach its separately authorized worker
targets and test a preview from the selected worker. No alias can substitute for one.

Apply Plan 167's Relay contract to relations, timeline and evidence. Page typed
relationship rows carrying authorized endpoints and stable row identity. Assemble the
bounded selected graph from those rows, retaining the root even for an empty page.
Use a smaller page maximum if required by the expansion budget. Test bidirectional
walks with tied keys and verify aliases never become navigation authority.

Extend through `shikigami-core/src/Shikigami/Objective/Observation.hs`, `shikigami-core/src/Shikigami/WorkerSession/Observation.hs`,
`shikigami-core/src/Shikigami/Execution/Observation.hs` and `shikigami-core/src/Shikigami/Workspace/ProcessObservation.hs`.
Represent objective assignment, checkpoint, worker handoff, tool or model operation,
resource use and execution site as distinct typed relations. For an enrolled machine
use a typed optional provider from `packs/machine-pack/src/MachinePack/Store.hs` under
[ADR 143](../adr/0143-keep-the-v1-flow-pack-constructor-stable.md). Keep stock execution independent of that pack. Use timestamps for overlap only
when both intervals are known. Show summary work as a wait only with current owner evidence.

Authorize endpoints separately. Use view-local aliases and explicit authorized navigation
references, never raw private child keys. Visit each typed identity and generation once.
Start with at most 100 visible nodes, 200 edges and eight levels per expanded selection,
with separate scan, query, byte and time caps. Omit dangling edges, flag incomplete coverage
and allow bounded continuation. Replace the visible selection on changed generation, gap
or partial refresh. Compare only the execution and approval waits supported by
`TaskGraph.project` with the owner explanation and scoped graph client. Test delegated
agent waits separately. Keep the three-node foreground format unchanged.
A live relation may vanish without erasing history.

### M2. A retained timeline survives restart and explains verified outcomes and gaps.

Add `shikigami-core/src/Shikigami/AgentRun/Timeline.hs` and `shikigami-core/inspection/Shikigami/Inspection/Operations/Timeline.hs`.
Expose `GET /runs/{run}/timeline` and `GET /runs/{run}/evidence`. Use `shikigami-core/src/Shikigami/Record.hs`
for admissions, decisions and deliveries, `shikigami-core/src/Shikigami/Execution/Transcript.hs` and owner reads
for attempts, tools, summary joins and receipts, and `shikigami-core/src/Shikigami/RunEvidence/Query.hs` for
eligible evidence. The current `findRunTransaction` fetches all calls and protected
values. Add a bounded metadata query at that owner and apply the exact evidence grant
before selecting rows. Test a run with more calls than the page limit and verify the
response and database read stay bounded.
Include approval state transitions, retries, handoffs, checkpoints,
verification and final outcome where retained. Project evidence kind, time, verifier,
safe verdict and bounded artifact metadata only with explicit evidence permission.
Exclude raw journals, arguments, content, local paths, private digests and workspace credentials.

Preserve owner sequence and event identity. Use an exclusive cursor with frozen source
bounds and deterministic tie-breaking across sources. Show source, timestamp and uncertainty.
Do not assert causality from clock order or double-count overlapping durations as elapsed time.
Refresh the head without gaps or duplicates. After disconnect, page older evidence missed by
the live client. Record explicit unavailable intervals for missing history. If the owner lacks
required durable links for new work, add them at the owner's transaction boundary and leave
historical gaps unknown. Follow [workflow versioning](../workflow-versioning.md) for any changed step.


## Concrete Steps

Work from the repository root. Initialize an empty schema checkout and run the remaining
commands in the development shell.

```bash
git submodule update --init
nix develop
```

If a new owner index or retained fact is needed, scaffold the additive migration once.
Check `shikigami-migrations/sql-migrations/manifest` first and reuse the entry on resume.

```bash
just new-migration retained-operation-links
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

Register `shikigami-server/test/Shikigami/OperationsTraceSpec.hs` in `shikigami-server/shikigami-server.cabal`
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
cabal test machine-pack-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
just keiro-gate api-baseline-v1
```

Expect PASS from each suite and a successful boundary check. Record the observable results
and any outstanding limitations here. Use only disposable credentials and migrated fixtures.


## Validation and Acceptance

Use `shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs` and `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs`
to cover a parked nested tool, simultaneous background summary, retries, uncertain effect
and verified completion. Stop and reopen the reader, merge pages through equal timestamps
and compare to owner receipts. Exercise hidden children, cycles, rotated generations, lost
notifications, garbage-collected evidence and machine provider absence. Record the maximum
page size and query count. No inaccessible branch can leak through aggregates or edges.


## Idempotence and Recovery

A client resets the selection on scope or stream change. Reopen retained history on a new
cursor. Remove the projection routes independently of graph watch. Leave additive owner facts
in place and preserve replay compatibility.


## Interfaces and Dependencies

Own relationship and timeline schemas and bounded evidence reads. Reuse [Plan 168](../plans/168-discover-agents-and-follow-authorized-runs-across-the-deployment.md) run references
and the existing `shikigami-core/src/Shikigami/AgentRun/TaskGraph.hs` projection when available. Keep topology
aliases unusable as command targets. [Plan 170](../plans/170-report-live-resource-use-and-surface-work-needing-attention.md) may link to these views but needs no traversal
to compute spending. Register machine support through the existing pack service mechanism.

Use the server route and capability registry in `shikigami-core/inspection/Shikigami/Inspection/Operations.hs`
from [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) M1. Add the feature's HTTP schemas, live messages where applicable and sanitized
examples to `contracts/operations/v1/` in the same change. Exercise them through the standalone
client. Preserve earlier v1 consumers under [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md). Run against the isolated
host first. If the M2 production mount is already present, repeat there before acceptance.
Otherwise register the same checks for the host's M2 integration run. Keep console code and UI dependencies outside the server.

Revision 2026-12-27. Specify paginated relationships, history and evidence with scoped drill-downs. This keeps the UI and server on one HTTP contract.

Revision 2026-12-27. Make the delegation proof reusable by cancellation and test parallel
waits separately from the smaller foreground graph. Bound evidence reads at source.
