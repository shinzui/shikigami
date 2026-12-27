---
id: 161
slug: offer-relevant-tools-and-trusted-guidance-within-the-model-budget
title: "Offer relevant tools and trusted guidance within the model budget"
kind: exec-plan
created_at: 2026-12-26T20:41:42Z
intention: "intention_01mat1cma1ent9vam2sxk75wpe"
master_plan: "docs/masterplans/27-make-governed-tools-easier-for-agents-to-use.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T20:41:42Z
  reviews:
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-12-27T04:16:43Z
      verdict: "changes-requested"
      note: "Original draft omitted the store and runner checks and left search state across summary and repair ambiguous."
  revisions:
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-12-27T04:21:46Z
      mode: "update"
      note: "Specified producing-menu checks at store admission and dispatch, one-request search semantics, and consistent request sizing."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T04:24:09Z
      mode: "implement"
      note: "Implement protected menu selection and qualify governed tool use"
---

# Offer relevant tools and trusted guidance within the model budget

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A Skill with many approved tools can start with a small menu, find the relevant tool and see trusted
usage guidance on its next turn. The same agent can resume without repeating discovery. A search cannot
reveal or grant an undeclared tool.


## Progress

- [x] 2026-12-27 M1. Captured full requests for 1, 16, 127 and 128 source tools. Exact-fit delivery passed and a single excess byte prevented dispatch.
- [x] 2026-12-27 M2. The direct store refused a hidden sibling. One search survived a summary, offered the declared CLI once and reverted on the following turn.
- [x] 2026-12-27 M3. The scripted provider received locally constructed guidance. The malicious description and unsupported CLI model tests passed, as did the repair restart.

## Surprises & Discoveries

Plan 157 M3 already budgets the pinned menu and checks the assembled request. The remaining sizing
work is to pass the selected menu into that path. `Store.checkedOperationInput` independently admits
tool calls, and `Runner.prepareAcceptedTool` checks the live tools. Both need the producing request's
menu alongside the driver's check.


## Decision Log

2026-12-26. Combine tool selection and instruction assembly because both must follow the exact menu sent
with a request. Make discovery opt-in. Measure its cost before recommending it for any default.

2026-12-27. Review update. Pin one next-menu selection until a non-summary call consumes it and require
the same producing-menu check at admission and dispatch. This closes the store path for hidden calls
and keeps a summary or restart from discarding a search result before the model can use it.


2026-12-27. Use the execution-helper/1 binding to pin the selection algorithm.
The admitted policy supplies initial names and match count. The eligible set
is the remaining frozen catalog after denials. Keep operator options outside
the declaration codec so assignments can narrow via their ordinary denials
and budgets without acquiring either feature.

## Outcomes & Retrospective

The model, admission store and runner now agree on one protected menu.
The extra search turn pays off for the large scripted catalog. See the
[paired measurements](../evidence/tool-menu.md). The reader occupied
a required slot throughout combined execution. No friction entries were
recorded for this child.


## Context and Orientation

`shikigami-core/src/Shikigami/Execution/Start.hs` freezes an assignment and
`shikigami-core/src/Shikigami/Execution/Tools.hs` describes its immutable catalog of schemas and
bindings. A binding pins a tool name, revision, input schema digest and recovery behavior.
`prepareSnapshotInput` and `checkRequestSize` in `shikigami-core/src/Shikigami/Execution/Policy.hs`
implement Plan 157's selected-context and assembled-request checks. The driver and store prepare input
with the frozen catalog, and `Executor.modelContext` restores that catalog for each non-summary
request. `validateToolInvocation` takes separate pinned and offered bindings. The driver and store
currently pass the full catalog for both. `Runner.prepareAcceptedTool` also checks the runtime binding
and fresh authorization before dispatch.
[ADR 127](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md)
sets the permitted CLI and MCP tools.
[ADR 36](../adr/0036-external-agent-actions-require-fresh-exact-authorization.md) requires fresh
invocation authority.
[ADR 59](../adr/0059-harness-policy-is-frozen-at-admission-and-shared-with-ephemeral-execution.md) pins
policy.
[ADR 140](../adr/0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md)
restricts CLI sessions to the run's MCP bridge. The bridge is a process that presents the selected tools
to a vendor CLI. That model-provider route is separate from a declared CLI tool that the Skill can
invoke. [ADR 150](../adr/0150-model-facing-tool-views-carry-no-authority.md) specifies how
an accepted menu limits calls while preserving each binding's existing authority checks.


## Plan of Work

### M1. The complete request budget includes tool definitions and guidance.

Capture assembled requests at the model-provider boundary in
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` for deterministic 1, 16 and 128 tool
menus. Record serialized bytes for messages, tool definitions with guidance, and the complete model
context. Report the pinned estimator's token charge separately from provider-reported usage and count
model calls. Include escaped Unicode and a single oversized schema. Keep credentials out of
measurements. Add
`shikigami-core/src/Shikigami/Execution/ToolMenu.hs` to compute bounded per-request selections. Pass
the selected schemas and descriptions to `prepareCoveredInput` before context selection, in both
driver preparation and store recomputation. Reuse `checkRequestSize` in `Executor.modelContext`
before provider dispatch. Fail before a model send when mandatory inputs do not fit. Preserve the
frozen system prompt and original workspace instruction suffix. Prove an exact-fit request is sent and
a request one byte over its pinned allowance leaves the provider counter at zero.

### M2. Search changes only the next accepted menu.

Add an operator opt-in to `shikigami-core/src/Shikigami/Execution/Policy/Types.hs` and the harness
setting in `shikigami-core/src/Shikigami/App/Config.hs`. The assignment can narrow the operator's
settings. Freeze the selection
revision, initial names, eligible deferred names and limits at admission. Keep the existing 128-binding
limit inclusive of helpers and reject collisions before entry into `mkRegistry`. Search only the
eligible frozen names and descriptions using normalized words, fixed scoring, name tie breaks and at
most eight matches. `search_tools` takes a bounded query string. It performs no provider acquisition.

Commit the search as an ordinary tool observation with the ordered result for the next ordinary
model request. Only the first search that yields a selection in a single model
reply sets that menu. Later searches in the same reply return a bounded refusal. Take the initial menu
plus the matches that fit, with required helpers first, and state when the limit excluded candidates.
The selection is consumed by the next completed non-summary response. A no-match leaves the initial
menu in use. Preserve the pending selection across summary and restart, and send an empty menu on the
summary itself. A retry reuses the accepted input and consumes no extra selection. If validation then
requires a repair, start its menu from the initial selection and bind it to the repair's own input.

Record the ordered names, schema and guidance digests and exact model-facing definitions in the
protected `ModelOperationInput` owned by `Policy.hs`. Resolve a committed reply back to the protected
input of its producing model operation in the same execution. Use that input's menu in
`Driver.hs`, `Store.checkedOperationInput` and `Runner.prepareAcceptedTool`. Keep the live binding and
fresh authorization checks at dispatch. Missing or mismatched menu data for an opted-in run refuses.
The historical fixed-menu interpretation applies to snapshots admitted without discovery. A search
result cannot authorize a sibling call in the reply that requested it. Prove this by trying a hidden
call through the direct store path and invoking the same declared CLI observation on the next allowed
request through a scripted API provider. The launcher counter increments once.

### M3. Only trusted guidance for visible tools reaches the model.

Derive short guidance from trusted code and validated declaration patterns in
`shikigami-core/local-host/Shikigami/Capability/Declared/Local.hs` and
`shikigami-core/src/Shikigami/Capability/Declared.hs`. Deduplicate deterministically, cap encoded size
and bind the content digest to the selection. Include it with model-facing tool descriptions to avoid
changing the fixed system prompt. Only locally constructed instructions can become guidance. Test
that adversarial remote descriptions, tool output and repository text never enter that guidance.
Share the pure budget and validation checks with `shikigami-core/src/Shikigami/Execution/Ephemeral.hs`
while preserving its fixed menu. For a discovery request on a fixed-menu CLI bridge or ephemeral
host, return an explicit unsupported diagnostic before the first provider call. CLI bridges can
enable discovery after their listing and calls can enforce the producing menu.

Repeat the benchmark using a scripted search then invoke. Record menu sizes, total request costs and
extra turns in `docs/evidence/tool-menu.md`. Document how to enable it and which hosts support it in
[declared tools](../user/declared-tools.md).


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
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding
just cli-bin
just api-baseline
```

Extend `shikigami-core/test/Shikigami/ExecutionPolicySpec.hs` and
`shikigami-core/test/Shikigami/CliSessionSpec.hs`. Use a recording provider. Expect the first request to
contain search plus required names, the next to include the selected tool, and one authorized provider
invocation.


## Validation and Acceptance

The large fixture must reduce first-request bytes and fit the configured cap. If the full menu
exceeds that cap, record its pre-send refusal. Use a cap that fits both arms for a separate comparison
of whole-task bytes, model calls and any available usage. Check no-match, helper collisions, hidden-name
calls, schema drift, malicious guidance, policy revocation and mixed same-reply calls. Force a summary
between search and the next ordinary turn. Restart and verify identical accepted menu bytes, guidance
and ordering with one search. In a separate repair case, verify the summary resumes the repair with
its own initial menu and the same correction. A wrong, missing or cross-execution producing input must
refuse before tool admission or dispatch. Verify that ordinary small assignments keep their original
menu and accepted-input bytes with the option off.


## Idempotence and Recovery

Keep the existing behavior for older snapshots. Disable the feature for new admissions to roll back.
Finish previously admitted work with a reader for its pinned selection version. Never reconstruct an
accepted menu from the current provider registry.


## Interfaces and Dependencies

The hard prerequisite is satisfied by
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) M3, including its
accepted model sizing interface and replay checks. Own `ToolMenu`, model-input encoding and the
required-helper contract here.
[Plan 162](../plans/162-read-bounded-tool-results-without-repeating-the-operation.md) independently
supplies an optional `read_tool_result` binding. It stays visible with discovery enabled whenever
admitted, and its schema consumes budget and a binding slot. Own the combined PostgreSQL regression.
Use Plan 162's preview projection and counting launcher fixture, force a summary that omits the original
tool message, and restart with a usable continuation. Follow
[workflow versioning](../workflow-versioning.md) for changes under Agent or Flow.
Declare a permanent patch in `domain/shikigami` for changed step shapes, retain the old branch and test
a suspended pre-change journal alongside a fresh run. Preserve absent-field encoding and old result
readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.
