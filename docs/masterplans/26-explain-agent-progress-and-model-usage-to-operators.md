---
id: 26
slug: explain-agent-progress-and-model-usage-to-operators
title: "Explain agent progress and model usage to operators"
kind: master-plan
created_at: 2026-12-26T20:41:42Z
intention: "intention_01mat1cgbkeqk9d41jqxjay1bh"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T20:41:42Z
---

# Explain agent progress and model usage to operators

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

An operator can explain what a run is awaiting and what its model work has consumed. Local commands
expose actionable waits and attributable usage for runs and conversations. Authorized run detail exposes
a bounded usage summary. A missing measurement remains unknown.

The committed task views and usage records reviewed in `mori://earendil-works/pi` at `8af3093bee`
prompted these reads. This work leaves approval decisions, scheduling, credential verification and
provider billing reconciliation with their existing owners.


## Decomposition Strategy

Wait reasons change as a run advances. Cost evidence can arrive after a run ends. Separate the two reads
to preserve their different freshness, authorization and failure rules.
[ADR 21](../adr/0021-operator-verbs-wrap-the-owning-library.md) and
`mori://shinzui/keiro/okf/adrs/concepts/ADR-28` require supported owner operations.
[ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md) separates review identity from
authority. [ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md)
defines lifecycle precedence.
[ADR 51](../adr/0051-resource-roots-own-conservative-reservations-and-actual-attempts.md) and
[ADR 52](../adr/0052-assignments-pin-whole-run-selection-and-account-every-provider-attempt.md)
distinguish reservations from actual calls.
[ADR 145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md) keeps each
local verb in its owning command plane.

Build on [Plan 146](../plans/146-index-every-admitted-agent-run-for-the-local-operator.md) for admission
lookup and [Plan 141](../plans/141-expose-shikigami-inspection-to-keiro-ui-with-the-ops-blueprint.md)
for administrative inspection.
[IR-32](../improvement-requests/serve-attributable-model-usage-and-cost-per-run.md) owns the requested
consumption behavior. [IR-30](../improvement-requests/serve-durable-approval-requests-and-resolution.md)
and [IR-31](../improvement-requests/verify-shomei-callers-on-the-agent-and-approval-api.md) remain
separate serving work.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Explain which dependency is holding an agent run | [docs/plans/159-explain-which-dependency-is-holding-an-agent-run.md](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) | None | None | Not Started |
| 2 | Report model usage and cost by run and conversation | [docs/plans/160-report-model-usage-and-cost-by-run-and-conversation.md](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) | None | None | Not Started |


## Dependency Graph

EP-1 ([Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md)) and EP-2
([Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md)) have no hard
prerequisites and can proceed independently. Start with one parked review and one accounted model call.
Reconcile command parsing and test both views against the same admitted run before accepting the
initiative. A run with no model calls must still be explainable.


## Integration Points

EP-1 owns the explanation model, owner edges, safe next actions and local runs explain command. It uses
`shikigami-core/src/Shikigami/AgentRun/Index.hs` for the admission pattern. EP-2 owns usage
observations, their indexes, aggregate reads, usage commands and the authorized optional status field.
Keep the run identity and lifecycle owned by `shikigami-core/src/Shikigami/AgentRun/Status.hs`. Consume
[Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) verdicts when
available. Never create a separate terminal classifier or use a session id as a grant.

EP-1 coordinates shared changes in `shikigami-agent/src/Shikigami/Agent/Command.hs`, completion tests
and local guide. EP-2 adds sibling verbs and owns the HTTP contract, client tests and OpenAPI artifact.
Check existing list, show and artifact invocations after merging the parser contributions. Reconcile
shared status and OpenAPI edits with
[Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) under
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md).

For acceptance, EP-2 drives a scripted call followed by an approval and a resumed call. EP-1 checks the
wait disappears on resolution. EP-2 checks replay does not change observed spend and an unauthorized
caller cannot obtain it. Record the owner-read and cost visibility rules as ADR amendments. Keep actual
billing and the production provider trial in
[Plan 86](../plans/86-qualify-integrated-adaptive-autonomous-delivery.md).


## Progress

Both plans are ready. The shared approval-and-usage scenario and compatibility checks remain open.


## Surprises & Discoveries


## Decision Log

2026-12-26. Make a bounded local explanation useful independently of public approval APIs. Restrict
usage reads to positively authorized owners because a model cost can reveal work invisible to the
caller.


## Outcomes & Retrospective
