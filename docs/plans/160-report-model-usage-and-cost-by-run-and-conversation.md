---
id: 160
slug: report-model-usage-and-cost-by-run-and-conversation
title: "Report model usage and cost by run and conversation"
kind: exec-plan
created_at: 2026-12-26T20:41:42Z
intention: "intention_01mat1cgbkeqk9d41jqxjay1bh"
master_plan: "docs/masterplans/26-explain-agent-progress-and-model-usage-to-operators.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T20:41:42Z
---

# Report model usage and cost by run and conversation

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

Show the model, observed token categories, cost basis and gaps for one run or conversation. A retry
costs another actual attempt. Reading an existing receipt adds nothing. A caller without access to the
run must learn nothing about its spend.


## Progress

- [ ] M1. One ordinary model attempt yields an attributable, repeatable observation.
- [ ] M2. Run and conversation totals reconcile across retries and child work.
- [ ] M3. Authorized users can inspect totals without reading a transcript.


## Surprises & Discoveries


## Decision Log

2026-12-26. Keep reporting separate from budget settlement. A partial subtotal always carries its
coverage. Neither estimated rates nor missing observations establish a paid invoice.


## Outcomes & Retrospective


## Context and Orientation

[IR-32](../improvement-requests/serve-attributable-model-usage-and-cost-per-run.md) requests
attributable reads. `shikigami-core/src/Shikigami/Execution/SelectionRuntime.hs` converts terminal
evidence into resource quantities. `shikigami-core/src/Shikigami/Execution/SelectionStore.hs` stores
`CallReceipt` and `CallOutcome` by assignment and actual attempt. A logical operation can own several
attempts. [ADR 51](../adr/0051-resource-roots-own-conservative-reservations-and-actual-attempts.md) and
[ADR 52](../adr/0052-assignments-pin-whole-run-selection-and-account-every-provider-attempt.md) require
each actual dispatch to be accounted once.
[ADR 99](../adr/0099-assignment-call-readers-preserve-corruption-and-transaction-ownership.md) refuses
corrupt assignment data inside its transaction.
[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) forbids using
reconstructed model history to estimate actual spend.
`shikigami-core/src/Shikigami/Agent/Conversation/SessionIndex.hs` links a conversation to a session,
whose identity must be checked through `mori://shinzui/kioku/packages/kioku-core`. The latest index
alone cannot account for older conversation turns.


## Plan of Work

### M1. One ordinary model attempt yields an attributable, repeatable observation.

Add a bounded versioned observation for model calls in
`shikigami-core/src/Shikigami/Execution/SelectionStore.hs` and capture it from the accepted terminal
evidence before `shikigami-core/src/Shikigami/Execution/SelectionRuntime.hs` reduces it to budget
dimensions. Persist it with the existing actual receipt in the same transaction, including the
late-reconciliation path. Keep observable estimates out of the trusted budget settlement fields. Link
agent, run or conversation turn, session, assignment, operation, attempt, selected and observed model,
purpose and evidence revision. Record unknown fields explicitly. Keep legacy outcome decoding,
absent-field encoding and request fingerprints stable. Use an additive indexed projection in the
Shikigami schema when associations cannot be looked up with a bounded query.

First round-trip one scripted ordinary call through
`shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs` and compare the observation
after replay. Use the accepted usage availability and cost basis from
`mori://shinzui/baikai/packages/baikai`. Keep input, output, cache read and cache write disjoint.
Reasoning tokens are an output subset. A synthetic zero or inconsistent usage conveys no measured total.

### M2. Run and conversation totals reconcile across retries and child work.

Add `shikigami-core/src/Shikigami/AgentRun/Usage.hs` with bounded indexed owner reads and a pure
aggregation function. Include generation, summary, repair and linked child attempts. Join
`shikigami-core/src/Shikigami/Decision/Evidence.hs` by its actual call identity where the same call has
two representations. Record authoritative membership at admission for conversations across turns and
rotations. Deduplicate by owned attempt identity, keep retry as a separate attribute, exclude proven
pre-send refusals from sent counts and identify unknown dispatch separately. An unresolved attempt
retains partial coverage until its own receipt settles.

Aggregate integer amounts by currency, unit, basis and pricing or evidence revision. Use checked
conversions and preserve reported, estimated and unavailable amounts separately. Return category totals
with observed and eligible counts, and null when no value is known. Test two turns, an internal retry, a
repeated receipt, a superseded late response and a summary. Count a shared child once. Bound response
groups and page drill-down deterministically without presenting a partial page as the aggregate.

### M3. Authorized users can inspect totals without reading a transcript.

Add `shikigami local runs usage RUN-ID [--json]` and
`shikigami local conversations usage CONVERSATION-ID [--json]` in
`shikigami-agent/src/Shikigami/Agent/Command.hs` alongside `runsParser`, with a new
`shikigami-agent/src/Shikigami/Agent/Command/Usage.hs`. For HTTP add an optional usage summary on run
detail through `shikigami-api/src/Shikigami/AgentRun/Api.hs` and
`shikigami-server/src/Shikigami/AgentRun/Handler.hs`. The current show handler looks up a run by agent
and id. Enforce a verified caller's explicit run-read permission before loading usage. Initially
restrict access to a verified matching request owner under configured policy, omit it under disabled
authentication or absent ownership and leave denied callers with no cost details. No inference from a
submitted identity. Test mismatched callers and agent ids through the server seam and typed client.

Refresh `docs/api/openapi.json`, [HTTP usage](../user/http-api.md) and the local guide. Address IR-32's
three criteria without claiming
[IR-31](../improvement-requests/verify-shomei-callers-on-the-agent-and-approval-api.md) or live invoice
qualification under [Plan 86](../plans/86-qualify-integrated-adaptive-autonomous-delivery.md).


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
cabal run shikigami-openapi
git diff -- docs/api/openapi.json
cabal test shikigami-api-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-client-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-agent-test --test-show-details=direct --test-options='--num-threads=1'
just migration-schema-isolation
just cli-bin
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Test the HTTP contract in `shikigami-server/test/Shikigami/AgentRun/HandlerSpec.hs`. With the fixture
identifiers and matching local test configuration, compare these outputs.

```bash
build/cli-bin/shikigami local runs usage "$RUN_ID" --json
build/cli-bin/shikigami local conversations usage "$CONVERSATION_ID" --json
```

Expect each result to match the corresponding fixture receipts. The authorized run detail must agree
with the first command.


## Validation and Acceptance

Review the generated API changes, regenerate a second time and confirm identical bytes. Apply any
additive storage migrations twice against a fresh test database and check both current and legacy
records. Use the checked-in declaration and journal corpus for compatibility.

Use two dispatched attempts reporting 100 and 40 total tokens plus one attempt with missing totals.
Expect three attempts, 140 known tokens and coverage two of three, unchanged by replay. Report an
estimated and a provider-reported amount separately. Prove a genuine reported zero remains visible,
legacy absence stays unknown, and late evidence fills exactly one gap. No read may change balances.
Include conversation rotation, an unlinked historical turn and a hidden child whose cost cannot be
disclosed.


## Idempotence and Recovery

Apply additive migrations twice to a scratch database. Preserve old rows. Rebuild summaries only from
retained ownership and receipt facts. A conflict aborts the transaction. A failed read returns
unavailable. Remove new readers before disabling new writes and preserve already captured evidence.


## Interfaces and Dependencies

No hard prerequisite. Own usage fields, read authorization for those fields, accounting joins and both
usage commands. Coordinate parser changes with
[Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) and independent optional
status fields with [Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md).
[ADR 21](../adr/0021-operator-verbs-wrap-the-owning-library.md) and
`mori://shinzui/keiro/okf/adrs/concepts/ADR-28` require owner APIs. Follow
[workflow versioning](../workflow-versioning.md) for changes under Agent or Flow. Declare a permanent
patch in `domain/shikigami` for changed step shapes, retain the old branch and test a suspended
pre-change journal alongside a fresh run. Preserve absent-field encoding and old result readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.
