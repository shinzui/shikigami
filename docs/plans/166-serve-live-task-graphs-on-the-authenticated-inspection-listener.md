---
id: 166
slug: serve-live-task-graphs-on-the-authenticated-inspection-listener
title: "Serve live task graphs on the authenticated inspection listener"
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

# Serve live task graphs on the authenticated inspection listener

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

An authorized operator can fetch a current run graph over HTTP and subscribe to updates over a WebSocket
on the existing inspection port. Reconnecting gives a fresh snapshot. The server stays responsive when a
reader is slow, and workers keep their existing inspection routes.


## Progress

- [ ] M1. A server-only HTTP read returns the same safe graph as the administrative projection.
- [ ] M2. Two authenticated sockets share one producer and recover a missed change from a fresh snapshot.
- [ ] M3. Backpressure, denial and shutdown release resources without blocking ordinary runs.


## Surprises & Discoveries


## Decision Log

2026-12-26. Mount a Shikigami-specific application on the shared listener. The existing Keiro protocol
enumerates workflows, timers and projection groups. A run graph combines several owners and requires its
own visibility rules. Preserve the native protocols and reuse the host, connection accounting and
database limits.


## Outcomes & Retrospective


## Context and Orientation

Complete [Plan 165](../plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md) first.
Its graph is a bounded view of one run, and its subscription starts with a full snapshot followed by
changes relative to a specific sequence. An administrative viewer receives safe lifecycle metadata only.

In `shikigami-core/inspection/Shikigami/Inspection/Runtime.hs`, `withInspectionRuntime` creates a
bounded pool, substitutes it into `inspectionStore`, allocates native feed handles, composes surfaces
and applies `authorizeInspection`. Today the extra applications arrive already built.
`shikigami-server/src/Shikigami/Inspection/Server.hs` passes an empty list.
`shikigami-workers/src/Shikigami/Inspection/Consumer.hs` supplies worker-local metrics.
[ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) assigns durable
inspection to the server, isolates the pool and forbids raw replay display.
[ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md) keeps approval authority
private. [ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md) retains
the owner's lifecycle.

Use the exported Compose, Feed and Budget modules from `mori://shinzui/keiro/packages/keiro-ops-http`.
Follow `mori://shinzui/keiro/okf/adrs/concepts/ADR-56` for bounded reads and schema checks. The snapshot
and poll recovery precedents are `mori://shinzui/keiro-ui/okf/adrs/concepts/ADR-2` and
`mori://shinzui/keiro-ui/okf/adrs/concepts/ADR-12`. A socket sequence has meaning only for one live
stream instance.


## Plan of Work

### M1. A server-only HTTP read returns the same safe graph as the administrative projection.

Factor a scoped extra-surface factory inside `withInspectionRuntime` after allocating the inspection
store and Keiro feed handle. Preserve the existing entry point for current callers. Bracket the server
graph registry inside the feed lifetime, around the listener. Supply only the dedicated inspection
store, validated settings and budgeted read operations. Keep the worker path unchanged. In
`shikigami-core/inspection/Shikigami/Inspection/TaskGraph.hs` create a `MountedSurface` with
`mkSurfacePrefix "shikigami"` through `composeSurfaces`. The application receives the remaining path
after prefix removal.

Allow the precise `GET /shikigami/runs/{runId}/graph` metadata path in `metadataRead`. Parse a single
valid run id and reject unsupported methods, flags and extra segments. Require the existing
administrative bearer credential and Origin policy, including with write credentials. Offer no mutation.
Bound request and response size, validate the expected schema and load the restricted
[Plan 165](../plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md) projection through
the inspection pool. Use `Feed.handleBudget` and `Feed.checkFeedSchema` under the read deadline. Arrange
one admission per read, avoiding nested acquisition through `boundedCompanion`. Keep the response
delivery deadline separate from database work.

Extend `shikigami-server/test/Shikigami/InspectionHttpSpec.hs` with a suspended approval. Compare a
native HTTP response against the same restricted graph from
[Plan 165](../plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md). Check missing
credentials, bad origins, malformed input, unavailable run, timeout, size refusal and schema failure.
Ensure a disabled listener and the worker role cannot serve this graph. Check the application listener
and existing native feeds are unchanged.

### M2. Two authenticated sockets share one producer and recover a missed change from a fresh snapshot.

Mount `/shikigami/ws` through the same exact metadata allowlist. Check bearer credentials before upgrade
and enforce the allowed Origin policy in the surface. Reject credentials in query parameters. Use
`Feed.withFeedConnection` around the connection lifetime. Check the schema under read admission at
connection time and at every refresh including timer-driven repairs. Never hold read capacity while
waiting for a client. Supply
[Plan 165](../plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md) with the dedicated
store, restricted scope and a budgeted reader. The server owns a single registry shared across
connections.

Define a versioned JSON protocol. A `subscribe` names a connection-local subscription id and one run.
Send `snapshot` with stream id, sequence and graph before `update` with base and next sequence. A full
replacement invalidates earlier state. Require a new snapshot after a gap, lost instance, overflow or
reconnect. Allow `unsubscribe` with explicit acknowledgement, ping/pong and safe error or close frames.
Bound identifiers and reject duplicate active ids, unknown versions and client-supplied scope. An
unsubscribe atomically detaches the subscriber and purges pending frames. Serialize acknowledgements and
sends so frames from an old subscription cannot follow the acknowledgement or leak into a reused id.

In `shikigami-server/test/Shikigami/InspectionSocketSpec.hs` use the real loopback listener and native
Haskell client. Compare the first snapshot with M1 under a stationary fixture. Subscribe twice to the
same authorized run and count shared reads. Resolve the approval through its owner, discard an update on
one client and reconnect. Compare both reconstructed views with a new GET after convergence, ignoring
observation time and transport metadata.

### M3. Backpressure, denial and shutdown release resources without blocking ordinary runs.

Use `shikigami-core/src/Shikigami/Inspection/Settings.hs` for `maxConnections`, `maxViews`,
`maxConcurrentReads`, `refreshMillis`, read and delivery deadlines, request, frame and response byte
caps and both queue limits. Bound per-connection subscriptions and total distinct graph drivers. Enforce
incoming bounds before unbounded frame assembly and measure complete encoded outbound frames including
the envelope. Limit pending sends across the entire connection. On overflow stop deltas for the affected
subscription and deliver a reserved resync signal or close within the deadline. Reject a snapshot too
large for a frame with a bounded error and offer the independently bounded GET when possible. Never send
truncated JSON.

Exercise a stalled socket alongside a healthy one, excess views and connections, bad and oversized
frames, subscription churn, schema change after upgrade, blocked SQL, interrupted reads and listener
shutdown. Check no recurring reads without subscribers, zero retained connections and joined workers
before pool teardown. Continue a real workflow on its ordinary pool during saturation. Scan frames, HTTP
bodies and captured errors for fixture secrets, inbox paths, prompts, private child data and local
action hints. Include a terminal run, a confirmed partial graph and revoked wait evidence.

Update [inspection operations](../operations/inspection.md) with example messages, gateway credential
forwarding, polling fallback, limits and version handling. Record the administrative display boundary
and resource ownership in an ADR. Inventory this surface under
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md). Keep the CLI and domain library free of
server dependencies.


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
cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-workers-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Run server and workers suites at M1, server again at M2 and all listed suites at M3. Expect `PASS` and
successful compatibility gates on the clean committed candidate. Use the fixtures' ephemeral loopback
ports and fake credentials. Record initial and final driver, connection, read and queue counts in this
plan.


## Validation and Acceptance

Require a successful authorized GET, HTTP 401 for missing credentials, rejection of a disallowed Origin
before any graph read, a first snapshot and an ordered update. No held read permit may outlive its
deadline. A deliberately slow client must resynchronize or close within its delivery budget while the
other client observes completion. A fresh GET must match the recovered graph. The tests must prove
server-only routing, continued workflow progress, no raw protected data and zero active graph resources
after close. A browser or external dashboard is unnecessary for this proof.


## Idempotence and Recovery

Re-run with a fresh fixture and a new socket. Discard any prior client sequence and start from a
snapshot. If rollout fails, remove the server mount and its two allowlist cases together, drain the
listener and join registry workers before closing the pool. No data migration, workflow patch or change
to native feed formats is involved.


## Interfaces and Dependencies

EP-2 requires the entire scoped graph, snapshot and subscription contract from
[Plan 165](../plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md). Keep transport
code in `shikigami-core:inspection` and role selection in `shikigami-server`. Use the existing Haskell
WAI and WebSocket stack. The graph adapter owns its envelope and shares the pure graph representation
with local watch. An upstream feed extension or separate broker is unnecessary.
