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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:20:25Z
      verdict: "changes-requested"
      note: "Define coverage for ModelRepair and how replay preserves the pending repair and budget if compaction requires a summary."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:26:53Z
      mode: "update"
      note: "Own the protected input codec and prove bounded summary-to-repair replay in M2 before evidence repair consumes it."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:49:27Z
      mode: "implement"
      note: "Implement summary acceptance, protected repair coverage and model bounds."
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

- [x] (2026-12-26 21:51Z) M1. A token-limited summary cannot replace history.
- [x] (2026-12-26 21:57Z) M2. Every source position has a reproducible disposition and a pending repair survives summary restart.
- [x] (2026-12-26 21:57Z) M3. Restart reuses the same selection under the pinned model budget.
- [x] (2026-12-26 22:14Z) All 597 PostgreSQL cases, the workflow gate and both API baselines passed on the committed implementation.


## Surprises & Discoveries

The continuing-worker fixture used an allowance derived from four old messages.
Freezing the label space made its summary source too large to fit. Six old
messages under the same relative pressure exercise the intended restart while
leaving both requests feasible. The new binding check also preserves the
existing refusal wording. Both targeted PostgreSQL reruns passed.

`prepareModelOperationInput` currently skips summarization for `ModelRepair`. The store
admits a summary from `NeedModel` only and the executor always returns a summary to
`NeedModel`. Removing the selector's special case alone would lose the pending repair.


## Decision Log

2026-12-26. Implement M2 and M3 with one optional snapshot marker. The
estimator charges a token per UTF-8 byte plus 256 framing tokens and the full
menu. Reserve one quarter of remaining bytes, capped at 4096, for a labeled
summary. Refuse a changed catalogue limit at preparation and dispatch.

2026-12-26. Freeze the selection of source messages before summarizing. Reserve space for the summary
and refuse explicitly if it cannot fit. This keeps the operation replayable and avoids an unbounded
chain of resampling.

2026-12-26. Keep one protected input codec for ordinary requests, summaries and repairs.
Resume a summarized repair at its original validation decision so a restart cannot turn
it into an unrestricted model turn.


## Outcomes & Retrospective

Before M1 the matching-digest Length example returned a ModelTurn. All 18 policy
tests now pass, including invalid summary blocks and the ordinary Length control.
Validation happens on consumption, leaving the original attempt accounted.

M2 and M3 passed 982 unit tests, 597 PostgreSQL examples and 11
kernel checks. The repair fixture stopped after summary commitment and
rejected a different response, a replacement summary, a skipped repair and a
wider model window. Duplicate delivery and two resumes left three model calls,
one repair debit and the same summary reference. The escaped summary byte
boundary and one byte over were exercised alongside an ephemeral repair.
The shared fixture exports the configuration and scripted provider for Plan 156.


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
[Proposed ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md)
keeps repair eligibility with the execution store and input representation with context selection.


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

Own the single encoder and decoder of `ModelOperationInput` in `Policy.hs`. Add an optional
versioned extension for coverage and, when repairing, a protected repair description.
Select the new rules explicitly on new `ExecutionSnapshot` values in
`shikigami-core/src/Shikigami/Execution/Transcript.hs` at admission in
`shikigami-core/src/Shikigami/Execution/Start.hs`. Omit absent extensions in old encodings.
Require coverage for new inputs. Bind it to the original source digest,
policy and summary outcome. Preserve ordering, original indices and complete groups. In
summaries-disabled mode report omissions explicitly. Test disjoint sets, exact union, Unicode escaping
and a one-byte overflow. Add a bounded diagnostic of counts and refusal reason without exposing prior
messages.

Use the same selection for `ModelRepair` as for ordinary turns. The repair description
identifies the original terminal response, the purpose (format or missing evidence), a
bounded correction and, for evidence, a reference to the trusted decision. Keep the
correction mandatory and separate from source positions. Bind the description and frozen
selection to the summary input and following repair. Never summarize away the correction
or grant tools through it. Reject unknown versions and mismatched purpose, source or response.
Use the format correction in both durable and ephemeral execution. Evidence repair is
durable only and stays disabled until its owner can verify the decision.

In `shikigami-core/src/Shikigami/Execution/Store.hs`, extend `checkedOperationInput`
to admit a summary from `NeedValidation` only for an eligible repair with allowance left.
Check the original response, purpose and remaining turns for both calls. In
`shikigami-core/src/Shikigami/Execution/Executor.hs` commit that summary with a continuation
back to `NeedValidation` for the same response. Check the continuation at the store boundary,
including late receipts. Ordinary summaries retain `NeedModel`. In
`shikigami-core/src/Shikigami/Execution/Driver.hs`, use `loadModelReplayWindow` to recover
the accepted summary and original repair description. Admit only the matching repair
after rechecking eligibility. Refuse stale evidence, a second summary for the same decision,
or a plain model turn that would skip the repair. Each accepted operation advances its
own cursor and counts as a model turn. Only admitting the repair spends a repair slot.

Prove the handoff in `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs`.
Force a format repair to need compaction, stop after summary commit and resume twice.
Require one summary, one repair, one repair debit, identical feedback and full source
coverage. Reject a substituted response, exhausted allowance or insufficient remaining
turns before sending. Exercise the same size boundary in the ephemeral loop. Expose
the fixture for [Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md)
M3 to supply its own evidence decision. This milestone needs no workspace implementation.

### M3. Restart reuses the same selection under the pinned model budget.

At admission resolve the selected binding through
`shikigami-core/src/Shikigami/Execution/SelectionRuntime.hs` and freeze the context limit,
output reservation, units and estimator version with the selection. In the driver, executor
and ephemeral loop apply a per-model input allowance with reserved
response capacity, narrowed by admitted policy. Use verified model limits and a conservative estimator
with explicit units where exact counts are unavailable. Keep the serialized byte ceiling independently
enforced. Store effective bounds with new input versions. Count fixed instructions and reserve space for
the offered menu through a shared sizing function. A summary has no menu. Prove a smaller model refuses
or compacts earlier and replay ignores later catalog changes. Recheck the assembled
request including the correction and actual menu before dispatch. A missing binding or
unverifiable bound refuses before sending. Repeat the M2 repair test with a changed
catalog between summary and repair and assert identical accepted bounds or explicit refusal.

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

No hard prerequisite. M2 supplies the protected repair input and replay contract to
[Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) M3.
That plan adds evidence eligibility and feedback without adding a second decoder.
This plan owns input sizing and source coverage.
[Plan 161](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md) supplies
serialized menu and guidance sizes to that interface. Until then measure the full frozen menu. Do not
admit new summaries, tools or budget through the sizing calculation. Follow
[workflow versioning](../workflow-versioning.md) for changes under Agent or Flow. Declare a permanent
patch in `domain/shikigami` for changed step shapes, retain the old branch and test a suspended
pre-change journal alongside a fresh run. Preserve absent-field encoding and old result readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.

Revision (2026-12-26). Added the repair continuation and replay test to M2 so dependent
work can reuse a verified codec before the model sizing changes in M3.
