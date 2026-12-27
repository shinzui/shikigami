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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:24:32Z
      verdict: "changes-requested"
      note: "Trace direct, prepared and decision attempts through their distinct transactions and authorize each included run before aggregation."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:29:34Z
      mode: "update"
      note: "Specify transaction-safe attempt attribution, scoped totals and authorization, legacy compatibility and end-to-end checks."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T02:15:38Z
      mode: "implement"
      note: "Capture usage in accepting transactions and expose scoped run and turn totals."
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

- [x] 2026-12-27 UTC. M1. Direct and prepared receipt publication passed restart, replay, interrupted-stream and transaction rollback checks.
- [x] 2026-12-27 UTC. M2. Run, conversation, decision, delegated and summary fixtures reconciled. Late receipts filled a gap during progress and after success.
- [x] 2026-12-27 UTC. M3. Both CLI entry points completed offline. Local processes, the bearer-protected typed client and the API compatibility gates passed.

The migration smoke tests passed with the refreshed schema snapshot. The isolated operator
trial applied migration 0060 again without error. The OpenAPI generator reproduced the
checked-in bytes. Only run detail gained the optional summary. The local help diff added
the new commands. The final targeted rerun passed 41 PostgreSQL, two agent and two server
tests after tightening uncertain counts and mapped decision publication.


## Surprises & Discoveries

The ordinary provider wrapper can commit directly or hand its result to an execution attempt.
An uncertain attempt can retain a late response before reconciliation accepts it. Decision
accounting can also run without a selection assignment. Reading only selection rows loses work,
and summing both ledgers counts some work twice. A typed decision may also have a
different assignment from its parent. The retained preparation and resource receipt identify
that selection. An ordinary assignment lookup alone would miss it.


## Decision Log

2026-12-26. Keep reporting separate from budget settlement. A partial subtotal always carries its
coverage. Neither estimated rates nor missing observations establish a paid invoice.


2026-12-27. Store membership in the existing admission, recall and record-user step bodies.
These writes are idempotent and neither step names nor journal result shapes change.
A replay that has already passed admission cannot certify historical coverage. Preserve the
original outcome encoding in the absence of an observation. Use a repeatable-read transaction
for authorization, membership and bounded pages of attempt facts. Verify recorded sessions
through the memory owner. Keep coverage loss for opaque coding-agent work monotonic.

2026-12-27. Expose `Shikigami.AgentRun.Usage` for authorized and local readers and `Shikigami.Execution.Usage` for their typed observations and membership fixtures. The provisional core export list gained only the three reviewed operator modules. Existing exports and the pack SDK stayed unchanged.

## Outcomes & Retrospective

Three sent calls contributed 100, 40 and unknown tokens. Both the typed HTTP client and the
local process reported 140 known tokens with two of three measured. The zero reported cost
and rate estimate remained distinct. All 101 calls contributed across two detail pages.
The original bearer retained access. A different bearer replaying the same key received
no usage even after the usage table was removed. Adding a hidden child with a measured
cost left the authorized summary unchanged.

Session rotation and a new epoch retained both turns. A gap in generations made coverage
partial and a shared child counted once. The mapped, root-only and evidence-only decision
fixtures agreed with their actual provider calls. Discarded and reused summaries retained
one dispatch. Superseded attempts settled without replacing the result. No speculative
worker was required. Plan 164 owns its separate integration when available.

[IR-32](../improvement-requests/serve-attributable-model-usage-and-cost-per-run.md) is complete.
[ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) preserves the
authorization and measurement rules. Plan 86 retains live billing reconciliation.
[FRIC-161](../friction-log/161-the-conventions-check-reports-seven-unrelated-findings-on-the-operator-candidate.md)
was accepted for this scope because the seven remaining conventions findings were present
in two unchanged files before implementation.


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
[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) keeps
protected replay and lifecycle changes atomic. [ADR 60](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md)
preserves the original attempt's receipt when recovery issues a replacement. A replayed transcript
cannot establish actual spend.
`shikigami-core/src/Shikigami/Agent/Conversation/SessionIndex.hs` links a conversation to a session,
whose identity must be checked through `mori://shinzui/kioku/packages/kioku-core`. The latest index
alone cannot account for older conversation turns. [ADR 58](../adr/0058-conversation-acceptance-and-wakes-retain-their-generation.md)
keeps the accepted message and workflow generation together. [ADR 43](../adr/0043-decision-provider-wrappers-own-actual-attempt-boundaries.md)
places each real decision call inside the provider wrapper. [ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md)
includes model summaries in the same accounting path. [ADR 47](../adr/0047-public-api-authentication-is-a-verifier-at-the-vertical-mount.md)
identifies the caller. [ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md)
limits totals to authorized attempts.


## Plan of Work

### M1. One ordinary model attempt yields an attributable, repeatable observation.

Add a bounded versioned observation for model calls in
`shikigami-core/src/Shikigami/Execution/SelectionStore.hs` and capture it from the accepted terminal
evidence before `shikigami-core/src/Shikigami/Execution/SelectionRuntime.hs` reduces it to budget
dimensions. Persist it with the existing actual receipt in the same transaction, including the
late-reconciliation path. Keep observable estimates out of the trusted budget settlement fields. Link
agent, run or conversation turn, session, assignment, operation, attempt, selected and observed model,
purpose and evidence revision. Record unknown fields explicitly. Keep legacy outcome decoding,
absent-field encoding and request fingerprints stable. Add indexed Shikigami-owned membership
and observation rows in a new migration. Use
`shikigami-migrations/sql-migrations/0017-execution-selection-call-facts.sql` as a reference.
Key membership by the admitted owner and assignment when present, and an observation by the owning
attempt. Index both directions. A missing observation must leave the attempt visible.

Start at `reserveSelectionCallTx` and `finishTerminal` in the selection store and runtime.
Bind the attempt to the recorded run and session before provider IO. Capture normalized evidence
from blocking and streaming terminals before `outcomeFor` drops category and estimate detail.
For direct calls commit with `finishSelectionCallTx`. For prepared calls follow `dispatchModel` in
`shikigami-core/src/Shikigami/Execution/Executor.hs` through `AttemptResult` in
`shikigami-core/src/Shikigami/Execution/Attempt.hs` into `completeExecutionAttempt` in
`shikigami-core/src/Shikigami/Execution/Store.hs`. Carry optional versioned facts through the
protected receipt, preserving old bytes when absent. Publish only inside the accepting transaction.
For uncertain attempts `recordLateExecutionReceipt` can stage a result. Publish on
`settleRetainedReceipt` during reconciliation or superseded settlement, preserving the replacement's
logical outcome. Never perform an independent write from the provider callback.

First round-trip one scripted ordinary call through
`shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs` and compare the observation
after replay. Use the accepted usage availability and cost basis from
`mori://shinzui/baikai/packages/baikai`. Keep input, output, cache read and cache write disjoint.
Reasoning tokens are an output subset. A synthetic zero or inconsistent usage conveys no measured total.
Use the pinned 0.11.0.0 availability annotation to distinguish missing categories from measured zero.
Test a dropped stream, a restarted prepared call and a forced transaction rollback. Require the
same attempt id and one observation on replay, no observation after rollback, and unchanged
settlement compared with the existing fixture.

### M2. Run and conversation totals reconcile across retries and child work.

Add `shikigami-core/src/Shikigami/AgentRun/Usage.hs` with bounded indexed owner reads and a pure
aggregation function. For local runs add or reuse the first `run.admitted` lookup by ascending sequence
for the exact run id in `shikigami-core/src/Shikigami/AgentRun/Index.hs`. Check the recorded agent and
principal against the membership. Follow `assignmentIdFor` in `shikigami-core/src/Shikigami/Agent/Workflow.hs`
and `admitConversationExecution` in `shikigami-core/src/Shikigami/Agent/Conversation.hs`. Persist
the original conversation id, epoch, workflow id, generation, message and session with the accepted
turn's assignment before its first call. Reuse `conversationAssignmentIdFor` from
`shikigami-core/src/Shikigami/Execution/AssignmentKey.hs`. Replaying the same message must converge.
Exercise inline and durable turns across rotation and a new epoch. Use the recorded Kioku session
in its memory space for verification. Never recover membership from an id prefix or latest session.
Persist exact parent and child coordinates at accepted delegation. Traverse those links once per
visible owner and deduplicate shared attempts. Preserve a gap for missing historical membership
and for providers that cannot report individual calls. Only a complete inventory can prove no calls.
Record coverage from admission onward, including an owner with no attempts. For a covered run
parked before its first call return zero sent attempts, zero eligible measurements and null
measurement totals. For an older run lacking inventory evidence return unknown coverage and
no assertion of zero calls. A measured zero has a positive observed count.

For decisions use `decisionCallHooksWithAccounting` in
`shikigami-core/src/Shikigami/Decision/Evidence.hs` and the call-to-receipt mapping in
`shikigami-core/src/Shikigami/Decision/Accounting.hs`. With `accountedDecisionHooks` use the mapped
selection attempt once. With `rootAccountedDecisionHooks` use the mapped root attempt even without
an assignment. For an evidence-only call use its owned decision call id in a distinct namespace.
Validate the retained preparation and run binding before merging. A provider id, request digest
or logical operation alone cannot identify an attempt. Count model generation, summaries, repairs
and linked child work once per attempt, retaining retry and purpose when known. Keep pre-send
refusals outside sent counts, uncertain dispatch separate and unresolved coverage partial.

Aggregate integer amounts by currency, unit, basis and pricing or evidence revision. Use checked
conversions and preserve reported, estimated and unavailable amounts separately. Return category totals
with observed and eligible counts, and null when no value is known. Test two turns, an internal retry, a
repeated receipt, a superseded late response and a summary. Count a shared child once. Bound response
groups and page drill-down deterministically without presenting a partial page as the aggregate.
Use one consistent read of the authorized membership and attempts. Aggregate over all matching
attempts before limiting detail. Test over 100 calls since `inspectSelection` caps inspection there.
Cap detail at 100 per page in stable owner and attempt order. Cap summary groups at 100, signal
truncation and preserve full coverage counts. Refuse corrupt rows inside the transaction.

For the pinned cost format convert nonnegative USD to integer millionths with explicit per-call
rounding up, checked before accumulation. Preserve basis and estimation reasons. Require an explicit
provider-total source with no estimation reasons even for zero. Keep rate-derived amounts
estimated and leave empty or ambiguous bases unknown. Never reprice historical calls from
today's catalog.

Exercise a summary whose result never enters the foreground history. Count its dispatch once
even after discard. Reuse of a ready result adds no attempt. A candidate withdrawn before
dispatch adds no sent call. If [Plan 164](164-run-speculative-summaries-alongside-foreground-skill-work.md)
is available, repeat these assertions in its held-provider fixture. Use the candidate's actual
attempt receipt and purpose. Never add the execution observation's summary counters to that
receipt. After the foreground run ends, accept a late receipt for that attempt and verify that
only its missing measurements and coverage change. Replay must preserve both the totals and
the terminal lifecycle. Plan 164 owns the worker and candidate state.

In ExecutionSelectionWorkflowSpec add a scripted Skill whose first call requests a gated tool.
Use the real permission path from `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs`
and a local test inbox. Reopen the store while parked, approve, resume and replay. Expect one
attempt before approval and exactly two after resume and replay. When the explanation read is
available, verify the nested review appears while parked and disappears on resolution before
resume. Keep the usage assertions runnable independently. Repeat with a declared approval before
any model call and compare the complete empty inventory with a legacy run lacking coverage.

### M3. Authorized users can inspect totals without reading a transcript.

Add `shikigami local runs usage RUN-ID [--json]` and
`shikigami local conversations usage CONVERSATION-ID [--json]` in
`shikigami-agent/src/Shikigami/Agent/Command.hs` alongside `runsParser`, with a new
`shikigami-agent/src/Shikigami/Agent/Command/Usage.hs`. Add a usage constructor to `RunsQuery` in
`shikigami-agent/src/Shikigami/Agent/Command/LocalRuns.hs` and dispatch it separately from show,
which rejects JSON. Register conversations in `localOperatorCommands`. Extend `localVerbs` in
`api-baseline/surfaces.dhall` and cover parsing, text, JSON and offline completion in CommandSpec
and FrontDoorSpec under `shikigami-agent/test/Shikigami/Agent/`. Use local operator authority
and the configured store. A supplied session id grants no access.

For HTTP add an optional usage summary on run detail through
`shikigami-api/src/Shikigami/AgentRun/Api.hs` and
`shikigami-server/src/Shikigami/AgentRun/Handler.hs`. The current show handler looks up a run by agent
and id. Keep that lifecycle path. Add a separate authorized reader to `ServerEnv` in
`shikigami-server/src/Shikigami/Server/Seam.hs` wired to the existing store in
`shikigami-server/src/Shikigami/Server/Boot.hs`. Use the verified caller from
`shikigami-server/src/Shikigami/Caller/Verifier.hs`. Introduce an explicit, default-empty set
of caller and agent pairs allowed to read run usage via `shikigami-core/src/Shikigami/App/Config.hs`.
Require bearer mode, a matching grant and a non-anonymous original `requestedBy` matching the
caller from `lookupRunRequestTx` in `shikigami-core/src/Shikigami/AgentRun/Ledger.hs`.
Test a replay by a different caller by reopening the same fixture under a second bearer identity.
The static verifier admits one configured identity at a time. Request data and the current
credential label alone confer no ownership. Keep issuer verification outside this work.

Apply that policy to each independently owned child before loading its usage. Internal operations
of the authorized assignment share its scope. Hidden children must affect no count, coverage,
group, flag or cursor. Compare the response with and without a hidden child. Omit the usage key
entirely on denial, disabled auth or missing ownership. For authorized reads distinguish a measured
zero, no calls and missing evidence. Handle store failure and corruption through the existing
unavailable and internal errors respectively. Preserve lifecycle precedence and existing errors.
Extend the custom `AgentRunStatus` encoder to omit each absent optional extension independently,
preserving existing nulls. Test every combination with `repositoryEvidence` and any accepted
outcome extension. Decode old responses and verify the new OpenAPI field remains optional.

Refresh `docs/api/openapi.json`, [HTTP usage](../user/http-api.md) and the
[local guide](../user/local-operator.md). Address IR-32's three criteria without claiming
[IR-31](../improvement-requests/verify-shomei-callers-on-the-agent-and-approval-api.md) or live invoice
qualification under [Plan 86](../plans/86-qualify-integrated-adaptive-autonomous-delivery.md).


## Concrete Steps

From the repository root, initialize the schema if empty and enter the development shell. Run the
relevant suite after each milestone and all suites below for acceptance. Register new test modules in
their suite’s Cabal stanza and Main module. The PostgreSQL suite uses `withShikigamiMigratedSuite` in
`shikigami-migrations/test-support/Shikigami/Migrations/TestSupport.hs` for an isolated database per
example. Use the test fixture and disposable inputs throughout. Scaffold the migration once in M1
and reuse the resulting manifest entry on subsequent runs.

```bash
git submodule update --init
nix develop
just new-migration attributable-model-usage
```

Run these checks inside that shell.

```bash
cabal test shikigami-core-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1'
cabal run shikigami-openapi
git diff -- docs/api/openapi.json
cabal test shikigami-api-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-client-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-agent-test --test-show-details=direct --test-options='--num-threads=1'
just migration-schema-isolation
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding
just cli-bin
just user-docs-validate
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Review the findings before refreshing changed surfaces. Confirm the diff contains only the intended
additions and repeat the gates on the combined candidate.

```bash
just api-baseline-pin cli-shikigami-local
just api-baseline-pin http-api
git diff -- api-baseline docs/api/openapi.json
just api-baseline
```

In `shikigami-server/test/Shikigami/AgentRun/HandlerSpec.hs` extend `withRunServerStore` to
exercise the real verifier and reader for disabled, ungranted, wrong-agent, wrong-owner and
authorized requests. Assert denied paths make zero usage queries. Exercise the typed show call
from `shikigami-client/src/Shikigami/Client.hs` against that server with test-only dependencies.
For the CLI add `shikigami-migrations:test-support` to the agent test suite. Keep
`withShikigamiFreshDatabase` open while invoking the front door supplied by Cabal through
the test's PATH. Set PG_CONNECTION_STRING to the fixture's connection and use its ids for
RUN_ID and CONVERSATION_ID. Supply a run with an HTTP acceptance and equal visible scope,
plus a separate two-turn conversation.

```bash
shikigami local runs usage "$RUN_ID" --json
shikigami local conversations usage "$CONVERSATION_ID" --json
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
disclosed. Verify a decision with both records counts once, a root-only decision counts once,
and distinct retries with identical input remain distinct. Check the same totals through text,
JSON and authorized HTTP where applicable. Exclude prompts, tool arguments, keys and raw evidence.


## Idempotence and Recovery

Apply additive migrations twice to a scratch database. Preserve old rows. Rebuild summaries only from
retained ownership and receipt facts. A conflict aborts the transaction. Roll out the additive
schema and compatible readers before writers. If publication fails, roll back the coupled write,
retain prior receipts and retry through the owner. Disable new writes before retiring readers.
Keep readers for any retained formats already written and preserve captured evidence.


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

2026-12-26 revision. Follow each receipt through its accepting transaction, prove turn membership
and filter before aggregation. These changes prevent missed attempts, duplicate spend and leakage
through coverage counts.

2026-12-26 follow-up. Distinguish a complete empty inventory from missing history and measured
zero. Test unused summary work against its dispatch receipt because consumption can end before
the provider reports usage.
