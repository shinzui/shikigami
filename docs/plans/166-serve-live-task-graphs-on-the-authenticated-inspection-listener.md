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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T15:24:06Z
      verdict: "changes-requested"
      note: "Enforce Origin on GET and upgrade, separate HTTP and socket admission lifetimes and exercise the production server mount."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T15:28:34Z
      mode: "update"
      note: "Specify server-only mounting, explicit Origin checks, shared admission, bounded delivery and recovery with a live peer."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T16:24:53Z
      mode: "implement"
      note: "Mount authenticated graph reads and bounded subscriptions and qualify recovery on the listener."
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

- [x] 2026-12-27 UTC. M1. A server-only HTTP read returns the same safe graph as the administrative projection.
- [x] 2026-12-27 UTC. M2. Two authenticated sockets share one producer and recover a missed change from a fresh snapshot.
- [x] 2026-12-27 UTC. M3. Backpressure, denial and shutdown release resources without blocking ordinary runs.

M1 passed 108 server and 314 worker tests. M2 passed 109 server tests. All 11
focused graph cases passed with delivery, admission and shutdown limits. M3
passed 1,000 core, 640 PostgreSQL, 117 server, 314 worker and 49 baseline tests.
The executable builds, CLI links, kernel fitness, Keiro gate against
`api-baseline-v1` and baseline checks passed. The inspection examples are
provisional and report-only. All 24 enforcing surfaces remained clean.

## Surprises & Discoveries

The existing server tests call the generic runtime with a list of prebuilt surfaces. A
server-only graph factory would be absent from that path. The composed CORS middleware
adds browser response headers but lets a disallowed Origin reach the application. Check
the Origin explicitly before either graph operation.

The pinned release of `mori://shinzui/keiro/packages/keiro-ops-http` accepts
the origin list, security flag and headers. The development checkout also takes a
host list. The release tag matches the application’s dependency.

A client can arrive during the observation that confirms completion. Only the
sampled viewers receive that verdict. The registry retains later arrivals for
the next read, so even a terminal snapshot is current for the new viewer.
A deterministic core test holds the first read, attaches a second viewer and
requires the second observation time.

## Decision Log

2026-12-26. Mount a Shikigami-specific application on the shared listener. The existing Keiro protocol
enumerates workflows, timers and projection groups. A run graph combines several owners and requires its
own visibility rules. Preserve the native protocols and reuse the host, connection accounting and
database limits.

2026-12-27. Share admission and connection counts with native Keiro feeds. Track graph
views separately because the native registry owns only its own drivers. Exercise both
protocols together at capacity.

2026-12-27. Run the built local front door against the test database with a stub
provider and temporary inbox. This produces a suspended admission and lets the test
resolve and resume it through its owner without duplicating workflow construction.
Pause actual reads and sends in the listener fixture. The production wrapper uses
the same mount with no pauses. Compare normalized listener JSON in the baseline
because this administrative protocol sits outside the public OpenAPI document.

## Outcomes & Retrospective

With notifications disabled and the clock fixed, GET agreed with both initial
snapshots. The remaining peer applied the update after resolution. Its graph,
a second GET and the reconnected viewer’s fresh snapshot agreed. Both sockets
received success after resume. The six owner reads comprised two polls and
four shared samples. A wrong base failed reconstruction. Schema drift suspended
publication until a fresh snapshot, even when the graph had not changed.

| Observation | Native drivers | Connections | Graph workers | Viewers | Total owner reads | Active reads | Frames | Bytes |
|---|---|---|---|---|---|---|---|---|
| Before polling | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| After terminal and disconnect | 0 | 0 | 0 | 0 | 6 | 0 | 0 | 0 |
| Separate shutdown during a read | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 |

Two sockets shared one graph worker and no native driver. With a two-frame
cap and one read permit, a blocked writer held one frame in flight and one
queued. Native HTTP succeeded and the healthy peer saw the workflow complete.
The blocked viewer received `resync` and rejoined at a terminal snapshot.
A separate delivery timeout released its in-flight reservation.

An exclusive lock on the admission table produced a bounded 503. With 300
extra child rows and a 100 ms refresh interval, the view reported partial
coverage and made between one and six further reads in 550 ms. The ordinary
workflow still resumed and completed. These measurements cover the fixture
workload only.

FRIC-163 in `docs/friction-log/` was promoted to [IR-33](../improvement-requests/bound-idle-cli-session-cleanup.md).
The idle fixture now waits for its cleanup event before closing the bridge.
The CLI session group passed three consecutive runs. One unrelated 100 ms
judgment deadline test missed a request under load and passed unchanged on the
full rerun.

Two additional repository checks still reported pre-existing findings.
The Haskell conventions check listed 31 findings in five files unchanged
from the starting commit. Mori reported 29 plan reference errors identical
to those from the prior improvement request bundle. The local OKF checks
passed and Mori resolved IR-33.


## Context and Orientation

Complete [Plan 165](../plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md) first.
Its graph is a bounded view of one run, and its subscription starts with a full snapshot followed by
changes relative to a specific sequence. Consume `Shikigami.AgentRun.TaskGraph` and
`Shikigami.AgentRun.Watch` from the internal core library. They own projection, identifiers,
comparison, refresh scheduling and subscription lifetime. For a poll, supply the same
projection with a fresh read. For a subscription, register a bounded offer with the shared
producer and release it on every exit.

Use `explainRun` in `shikigami-core/src/Shikigami/AgentRun/Explanation.hs` with the dedicated
store, validated workflow id, current clock and `Nothing` for local evidence. This skips
the inbox but leaves private child ids in the result. Apply the administrative projection
before caching or encoding. [ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md)
requires current wait evidence. [ADR 151](../adr/0151-summary-settlement-and-context-adoption-are-separate-decisions.md)
permits a summary reason and deadline on the execution only for a confirmed foreground wait.
[ADR 152](../adr/0152-live-run-graphs-share-only-authorized-observations.md) limits
inspection to the requested run, lifecycle, coverage, observation time, visible dependency
structure, generations, safe state, reason and deadlines. Only opaque aliases may name
children. Never encode a raw explanation, local action or protected content.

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

Use the exported Compose, Cors, Feed and Budget modules from `mori://shinzui/keiro/packages/keiro-ops-http`.
Follow `mori://shinzui/keiro/okf/adrs/concepts/ADR-56` for bounded reads and schema checks. The snapshot
and poll recovery precedents are `mori://shinzui/keiro-ui/okf/adrs/concepts/ADR-2` and
`mori://shinzui/keiro-ui/okf/adrs/concepts/ADR-12`. A socket sequence has meaning only for one live
stream instance.


## Plan of Work

### M1. A server-only HTTP read returns the same safe graph as the administrative projection.

In `shikigami-core/inspection/Shikigami/Inspection/Runtime.hs` factor a scoped surface
factory after allocation of the inspection pool and feed handle. Preserve `withInspectionRuntime`
for existing callers. Add a server-specific wrapper that accepts the runtime callback so both
`withServerInspection` and real listener tests select exactly the same mount. Keep the worker
path unchanged. Bracket one graph registry inside the feed lifetime, around the listener.
Give it only the dedicated store, validated settings and operations bound to that handle.

Register `shikigami-core/inspection/Shikigami/Inspection/TaskGraph.hs` in the `inspection`
stanza of `shikigami-core/shikigami-core.cabal`. Mount it with `mkSurfacePrefix "shikigami"`
in `composeSurfaces` alongside Keiro, outside the list wrapped by `boundedCompanion`.
Companions have their own admission counter. The outer `authorizeInspection` checks full
paths while the mounted application receives the path with one prefix removed.

Allow only `GET /shikigami/runs/{runId}/graph` for polling. Extend the server's `metadataRead`
allowlist with that exact path shape. Check the method in the application, including for
a write credential.
Leave preflight with the router. Require exactly one valid administrative bearer header.
Use `Keiro.Ops.Http.Cors.originAllowed` with the configured origins, request security flag
and headers before any graph work. Reject duplicate or disallowed Origins, query parameters,
unexpected bodies, extra segments and oversized input. Validate one decoded run id using
`Keiro.Workflow.Types.mkWorkflowId` in `mori://shinzui/keiro/packages/keiro`. Preserve natural
workflow keys as well as UUIDs. Apply the same validation to socket subscriptions.

Use `Budget.withInspectionAdmission` on `Feed.handleBudget` once per GET. Within it use
`Budget.withInspectionDeadline` for `Feed.checkFeedSchema`, owner reads, projection and
`Budget.encodeBounded`. Require `FeedSchemaMatches`. This checks the Keiro schema. Preserve
the application's boot migration check in `shikigami-server/src/Shikigami/Server/Boot.hs`.
Deliver the forced response under `Budget.withInspectionDelivery` before releasing HTTP
admission. Refuse excess reads with 503, timeout before delivery with 504 and excess
bytes with 413. Use safe errors for missing admission, unretained history, invalid history
and unavailable or stale evidence. Never invent a terminal or empty graph. A successful
GET has a versioned graph without a stream sequence.

Extend `shikigami-server/test/Shikigami/InspectionHttpSpec.hs` beside `withFixtureSurfaces`
with the server wrapper. In a fresh migrated database park a real admitted approval following
the setup in `shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs`. Keep the test
setup in the server suite for reuse by its socket tests. Compare an authorized GET with an
independent restricted projection of the stationary run. Check 401 on missing or duplicate
credentials, denial of bad Origins before any graph read, malformed input, unavailable run,
timeout, size refusal and schema failure. Verify the mount appears only on enabled server
inspection, never on the application listener or the worker fixture in
`shikigami-workers/test/Shikigami/Inspection/ConsumerSpec.hs`. Retain native route checks.

### M2. Two authenticated sockets share one producer and recover a missed change from a fresh snapshot.

Add only the exact `GET /shikigami/ws` upgrade to the same server allowlist. Enforce the
same bearer, Origin, path and query checks before upgrade. Reserve `Feed.withFeedConnection`
before schema work and hold the slot through connection cleanup. Use `Budget.withInspectionBudget`
on the same feed budget for the upgrade schema check. Release read admission before waiting
for messages. Enclose each shared initial or subsequent refresh, including timer repairs,
in one such budget. Check the schema again, project the owner read, compare and prepare
bounded frames under its deadline. Never take a second permit inside the producer. On schema failure stop
graph publication until a successful check and fresh snapshot. Purge unsent graph changes before reporting stale
status. Check cancellation and recovery even when the next graph is unchanged.

Define a versioned JSON protocol. A `subscribe` names a connection-local subscription id and one run.
Batch joining viewers into the next shared read. Send `snapshot` with stream id, sequence and
graph before `update` with base and next sequence. Never bootstrap from a cached pre-join graph. A full
replacement invalidates earlier state. Require a new snapshot after a gap, lost instance, overflow or
reconnect. Allow `unsubscribe` with explicit acknowledgement, ping/pong and safe error or close frames.
Bound identifiers and reject duplicate active ids, unknown versions and client-supplied scope. An
unsubscribe atomically detaches the subscriber and purges pending frames. Serialize acknowledgements and
sends so frames from an old subscription cannot follow the acknowledgement or leak into a reused id.
On initial failure send a bounded refusal. After a failed refresh signal stale status, suspend
updates and resume with a snapshot. On a confirmed terminal verdict deliver the final graph
and release just that subscription. A slow client must resynchronize or close.

In `shikigami-server/test/Shikigami/InspectionSocketSpec.hs` use the real loopback listener and native
Haskell client. First compare the initial snapshot with M1's GET on the parked run. Relabel
opaque aliases by dependency path for independent reads and ignore observation time and
transport metadata. Within a stream verify stable references and exact edge endpoints.
Subscribe two clients before the first sample and count one shared owner read separately
from upgrade checks. Resolve the approval, discard one change and reconnect that viewer
while its peer remains attached. Suppress notifications. Require a new sample, compare both
reconstructed graphs with GET, then resume the run. Require a terminal frame before release.
Use a controlled clock and a barrier before sampling so read counts do not depend on timing.
Also force a base sequence mismatch. Discard the invalid state, poll and resubscribe. Never
apply a delta to a GET response.

### M3. Backpressure, denial and shutdown release resources without blocking ordinary runs.

Use `shikigami-core/src/Shikigami/Inspection/Settings.hs` for `maxConnections`, `maxViews`,
`maxConcurrentReads`, `refreshMillis`, read and delivery deadlines, request, frame and response byte
caps and both queue limits. Use `maxViews` for the per-connection subscription cap and total distinct
graph views, including initializing and retiring workers. The native view registry remains
separately bounded. Share `maxConnections` and `maxConcurrentReads` with Keiro. Enforce
incoming bounds before unbounded frame assembly and measure complete encoded outbound frames including
the envelope. Use one writer and one queue per connection. Charge snapshots, changes,
controls and in-flight frames against both limits across all subscriptions. Avoid a second
backlog per subscription. On overflow stop deltas for the affected
subscription and deliver a reserved resync signal or close within the deadline. Reject a snapshot too
large for a frame with a bounded error and offer the independently bounded GET when possible. Never send
truncated JSON.

Adapt the shared-admission test in `InspectionSocketSpec.hs` with one read permit.
Hold it with a native driver and require graph GET and upgrade to refuse promptly. Hold it
with a graph read and require native HTTP to refuse. Release and repeat successfully.
At one connection, hold a native socket and check a graph upgrade cannot bypass the limit.
Use graph registry counters alongside `Feed.feedStats`, which cannot count graph workers.

Exercise a stalled socket alongside a healthy one, excess views and connections, bad and oversized
frames, subscription churn, schema change after upgrade, blocked SQL, interrupted reads and listener
shutdown. Check no recurring reads without subscribers, zero retained connections and joined workers
before pool teardown. Continue a real workflow on its ordinary pool during saturation. Scan frames, HTTP
bodies and captured errors for fixture secrets, inbox paths, prompts, private child data and local
action hints. Include a terminal run, a confirmed partial graph and revoked wait evidence.
Measure owner reads and workflow progress with many child rows and at the configured refresh
interval. Row limits alone do not bound query cost.

Update [inspection operations](../operations/inspection.md) with example messages, gateway credential
forwarding, polling fallback, limits and version handling. Record the administrative display boundary
and resource evidence in ADR 152. Review its proposed status after both plans pass. Inventory
this surface under
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md). Register the versioned inspection contract
in `api-baseline/surfaces.dhall` as provisional and report-only. The existing OpenApi check
renders the public agent API only. Keep it unchanged. Pin representative normalized GET,
snapshot, update, resync and error examples against the listener tests. For this corpus add
a comparison of current and pinned JSON examples to `api-baseline/Surface.dhall`,
`tools/api-baseline/src/ApiBaseline/Types.hs` and `tools/api-baseline/src/ApiBaseline/Run.hs`.
Use the same checked-in current examples in the listener assertions so the comparison cannot
pass on stale samples. Normalize generated ids and timestamps consistently across the sequence. In `tools/api-baseline/test/Main.hs` verify that removing a required
field is reported and unchanged examples pass. Keep server dependencies out of the CLI and domain library.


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
cabal test api-baseline-test --test-show-details=direct
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding
just cli-bin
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
before any graph read, a first snapshot and an ordered update. No socket send may retain read
admission. Bound GET computation and delivery separately and verify that refusal, timeout and
cancellation return capacity. A deliberately slow client must resynchronize or close within its
delivery budget while the other client observes completion. A fresh GET must match the recovered graph.
The tests must prove server-only routing, continued workflow progress, no raw protected data and zero active graph resources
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

2026-12-27 revision. Aligned the server fixture, Origin checks, read admission and connection
accounting with the existing runtime. Added recovery checks with an active peer and a direct
comparison against a fresh restricted poll.
