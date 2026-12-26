---
id: 165
slug: watch-a-bounded-run-graph-through-shared-streamly-updates
title: "Watch a bounded run graph through shared Streamly updates"
kind: exec-plan
created_at: 2026-12-26T21:25:26Z
intention: "intention_01mat3wywqe16btdr1h4vwze1e"
master_plan: "docs/masterplans/29-subscribe-to-live-agent-task-graphs.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T21:25:26Z
---

# Watch a bounded run graph through shared Streamly updates

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Run `shikigami local runs watch RUN-ID` to see the current dependency graph and changes until a run
finishes or the viewer leaves. With `--json` each line is a complete machine-readable frame. A later
network adapter can use the same subscription without importing the CLI.


## Progress

- [ ] M1. An authorized snapshot and a sequence of changes reconstruct the same bounded graph.
- [ ] M2. Two viewers converge through one bounded Streamly producer even with missing wakes.
- [ ] M3. The local command prints a snapshot, changes and a final status and exits cleanly.


## Surprises & Discoveries


## Decision Log

2026-12-26. Use a serial Streamly producer per distinct authorized view. Share the resulting changes
through bounded subscriptions. A durable owner read is the source of truth. Wakes reduce latency and
periodic checks repair missed notifications.


## Outcomes & Retrospective


## Context and Orientation

Start after [Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) M2 provides
`explainRun` in `shikigami-core/src/Shikigami/AgentRun/Explanation.hs`. That read joins admission and
lifecycle in `shikigami-core/src/Shikigami/AgentRun/Index.hs` and
`shikigami-core/src/Shikigami/AgentRun/Status.hs` with
`shikigami-core/src/Shikigami/Approval/Observation.hs` and
`shikigami-core/src/Shikigami/Execution/Observation.hs`. A task here is a confirmed run, execution,
operation or wait from that read. A directed edge goes from the waiting task to its dependency. A parent
link alone cannot prove a wait. A generation distinguishes successive instances under a reused workflow
identity.

[ADR 21](../adr/0021-operator-verbs-wrap-the-owning-library.md) and
`mori://shinzui/keiro/okf/adrs/concepts/ADR-28` require supported owner reads.
[ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md) defines lifecycle
precedence. Avoid the reconciliation write described by
[ADR 50](../adr/0050-run-status-reconciles-retained-dead-letters-through-the-released-read-api.md).
[ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md) keeps review tokens private.
[ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) restricts
administrative display to metadata and isolates transport.
[ADR 145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md) and
[ADR 146](../adr/0146-shell-completion-is-offline-bounded-and-routed-through-the-front-door.md) place
the command and its offline completion in the local plane.
`shikigami-core/src/Shikigami/Execution/SelectionRuntime.hs` already uses Streamly for model events.
Keep this stream independent of model execution.


## Plan of Work

### M1. An authorized snapshot and a sequence of changes reconstruct the same bounded graph.

Create `shikigami-core/src/Shikigami/AgentRun/TaskGraph.hs`. Project a successful explanation to a typed
graph with root, lifecycle, coverage, stable node keys, state, reason, optional deadline and confirmed
edges. Include owner kind, stable identity and generation in keys. Require both endpoints to be visible.
Apply the caller's trusted display policy before deriving counts, coverage, cached values or changes.
Keep local hints only when the owner can prove them now. For the administrative variant disable inbox
reads and strip action hints, paths, raw errors, request text and private identifiers at the producer.
Do not let the client select a stronger policy.

Keep the explanation's bounds of 100 nodes and eight levels including the root, together with its page
and association budgets. Bound edges and encoded output too. Preserve explicit partial and unknown
states. Do not infer completion from a disappeared node. Use a fresh snapshot on changed root generation
or incomplete coverage that makes removals ambiguous. Replace old hints when a view goes stale. Emit a
terminal graph only on confirmed terminal lifecycle.

Define a snapshot with stream instance and sequence, and an atomic update with base sequence, next
sequence, changed graph metadata, node and edge removals and upserts. Sort deterministically. Ignore
observation time alone for equality. Require an exact base match. In
`shikigami-core/test/Shikigami/AgentRun/TaskGraphSpec.hs` check that applying changes reproduces the
next visible graph, including simultaneous removals and additions. Exercise cycles, missing links,
changed generation, hidden branches, equal timestamps with different states and timestamp-only
refreshes.

Reuse the sorted keys, confirmed edges and optional evidence reader from the explanation. Require
current owner evidence for every visible dependency and local action. Reuse the two-reader test in
`shikigami-core/test-postgres/Shikigami/AgentRun/IndexSpec.hs`
and verify that the metadata path requires neither inbox access nor a usage query. If
[Plan 164](../plans/164-run-speculative-summaries-alongside-foreground-skill-work.md) is available,
watch its held-provider fixture. Add an edge only for a confirmed foreground wait and remove it on
release or loss of that generation's evidence.

### M2. Two viewers converge through one bounded Streamly producer even with missing wakes.

In `shikigami-core/src/Shikigami/AgentRun/Watch.hs` accept a scoped reader, validated limits, clock and
wake source. Use `Streamly.Data.Stream.unfoldrM` for serialized refresh steps and
`Stream.fold Fold.drain` over `Stream.mapM` for publication, from
`mori://composewell/streamly/packages/streamly-core`. Put acquisition and teardown outside the stream in
a bracket. Declare direct `async` and `stm` dependencies where used in
`shikigami-core/shikigami-core.cabal`. Keep WAI, WebSockets and inspection packages out of the domain
library.

Scope a registry to one host and store. Normalize the run id, trusted visibility scope, local evidence
source and view options into its key. Cap active views, subscribers, concurrent reads, read duration,
queued frames and bytes. Use a supervised worker per active key, a shared last visible snapshot and a
bounded STM queue per subscriber. Attach before the initial read. In one transaction register a joining
subscriber and enqueue the current snapshot or wait for the first publication. Never deliver a delta
first. Commit cache replacement and nonblocking queue offers together. Overflow invalidates that
subscriber's pending deltas and signals resynchronization out of band. A slow consumer cannot hold up
the others.

While at least one view exists, have one scoped pump call `Keiro.Wake.wakeSignalFromStore` and
`waitForWake` in `mori://shinzui/keiro/packages/keiro`. The wait consumes notifications on its cursor.
Broadcast a coalesced dirty epoch to all live keys. Sample it before reading and retain changes during
the read for the next allowed refresh. Throttle bursts, never overlap reads for one key and refresh on a
finite fallback timer even when the epoch is unchanged. Missed notifications and time-based deadlines
must both converge. Convert transient failures into a bounded stale status without actions and recover
with a fresh snapshot. Bound retries and report permanent errors separately. Propagate asynchronous
cancellation.

Extend `shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs` with two subscribers to a suspended
approval. Resolve it through its owner while the inbox file remains. Suppress notifications with
`Keiro.Wake.neverWake` and drive the refresh clock. Both views must remove the action on the next
successful poll. Count reads, test a wake during sampling, force one queue to overflow, and join all
workers on last detach, terminal delivery or cancellation. Ensure a simultaneous new attach cannot
inherit a retiring worker.

### M3. The local command prints a snapshot, changes and a final status and exits cleanly.

Expose only the necessary watch interface through the core library. Extend `runsParser` in
`shikigami-agent/src/Shikigami/Agent/Command.hs` before the positional fallback, and `RunsQuery` and
`runLocalRuns` in `shikigami-agent/src/Shikigami/Agent/Command/LocalRuns.hs`. Use the same store
lifetime as explain. Render the first graph and meaningful state changes in text. Flush one versioned
JSON object per line in JSON mode, diagnostics on stderr. On overflow announce resync and attach for a
new snapshot. Emit the final state before closing. Distinguish a failed run from failure to watch it.
Interrupt or a broken pipe releases only the subscription.

Update `localVerbs` in `api-baseline/surfaces.dhall`, [local operator usage](../user/local-operator.md)
and the tests in `shikigami-agent/test/Shikigami/Agent/CommandSpec.hs` and
`shikigami-agent/test/Shikigami/Agent/FrontDoorSpec.hs`. Check both entry points, offline completion,
existing positional detail and malformed ids. Document snapshot replacement, sequence gaps, terminal
handling and the visibility key in an ADR.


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
cabal test shikigami-agent-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Run core for M1, add PostgreSQL for M2 and run all three for M3. Expect `PASS` from each suite. In a
disposable local environment with a suspended approval, set RUN_ID to its admitted run id and start the
viewer before resolving the approval in a second terminal.

```bash
shikigami local runs watch "$RUN_ID" --json
```

Expect a snapshot first, a changed wait after resolution and a confirmed terminal state last. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to the exported interface and verb. Run the
gates against the clean committed candidate.


## Validation and Acceptance

Observe one initial read for two simultaneous identical subscribers and at most one in flight per key. A
different authority must use a separate view. A burst during a read causes a bounded follow-up, an
unchanged poll emits no delta and a lost wake converges within one fallback interval plus a successful
read. Replay the output in a test reducer and compare with a fresh explanation under the same scope.
Verify slow-subscriber recovery, no private data in any frame, zero reads after last release and
unchanged durable state from observation alone.


## Idempotence and Recovery

The watch has no persistent cursor. Discard a stale instance or sequence gap and request a fresh
snapshot. On shutdown cancel and join the reader and wake pump before releasing the store. Repeat
fixture tests with a fresh database. Reverting the command and producer requires no journal or schema
change.


## Interfaces and Dependencies

EP-1 requires the bounded read and local evidence rules of
[Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) through M2. Offer a scoped
subscription, next-frame read and safe release with opaque trusted scope and a pure snapshot projection.
[Plan 166](../plans/166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md) supplies the
administrative read budget and delivery limits. Pass the read operation into the producer so the same
algorithm works in both environments. No dependency on the server or inspection runtime belongs in the
local executable.
