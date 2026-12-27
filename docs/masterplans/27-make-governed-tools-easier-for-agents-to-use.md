---
id: 27
slug: make-governed-tools-easier-for-agents-to-use
title: "Make governed tools easier for agents to use"
kind: master-plan
created_at: 2026-12-26T20:41:42Z
intention: "intention_01mat1cma1ent9vam2sxk75wpe"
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
      note: "Original draft had a stale prerequisite and left shared execution ownership and the combined restart gate underspecified."
  revisions:
    - model: "gpt-6.2-sol"
      harness: "codex-cli"
      at: 2026-12-27T04:21:46Z
      mode: "update"
      note: "Reconciled accepted Plan 157 M3, assigned shared interfaces, and pinned combined compaction and restart acceptance."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T04:24:09Z
      mode: "implement"
      note: "Implement protected menu selection and qualify governed tool use"
---

# Make governed tools easier for agents to use

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

An agent with many governed tools can discover relevant ones, receive trustworthy instructions and page
through retained results within its budget. An operator can compare the size and cost of that
interaction with the original full menu. Discovery and paging cannot widen authority or repeat the
source effect.

The deferred tool search, tool instructions and actionable truncation notices reviewed in
`mori://earendil-works/pi` at `8af3093bee` motivate the design. Both features are opt-in. Ambient shell
access, arbitrary extension loading, unbounded output retention and new platform permissions are
outside this initiative.


## Decomposition Strategy

Separate the input and output sides of a model turn. EP-1 chooses visible schemas and their guidance
together because they must refer to the same menu. EP-2 retains bounded evidence and serves authorized
portions of it. A result reader can work with the current fixed menu.
[ADR 127](../adr/0127-declared-tools-carry-their-authority-and-reach-each-host-through-one-decision.md)
binds declared tools to approved contracts.
[ADR 36](../adr/0036-external-agent-actions-require-fresh-exact-authorization.md) retains exact
invocation checks.
[ADR 59](../adr/0059-harness-policy-is-frozen-at-admission-and-shared-with-ephemeral-execution.md) pins
policy and instructions.
[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md) protects
replay. [ADR 147](../adr/0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md) refuses
incomplete gate evidence.
[ADR 140](../adr/0140-cli-sessions-are-turn-mapped-model-providers-behind-a-per-run-mcp-bridge.md)
limits what a CLI bridge may expose.
[ADR 150](../adr/0150-model-facing-tool-views-carry-no-authority.md) records the common
boundary between model presentation and authority.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Offer relevant tools and trusted guidance within the model budget | [docs/plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md) | Plan 157 M3 (accepted) | None | Complete |
| 2 | Read bounded tool results without repeating the operation | [docs/plans/162-read-bounded-tool-results-without-repeating-the-operation.md](../plans/162-read-bounded-tool-results-without-repeating-the-operation.md) | None | None | Complete |


## Dependency Graph

EP-2 ([Plan 162](../plans/162-read-bounded-tool-results-without-repeating-the-operation.md)) can begin
using the existing fixed menu. EP-1
([Plan 161](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md)) required
the pinned model sizing and replay checks from
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) M3. That milestone
is accepted and [MasterPlan 25](25-make-agent-outcomes-trustworthy-across-failures-and-restarts.md)
is complete. Each child qualified independently using a declared local CLI
observation. The combined test then exercised EP-1's per-request menu and
trusted guidance with EP-2's protected page reader.


## Integration Points

EP-1 owns the immutable catalog and required-helper registration contract in
`shikigami-core/src/Shikigami/Execution/Tools.hs`. EP-2 supplies the schema, binding and handler for
`read_tool_result` through that existing registry. EP-2 can register the reader in a fixed-menu run.
With discovery enabled, EP-1 includes the admitted reader in every ordinary and repair menu and charges
it against both the binding cap and request budget. Summaries carry an empty menu.

EP-1 owns the common harness configuration in `Execution/Policy/Types.hs` and `App/Config.hs`
under `shikigami-core/src/Shikigami/`. EP-2 adds its own optional reader setting through that decoder
and freezes it at admission. Either option works independently in its supported host composition.

For `Policy.hs`, `Transcript.hs`, `Store.hs` and `Executor.hs` under
`shikigami-core/src/Shikigami/Execution/`, EP-1 owns the accepted model-input encoding, request sizing,
and validation against the menu that produced the response. EP-2 owns the result-outcome encoding,
protected stream access, and bounded observation projection supplied to context selection. The shared
sizing path counts both the rendered observation and the actual selected schemas, including guidance.
The two encodings keep absent fields byte-compatible. EP-1 owns the combined regression in
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` and coordinates
[declared tools](../user/declared-tools.md). EP-2 supplies the counting launcher fixture and the paging
examples.

Before expanding adapter coverage, EP-1 sends a small menu through a scripted API model provider and
invokes a selected declared CLI tool. EP-2 demonstrates a second page using that class of tool in a
fixed-menu run. For combined acceptance, search for a verbose tool, invoke it once, force compaction
to omit the original result group, and restart after summary commitment. The next ordinary request
must carry a usable continuation and the required reader. Read the correct tail with a single source
launch across the restart. A second execution's cursor and a revoked source grant must produce the
same bounded refusal without result bytes. Record serialized request sizes and total model calls in
`docs/evidence/tool-menu.md` for the combined path and the available fixed-menu controls.


## Progress

Complete on 2026-12-27 UTC. Both children passed the combined gate.
The declared CLI launched once, its result group left the context, and
the reader recovered the tail after summary commitment and executor
restart. See [request measurements](../evidence/tool-menu.md).

## Surprises & Discoveries

The execution store independently checks both model and tool admissions. The menu check must hold at
that boundary as well as in the driver and at dispatch. The local launcher currently decodes captured
bytes with replacement, and protected replay payloads have no automatic deletion path. The child
plans now identify the capture boundary and define reader expiry separately from physical retention.


## Decision Log

2026-12-26. A successful search changes future presentation only. Only retained data can be paged. These
constraints let both improvements reuse the original admission and avoid accidental authority expansion.

2026-12-27. Review update. Marked the sizing prerequisite accepted, assigned each shared interface an
owner, and made compaction of the original result group part of the combined gate. This checks that
the continuation survives when the original tool message leaves the model context.


2026-12-27. Run the independent capture work alongside menu qualification to
test their common protected input boundary before closing either child.
The two new core modules are additive on the provisional exposed-module
surface. Reviewed the generated pin for just these additions.

## Outcomes & Retrospective

Both features ship disabled by default. At 127 source tools, discovery
reduced the scripted task from 64,519 to 4,153 serialized context bytes
and added one call. The result reader survived compaction with its
authority checks intact. Revocation after page commitment stopped first
delivery. No new storage, workflow step or declaration format was needed.

The full runs passed 986 core tests, 623 PostgreSQL tests and 125 agent
tests. The final receipt limit and search refinements passed the repeated
core and agent suites and all 11 focused PostgreSQL tests, including the
additional two-command case. Kernel fitness passed 11 checks, the Keiro
gate reported replay-neutral and conformance passed, and all 24 API
baseline surfaces were clean. Only ToolMenu and ResultPage were added to
the provisional core module inventory. ADR 150 records the durable
boundary. No initiative friction remained to triage.
