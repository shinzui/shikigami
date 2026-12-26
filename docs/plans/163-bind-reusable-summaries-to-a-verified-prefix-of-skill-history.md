---
id: 163
slug: bind-reusable-summaries-to-a-verified-prefix-of-skill-history
title: "Bind reusable summaries to a verified prefix of Skill history"
kind: exec-plan
created_at: 2026-12-26T21:25:22Z
intention: "intention_01mat3wvsdemrv34pz9wtcc4t3"
master_plan: "docs/masterplans/28-compact-durable-skill-context-in-the-background.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T21:25:22Z
---

# Bind reusable summaries to a verified prefix of Skill history

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A Skill can summarize an older, complete part of its history and safely use the result after more
messages have arrived. A clean restart must yield the same model input. This plan delivers a synchronous
mode and a tested adoption function for a later background producer.


## Progress

- [ ] M1. A prefix proof distinguishes an append from a changed source.
- [ ] M2. A protected synchronous summary survives restart and covers the next input exactly once.
- [ ] M3. A real stored result can be checked against a longer window without weakening legacy replay.


## Surprises & Discoveries


## Decision Log

2026-12-26. Give prefix summaries an explicit protected version. The current whole-input digest remains
valid for the existing mode. A prefix needs its own proof because adding a tool exchange changes the
whole input.


## Outcomes & Retrospective


## Context and Orientation

Start after [Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) M3.
That work distinguishes incomplete summaries from clean text, tracks which source positions the next
request covers, protects corrections to invalid responses and freezes the model budget. A prefix is the
contiguous oldest sequence of complete, replaceable groups in this history. A group can contain an
assistant call and all matching tool results. A frontier marks the first group left out of the summary.
The suffix starts there and can grow.

In `shikigami-core/src/Shikigami/Execution/Policy.hs` follow `selectContextView` and
`prepareModelOperationInput`. A selection of recent messages can omit nonadjacent groups. Its complement
need not be a prefix. `shikigami-core/src/Shikigami/Execution/Store.hs` reconstructs a replay window
from the latest ordinary accepted model input and subsequent results. A replay window can have different
relative offsets after compaction. `shikigami-core/src/Shikigami/Execution/Transcript.hs` defines the
durable identities.
[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) requires
protected inputs and lifecycle to commit together.
[ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md) preserves mandatory
context and charges each tool-free summary as a model call.
[ADR 59](../adr/0059-harness-policy-is-frozen-at-admission-and-shared-with-ephemeral-execution.md) keeps
policy stable across resume and shares the ordinary rules with ephemeral execution.
[ADR 52](../adr/0052-assignments-pin-whole-run-selection-and-account-every-provider-attempt.md) fixes
the binding for the assignment.


[Proposed ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md) assigns repair
eligibility to the execution store. Keep purpose, trusted evidence and allowance checks there. A
reusable summary cannot authorize a repair or complete a run.

## Plan of Work

### M1. A prefix proof distinguishes an append from a changed source.

In `shikigami-core/src/Shikigami/Execution/Policy/Types.hs` and
`shikigami-core/src/Shikigami/Execution/Policy.hs` add a pure planner and verifier. Identify positions
by durable lineage and group identity, including the prior adopted summary and its coverage, even across
a rebased replay window. Bind the execution, history origin, prior adoption, ordered covered identities
and content digests, frontier, mandatory instructions and anchor, policy, model binding, estimator and
budget version. Bind the summary request to its exact source, instructions and output bound. Keep the
full original selection digest and an ordered commitment to the retained tail for checking that existing
history grew only by appending. Keep all of this in protected data.

Choose a boundary with a complete retained tail and enough room for a labeled summary. Preserve
immutable instructions, the initial request, required opaque or signed continuations and every
unresolved exchange. Refuse a cut through a required group or a gap in the covered range. Use the
ordinary blocking policy where no safe prefix exists. Keep repair turns on the dedicated protected path
from [Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md). A changed
correction or intervening repair invalidates a pending candidate.

Add examples to `shikigami-core/test/Shikigami/ExecutionPolicySpec.hs`. Use groups A, B, C with B a tool
exchange. Summarize A and B, retain C, append D. Accept C and D exactly once. Reject a missing result,
reordered C, modified A, different execution, replaced predecessor, changed binding, unknown encoding or
incomplete model finish. Test repeated identical messages at distinct positions.

### M2. A protected synchronous summary survives restart and covers the next input exactly once.

Select the new format explicitly on fresh durable admissions through
`shikigami-core/src/Shikigami/Execution/Start.hs` and
`shikigami-core/src/Shikigami/Execution/Transcript.hs`. Preserve old absent fields and digest bytes.
Keep the feature disabled by default. Use the same policy encoder and result validator as
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md). Store the
descriptor with the accepted `ModelSummary` input and bind the successful protected result to that
operation. Keep its ordinary cursor, continuation and accounting rules.

Pass the accepted result from `loadModelReplayWindow` through
`shikigami-core/src/Shikigami/Execution/Driver.hs`. At `checkedOperationInput` in
`shikigami-core/src/Shikigami/Execution/Store.hs` independently verify the current history with the
shared function. Rebuild retained groups from the current window. Require exact disjoint coverage of old
and new positions, expanding earlier summaries transitively. Check actual encoded bytes and pinned model
units including the actual menu, mandatory context and response reserve. If the remaining suffix is too
large, refuse adoption and ask the ordinary policy for a new valid selection or an explicit refusal.
Never truncate or summarize the same failed call again implicitly.

Commit the chosen result reference, frontier, new coverage and final input together under the expected
cursor and predecessor. A repeated delivery returns the original accepted bytes. A competing adoption
loses the compare-and-set. Make later reconstruction use the accepted input without reading current
policy. In `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` run the existing blocking
summary fixture in both modes. Restart after summary settlement and again after next-input acceptance.
Compare the dispatched request and operation count with an uninterrupted control.

### M3. A real stored result can be checked against a longer window without weakening legacy replay.

In the same PostgreSQL suite load the real M2 result through the production reader. Supply a
reconstructed extended window from the fixture with one complete later exchange, using the production
verifier before submission. Verify the exact new model input and run the negative controls with a
changed retained group and a one-byte overflow. Keep this test independent of a second producer. Actual
simultaneous writes are covered in
[Plan 164](../plans/164-run-speculative-summaries-alongside-foreground-skill-work.md).

Exercise two compactions in succession, stale predecessor replay, catalog changes and the protected
repair fixture. Confirm the old full-digest reader rejects an altered source. Record the format,
retained lineage and compatibility decision in a new ADR alongside
[ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md) and document
activation and refusal reasons in [durable execution](../operations/durable-execution.md).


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
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Run the core suite for M1 and both suites for M2 and M3. Expect `PASS` for each suite and successful
gates. Record the observed counts and the two restarted request comparisons in this plan. Follow
[workflow versioning](../workflow-versioning.md) for changes under Agent or Flow. Declare a permanent
patch in `domain/shikigami` for changed step shapes, retain the old branch and test a suspended
pre-change journal alongside a fresh run. Preserve absent-field encoding and old result readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.


## Validation and Acceptance

Use the deterministic model fixture. For A+B summarized and C+D retained, inspect the outgoing messages
for one labeled result, exactly one C and D in order and all mandatory context. The covered source
contains A and all of B once. Reusing this result after changing C must fail before provider dispatch.
Reopening the accepted operation twice must produce byte-identical input and no extra summary debit. No
message, protected digest or raw model output may enter ordinary diagnostics.


## Idempotence and Recovery

Repeat suites on fresh fixture databases. Fail closed on corrupted protected bytes. A valid but stale
result can be ignored while its accounting remains intact. Disable new admissions to roll back. Retain
the new readers until every execution using them has drained. Never rewrite accepted inputs, drop
protected history or regenerate baseline files just to pass a gate.


## Interfaces and Dependencies

This is EP-1 of the linked MasterPlan. It requires
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) through M3. Keep
the prefix descriptor, summary result reference and prepare/verify functions internal to the execution
policy. Return a checked model input or a typed refusal.
[Plan 164](../plans/164-run-speculative-summaries-alongside-foreground-skill-work.md) must use the same
verifier at the store boundary. Keep Haskell record fields unprefixed. Any published Dhall option
follows [schema publication](../architecture/schema-publication.md) with a separate schema commit and
submodule update.
