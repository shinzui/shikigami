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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T05:18:37Z
      verdict: "changes-requested"
      note: "A valid append changes the immediate predecessor and source digest. Specify how to verify ancestry and current coverage with menu and cursor changes."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T05:23:33Z
      mode: "update"
      note: "Specify protected ancestry, separate source and adoption digests, and test real menu, page and repair paths."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T05:25:16Z
      mode: "implement"
      note: "Implement and qualify protected prefix selection and replay."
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

- [x] (2026-12-27 05:33Z) M1. All 988 core tests passed, including lossless append, broken chain, changed source, mandatory gap and escaped-byte boundary cases.
- [x] (2026-12-27 05:43Z) M2. A protected synchronous summary survives restart and covers the next input exactly once.
- [x] (2026-12-27 05:43Z) M3. A real stored result can be checked against a longer window without weakening legacy replay.


All 988 unit tests, 625 PostgreSQL tests, the additional two-cut driver case, 11 kernel checks,
workflow conformance and 24 API surfaces passed. The full database rerun used four test threads.
Both prefix cases also passed together with one thread. The original serial suite used the
earlier overfull fixture.

## Surprises & Discoveries

The V1 input decoder equates the consumed summary's source digest with the current coverage
digest. A real append changes the latter. Also, `modelReplayWindow` replaces the predecessor
on each ordinary turn and rebuilds page notices from accepted outcomes.


The first append fixture filled the suffix too tightly for another complete exchange.
Changing only the history grouping kept the ceiling at 2300 bytes and made room for a
positive control. Both replay bytes and the assembled request count toward that ceiling.

## Decision Log

2026-12-26. Give prefix summaries an explicit protected version. The current whole-input digest remains
valid for the existing mode. A prefix needs its own proof because adding a tool exchange changes the
whole input.


2026-12-27. Reuse the existing snapshot policy field to carry the optional versioned marker.
The run and conversation branches choose their context at admission without changing a journal
step. Use the same receipt projection to build the replay window and to check appended groups.

## Outcomes & Retrospective

Both the ordinary and prefix controls produced the same encoded request after restart as
uninterrupted selection for their own mode. Each paid for one tool-free summary and one reply.
Two successive summaries around a tool exchange spent four model turns and retained one label.
The isolated append used the real stored answer and a synthetic lossless link. The next plan
must supply the actual concurrent producer. The operator switch is off by default. Workflow
steps did not change. No friction entries required triage.


## Context and Orientation

[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) M3 is accepted
(`22246aa8`, evidence in `02e1c183`). Its protected coverage partitions source positions, its validator
rejects incomplete summaries and its snapshot fixes the model window and output reserve. A prefix is the
contiguous oldest sequence of complete, replaceable groups in this history. A group can contain an
assistant call and all matching tool results. A frontier marks the first group left out of the summary.
The suffix starts there and can grow.

Start at `prepareSnapshotInput` in `shikigami-core/src/Shikigami/Execution/Policy.hs`.
New snapshots use `prepareCoveredInput` with `inputBounds`. Only snapshots without pinned limits
use `prepareModelOperationInput`. The newest-first selection in `selectWithin` can skip a large
group and retain an older small one. Its omissions need not form a prefix.
In `shikigami-core/src/Shikigami/Execution/Store.hs`, `modelReplayWindow` starts from the last
settled turn or repair's accepted context, adds the reply and tool results and projects the latest
page cursors. A cursor identifies the next position in retained output. The execution cursor instead
identifies the next ordinary operation. Keep both separate from message offsets.

[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) requires
protected inputs and lifecycle to commit together.
[ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md) preserves mandatory
context and charges each tool-free summary as a model call.
[ADR 59](../adr/0059-harness-policy-is-frozen-at-admission-and-shared-with-ephemeral-execution.md) keeps
policy stable across resume and shares the ordinary rules with ephemeral execution.
[ADR 52](../adr/0052-assignments-pin-whole-run-selection-and-account-every-provider-attempt.md) fixes
the binding for the assignment.

[ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md) assigns repair
eligibility to the execution store. Keep purpose, trusted evidence and allowance checks there. A
reusable summary cannot authorize a repair or complete a run.
[ADR 150](../adr/0150-model-facing-tool-views-carry-no-authority.md) requires the accepted menu
and typed page notices to survive compaction. This plan supplies the synchronous proof for
[proposed ADR 151](../adr/0151-summary-settlement-and-context-adoption-are-separate-decisions.md).


## Plan of Work

### M1. A prefix proof distinguishes an append from a changed source.

In `shikigami-core/src/Shikigami/Execution/Policy/Types.hs` and
`shikigami-core/src/Shikigami/Execution/Policy.hs` extend the existing pure selector with a prefix planner
and verifier. Use `messageGroups` and the mandatory rules of `selectWithin`. Keep the original
instructions and initial request intact. Locate the anchor with `contextRequest`. It can follow
initial history. Start at the oldest group, skipping the anchor only when it comes first.
Stop before an interior anchor, mandatory recent group, signed or opaque continuation, page
notice or incomplete exchange. Never jump across one. For blocking work choose the shortest
nonempty prefix that leaves the full suffix and label reserve within the ordinary allowance and
whose tool-free summary request also fits. For an early request expose the same search with a
minimum saving in encoded bytes after the reserve. Use the existing quarter of available bytes,
capped at 4096, for the encoded label and text. Keep the ordinary covered path if no cut works.

Identify original positions by snapshot and index, new replies and results by their accepted
operation and position within it. Carry those identities through retained groups. Bind the
descriptor to the execution, immutable snapshot, prior adoption, ordered group identities and
content digests, frontier, original source digest and retained tail. Include the exact summary
request, instructions, binding, estimator, limits and output cap in the verification. Preserve
the prior summary's coverage through its protected reference. Keep the proof bounded by using
references to earlier accepted partitions instead of copying full history into each request.

Check the chain of accepted inputs back to the recorded base. Allow intervening lossless ordinary
turns with matching predecessors. Reject missing links, substitutions, reordered or changed groups,
a new compaction or any repair. Recompute the current page notice from trusted operations separately
from the group comparison. A changed notice needs a matching result or page receipt. Preserve
committed preview bytes. Never infer group identity or page authority from generated text.

Add examples to `shikigami-core/test/Shikigami/ExecutionPolicySpec.hs`. After the anchor, summarize
A and B where B is a complete tool exchange. Retain C and append D through a new ordinary input.
Accept C and D exactly once despite the changed immediate predecessor. Reject a missing result,
modified A or C, broken chain, changed binding, different execution, forged notice, unknown version
or incomplete finish. Test history before a request, identical messages at distinct positions, a
mandatory gap and the smallest fitting cut on either side of an escaped-byte boundary.

### M2. A protected synchronous summary survives restart and covers the next input exactly once.

Add an operator-only `prefixSummaries` switch, off by default, to `harnessSetting` in
`shikigami-core/src/Shikigami/App/Config.hs`. Follow the existing `toolDiscovery` split from
`HarnessOverrides`. Require enabled `summaryTokens`, respect narrowing to zero and test decoding
in `shikigami-core/test/Shikigami/AppConfigSpec.hs`. Pass eligibility explicitly from Skill run
admission in `shikigami-core/src/Shikigami/Agent/Workflow.hs` through
`shikigami-core/src/Shikigami/Execution/Start.hs`. Freeze an optional marker in
`shikigami-core/src/Shikigami/Execution/Transcript.hs`. Leave conversation and ephemeral inputs on
their existing rules. No declaration change is needed.

Extend the single `ModelOperationInput` codec in `Policy.hs` with a versioned protected extension.
Omit absent fields. Keep V1 digest equality and exact request matching on all unmarked inputs,
including covered snapshots with no prefix marker. Bind the summary reference to the original
source and accepted outcome. On adoption bind the new view and coverage to the current source.
Require the verified extension to relate those two digests. Reject missing or conflicting proof.
Store the descriptor on the blocking `ModelSummary` input and retain its ordinary turn charge,
cursor and `NeedModel` continuation. Repairs still use the existing `NeedValidation` path.

Use `loadModelReplayWindow` in `shikigami-core/src/Shikigami/Execution/Driver.hs` for the proposal.
At `checkedOperationInput` in `Store.hs` independently reload the protected result and source,
verify its ownership and run the same selector under lock. Validate the reply with `validateSummary`.
Place the label once at the cut and preserve the entire current suffix in order. Require disjoint
coverage with exact union, including the earlier summary's underlying positions. Keep the current
predecessor. Reject an invalid blocking result explicitly without resampling. Return a typed stale
or too-large decision for an optional candidate so its caller can try ordinary selection. Corrupt
protected data always fails closed.

Compute the foreground menu from the current source before replacement via
`shikigami-core/src/Shikigami/Execution/ToolMenu.hs`. A committed search selects one request.
A summary uses no tools and consumes no search. Keep the latest typed notice from
`shikigami-core/src/Shikigami/Execution/ResultPage.hs`. Run the same fit check during the store's
preview sizing loop and at admission. Charge the escaped label, rendered notice, selected schemas,
guidance, framing and output reserve. Verify the assembled request again in `modelContext` in
`shikigami-core/src/Shikigami/Execution/Executor.hs`.

Commit the chosen reference, frontier, coverage and input together under the expected execution
revision, cursor and predecessor. Duplicate delivery returns the same accepted bytes. A competing
proposal must reload after losing that revision. Extend the recorded summary test using
`summaryConfiguration` in `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs`.
Run the original and prefix modes, restarting after summary settlement and after input acceptance.
Compare each with its uninterrupted control and verify one summary debit.

### M3. A real stored result can be checked against a longer window without weakening legacy replay.

Read the actual M2 operation, protected input and outcome through the production reader. Pair
them with a fixture history extended by one lossless model turn and complete tool exchange.
Exercise the same verifier used at admission before submitting anything. Compare against a
hand-checked message order and coverage. Mutate a retained group, remove a link and exceed the
final allowance by one byte. Each must refuse reuse. This fixture tests the verifier in isolation.
[Plan 164](../plans/164-run-speculative-summaries-alongside-foreground-skill-work.md) supplies
the concurrent database writes.

Run two successive compactions and verify earlier coverage is counted once. Extend `menuCase`
and `pageCase` in the same suite with a search or page advance after the cut. Verify that restart
preserves the selected menu and latest cursor, a hidden tool stays unavailable and revoked page
authority still refuses delivery. Exercise both format and evidence repair, a changed catalog and
the legacy full-digest rejection. Record the compatibility evidence in
[proposed ADR 151](../adr/0151-summary-settlement-and-context-adoption-are-separate-decisions.md)
and document activation and refusal reasons in [durable execution](../operations/durable-execution.md).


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
verifier at the store boundary. Keep Haskell record fields unprefixed.

Revision (2026-12-27). Rebased on accepted coverage and governed tools. Distinguish the original
summary source from the current request so a genuine append can pass without accepting substitutions.
