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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:24:32Z
      verdict: "changes-requested"
      note: "Assign shared CLI and admission ownership and prove both reads against a resumable workflow before final acceptance."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:29:34Z
      mode: "update"
      note: "Keep both children independent and assign admission, CLI, scripted approval and HTTP integration checks under proposed ADR 149."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T02:09:16Z
      mode: "implement"
      note: "Implement owner-backed operator reads and verify their command and workflow boundaries."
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
[ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) defines which
owner facts can support an action or enter a visible total. [ADR 47](../adr/0047-public-api-authentication-is-a-verifier-at-the-vertical-mount.md)
provides caller identity at the HTTP boundary.

Build on [Plan 146](../plans/146-index-every-admitted-agent-run-for-the-local-operator.md) for admission
lookup and [Plan 141](../plans/141-expose-shikigami-inspection-to-keiro-ui-with-the-ops-blueprint.md)
for the existing administrative inspection boundary. Neither child adds an administrative endpoint
or a dependency from the local command to the inspection server.
[IR-32](../improvement-requests/serve-attributable-model-usage-and-cost-per-run.md) owns the requested
consumption behavior. [IR-30](../improvement-requests/serve-durable-approval-requests-and-resolution.md)
and [IR-31](../improvement-requests/verify-shomei-callers-on-the-agent-and-approval-api.md) remain
separate serving work.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Explain which dependency is holding an agent run | [docs/plans/159-explain-which-dependency-is-holding-an-agent-run.md](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) | None | None | Complete |
| 2 | Report model usage and cost by run and conversation | [docs/plans/160-report-model-usage-and-cost-by-run-and-conversation.md](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) | None | None | Complete |


## Dependency Graph

EP-1 ([Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md)) and EP-2
([Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md)) have no hard
prerequisites and can proceed independently. Prove each M1 through its own producer first.
Each child can finish its own commands and tests against its own fixtures. As soon as both M2
reads exist, EP-2 runs the combined fixture below with EP-1's wait assertions. Repeat it on the
merged candidate before closing this initiative. A pending combined test does not block acceptance
of either child's independently demonstrated milestones.

[Plan 165](../plans/165-watch-a-bounded-run-graph-through-shared-streamly-updates.md) depends on
EP-1 through M2 and can start as soon as the bounded explanation passes its own tests.
[Plan 164](../plans/164-run-speculative-summaries-alongside-foreground-skill-work.md) can supply
additional model attempts when available. Neither downstream plan is a prerequisite here.


## Integration Points

EP-1 owns the explanation model, current wait edges, safe next actions and local runs explain command.
It coordinates the exact first-admission lookup in `shikigami-core/src/Shikigami/AgentRun/Index.hs`.
Either child can land that lookup first. Reuse it for local run identity, with one query by run id
returning the recorded agent and principal. EP-2 owns durable usage membership, attempt
observations, their indexes, aggregate reads, usage commands and the authorized optional status field.
Keep retained ownership checks and lifecycle in `shikigami-core/src/Shikigami/AgentRun/Status.hs`. Consume
[Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) verdicts when
available. Never create a separate terminal classifier or use a session id as a grant.

EP-1 coordinates `runsParser` in `shikigami-agent/src/Shikigami/Agent/Command.hs` and `RunsQuery`
in `shikigami-agent/src/Shikigami/Agent/Command/LocalRuns.hs`. Preserve the old record constructor
and add distinct alternatives for explain and usage. EP-2 supplies the usage alternative and its
handler, plus the conversations command. EP-1 reconciles the additions to CommandSpec and FrontDoorSpec
in `shikigami-agent/test/Shikigami/Agent/`, [local guide](../user/local-operator.md), `localVerbs`
in `api-baseline/surfaces.dhall` and local help goldens. Each child registers its own modules in
the core and agent Cabal files and test entry points. EP-1 checks the combined registrations,
offline completion and the existing list, show, positional and artifact invocations.

EP-2 owns the optional usage field on HTTP detail, its authorization, client tests, HTTP guide and
OpenAPI artifact. Reconcile the status encoder, handler and generated description with
[Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) under
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md).

EP-1 supplies a single observation with confirmed dependencies and an optional local hint source.
Plan 165 owns graph projection, visibility filtering and subscriptions. Its metadata-only reader
must work without an inbox or a usage query. Preserve its watch verb when reconciling the local
parser and help if it has landed.

Plan 164 owns background summary admission, adoption and settlement. When available, reuse its
held-provider test in ExecutionSelectionWorkflowSpec. While foreground work advances, EP-1
shows no blocking edge to that summary. EP-2 accounts for the dispatched attempt even if the
result is discarded. Only a recorded foreground wait can make that same summary a dependency.

EP-2 owns a PostgreSQL case in `shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs`.
Drive an admitted Skill through a scripted model call requesting a human-gated tool, then through
the execution child's approval and a second model call. Use the bound approval example in
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs`. A final output approval
alone cannot exercise another model turn. EP-1 checks that only the active review is actionable,
including after reopening the store, and that resolution removes the action even before parent resume.
EP-2 checks one attempt while parked, two after resume and still two after replay. Also park a
declared approval before any model call. EP-1 must explain the wait and EP-2 must report zero
attempts for a complete inventory. In the server fixture EP-2 compares the
same receipt facts for an authorized scope and checks the denied response discloses no totals.
Record the combined results here and revisit ADR 149 against them. Keep actual
billing and the production provider trial in
[Plan 86](../plans/86-qualify-integrated-adaptive-autonomous-delivery.md).


## Progress

Both children and the integrated acceptance checks completed on 2026-12-27 UTC.
[ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) is accepted.
The local metadata reader is ready for Plan 165.


## Surprises & Discoveries

Approval associations identify a parent without its generation. A decision may have both a
selection receipt and decision evidence, or only a root receipt. Each read needs the relevant
owner's identity proof beyond the first admission lookup. The typed decision assignment
can differ from its parent. The retained preparation and resource mapping connect it to
the correct workflow generation. A review action can disappear before a parent's lifecycle
changes, just as a later receipt can improve usage after completion.


## Decision Log

2026-12-26. Make a bounded local explanation useful independently of public approval APIs. Restrict
usage reads to positively authorized owners because a model cost can reveal work invisible to the
caller.

2026-12-26 revision. Keep two independent work streams. Assign the shared parser and admission
lookup to EP-1 and the combined fixture to EP-2 so either can start without duplicating an owner
or relying on a terminal approval to trigger model work.

2026-12-26 follow-up. Make the M2 handoff independent of combined acceptance so the live
reader can proceed. Separate evidence of a foreground wait from evidence of a dispatched
summary so unused work appears in usage without misreporting progress.


2026-12-27. Keep the two observations independent. A foreground dependency requires
current owner evidence. The usage inventory instead survives lifecycle changes and
filters independently owned runs before aggregating. Preserve legacy unknowns rather
than reconstructing calls from session history.

## Outcomes & Retrospective

The scripted Skill dispatched once, parked on a tool review and retained one actionable
review and one attempt across store reopen. Resolution removed the action before the
parent resumed. The next model turn brought the total to two. Replay kept it at two.
A separate declared gate showed a pending dependency before the first model call with
zero attempts and no measured token or cost total. The manual output approval trial
also completed successfully.

The serial suite runs passed 983 core, 616 PostgreSQL, 125 agent, 38 API, 106 server,
13 client and 23 migration tests. A further 10 cases repeated the two integration paths. The
focused checks covered late, dropped and mapped calls. The build, migration isolation, user
documentation, kernel fitness and Keiro gate against `api-baseline-v1` passed.
The API baseline was clean on all 24 enforcing surfaces at 74228ca8. Regenerating
OpenAPI reproduced the pinned bytes. The grants and CLI examples
are in [HTTP usage](../user/http-api.md#read-usage-on-a-run) and
[local usage](../user/local-operator.md#inspect-model-usage).

ADR 149 records the decisions shared by both children. Live provider invoices, public approval
resolution, issuer verification and graph subscriptions remain separate work.
[FRIC-161](../friction-log/161-the-conventions-check-reports-seven-unrelated-findings-on-the-operator-candidate.md)
records the additional conventions check, which still reports seven findings outside
the change. No friction recurred across the two children.
