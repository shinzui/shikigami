---
id: 167
slug: serve-a-versioned-operator-contract-and-scoped-live-graphs
title: "Serve a versioned operator contract and scoped live graphs"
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
      note: "Define the typed HTTP contract, generated OpenAPI, error formats, pagination and batch rules."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      mode: "update"
      note: "Supply the shared host and provider fixtures early and isolate operations schema checks."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T18:29:05Z
      mode: "implement"
      note: "Start the scoped operations host and independent contract checks in Plan 167 M1."
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      verdict: "approved"
      note: "Checked inspection routing, admission identity, graph projection and independent contract checks."
---

# Serve a versioned operator contract and scoped live graphs

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Give a future UI developer a versioned description, sample messages and a working client
that can discover permissions and watch a real parked run without either browser project.
Prove that another operator cannot inherit this view.


## Progress

- [x] 2026-12-27. M1. An independent client discovers its own permissions and validates the contract.
- [x] 2026-12-27. M2. A real server streams only authorized graphs and revocation stops delivery.

The [independent contract](../../contracts/operations/v1/README.md) and
`just operations-contract` passed on loopback and the production listener.
Both hosts rejected reassignment of an unexpired bearer, dropped a pending
snapshot on revocation and closed the idle socket within two seconds. A
reviewer recovered a dropped change on reconnect while the restricted
observer's graph stayed unchanged. The focused core and PostgreSQL suites passed, along
with 120 server, 314 worker, 38 public API, 50 comparator and 11 kernel cases.
The separate operations HTTP and socket surfaces, public HTTP API and native
graph examples all compared cleanly at `23f4ae29`.
The first growing list and batch will exercise the shared HTTP rules in
[Plan 168](168-discover-agents-and-follow-authorized-runs-across-the-deployment.md).

## Surprises & Discoveries

The admission entry carries the run key. The original journaled job supplies
the repository and objective. Check its key, agent and principal before using
either. The registered dependency checkout includes fields unavailable in the
selected release ([FRIC-164](../friction-log/164-local-workflow-instance-fields-differ-from-the-released-cohort.md)).

The existing host accepts a read or write bearer for metadata. Neither identifies the
person behind a gateway. HTTP Origin response headers alone cannot reject an unsafe request.
The server uses `withServerRuntime` and the worker uses the shared inspection component.
Registering ordinary extra surfaces puts them behind native authentication.


## Decision Log

2026-12-27. Serve the application contract under a dedicated verifier and exact prefix.
Keep shared listener resources and preserve the older native protocols.


2026-12-27. Use random reference handles with a fifteen minute lifetime and
a maximum of 4096 entries per host. A restart requires rediscovery. Compare
the original admission and instance creation time on resolution. This agent
workflow has no verified generation transfer, so reject any nonzero generation.
Reuse the inspection graph writer and byte accounting with separate registries
per operator scope. Revalidate after any writer delay.

2026-12-27. Accept the provisional HTTP schema correction for a nullable
graph deadline. The released example sequence and both transports already
represent an unknown deadline as JSON null. The comparator flags the change
from a timestamp reference to a union. Validate the same example against
the generated HTTP schema and refresh only the operations HTTP pin.
The native graph and public HTTP contracts are unchanged.

2026-12-27. Refresh the additive flow and pack SDK export baselines.
The former gained the observation service constructor. The latter gained
the observation provider, result and fact vocabulary. The full comparison
reported additions only and passed across all 27 surfaces after updating
those two export lists. The v1 pack constructor stays unchanged.

## Outcomes & Retrospective

The server and test application serve the same discovery and graph protocol.
Native authentication stays separate. The first client uses a disposable
gateway credential per identity, including requests with browser Origin.
An external browser gateway, full fleet discovery and production qualification
remain separate integration work. Keep IR-31 open.
[FRIC-164](../friction-log/164-local-workflow-instance-fields-differ-from-the-released-cohort.md)
was accepted with a release-tag lookup for the selected owner library.


## Context and Orientation

M1 can start independently. M2 builds on the accepted [Plan 166](166-serve-live-task-graphs-on-the-authenticated-inspection-listener.md)
implementation, including the scoped server mount, graph projection, read admission,
teardown and authenticated listener proof.

Read `shikigami-core/inspection/Shikigami/Inspection/Runtime.hs` for `withServerRuntime`,
`withSurfaces` and `authorizeFor`. The native feeds and graph share a feed handle.
The companion budget is separate.
`shikigami-core/src/Shikigami/Inspection/Settings.hs` validates secret host settings.
`shikigami-server/src/Shikigami/Server/Boot.hs` allocates the catalog, directory and store
before `shikigami-server/src/Shikigami/Inspection/Server.hs` starts inspection.
`shikigami-server/src/Shikigami/Caller/Verifier.hs` shows the separate public caller model
under [ADR 47](../adr/0047-public-api-authentication-is-a-verifier-at-the-vertical-mount.md). Its anonymous mode is unsuitable for operations. [ADR 152](../adr/0152-live-run-graphs-share-only-authorized-observations.md) describes scoped graphs.
[ADR 143](../adr/0143-keep-the-v1-flow-pack-constructor-stable.md) preserves old pack constructors. [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) governs additions to the API inventory.

[ADR 153](../adr/0153-shikigami-owns-a-dedicated-agent-operations-contract.md) proposes an opt-in, server-only API for the future `shikigami-ui`. Paths below are
relative to `/v1/shikigami/ops`. [ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) keeps its pool and listener separate from the public
agent API. The browser never receives upstream credentials. A scope is the verified operator,
deployment, grant revision and permitted resources. Recheck it before returning protected data.


## Plan of Work

### M1. An independent client discovers its own permissions and validates the contract.

Create `shikigami-core/inspection/Shikigami/Inspection/Operations.hs` in the inspection component with a route registry,
checked request sizes, deadlines, a replaceable operator verifier and a deny-by-default
policy. Add a disabled-by-default settings block with a deployment identity, separate
read and mutation switches, allowed origins and a server-managed credential source. For
the first implementation let a trusted same-origin gateway map authenticated sessions to
distinct opaque upstream bearer credentials per operator. Strip incoming identity and
authorization headers. Keep credentials out of URLs, browser storage, socket protocols,
logs and example files. Require explicit permitted origins for browser upgrades and writes,
protect session-backed writes from cross-site submission and reject ambiguous paths and headers.

Bind each credential to one subject, deployment, grant version and expiry. Load a validated,
replaceable grant snapshot. Deny expired, revoked, unknown, stale or unavailable authority.
Check each verb and exact target against agent, repository, objective and run restrictions
where applicable. Reject a missing required binding. Separate list, detail, evidence, usage,
attention, review, command, receipt and audit grants. Use 401 for invalid identity, indistinguishable 404 for
missing or invisible resources, 403 for denied actions on visible targets, 409 for conflicts,
and bounded 413, 429 and 503 errors for size, rate and availability. Return a safe code,
request id and retry guidance. Never reflect a secret or internal exception.

Start with `GET /capabilities`. Return deployment identity, protocol major, server time,
enabled operations, supported feeds, per-view limits and scoped reasons for disabled
actions. Do not enumerate hidden resources. Add typed registration for read handlers,
optional pack providers and command handlers. Classify by operation, since read-only
batch lookups use POST even with mutations disabled. Include a typed provider for
command targets that takes verified scope and owner facts. Return no links when absent.

Write the minimal authenticated loopback
fixture in `shikigami-server/test/Shikigami/OperationsFixture.hs` using a temporary grant source and real migrated
store. Before expanding, exercise two identities and one denied request over HTTP.

Define the common resource reference format and a checked, exact run resolver using
`lookupAdmission` in `shikigami-core/src/Shikigami/AgentRun/Index.hs`. It returns only the first
agent and principal. Add an owner read for the first admission sequence and verify current
generation through the workflow owner. Resolve any required repository or objective
binding from admitted facts, failing closed on gaps. Prove a duplicate admission cannot
change the owner. A reference binds the deployment, resource kind and durable identity.
Resolve the current owner and check access each time.
Bind navigation to the original admission. A verified continuation of that admission
can advance the generation. Expire old previews and resnapshot the live view in that
case. Refuse identity reuse or an unproven continuation. Keep view-local graph aliases
separate from navigation references.

Define subscribe and unsubscribe with connection-local ids, acknowledgement, stream id,
sequence, full snapshot, exact-base updates, stale notice, resync, error and close.
Reject duplicate ids, untrusted scope and excessive subscriptions. Give other view providers
a bounded full-replacement option. Key shared reads by effective scope, revision and
normalized selection. Bound pending and in-flight bytes per connection and allow only one
writer. Revalidate on refresh, before delivery and at a finite idle interval, with an expiry
timer. On revocation atomically invalidate the binding, discard queued output, terminate
the stream and join readers. Define the maximum revocation delay and measure it.

Exercise the socket contract on the loopback host with a controlled provider. Test a
sequence gap and a permission change before releasing M1 to downstream feature authors.
Give the fixture two modes with the same scenario inputs. M1 runs a listening test
application. M2 runs the production listener and replays all registered scenarios.

Define the observation provider types on the domain side, reachable from the pack SDK.
Add a `PackService` case and a total collector in `shikigami-core/src/Shikigami/Flow/Pack.hs`.
Keep Servant, socket types and the route registry in the inspection component. Pass the
catalog, directory handle and collected providers into the host. Test a v1 pack with no
services and a service returning one authorized row. Distinguish absent, failed and empty
sources. Define the registration for attention rows and command outcomes here so those
features can test independently.

#### Shared HTTP requirements for all operations slices

Follow `mori://shinzui/haskell-jitsurei/docs/api-servant-routes`. Mount domain-owned
`NamedRoutes` records with authentication on every protected field. Keep the registry
for provider implementations and availability. Serve one typed HTTP tree even when a
capability is disabled. Keep the WebSocket upgrade separate. Declare literals before
typed captures, reject reserved segments, enforce missing fields as errors and test
same-typed handler dispatch. Use `MultiVerb` on every JSON operation with a shared
error tail, total fault mapping and handwritten `AsUnion` in both directions.

Use `mori://shinzui/haskell-jitsurei/docs/api-rfc9457-problem-details` for handler,
formatter, verifier and middleware errors. Use `RespondAs ProblemJSON` and
`application/problem+json` with `type` set to `about:blank`, stable `title`, matching
numeric `status`, safe `detail`, snake_case `code` and `retryable`. Correlate via
`X-Request-Id`. Keep hidden and absent problems identical. Distinguish nonretryable
500 faults from temporary 503 dependencies. Test empty framework 405/406/415 responses.

Use `mori://shinzui/haskell-jitsurei/docs/api-relay-pagination` for all growing lists.
Use `RelayPage 20 100` unless a smaller documented maximum is needed. Return
`Connection` on 200 with observation and coverage metadata in typed response headers.
The named exception is JSON `RelayPageError` for 400 on these routes, including
handler cursor rejection. Validate other semantic filters separately with 422.
Keep all four paging parameters and enforce one direction. Apply visibility before
keyset selection. Use the core, Servant, Hasql and conformance packages, a trusted
non-null indexed `SortSpec` with unique final key, opaque scope-bound continuations
and frozen membership. Exercise all six conformance properties in both directions
through Warp and a test database with ties crossing a page. Never encode private
keys in reversible client cursors. Use a bounded server-side selection with opaque row
handles. Bind each continuation to the selection, direction-compatible sort, filters,
deployment, subject and grant revision. Recheck visibility on read. Reject expired or
invalidated selections with the same cursor error. Document lifetime, eviction and
space limits. Test a revoked item between pages and loss of the selection on restart.

Use `mori://shinzui/haskell-jitsurei/docs/api-batch-lookups` for agent, run, command
and review details. Pair each with a read-only retry-safe collection `POST /batch`
named `batchGet<Collection>`. Validate 1 to 100 typed `ids` before deduplication.
Use set-based reads. Return 200 with the collection of single-lookup DTOs and
`missing`, partitioning distinct inputs once, unordered. Treat invisible IDs as
missing. Reject invalid requests with 400 and whole-request failures as problems.
Test parity, permissions, duplicates, cap, schema bounds and shared item references.
Document every operator-only single-target exemption in its OpenAPI description.
Start `tests/operations/` with a capabilities Hurl file and a runner taking a fixture
URL and disposable credentials. Run it on the listening fixture in M1. Each feature adds
resource-specific Hurl cases alongside its handlers. Keep mutation cases opt-in.
[Plan 173](173-qualify-the-shikigami-ui-contract-and-production-operating-limits.md)
reuses them through the gateway.

Generate the HTTP artifact per `mori://shinzui/haskell-jitsurei/docs/api-openapi-from-types`.
Use one `toOpenApi` module over the served records, `openapi-hs` and `servant-openapi-hs`,
Relay OpenAPI instances, DTO and parameter schemas and explicit security requirements.
Assign stable unique operation IDs. Run a dedicated executable to emit deterministic
OpenAPI 3.1 JSON with sorted keys and a final newline. Check in the output. Fail CI on
drift, path or response mismatch, missing security or examples inconsistent with
codecs and schemas. Keep the socket protocol in its own schema and fixture suite.

#### Packaging and first consumer

Create `contracts/operations/v1/` with a standalone OpenAPI document for HTTP, JSON
schemas and example sequences for WebSocket messages, error codes, compatibility rules
and a README. Define UTC timestamps, string representations for exact large integers and
money, opaque references, exclusive bounded cursors bound to scope and filters, and explicit
observation time, coverage and freshness. An opaque reference identifies a resource without
granting access. Reject unknown major versions and tolerate additive response fields.
Publish both machine-readable and human-readable examples. Create a Haskell consumer
in `shikigami-server/test/OperationsClient.hs` with its own decoders and no imports of
server handlers or domain encoders. Prove decoding with an added field and rejection of a
missing required field. Provide a repeatable export and comparison through a new
`just operations-contract` recipe. Test this recipe independently of Plan 166 in M1.
Freeze that capabilities client for the first upgrade trial.

At M2 inventory the HTTP schema and socket examples separately in `api-baseline/surfaces.dhall`.
Use `JsonExamples` from Plan 166 for normalized socket sequences. The `OpenApi` branches
of `tools/api-baseline/src/ApiBaseline/Run.hs` always render the public agent API.
Add an operations-specific check and pin path in that module, its sibling `Types.hs`
and `api-baseline/Surface.dhall`. Compare the regenerated operations document to its own
frozen copy with the existing OpenAPI comparator. Remove one operations response in a
fixture in `tools/api-baseline/test/Main.hs` and require a breaking finding while the
public and native graph pins stay byte-identical. Exercise both check and pin against
disposable copies.

### M2. A real server streams only authorized graphs and revocation stops delivery.

Wire the secret settings through `shikigami-core/src/Shikigami/App/Config.hs`. Pass the
server inputs from `withServerInspection` into a server-only runtime constructor. Inside
`withSurfaces`, use the same inspection store and feed handle as `withGraphs`. Dispatch
the exact operations prefix before `authorizeFor`, including upgrades and preflight.
Keep the full versioned path for the typed router. Preserve the existing worker entry point.
Reject fallback between credential types. Refuse any operator credential that also
authenticates to the native listener, including during rotation.
Test the full paths `GET /v1/shikigami/ops/capabilities` and `GET /v1/shikigami/ops/ws`.
Assert every generated path begins with `/v1/shikigami/ops/`. Reject unversioned,
suffix-versioned and unknown-major mounts without redirects or credential fallback.
Share the dedicated inspection store, read budget and connection limits from Plan 166.
Preserve existing public, worker and native routes. Use `GET /runs/{run}/graph` and
`GET /ws` for the first production subscription. Resolve the run against admitted identity
and scope before sampling. Reuse `shikigami-core/src/Shikigami/AgentRun/TaskGraph.hs` and `shikigami-core/src/Shikigami/AgentRun/Watch.hs`
with the inspection policy. Its projection aliases children but retains the root.
Supply a scope-specific `Watch.Source` that filters the owner explanation before projection
and substitutes the opaque root in every key and edge. Recompute visible reasons and
deadlines and remove disconnected descendants before comparing snapshots. Never share
a native registry with this source. Document the single-run graph exemption from batch
lookup in OpenAPI. Use view-local aliases consistently for visible children in snapshots and edits. If the
source cannot provide enough evidence to scope a change, invalidate the view and require
a fresh authorized snapshot. Never relay a broader bearer-authenticated response unchecked.

In `shikigami-server/test/Shikigami/InspectionSocketSpec.hs` watch a parked approval via the contract client.
Compare with the scoped GET after relabelling child references. Check that a hidden child
changes neither visible counts nor edits and that no raw run id reaches either transport.
Drop a change, reconnect while another client is attached and recover from a new snapshot.
Verify that graph routes reject writes and native credentials and expose no inbox actions.


## Concrete Steps

Work from the repository root. Initialize an empty schema checkout and run the remaining
commands in the development shell.

```bash
git submodule update --init
nix develop
```

Register the host and the direct HTTP, Relay and OpenAPI dependencies in the `inspection`
library of `shikigami-core/shikigami-core.cabal`. Expose the host interface to the server.
Keep the domain library independent of transport. Follow the emitter pattern in
`shikigami-api/shikigami-api.cabal` for a separate operations executable.
Register tests in `shikigami-server/test/Main.hs` and `shikigami-server/shikigami-server.cabal`.
Use `withShikigamiMigratedSuite` in `shikigami-migrations/test-support/Shikigami/Migrations/TestSupport.hs`.
Run server and contract checks after M1 and all suites after M2.

```bash
cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-workers-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-api-test --test-show-details=direct --test-options='--num-threads=1'
cabal test api-baseline-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
```

Run the new recipe from M1 onward. It must validate the standalone artifact, replay positive
and negative examples, run the read-only Hurl cases and fail on unreviewed drift.
At M2 compare both operations artifacts without changing the public agent OpenAPI pin.

```bash
just operations-contract
```


## Validation and Acceptance

A client with only the published contract and a test gateway discovers its target and sees
only its grant. Exercise an absent module, disabled host, wrong deployment, forged identity,
foreign Origin, duplicate credential and overlapping roles. Revoke access with an idle socket
and queued data. Verify no further protected delivery, no retained workers and no secrets
in outputs. Exercise separate browser sessions and service identities against the same target.
Keep [IR-31](../improvement-requests/verify-shomei-callers-on-the-agent-and-approval-api.md)
open for its issuer and public API obligations. The public listener, worker and native
CLI continue to pass their tests.


## Idempotence and Recovery

Disable the operations mount, close subscriptions and drain the host before releasing the
pool. Keep previous v1 artifacts to replay compatibility. A client changing targets drops
all cached cursors and subscriptions. Do not retry under a broader credential.


## Interfaces and Dependencies

Own scope validation, router, test host, feature registration, bounded live delivery and
contract publication. [Plan 168](../plans/168-discover-agents-and-follow-authorized-runs-across-the-deployment.md) through [Plan 172](../plans/172-list-and-resolve-pending-agent-approvals-under-operator-authority.md) supply feature modules and examples. Keep typed pack
services in `shikigami-core/src/Shikigami/Flow/Pack.hs` additive. Use the released budgets in
`mori://shinzui/keiro/packages/keiro-ops-http` under `mori://shinzui/keiro/okf/adrs/concepts/ADR-56`.
The consumer is a test tool for the future UI and ships no UI runtime.

Revision 2026-12-27. Define the typed HTTP contract, generated OpenAPI, error formats, pagination and batch rules. This keeps the UI and server on one HTTP contract.

Revision 2026-12-27. Separate operations compatibility from the public API pin. Supply
the test runner, scope checks and pack interface before feature work begins.
