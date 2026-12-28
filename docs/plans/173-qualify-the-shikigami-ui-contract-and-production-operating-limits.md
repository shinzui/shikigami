---
id: 173
slug: qualify-the-shikigami-ui-contract-and-production-operating-limits
title: "Qualify the shikigami-ui contract and production operating limits"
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
      note: "Gate release on HTTP conformance, Hurl, telemetry and probe checks."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      mode: "update"
      note: "Reuse early contract cases and separate legacy upgrade from populated candidate recovery."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T19:09:41Z
      mode: "update"
      note: "Rehearse Keiro 0.29 migration, gateway checks and recovery of owner receipts."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T22:00:00Z
      mode: "implement"
      note: "Qualify the packaged operations gateway and record release evidence and remaining limits."
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      verdict: "approved"
      note: "Checked six prerequisites, gateway and replica tests, first-release fixtures and restore evidence."
---

# Qualify the shikigami-ui contract and production operating limits

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Give the future UI team a reproducible client contract and the operator a tested release
procedure. Demonstrate observation, supervision and recovery through an authenticated
gateway against packaged roles. State exactly which deployment profile passed.


## Progress

- [x] M1. A client built from the published contract can observe and supervise through the gateway.
- [x] M2. Measured limits protect normal work during overload, revocation and failure.
- [x] M3. A rehearsed upgrade and restore produce a versioned release kit and operating guide.


2026-12-28. Packaged M2 and M3 passed for the stock arm64 macOS
profile at `d360c9c6cec94721d957fb43cb83623477df6c7f`.
See the [evidence index](../evidence/operations/README.md) for
the exact transcripts, scope and reproduction commands. Earlier
development entries below record the sequence of discoveries.

2026-12-28. Packaged M1 passed on arm64 macOS. The
[smoke transcript](../evidence/operations/smoke.json) was identical
from the recipe and a kit outside the checkout. The separate
[Linux probe](../evidence/operations/linux.json) verifies role startup
and migrations only. The gateway trial qualifies the stock profile.
It contains no workspace transfer provider. The replacement race
remains owner-only evidence from Plan 171. Do not enable handoff
from these results.

2026-12-28. Development checkpoint. The first perimeter trial found
a Host check missing on the dedicated mount. After the fix both
listener fixtures passed 26 Hurl requests each and direct HTTP and
upgrade-path refusals. The external gateway then received 421 and
host_not_allowed from the actual server. Release evidence still needs
a matching packaged candidate.

The first complete development smoke exercised the native schema
probes, restricted browser discovery, batch, graph reconnect, an
opaque-origin iframe POST, socket revocation, the withdrawn controller,
private review, root stop, cancellation with a withheld child and
late resource settlement. Both the stock worker and scheduler passed
readiness. Separate owner reads matched the local delivery success
and the worker's refusal to dispatch an unregistered local output.
A fresh server rejected the previous cursor and recovered the original
receipt. Hurl passed all 26 requests through the gateway after restart.
The test-only owner fixture writes its own admitted examples. The
frozen consumer imports no server types. A development run is excluded
from release evidence.

The production operations listener now passes a sanitized request
to the outer WAI span and correlated logger. Only finite method and
route labels and trace context cross that boundary. The application
gets the original request with the trace vault. The targeted checks
passed with both in-memory exported span and request-log assertions.

The isolated listener now emits bounded process counters every five
seconds and at shutdown. All 121 server tests passed. The packaged
macOS and Apple guest builds started independently.

### Load protocol recorded before measurement

Use the Apple M5 Ultra host, arm64 Darwin and local PostgreSQL 18
over a private socket, default RTS and one server and worker. Clone one
seed containing a parked review, suspended oldest job, five delegated
children, an uncertain charge and 128 completed jobs. Run three
matched rounds of disabled, enabled idle, capacity and overload.
Warm up with four public heartbeat workflows. Measure 24 more in
groups of four from POST to observed completion. At capacity use two
simultaneous operators, two sockets, four views, four read slots,
500 ms refresh, one second read deadline and a four-frame queue
per socket. Include shared and distinct selections and at least
12 command previews. Under overload block audit reads, flood that
endpoint and leave a socket unread. For each matched capacity arm
require throughput at least 90% of disabled and p95 at most 120%
of disabled. Require all workflows to finish, overload to refuse,
all receipts preserved and all gauges released. Do not infer limits
for another host, pack or replica topology.

The second development matrix ran all three pairs with zero active
slots at shutdown. The extended driver also measures durable review
confirmations, observes database occupancy and holds the last capacity
arm across two full selection expiry periods. It asserts the original
thresholds. The fresh child race returned 409 and left the entire
seven-member tree suspended. Restored decisions, owner markers,
audit and root rows compared equal in the development trial. A
separate claim survived SIGKILL with an open socket and finished
once after the lease expired. The previous binary upgrade, clean
candidate and independent kit still need acceptance evidence.
[FRIC-168](../friction-log/168-a-fresh-apple-guest-lost-an-apt-signature-file-during-bootstrap.md)
records a transient guest signature verification failure. Recreating
the guest preserved package verification.

The extended development matrix completed 288 measured workflows,
six decisions, two full selection expiries and all shutdown checks.
The stock worker was killed after owner acceptance and its replacement
completed the original job. A blocked audit transaction left no
committed approval or receipt. A timer retry on a restored database
returned the exact original event. Chrome for Testing headless shell
161.0.8219.4 completed the browser trial twice after the intermittent
desktop launch issue in [FRIC-169](../friction-log/169-desktop-chrome-intermittently-stalls-before-the-loopback-login.md).
The native Linux binaries reported the pinned revision. The first
database probe combined the PostgreSQL manual and binary output paths.
Select the out output alone and verify initdb before building again.

The full compatibility rerun passed all 27 surfaces, 39 public Hurl
requests and migration isolation. The 662 PostgreSQL, 121 server,
314 worker, 11 migration and 50 baseline tests passed. The focused
operations suite, 11 kernel checks and replay-neutral Keiro gate passed.

## Surprises & Discoveries

The first development load rehearsal failed the second capacity
shutdown. It reported one view after the connection count had
reached zero. A cancellation interrupting a sampler join could skip
later entries. Disconnect now finalizes every entry, counts detach
once even if unsubscribe is retried and removes retiring samplers
before joining them. Keep all thresholds and rerun the full matrix.
The operational snapshot also samples unresolved receipt age under
the existing read budget. A missed probe increments an explicit
counter. Audit endpoint failures have their own counter.

The operations router branches before Keiro's composed native router.
A guard on the native composition alone cannot protect this prefix.
The development server also correctly refused a newer migration head
before rebuilding the roles together. A portable-note approval carries
no workspace root. Use the resource owner's admitted test job to
qualify an irreversible stop independently of resolving a review.


[The earlier deployment assessment](../evidence/deployment-readiness-2026-12-14.md)
distinguishes isolated suite results from an installed, multi-principal recovery trial.
A passing local graph test does not exercise gateway upgrades or role restart.


## Decision Log

2026-12-28. The full compatibility check caught three additive
surfaces outside the operations-only check. Keep the bounded
`Shikigami.Record.readActivity` reader in the record port. Expose
`Shikigami.AgentRun.Relations` alongside the owner timeline so
authorized consumers can verify delegation through the same source
as the listener. The shared administrative parser also offers
`publish-root-grants` in machine-admin. Its help adds only that
command. Pin those three additions and keep all rules unchanged.

2026-12-28. Pin all roles to one immutable runtime revision. The
independent consumer and evidence can advance separately. Refuse a
different runtime, schema, contract or client when comparing against
that candidate. The only baseline exclusions are the three reviewed
goldens. Use the release kit on its build platform with its linked
libraries and the named role closures. It contains no database or
deployment credentials.

2026-12-27. Use a standalone client, a minimal browser transport probe and packaged server
roles. Neither console application is needed to qualify the backend. Keep managed deployment
and browser product acceptance separate.


## Outcomes & Retrospective

The [operator guide](../operations/shikigami-ui.md) and independent
kit cover the stock profile. On the Apple M5 Ultra each capacity
trial exceeded 90% of its paired baseline throughput and kept p95
under 120%. The minimum throughput ratio was 98.1% and maximum p95
ratio was 100.7%. All 288 measured runs completed. The three overload
bursts refused 48 blocked reads. Six approvals each recorded a single
decision and receipt. No shutdown held a live slot or queued bytes.
The same observer recovered two consecutive cursor expiries.

The pre-operations roles at `b9f2e8f0d93eaa283a6ec86ddb6b9d4459181045`
seeded a public acceptance and parked review. The test fixture
also retained an uncertain charge and a finished composite id.
The upgraded copy passed migration through Keiro 0037 and Shikigami
0067, a repeated up, legacy resolution and owner replay. The prior
backup worked with the prior roles and inbox. A second backup of
the candidate retained four final operations, audit rows, the root
state, both decision event ids and both cancellation markers. A
separate interrupted claim was recovered after lease expiry on a
replacement server. Duplicate confirmation returned the same outcome.
A separate restored timer returned the original winning event.

Keep larger deployments and workspace controls outside this result.
The Linux guest tested versions and database setup. It did not host
the browser workload. The stock profile has no configured workspace
transfer owner for a live replacement race. The owner race in Plan 171
and gateway denial without that provider do not certify such a
deployment. The slow-reader trial did not fill a kernel send buffer.
Retain the separate deterministic queue and resync tests.
No managed service, existing database or live authority was changed.

[FRIC-168](../friction-log/168-a-fresh-apple-guest-lost-an-apt-signature-file-during-bootstrap.md)
was handled by recreating the disposable guest with signature checks
enabled. For [FRIC-169](../friction-log/169-desktop-chrome-intermittently-stalls-before-the-loopback-login.md)
the headless shell completed the same browser checks reliably.


## Context and Orientation

Require all six children complete. [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) supplies the contract, scopes, authenticated
graph and client. [Plan 168](../plans/168-discover-agents-and-follow-authorized-runs-across-the-deployment.md) adds the fleet, [Plan 169](../plans/169-trace-delegated-work-and-inspect-retained-execution-timelines.md) supplies relations and history, [Plan 170](../plans/170-report-live-resource-use-and-surface-work-needing-attention.md) covers
costs and attention, [Plan 171](../plans/171-control-agent-work-through-attributed-commands-and-durable-receipts.md) owns controls and audit, and [Plan 172](../plans/172-list-and-resolve-pending-agent-approvals-under-operator-authority.md) adds reviews. Run the combined
trial on their merged candidate with all advertised registrations enabled.

`flake.module.nix` exports role packages using [ADR 39](../adr/0039-deployment-roles-share-a-frozen-cabal-source-closure.md). Compare
[Plan 31](31-deployable-service-stack-process-compose-packaging-and-configuration.md)
for packaging and the [Keiro 0.29 rollout](../operations/keiro-0.29-rollout.md) for database
rehearsal. `shikigami-server/src/Shikigami/Server/Boot.hs` owns server lifetime.
`shikigami-server/src/Shikigami/Server/Telemetry.hs` and
`shikigami-server/src/Shikigami/Server/RequestLog.hs` cover the application listener.
Instrument the isolated host independently. [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md) protects existing surfaces. [ADR 152](../adr/0152-live-run-graphs-share-only-authorized-observations.md)
requires snapshot recovery. [ADR 123](../adr/0123-the-kernel-owns-its-action-vocabulary-authority-port-and-action-record.md) requires a durable decision before an effect.

[ADR 153](../adr/0153-shikigami-owns-a-dedicated-agent-operations-contract.md) specifies an opt-in, server-only API for the future `shikigami-ui`. Paths below are
relative to `/v1/shikigami/ops`. [ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) keeps its pool and listener separate from the public
agent API. The browser never receives upstream credentials. A scope is the verified operator,
deployment, grant revision and permitted resources. Recheck it before returning protected data.


## Plan of Work

### M1. A client built from the published contract can observe and supervise through the gateway.

Extend the Hurl runner and cases in `tests/operations/` from Plan 167. Add the
`just operations-qualify` recipe to run those cases through the gateway. Use Haskell for
the scenario driver. Keep shell glue to role startup and cleanup and use a minimal
browser harness for browser-only cookie, Origin, cross-site request and socket behavior.
Use temporary loopback ports, distinct disposable identities and a private migrated
PostgreSQL 18 database. Use the packaged server, worker, scheduler and migrator with a
stub provider. Package matching optional role builds for any separately claimed profile.
Keep production credentials, external dispatches and paid calls out of the trial.

Apply `mori://shinzui/haskell-jitsurei/docs/api-hurl-integration-testing`. Run
`hurlfmt --check` and independent resource-family Hurl files through the packaged
gateway with explicit temporary configuration. Assert status, media type, safe
semantics, authentication, Relay errors and batch parity. Isolate opt-in mutation
fixtures from the default read suite. Bound readiness waits and retain sanitized
failure reports. Keep typed conformance and browser/socket tests separate.

Follow `mori://shinzui/haskell-jitsurei/docs/api-opentelemetry-integration` and
`mori://shinzui/haskell-jitsurei/docs/api-request-logging` for outer server spans,
route templates and correlated bounded request logs. Redact captures at this
sensitive boundary. Exclude bodies, credentials, queries and probe noise. Apply
`mori://shinzui/haskell-jitsurei/docs/api-health-endpoints` to service probes.
Reuse the established host wiring and servant-health test kit for any added mount.
Keep liveness dependency-free and readiness bounded to required local dependencies.
Test the native inspection listener separately with the inspection read
credential. Require `/keiro/ready` to detect schema drift even while
`/keiro/health` reports liveness. Never proxy these probes into the operator API.

Start a dedicated test gateway mapping a browser session to the verified operator for
both HTTP and upgrade requests. Expose only the operations prefix. Send a
loopback `Host` upstream on both paths while validating the browser's real
Origin at the gateway. Verify a direct non-loopback Host receives 421
and `host_not_allowed`. Prove rejection of
unauthenticated, foreign-origin, forged identity and cross-deployment requests. Use the
independent client from `shikigami-server/test/OperationsClient.hs`. Test a viewer, approver
and controller with overlapping and disjoint scopes. Revoke one session with buffered
frames, change target and rotate credentials while another remains live.

First enable reads with mutations disabled. Confirm an authorized batch POST succeeds
while a direct command fails without an owner effect. Repeat with mutations enabled
and only the controller's write grant revoked. Run the remaining scenarios with fresh grants.

Start at capabilities, discover a run without knowing its id, follow a delegated child,
cross a page boundary, inspect safe evidence, see an uncertain charge and a pending review.
Drop an update and reconnect. Deny the viewer, allow the approver, lose the confirmation
response and recover the same receipt. Verify the inbox clears, the worker resumes, the
parent reaches its actual verdict and the eventual charge settles once. Separately cancel
eligible work and check descendant and root outcomes. Race a replacement handoff and a
new child against old previews. Verify a refused command leaves the new work untouched.
After losing a successful reply, reload without the preview or key and recover the
receipt from the caller's history. Save sanitized client transcripts,
including negative paths, under `docs/evidence/operations/`.

### M2. Measured limits protect normal work during overload, revocation and failure.

Add a reproducible paired workload with the same seed and resources with inspection
disabled, enabled idle, at configured capacity and above capacity. State the hardware,
dataset, concurrency, refresh intervals, sample count and the latency and throughput
budgets before measurement. Start with a provisional requirement of at least 90% of
baseline throughput and at most 20% higher p95 workflow latency across three paired
runs at the advertised operating load. Record variance and any justified revision
before rerunning, never after a failing result to make it pass. Include an old active run, many closed runs, at least two
operators, shared and distinct selections, a slow reader, large frames and blocked reads.
Run several complete refresh and expiry periods. Record p50, p95 and p99 command and
workflow latency, progress, database reads, refusals, bytes, memory and queue depth.
Document the largest passing envelope. Require continued unrelated workflow completion,
bounded overload refusal, zero lost receipts and zero retained slots after shutdown.
Fail qualification on a missed configured bound or an unmeasured required workload.

Instrument the inspection runtime with active views, in-flight reads and commands,
refresh latency, stale age, dropped frames, resyncs, authorization denials, audit failures
and unresolved receipt age. Use bounded labels, omit raw paths and identifiers, and scan
logs, spans, wire examples and metrics for planted secrets. In
`shikigami-server/test/Shikigami/Server/TelemetrySpec.hs` and `shikigami-server/test/Shikigami/Server/RequestLogSpec.hs` check public
instrumentation still works. Kill only fixture-owned processes by recorded pid. Interrupt
a worker after owner acceptance and restart the server with an open socket. Reconnect
through a second replica using the same durable store and policy. Submit a command
before the restart and recover its original receipt on the second replica. Present a cursor whose selection was evicted and recover from the
documented pagination error by loading the first page. Check revocation
propagation, per-replica limits and total database capacity. Schema drift, an unavailable
verifier, missing pack, expired grant and unavailable audit storage must fail safely.

### M3. A rehearsed upgrade and restore produce a versioned release kit and operating guide.

Record the exact prior and candidate revisions, role binaries, settings and migration
heads. For the first release use a pre-operations build for the upgrade. Seed active
workflows, a parked legacy review, public admission receipts and an uncertain charge.
Follow [ADR 155](../adr/0155-one-module-builds-every-workflow-id.md).
Include a finished legacy composite id and verify it remains readable.
Finish or cancel any running or suspended id containing `:` or `#` with
the old binaries before taking the backup. Use a valid id for the parked review.

Quiesce all writers and collectors, back up with baseline counts and
upgrade an isolated copy. Run status, up, verify, verify-schema and up
again. Verify Keiro migrations `0034`–`0037` and a no-op second application.
Start matching roles only. Check readiness, journal replay and counts.
Migration `0036` supplies workflow incarnations and cancellation receipts.
Migration `0037` records suspension evidence for new waits. Resolve the
proven legacy wait through its existing resolver. Never offer it as a
new remote decision or fall back to that path for an unverified new wait.

A pre-operations build has no command receipts or operations client. On the upgraded
copy use the frozen Plan 167 capabilities client and test the older public and native
clients separately. Resolve a new bound review, commit a root stop and
a reviewed cancellation, and interrupt a separate intent. Back up this populated
candidate and restore it under matching binaries. Compare Shikigami's
receipts and audit with the original stop revision, Keiro cancellation
marker and winning decision event. Require one outcome per operation
after restart, including a timer retry and a lost cancellation reply.
Verify that a revoked operator cannot initiate an effect during recovery.
For later releases seed operations receipts before upgrade too and replay the prior supported
client. Reject incompatible protocol versions and recover lost selections by polling.

Close command admission, drain workers and sockets within configured deadlines, and rehearse
restoring the matching prior data, configuration and binaries on another isolated copy.
Reconcile work accepted after the backup before considering any cutover. Verify immutable
audit retention, expiry of old sessions, data cleanup and recovery with active work.
Document risks that prevent promotion. Never test rollback against a live deployment.

Publish `docs/operations/shikigami-ui.md` with supported versions, gateway header handling,
permissions, operational switches, health checks, sizing, alerts, failure diagnosis, backup,
restore and rollback. Bundle `contracts/operations/v1/` with HTTP and socket examples,
a capability matrix by role and pack, measured limits, known exclusions and instructions
for reproducing the trial. Provide a one-command local smoke test and check the pack
contains no credentials. Review ADR 153 against the actual evidence.


## Concrete Steps

Work from the repository root. Initialize an empty schema checkout and run the remaining
commands in the development shell.

```bash
git submodule update --init
nix develop
```

Extend `justfile` without replacing the contract recipe. Give the qualification recipe `smoke`,
`load` and `recovery` modes. Each must bracket its processes and connections and clean up
on failure. Run on the clean candidate. Use local Apple containers for Linux qualification
on macOS, a configured builder when compilation requires it, and record the actual runtime
architecture and host. A remote build alone supplies no runtime evidence.

```bash
nix build .#shikigami-server .#shikigami-worker .#shikigami-scheduler .#shikigami-migrate --no-link
just operations-contract
just operations-qualify smoke
just operations-qualify load
just operations-qualify recovery
```

Run smoke first at M1, load at M2 and recovery at M3. Resolve the packaged executables
from the exact build outputs, record their versions and fail if any role is missing.
Bundle the standalone driver, frozen client, Hurl cases, browser probe, gateway setup
and disposable fixture instructions with the kit. Test smoke outside the source tree
using only that kit and its declared runtime prerequisites. For the compatibility checks, build
the binaries first and link the front door. Run the following from the development shell.

```bash
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding
just cli-bin
just api-baseline
just migration-schema-isolation
just hurl
```

```bash
cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-workers-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-migrations-smoke --test-show-details=direct --test-options='--num-threads=1'
cabal test api-baseline-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
just keiro-gate api-baseline-v1
```

Require PASS from the suites, no unreviewed compatibility change and a machine-readable
result from each rehearsal identifying candidate, profile, observed bounds and failures.
Preserve existing gates. A skipped scenario is a named gap, never a passing measurement.


## Validation and Acceptance

Retain evidence for each release stage, including the old-client transcript, fresh poll
comparison, per-operator audit receipts, measurements against agreed limits, restored
database and working owner resume. Repeat the smoke run in a clean environment from
the release kit alone. Record separate outcomes for stock and optional distributions.
Keep promotion blocked on a leak, duplicated effect, unexplained charge, missing proof,
failed restore or resource leak. No managed production change is authorized here.


## Idempotence and Recovery

Use a new isolated store and private gateway secrets for each run. On interruption stop
admission, join owned processes and preserve only scrubbed evidence. Disable the operations
mount independently of public APIs. Restore backups only into isolated targets with matching
binaries. Never replay an unresolved external effect as part of a test rerun.


## Interfaces and Dependencies

Own the test gateway, production qualification recipe, measured profile, handoff and
operating documentation. Return contract defects to the producing feature and preserve
one shared schema. Keep [native inspection](../operations/inspection.md) independent.
No live infrastructure, browser repository or runtime dashboard release is a prerequisite.

Revision 2026-12-27. Gate release on HTTP conformance, Hurl, telemetry and probe checks. This keeps the UI and server on one HTTP contract.

Revision 2026-12-27. Reuse the feature suites and separate the first legacy upgrade
from recovery of commands created only after the new schema exists.

Revision 2026-12-28. Rehearse the Keiro 0.29 migration, gateway and
restored owner receipts so the trial exercises the upgraded roles.
