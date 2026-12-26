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
`mori://earendil-works/pi` at `8af3093bee` motivate the design. Ambient shell access, arbitrary
extension loading, unbounded output retention and new platform permissions are outside this initiative.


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


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Offer relevant tools and trusted guidance within the model budget | [docs/plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md) | Plan 157 M3 | None | Not Started |
| 2 | Read bounded tool results without repeating the operation | [docs/plans/162-read-bounded-tool-results-without-repeating-the-operation.md](../plans/162-read-bounded-tool-results-without-repeating-the-operation.md) | None | None | Not Started |


## Dependency Graph

EP-2 ([Plan 162](../plans/162-read-bounded-tool-results-without-repeating-the-operation.md)) can begin
immediately using the existing menu. EP-1
([Plan 161](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md)) requires
acceptance of [Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) M3
in [MasterPlan 25](25-make-agent-outcomes-trustworthy-across-failures-and-restarts.md), including the
shared model sizing and replay contract. The two children have an integration dependency. Once its
prerequisites are met, each can exercise its own feature against an ordinary fixture binding.


## Integration Points

EP-1 owns selection, guidance, input versioning and validation against the menu sent to the model. EP-2
owns protected result references, page cursors, retention and the reader binding. Both touch
`shikigami-core/src/Shikigami/Execution/Tools.hs`,
`shikigami-core/src/Shikigami/Execution/Transcript.hs` and
`shikigami-core/src/Shikigami/Execution/Executor.hs`. Keep the immutable catalog common. EP-1 selects
from that catalog on the model path. EP-2 captures on the result path. Integrate optional fields with
legacy byte tests and keep one registry entry per helper. EP-1 coordinates
[declared tools](../user/declared-tools.md) and shared compatibility checks. EP-2 supplies the paging
examples.

Before expanding adapter coverage, EP-1 sends a small menu and invokes a selected CLI observation. EP-2
demonstrates a second page in a fixed-menu run. At integration, search for a verbose tool, invoke once,
compact and restart before reading the tail. Assert that the reader stays available within the cap, the
original command ran once, the cursor cannot cross runs and a revoked grant prevents further access.
Measure combined request size and extra model calls. Adopt an ADR for the distinction between admitted
and visible tools, and document the separate capture and preview bounds.


## Progress

EP-2 is ready. EP-1 awaits
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) M3. Combined
discovery, restart and paging qualification remains open.


## Surprises & Discoveries


## Decision Log

2026-12-26. A successful search changes future presentation only. Only retained data can be paged. These
constraints let both improvements reuse the original admission and avoid accidental authority expansion.


## Outcomes & Retrospective
