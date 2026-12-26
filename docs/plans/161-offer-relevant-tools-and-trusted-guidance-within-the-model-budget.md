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

- [ ] M1. The complete request budget includes tool definitions and guidance.
- [ ] M2. Search changes only the next accepted menu.
- [ ] M3. Only trusted guidance for visible tools reaches the model.


## Surprises & Discoveries


## Decision Log

2026-12-26. Combine tool selection and instruction assembly because both must follow the exact menu sent
with a request. Make discovery opt-in. Measure its cost before recommending it for any default.


## Outcomes & Retrospective


## Context and Orientation

`shikigami-core/src/Shikigami/Execution/Start.hs` freezes an assignment and
`shikigami-core/src/Shikigami/Execution/Tools.hs` describes its offered tools.
`shikigami-core/src/Shikigami/Execution/Executor.hs` restores every schema after checking the serialized
message budget. `shikigami-core/src/Shikigami/Execution/Driver.hs` currently supplies the same bindings
as pinned and offered to `validateToolInvocation`. A smaller model menu therefore also needs a matching
dispatch check.
[ADR 127](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md)
sets the permitted CLI and MCP tools.
[ADR 36](../adr/0036-external-agent-actions-require-fresh-exact-authorization.md) requires fresh
invocation authority.
[ADR 59](../adr/0059-harness-policy-is-frozen-at-admission-and-shared-with-ephemeral-execution.md) pins
policy.
[ADR 140](../adr/0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md)
restricts CLI sessions to the run's MCP bridge. The bridge is a process that presents the selected tools
to a vendor CLI.


## Plan of Work

### M1. The complete request budget includes tool definitions and guidance.

Capture actual model-facing requests in
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` for deterministic 1, 16 and 128 tool
menus. Record serialized bytes for messages, normalized tool schemas, guidance and the complete request,
estimated tokens, round trips and observed usage when available. Include escaped Unicode and a single
oversized schema. Keep credentials out of measurements. Add
`shikigami-core/src/Shikigami/Execution/ToolMenu.hs` to compute bounded per-request selections. Pass
actual encoded menu cost to the input sizing interface from
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) before context
selection. Check the assembled request again at dispatch. Fail before a model send when mandatory inputs
do not fit. Preserve the frozen system prompt and original workspace instruction suffix.

### M2. Search changes only the next accepted menu.

Add an operator opt-in to `shikigami-core/src/Shikigami/Execution/Policy/Types.hs` and the existing
harness configuration decoder. Freeze a revision, allowed initial names, eligible deferred names and
size limits in new snapshots. Keep the existing 128-binding limit inclusive of built-in helpers. Reject
collisions. Start with a deterministic name and description search of the admitted catalog using
normalized words, fixed scoring, stable name tie breaks and at most eight eligible matches. No remote
discovery happens during search.

Expose a reserved search tool as an ordinary accepted observation only for opted-in assignments. Record
its result and next-menu selection through the existing operation commit. Store ordered names and schema
digests with each protected model input and bind the assistant response to that input. In
`shikigami-core/src/Shikigami/Execution/Driver.hs` validate every requested name against the menu that
produced the response. A later search in the same response cannot authorize a sibling call. Recheck
pinned binding and current authority at dispatch. On overflow return fewer matches with an explicit
reason. A search can never displace required helpers. Test replay, changed catalog order and denied
grants before adding guidance.

### M3. Only trusted guidance for visible tools reaches the model.

Derive short guidance from trusted code and validated declaration patterns in
`shikigami-core/local-host/Shikigami/Capability/Declared/Local.hs` and
`shikigami-core/src/Shikigami/Capability/Declared.hs`. Deduplicate deterministically, cap encoded size
and bind the content digest to the selection. Include it with model-facing tool descriptions to avoid
changing the fixed system prompt. Do not promote remote descriptions, output or repository text into
trusted rules. Suppress tools on summaries. Share validation with
`shikigami-core/src/Shikigami/Execution/Ephemeral.hs`. Keep dynamic discovery disabled with an explicit
diagnostic on fixed-menu CLI bridges until their list and call checks can enforce the same per-turn set.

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
just api-baseline
```

Extend `shikigami-core/test/Shikigami/ExecutionPolicySpec.hs` and
`shikigami-core/test/Shikigami/CliSessionSpec.hs`. Use a recording provider. Expect the first request to
contain search plus required names, the next to include the selected tool, and one authorized provider
invocation.


## Validation and Acceptance

The large fixture must reduce first-request bytes and fit the configured cap. Report any increase in
whole-task cost and retain opt-in behavior. Check no-match, hidden-name calls, schema drift, malicious
guidance, policy revocation and mixed same-turn calls. A restart must restore the exact menu, guidance
and ordering without a second search. Verify that ordinary small assignments remain unchanged with the
option off. Omitted tools cannot execute by guessed name.


## Idempotence and Recovery

Keep the existing behavior for older snapshots. Disable the feature for new admissions to roll back.
Finish previously admitted work with a reader for its pinned selection version. Never reconstruct an
accepted menu from the current provider registry.


## Interfaces and Dependencies

Hard prerequisite is
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) M3, including its
accepted model sizing interface and replay checks. Own `ToolMenu` and model-input selection here.
[Plan 162](../plans/162-read-bounded-tool-results-without-repeating-the-operation.md) independently
supplies an optional result reader binding. Exercise its inclusion as a required helper when both are
enabled. Follow [workflow versioning](../workflow-versioning.md) for changes under Agent or Flow.
Declare a permanent patch in `domain/shikigami` for changed step shapes, retain the old branch and test
a suspended pre-change journal alongside a fresh run. Preserve absent-field encoding and old result
readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree.
