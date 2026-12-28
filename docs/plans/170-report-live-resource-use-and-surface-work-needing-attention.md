---
id: 170
slug: report-live-resource-use-and-surface-work-needing-attention
title: "Report live resource use and surface work needing attention"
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
      note: "Specify bounded aggregate reads, paginated attention and usage breakdowns."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      mode: "update"
      note: "Replace locking observations with read-only snapshots and intersect attention and review permissions."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-28T19:58:06Z
      mode: "implement"
      note: "Verify scoped attempt totals and nonlocking resource observations."
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T17:18:44Z
      verdict: "approved"
      note: "Checked root and capacity lock isolation, bounded aggregation and provider visibility."
---

# Report live resource use and surface work needing attention

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

An operator can see where a run spent its allowance, what remains held and which work
needs attention. A mixed deployment can show watchdog findings when available and explain
an absent source without presenting an empty healthy result.


## Progress

- [x] 2026-12-28. Verified nonlocking ledger observations and bounded,
  assignment-specific usage reads in PostgreSQL.
- [x] 2026-12-28. M1. Authorized usage and resource views account for late and uncertain attempts.
- [x] 2026-12-28. Both hosts served the same scoped attention connection over
  HTTP and the socket. The registered watchdog distinguished an overdue
  completion from an unfinished attempt.
- [x] 2026-12-28. M2. A scoped attention feed combines owner findings without granting intervention rights.


## Surprises & Discoveries

A resource root can span several runs. A late provider receipt can change spend after a
run ends. A quiet watchdog can indicate that its own observation stopped.

`ResourcesStore.inspectRootTx` calls `withRoot` and `Capacity.inspectTx` calls `control`.
Both select rows for update. They compete with admission and cannot run in the read-only
transaction used by `AgentRun/Usage.hs`.


The selection ordinal counts the whole assignment. Only additional dispatches
under the same workflow and operation provide evidence of retries. Root holds
include exclusive allocations. An uncertain charge is part of the reservation,
so adding the two would double count it.

The standalone watchdog suite compiles the shared agent workflow fixture.
That fixture now imports the relations reader. Re-export it alongside the
other application run readers so the test uses the built owner module.
The pack SDK does not gain the application reader.

## Decision Log

2026-12-27. Give spending and attention their own refresh schedules and evidence checks.
A terminal foreground graph must not end accounting updates or confer control rights.


2026-12-28. Select up to 20 individually authorized generation-zero assignments.
Recheck original admissions in the same read-only repeatable-read transaction
as membership and attempts. Never follow a parent or a session as a grant.
Stop at 20 pages of 100 attempts across the request. Keep the public caller
and local inventory paths separate. Bound uncertain hold attribution at 200
attempts and require agreement with the root count before reporting amounts.

2026-12-28. Page coverage notices alongside findings. Order by urgency then
episode and invalidate a continuation if its source boundary changes. Keep
source failures independent with a 250 ms budget per optional reader.
Project deployment-wide watchdog facts only under an unrestricted grant.
Use the configured schedule and the operator command's default grace period.

## Outcomes & Retrospective

All 59 ExecutionResources and ExecutionSelectionWorkflow tests passed.
With both control rows updated in an uncommitted transaction, a separate
read-only poll returned both prior values within two seconds. After commit
both matched the locking reads. A partially billed attempt held only cost
until reconciliation. The operations summary matched native usage before
and after execution, across a parked approval, restart and replay. Duplicate
and stale grants failed closed. Both hosts passed the independent client and 16 Hurl
requests. A completed run with an uncertain attempt retained its subscription.
Late reconciliation produced three tokens once, including after reconnect.
An independently admitted hidden child spent 40 tokens. Fleet totals were
43 and three for the two viewers. Only the unrestricted grants exposed
capacity and the six root dimensions, with 57 of 100 tokens remaining.
Provider groups agreed with the run. The 80 percent warning uses integer
arithmetic over settled plus reserved units. All 94 focused watchdog and nine Kikan checks passed.
The mounted and loopback trials verified tied urgency, duplicate provider
rows, hidden sibling and review filtering, a cross-grant cursor refusal,
one stalled provider and the absent watchdog report. The socket matched
the default HTTP page. Notices can be on subsequent pages. Full regression passed with
656 PostgreSQL, 1,007 core, 314 worker, 120 server, 115 watchdog and
49 Kikan tests. All 11 kernel checks and the updated API comparisons
passed. Repeat the attention integration when Plans 171 and 172
register the command and review sources.


## Context and Orientation

Start after [Plan 168](../plans/168-discover-agents-and-follow-authorized-runs-across-the-deployment.md) M1 supplies scope-checked selection on the [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) M1 host. Use [Plan 169](../plans/169-trace-delegated-work-and-inspect-retained-execution-timelines.md) evidence
links if available. Independent run, usage and attention responses must work without them.

`shikigami-core/src/Shikigami/AgentRun/Usage.hs` provides `readAuthorizedUsage` for original public callers,
local reads and an attempt aggregator. Preserve the [ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) public grant and original
request-owner checks. Under [ADR 51](../adr/0051-resource-roots-own-conservative-reservations-and-actual-attempts.md) and [ADR 52](../adr/0052-assignments-pin-whole-run-selection-and-account-every-provider-attempt.md) a root is the shared ledger that reserves
resources for a run and descendants. `shikigami-core/src/Shikigami/Execution/ResourcesStore.hs` owns balances.
`shikigami-core/src/Shikigami/Execution/Capacity.hs` owns deployment concurrency under [ADR 109](../adr/0109-runtime-capacity-admission-shares-accepted-attempt-fences.md). [ADR 118](../adr/0118-the-watchdog-is-an-advisory-flow-agent-without-intervention-authority.md) and [ADR 120](../adr/0120-watchdog-liveness-is-an-operator-facing-ledger-verdict.md)
separate advisory findings from the watchdog's own liveness.

[ADR 153](../adr/0153-shikigami-owns-a-dedicated-agent-operations-contract.md) proposes an opt-in, server-only API for the future `shikigami-ui`. Paths below are
relative to `/v1/shikigami/ops`. [ADR 71](../adr/0071-first-release-inspection-is-an-isolated-administrative-runtime.md) keeps its pool and listener separate from the public
agent API. The browser never receives upstream credentials. A scope is the verified operator,
deployment, grant revision and permitted resources. Recheck it before returning protected data.


## Plan of Work

### M1. Authorized usage and resource views account for late and uncertain attempts.

Add an explicit operations scope to the usage owner and a projection in
`shikigami-core/inspection/Shikigami/Inspection/Operations/Resources.hs`. Serve `GET /runs/{run}/usage`,
`GET /roots/{root}/resources` and `GET /resources` for scoped fleet summaries.
An administrative read needs an explicit usage grant for each included owner.
Never impersonate the original caller or use a local unfiltered read. Select membership,
receipts and unique attempts in one repeatable-read transaction. Check conversation
and delegation membership independently. Require root-wide authority for root balances
and a deployment grant for shared capacity. A visible run alone must reveal neither.

Apply Plan 167's HTTP rules. Treat usage and root resources as operator-only
single-target projections. Document that exemption and the fixed dimension bounds
in OpenAPI. Serve growing provider/model breakdowns as a Relay connection at
`GET /resources/groups` with an authorized scope selector. Use Relay for attention.
Test equal urgency across page boundaries and prevent hidden groups affecting totals.

Use `observeRoots` in `shikigami-core/src/Shikigami/Execution/RootObservation.hs` for
bounded metadata. Add nonlocking balance and capacity reads in `ResourcesStore.hs` and
`Capacity.hs`, reusing their checked decoders and arithmetic. Keep the locking paths for
mutations. In a second connection hold uncommitted changes to the root and capacity
rows. Require an authorized read-only poll to return the prior committed snapshot
within its deadline while both locks are held. Commit, refresh and compare with owner
state. Limit total pages of attempts examined per refresh, marking incomplete coverage
when the limit is reached. A per-query row limit alone cannot bound the existing
`readMember` loop.

Report allocated, reserved, settled, held unknown, remaining and exhausted amounts
by dimension with explicit limits or unbounded state. Include time cutoff, active work,
waiting tickets, retry pressure and separate provider/model groups where evidenced.
Do not label total execution capacity as a provider quota. Group exact reported costs
separately from estimates by currency, unit and rate revision. Distinguish partial counts
and unknown tokens from zero. Count a dispatched discarded summary once, reuse zero times.
Include scoped budget warning thresholds with basis and observation time.

First compare the client with `shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs` before and
after a retry. Add `usage` and `resources` subscriptions on `/ws`. Share bounded
refreshes by equivalent scopes. Deliver late reconciliation after a terminal run and
verify no duplicated attempts after reconnect. Test root control, unknown settlement and
partial release against `shikigami-core/test-postgres/Shikigami/ExecutionResourcesSpec.hs`.

### M2. A scoped attention feed combines owner findings without granting intervention rights.

Create `shikigami-core/inspection/Shikigami/Inspection/Operations/Attention.hs` with `GET /attention` and an `attention`
subscription. Use the registered provider interface. Collect unresolved effects, verification
failures, exhausted budgets, expiring waits, blocked assignments and unavailable execution
sites from owner evidence. For each item include a stable source and episode reference,
safe severity, current reason, last evidence time, deadline, source coverage and permitted
links. Deduplicate within an episode. A new generation may create a new episode. Derive
available actions from the command owner at read time. Recheck on execution.

Build a bounded first page ordered by urgency and a stable tie-breaker. Retain the input
source boundaries for continuation. Never equate an item falling off a page with resolution.
When one provider times out, mark that source stale, withdraw actions and keep other sources
available. Do not persist a second truth about a review or unresolved effect.

For the optional watchdog, adapt `packs/flow-pack-watchdog/bodies/FlowPack/Watchdog/Ledger.hs`
inside the pack using a service registration under [ADR 143](../adr/0143-keep-the-v1-flow-pack-constructor-stable.md) and [ADR 131](../adr/0131-one-kernel-is-composed-two-ways-and-kikan-services-are-bindings.md). Report latest attempt,
last completed sweep, findings and incomplete coverage under a verified read scope.
Test the stock host without the pack and the Kikan distribution with an overdue completion
using `packs/kikan-shikigami/test/Kikan/WatchdogQualificationSpec.hs`. Accept typed provider
rows for decisions and reviews. A review row requires both attention and review access.
Check that losing either removes it from the feed and that a viewer without review
access sees no change in counts. Until installed, use test providers and report unavailable
capabilities. Repeat against each real provider when both sides are present.
Never manufacture a pending review from an approval-shaped graph node.


## Concrete Steps

Work from the repository root. Initialize an empty schema checkout and run the remaining
commands in the development shell.

```bash
git submodule update --init
nix develop
```

Register `shikigami-server/test/Shikigami/OperationsAttentionSpec.hs` in `shikigami-server/shikigami-server.cabal`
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
cabal test flow-pack-watchdog-test --test-show-details=direct --test-options='--num-threads=1'
cabal test kikan-shikigami-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-workers-test --test-show-details=direct --test-options='--num-threads=1'
just kernel-fitness
```

Expect PASS from each suite and a successful boundary check. Record the observable results
and any outstanding limitations here. Use only disposable credentials and migrated fixtures.


## Validation and Acceptance

With two scopes over the same deployment, hide one expensive child and check that its
spend, activity and attention count are absent for the narrower viewer. Verify independent
capacity permission, completion after disconnect, an uncertain charge and a late settlement.
Compare the first live page with GET after throttling, a missing wake and provider restart.
A stalled viewer cannot delay durable work or leave a sampler running after disconnect.


## Idempotence and Recovery

Disable a provider or detach a subscription independently. Recover with a fresh page,
never by releasing held funds or replaying a command. Preserve every original receipt.
Use the [resource guide](../operations/execution-resources.md) and
[watchdog guide](../operations/watchdog.md) to check owner state.


## Interfaces and Dependencies

Own the usage and attention views. [Plan 171](../plans/171-control-agent-work-through-attributed-commands-and-durable-receipts.md) owns outcomes and [Plan 172](../plans/172-list-and-resolve-pending-agent-approvals-under-operator-authority.md) owns actionable approval
entries. Consume them through the typed registration without requiring their implementations.
Use the separate per-source coverage flags in the combined trial. Keep framework diagnostics
and optional services outside the core kernel.

Use the server route and capability registry in `shikigami-core/inspection/Shikigami/Inspection/Operations.hs`
from [Plan 167](../plans/167-serve-a-versioned-operator-contract-and-scoped-live-graphs.md) M1. Add the feature's HTTP schemas, live messages where applicable and sanitized
examples to `contracts/operations/v1/` in the same change. Exercise them through the standalone
client. Preserve earlier v1 consumers under [ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md). Run against the isolated
host first. If the M2 production mount is already present, repeat there before acceptance.
Otherwise register the same checks for the host's M2 integration run. Keep console code and UI dependencies outside the server.

Revision 2026-12-27. Specify bounded aggregate reads, paginated attention and usage breakdowns. This keeps the UI and server on one HTTP contract.

Revision 2026-12-27. Avoid locking admission rows during live observation and prove
that a viewer cannot learn about a restricted review through attention counts.
