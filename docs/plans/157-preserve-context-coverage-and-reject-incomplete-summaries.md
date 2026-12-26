---
id: 157
slug: preserve-context-coverage-and-reject-incomplete-summaries
title: "Preserve context coverage and reject incomplete summaries"
kind: exec-plan
created_at: 2026-12-26T20:41:42Z
intention: "intention_01mat1c89getsbd3je3z49vb4y"
master_plan: "docs/masterplans/25-make-agent-outcomes-trustworthy-across-failures-and-restarts.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T20:41:42Z
---

# Preserve context coverage and reject incomplete summaries

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A long-running Skill can resume with a complete account of which messages the model saw and which were
summarized. A partial summary ending at a token limit never becomes accepted context. Existing summaries
remain disabled by default.


## Progress

- [ ] M1. A token-limited summary cannot replace history.
- [ ] M2. Every source position has a reproducible disposition.
- [ ] M3. Restart reuses the same selection under the pinned model budget.


## Surprises & Discoveries


## Decision Log

2026-12-26. Freeze the selection of source messages before summarizing. Reserve space for the summary
and refuse explicitly if it cannot fit. This keeps the operation replayable and avoids an unbounded
chain of resampling.


## Outcomes & Retrospective


## Context and Orientation

`shikigami-core/src/Shikigami/Execution/Policy.hs` selects groups of messages with `selectContextView`.
A group keeps a tool request and its observations together. `prepareModelOperationInput` summarizes
omitted positions, adds the resulting text and currently selects again. That second selection may
displace another group. The ordinary reply validator also allows the model's `Length` stop reason. Both
are source findings to reproduce.
[ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md) gives summaries
normal accounting, no tools and an exact source digest.
[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) preserves
original protected operations.
[ADR 59](../adr/0059-harness-policy-is-frozen-at-admission-and-shared-with-ephemeral-execution.md) keeps
repository instructions and the current request fixed and shares policy with one-off execution.


## Plan of Work

### M1. A token-limited summary cannot replace history.

Start with `shikigami-core/test/Shikigami/ExecutionPolicySpec.hs`. Supply nonempty partial text with
`Length` and a matching source digest. Add a dedicated `validateSummary` in
`shikigami-core/src/Shikigami/Execution/Policy.hs` requiring a normal Stop, valid header, nonblank plain
text, no tool calls, unsupported data or failure. Use it at summary consumption in both durable and
`shikigami-core/src/Shikigami/Execution/Ephemeral.hs` paths. Verify an ordinary answer still uses its
own output policy. Keep the failed actual call accounted.

### M2. Every source position has a reproducible disposition.

Create a near-ceiling fixture where adding a summary would push out an extra message. Include a signed
continuation, grouped tool results, fixed instructions and an explicit request. Compute a protected
coverage record mapping original positions to retained, summarized or explicitly omitted by policy.
Summarization-enabled compaction must cover all non-retained groups. Reserve bounded serialized bytes
for the labeled summary before selecting its source. Attach the accepted summary only to that frozen
selection. Refuse if the full source, mandatory messages or actual encoded result cannot fit. Never use
a token count as a byte count.

Keep coverage optional and versioned on `ModelOperationInput`. Bind it to the original source digest,
policy and summary outcome. Preserve ordering, original indices and complete groups. In
summaries-disabled mode report omissions explicitly. Test disjoint sets, exact union, Unicode escaping
and a one-byte overflow. Add a bounded diagnostic of counts and refusal reason without exposing prior
messages.

### M3. Restart reuses the same selection under the pinned model budget.

In `shikigami-core/src/Shikigami/Execution/Driver.hs` and
`shikigami-core/src/Shikigami/Execution/Executor.hs` apply a per-model input allowance with reserved
response capacity, narrowed by admitted policy. Use verified model limits and a conservative estimator
with explicit units where exact counts are unavailable. Keep the serialized byte ceiling independently
enforced. Store effective bounds with new input versions. Count fixed instructions and reserve space for
the offered menu through a shared sizing function. A summary has no menu. Prove a smaller model refuses
or compacts earlier and replay ignores later catalog changes.

Extend the recorded-summary restart fixture in
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` across a stop after summary
commitment and before the next request. Use `shikigami-core/src/Shikigami/Execution/Store.hs` to restore
the same inputs. Document counts, defaults and refusal behavior in
[durable execution](../operations/durable-execution.md).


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

Check that the policy suite exercises both Length and Stop. Require the PostgreSQL fixture to observe
exactly one summary and one subsequent model request on successful restart, with the same accepted
summary reference.


## Validation and Acceptance

Check message coverage for budget boundaries and mixed tool exchanges. A summary with a tool call, stale
digest, token cutoff or empty body cannot reach the next request. An unavailable or changed model must
never silently expand a budget. Re-run without summaries, check old input byte fixtures and verify no
extra summary call. Limit the guarantee to coverage of source messages. Semantic faithfulness of
generated prose is a separate question.


## Idempotence and Recovery

Run with scripted responses. Preserve old decoders and never rewrite accepted inputs. Keep the old
selection rule for historical snapshots that lack the new version. Fail a new attempt explicitly if
coverage cannot be proved. A restart must not spend another summary call to hide the failure.


## Interfaces and Dependencies

No hard prerequisite. This plan owns the input sizing and source coverage functions.
[Plan 161](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md) supplies
serialized menu and guidance sizes to that interface. Until then measure the full frozen menu. Do not
admit new summaries, tools or budget through the sizing calculation. Follow
[workflow versioning](../workflow-versioning.md) for changes under Agent or Flow. Declare a permanent
patch in `domain/shikigami` for changed step shapes, retain the old branch and test a suspended
pre-change journal alongside a fresh run. Preserve absent-field encoding and old result readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.
