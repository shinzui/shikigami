---
id: 168
slug: discover-agents-and-follow-authorized-runs-across-the-deployment
title: "Discover agents and follow authorized runs across the deployment"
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
      note: "Align fleet pages, partial coverage and batch lookups with the shared API standards."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      mode: "update"
      note: "Distinguish queued receipts from admitted work and freeze scoped page membership."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T18:56:02Z
      mode: "implement"
      note: "Build the read-only fleet inventory from first admissions and retained request receipts."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T20:04:36Z
      mode: "implement"
      note: "Narrow fleet evidence reads, recheck identities and stabilize post-admission links."
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      verdict: "approved"
      note: "Checked original admission precedence, read-only status, batch parity and page transitions."
---

# Discover agents and follow authorized runs across the deployment

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Let an operator find active, blocked and recently completed work without knowing run ids.
The same view explains which agents are available, whether work entered execution and when
the inventory is incomplete.


## Progress

- [ ] M1. A scoped caller finds an admitted run and opens its detail across trigger types.
- [ ] M2. The agent directory and fleet overview show live, permission-filtered changes.


2026-12-27. Both hosts passed `just operations-contract` with six Hurl requests,
forward and backward Relay walks over tied timestamps, cursor replay across
subjects, missing and duplicate batch inputs, size rejection, an empty 415,
and a parked run opened from discovery through detail to its live graph.
All eleven RunIndex PostgreSQL cases passed, including replacement of a
pending receipt by one verified workflow without changing its ledger row.
M1 remains open for fully set-based owner reads, selection expiry and restart
coverage, and the remaining trigger and membership races.

2026-12-27. M2 directory list, detail and batch pass all nine combined
Hurl requests on both mounts. The fixture follows a declaration with
an explicit principal whose handle differs from the agent name through
unavailable, active and paused directory snapshots. It checks hidden
membership, withheld detail and duplicate references. Overview,
filters, navigation and live replacements remain open.

2026-12-27. All 120 server tests passed for directory discovery. The
overview and filtered list now pass eleven Hurl requests and the mounted
and loopback scenarios. Both find an older waiting workflow on a second
bounded scan after a partial zero, exclude a hidden first admission, reject
cross-filter cursor reuse and distinguish a malformed interval from a
pagination error. The newer fixtures are retained admissions without
instances. Measuring completed-run churn and live delivery remains open.

2026-12-27. Both hosts passed all three operations scenarios after
adding fleet and overview subscriptions. Matching viewers shared a stream
and compared each replacement with GET. A directory refresh changed the
available count. Completing a parked workflow evicted it from a waiting
selection. Revocation discarded a held graph and a held overview and
disconnected an idle client within two seconds. Expiring one grant left
another viewer able to receive a directory change. The independent client
read both new socket sequences. All four contract comparisons passed.

2026-12-27. All twelve RunIndex PostgreSQL tests passed. Five real
workflows recorded schedule, operator, event, stream and delegation
triggers. Discovery and exact lookup agreed on each trigger and successful
lifecycle. A single ledger query now loads the retained receipts for all
admitted agent and workflow pairs, including when the HTTP caller differs.
FRIC-165 remains open for the separate workflow and associated owner calls.

2026-12-27. All three operations scenarios passed with sixteen HTTP
requests on each host. The shared selection cache rejected an agent cursor
after a 121-second clock advance and another after restarting the listener
with identical authority. Both used the same invalid-cursor response as
an evicted row. The complete core, public API and server suites passed
1,001, 38 and 120 cases respectively before the clock injection. Pending
admission between HTTP pages, completed-run load measurements and fully
batched owner facts are outstanding.

2026-12-27. Both hosts passed the HTTP membership race. Start with
two retained queue receipts, then install generation zero and its ingest
step through the workflow owner and append the original admission. The old
pending detail and graph are inaccessible, both directions of its old
page sequence reject the cursor, and refreshing yields a new executing
reference once without changing the receipt. The isolated PostgreSQL test
also runs the full workflow from queue acceptance to completion.
Remaining gates include FRIC-165 and measurements under completed-run churn.

2026-12-27. On disposable PostgreSQL, seed one executing workflow
behind 21 newer completed workflows through the instance and step owners.
The first scan found 20 successes and correctly reported a partial zero
for executing work. The second found the executing row. The two executing
overview requests together took 28 ms on loopback and 27 ms on the
mounted listener. These are fixture observations only. The scans still
reread individual owners, including earlier rows when extending coverage.
The full PostgreSQL run passed 644 cases before the later worker guard,
which has separate focused coverage. Do not treat this as qualification
of owner query counts or production refresh capacity.

2026-12-27. All twelve RunIndex tests and all three operations scenarios
passed. The five-trigger fixture now drops the repository evidence read
table and verifies no session, evidence or output bodies enter the fleet
facts. Both listeners repeated the post-admission selection eight times
with identical handles and cursors. The two overview scans took 13 ms
and 12 ms respectively on disposable databases. One workflow connection
now brackets a repeatable-read step snapshot with header checks. Each
header and label still costs a point query. M1 awaits
`mori://shinzui/keiro/okf/improvement-requests/concepts/IR-75`
and M2 still needs shared-view query counts under churn.

## Surprises & Discoveries

[FRIC-165](../friction-log/165-fleet-lifecycle-reads-require-one-workflow-owner-query-per-run.md)
was promoted to `mori://shinzui/keiro/okf/improvement-requests/concepts/IR-75`.
First admissions and retained receipts use set-based reads. The selected
release and the 0.28.0.0 tag both lack an exact multi-key workflow read.

When the pending and admitted bindings coexist, selecting one binding
per workflow by random reference order can discard the current handle.
Look up the exact owner within the deployment and workflow instead.

Public run history records HTTP acceptance. Local listing can include report paths and
raw reasons. Neither response can be served directly as a deployment-wide browser view.


## Decision Log

2026-12-27. Use durable admission as the inventory anchor and keep queue disposition,
workflow lifecycle, current activity and retention separate.


2026-12-27. A pending receipt requires the operator subject to match the
retained HTTP caller. Its link expires at admission. A fresh link requires
the original run key, agent and principal to agree with the journal.

2026-12-27. Accept the provisional HTTP schema correction for a nullable
graph deadline. The released example sequence and both transports already
represent an unknown deadline as JSON null. The comparator flags the change
from a timestamp reference to a union. Validate the same example against
the generated HTTP schema and refresh only the operations HTTP pin.
The native graph and public HTTP contracts are unchanged.

2026-12-27. Mint catalog references once per host lifetime. Batch
reads use one directory snapshot and the same principal lookup as
admission. Refresh the provisional HTTP pin for the compatible agent
routes. The four HTTP and socket comparisons passed after the refresh.

2026-12-27. Count the whole authorized window before slicing a page.
Refresh prior owner facts before aggregating and keep incomplete scans
explicit. Grant overview separately, requiring run list access and omitting
directory counts unless agent listing is also permitted. Use 422 for
filter errors so the Relay 400 remains unambiguous. The contract comparator
classified the new queries, response and operation as compatible. Refresh
the operations HTTP pin with the examples.

2026-12-27. Use full first-page replacements for inventory, sharing
one polling worker per authorized query until the last detach. Reuse the
inspection writer, frame limits and read budget. Directory counts and run
selection have no guaranteed wake source. Treat poll failure as resync.
The socket comparator reported two added examples. Refresh that pin and
preserve the original graph sequence.

## Outcomes & Retrospective


## Context and Orientation

Start after [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) M1 supplies verified scope, contract registration, the read-only live protocol
and a loopback fixture. No graph dependency is needed to enumerate runs.

`shikigami-core/src/Shikigami/AgentRun/Index.hs` pages the first `run.admitted` action by sequence.
`shikigami-core/src/Shikigami/AgentRun/Ledger.hs` retains HTTP receipts and `shikigami-core/src/Shikigami/AgentRun/Status.hs`
classifies owner facts. [ADR 48](../adr/0048-http-run-acceptance-and-queue-send-commit-as-one-fact.md) explains atomic acceptance, [ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md) owns terminal precedence
and [ADR 50](../adr/0050-run-status-reconciles-retained-dead-letters-through-the-released-read-api.md) explains why a public status call can write a dead-letter receipt.
`shikigami-core/src/Shikigami/Agent/Catalog.hs` supplies boot declarations and `shikigami-core/src/Shikigami/Directory.hs`
supplies current lifecycle under [ADR 46](../adr/0046-http-agent-catalog-joins-declarations-to-the-live-directory.md) and [ADR 142](../adr/0142-a-directory-snapshot-admits-work-only-within-its-freshness-bound-and-a-live-source-is-a-binding.md). Do not infer health from an old declaration.

[ADR 153](../adr/0153-shikigami-owns-a-dedicated-agent-operations-contract.md) proposes an opt-in, server-only API for the future `shikigami-ui`. Paths below are
relative to `/v1/shikigami/ops`. [ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) keeps its pool and listener separate from the public
agent API. The browser never receives upstream credentials. A scope is the verified operator,
deployment, grant revision and permitted resources. Recheck it before returning protected data.


## Plan of Work

### M1. A scoped caller finds an admitted run and opens its detail across trigger types.

Create `shikigami-core/src/Shikigami/AgentRun/Fleet.hs` with a bounded authorized selection and exact
lookup. Resolve durable owning agent, principal, repository and objective associations
from trusted records. Exclude resources missing a required binding before pagination,
counts, caching and error classification. Preserve natural workflow keys. Use the host's opaque
deployment-bound run reference for links. Resolve and reauthorize every direct lookup,
including descendants. Never reconstruct ownership from a client tag, session or name.

In `shikigami-core/inspection/Shikigami/Inspection/Operations/Fleet.hs` serve `GET /runs` and `GET /runs/{run}`.
Add the selection read beside the private `indexStatement` in `AgentRun/Index.hs`.
Select the first admission per workflow before filtering even if a later duplicate would
be visible. Reuse the host resolver for direct access. Use `gatherAdmittedRunFacts` and
`classifyRun` as the read-only reference for lifecycle. Project safe fields explicitly,
excluding session identifiers, payloads, raw reasons and report locations. Keep waiting, executing,
unknown history, absent instance, malformed history and unavailable store distinct.
Show HTTP receipts awaiting workflow admission separately and merge once by verified
run identity. In `AgentRun/Ledger.hs` use retained acceptance and disposition only.
Do not call `refreshRunDisposition`. Tag queued entries separately and authorize against
the receipt's agent and caller. Omit them when a required binding is missing. Allow
receipt detail only, without graph or command targets, until the first admission proves
the owning principal. On refresh replace the queued row with the admitted one only after
checking both identities and the current scope. Include eligible command targets in admitted
detail through the host provider when available. Test an absent provider and follow a
real root target into preview when the command handler lands.

Label pre-admission coverage honestly for triggers without a durable receipt.
Retain schedule, event, stream, manual and delegated admissions. Expose
conversation-linked work only with a recorded association and separate permission.
Never turn an unattached conversation turn into an admitted run.

Use the host's Relay connection and error rules for growing lists. Ship
`POST /runs/batch` (`batchGetRuns`) with run detail in M1 and `POST /agents/batch`
(`batchGetAgents`) with agent detail in M2. Batch the facts for all visible IDs without
mutating queue state. With the same grants, test a hidden sibling, missing ID and
duplicate against single lookups. Test bidirectional Relay walks with tied sort keys.

Start in `shikigami-core/test-postgres/Shikigami/AgentRun/IndexSpec.hs` with a permitted parked approval, a
forbidden sibling and a queued request. From the first page open detail, drive admission,
then observe one run. Test page boundaries with identical timestamps, hidden rows and
an older retained admission. Use a stable high-water mark and last examined key for
bounded traversal. Bind opaque continuations to caller, policy revision, filters and
deployment. Cap a page at 100. Keep the last examined scan position server-side.
When a bounded scan exhausts its budget, expose partial coverage and resume building
a new selection on the server. Freeze membership and sort keys of every issued page
sequence, including partial ones. Refresh the first page to pick up new coverage.
Admit the queued request between pages and walk both directions. The old sequence must
retain its original membership or explicitly expire. A fresh sequence shows one run.
Never mint a phantom Relay edge or imply an empty partial result is definitive.

### M2. The agent directory and fleet overview show live, permission-filtered changes.

Add `GET /agents`, `GET /agents/{agent}` and `GET /overview`. Reuse the catalog
and directory passed from server boot. Return safe declared capabilities, enabled
state, admission availability, freshness and links to permitted recent work. Distinguish
declared capability from effective permission. Exclude secrets and configuration paths.

Support exact run lookup and filters by agent, trigger, objective, lifecycle, activity
and time range. Define visible active, waiting, failed and terminal totals over the
selected interval, separately from page length. State whether totals are complete.
Avoid walking every workflow per refresh. Measure bounded batches on an old active
run behind many completed runs. Add an indexed Shikigami-owned read model if needed,
backfilled only from durable facts, with lag, restart and rebuild checks. An incomplete
scan must never report a complete zero.

Publish `fleet` and `overview` subscriptions on `/ws` for identical filter scopes.
Use a bounded first-page replacement after membership changes. Page eviction does not
establish termination. Cache only equivalent authorized views. Suppress wakes, change
a directory record and finish a run. Verify recovery on fallback, then revoke one
viewer and ensure another continues. Compare each recovered view with a fresh GET.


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
just new-migration operations-fleet-lookup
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

Register `shikigami-server/test/Shikigami/OperationsFleetSpec.hs` in `shikigami-server/shikigami-server.cabal`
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
cabal test shikigami-api-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
```

Expect PASS from each suite and a successful boundary check. Record the observable results
and any outstanding limitations here. Use only disposable credentials and migrated fixtures.


## Validation and Acceptance

With two differently scoped operators, compare returned keys and totals against seeded
visible admissions. Adding a hidden agent must leave visible counts, identifiers and
live changes unchanged. Try replaying a cursor after policy change or against another
deployment. Check queue contents, dead-letter receipts and workflow histories before
and after observation. Measure reads per shared view under churn and after detachment.


## Idempotence and Recovery

Discard expired cursors and fetch the first page. Rebuild derived rows in batches from
verified admissions without rewriting owners. Disable the fleet registration independently
of public run history. If storage changed, preserve it through rollback.


## Interfaces and Dependencies

Reuse the host's run reference and exact access guard. Own bounded fleet selection,
detail composition and fleet subscriptions. [Plan 169](../plans/169-trace-delegated-work-and-inspect-retained-execution-timelines.md) and [Plan 170](../plans/170-report-live-resource-use-and-surface-work-needing-attention.md)
consume M1. Offer graph navigation through the scoped graph endpoint only when registered.
Keep local `RunIndexRow` JSON and `shikigami-api/src/Shikigami/AgentRun/Api.hs` unchanged.

Use the server route and capability registry in `shikigami-core/inspection/Shikigami/Inspection/Operations.hs`
from [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) M1. Add the feature's HTTP schemas, live messages where applicable and sanitized
examples to `contracts/operations/v1/` in the same change. Exercise them through the standalone
client. Preserve earlier v1 consumers under [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md). Run against the isolated
host first. If the M2 production mount is already present, repeat there before acceptance.
Otherwise register the same checks for the host's M2 integration run. Keep console code and UI dependencies outside the server.

Revision 2026-12-27. Align fleet pages, partial coverage and batch lookups with the shared API standards. This keeps the UI and server on one HTTP contract.

Revision 2026-12-27. Separate queued receipt access from admitted runs and keep each
page sequence stable when admission or scan coverage changes.
