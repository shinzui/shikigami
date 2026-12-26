---
id: 25
slug: make-agent-outcomes-trustworthy-across-failures-and-restarts
title: "Make agent outcomes trustworthy across failures and restarts"
kind: master-plan
created_at: 2026-12-26T20:41:42Z
intention: "intention_01mat1c89getsbd3je3z49vb4y"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T20:41:42Z
---

# Make agent outcomes trustworthy across failures and restarts

This MasterPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.


## Vision & Scope

A caller can trust the reported outcome of a durable agent run after a denial, interruption or human
review. A stopped playbook fails. A required commit must carry passing validations on its exact tree. A
summary cut off by the model cannot replace earlier work. A two-repository campaign demonstrates how
each accepted effect survives restart.

The Pi review at `mori://earendil-works/pi` revision `8af3093bee` motivated the separation of tool
intent, acceptance and recovery. All implementation and qualification here use Shikigami's Haskell
kernel, existing grants and native PostgreSQL fixtures. Publishing commits, changing permission models
and resolving historical unknown effects are outside this scope.


## Decomposition Strategy

Three independently testable decisions occur at different boundaries.
[ADR 36](../adr/0036-external-agent-actions-require-fresh-exact-authorization.md) and
[ADR 54](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md) place authorization
immediately before effects inside fenced attempts.
[ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md) currently derives
terminal status from workflow and completion evidence.
[ADR 147](../adr/0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md) keeps failed
checks visible even after approval.
[ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md) requires accepted,
accounted summaries. A fourth child exercises these decisions across restarts using the campaign from
[Plan 154](../plans/154-run-multi-repository-playbook-campaigns-with-declared-gates-preflight-and-kept-artifacts.md).
Keeping the verification at each owner avoids folding tool errors, task failure and missing context into
one generic retry policy.

[Plan 142](../plans/142-run-approved-remote-mcp-tools-through-the-existing-declared-tool-provider.md)
recorded the revoked-grant gap.
[IR-22](../improvement-requests/attest-workspace-run-outcomes-in-run-status.md) supplies the terminal
contract. [Plan 74](../plans/74-run-shikumi-decisions-through-governed-provider-calls.md) retains
ownership of unterminated decision streams. This initiative neither duplicates that work nor claims its
separate qualification.


## Exec-Plan Registry

| # | Title | Path | Hard Deps | Soft Deps | Status |
|---|-------|------|-----------|-----------|--------|
| 1 | Record denied tool calls as refused before dispatch | [docs/plans/155-record-denied-tool-calls-as-refused-before-dispatch.md](../plans/155-record-denied-tool-calls-as-refused-before-dispatch.md) | None | None | Not Started |
| 2 | Verify declared outcomes before completing agent runs | [docs/plans/156-verify-declared-outcomes-before-completing-agent-runs.md](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) | None | EP-1 | Not Started |
| 3 | Preserve context coverage and reject incomplete summaries | [docs/plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) | None | None | Not Started |
| 4 | Exercise gated campaigns at every durable restart boundary | [docs/plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md](../plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md) | EP-2 | EP-1, EP-3 | Not Started |


## Dependency Graph

Start EP-1 ([Plan 155](../plans/155-record-denied-tool-calls-as-refused-before-dispatch.md)), EP-2
([Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md)) and EP-3
([Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md)) independently.
Prefer the denial fix first because the existing revoked-grant test already demonstrates the problem.
EP-2 can test denial using a fixture. EP-4
([Plan 158](../plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md)) starts when
EP-2 is Complete so it can compare authoritative outcome records in every interruption case. Run its
final matrix again with EP-1 and EP-3 accepted. Coordination with
[Plan 161](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md) starts
once EP-3 M3 provides the input sizing contract.


## Integration Points

EP-1 owns the guard-to-executor refusal result and proves it through a revoked remote call. EP-2
consumes that result without reclassifying exceptions. EP-2 owns the completion requirement, verdict,
schema publication, accepted repair decision and run status additions. Check a declined nested review
through HTTP before adding Git rules.
[Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) and
[Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) consume the same owner
reads for independent wait and usage views.

EP-3 owns coverage, summary validation and model sizing in
`shikigami-core/src/Shikigami/Execution/Policy.hs`. EP-2 supplies the purpose and bounded feedback for a
repair. Both extend `shikigami-core/src/Shikigami/Execution/Driver.hs` and the protected inputs in
`shikigami-core/src/Shikigami/Execution/Transcript.hs`. Keep one versioned decoder and verify a repaired
turn following a summary. EP-1 owns tool dispatch in
`shikigami-core/src/Shikigami/Execution/Executor.hs`, EP-3 owns its model-input checks. Coordinate
shared test registration and baseline changes under
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md).
EP-4 owns only the interruption runner, fixtures and comparison report.

At closure rerun the two-review campaign, a revoked Skill call and a summary followed by repair. Compare
stored outcomes, dispatch counts, retained reservations and approval identities with the uninterrupted
controls. Distill new task completion precedence, denial evidence and context coverage into the owning
ADRs. Apply [workflow versioning](../workflow-versioning.md) to changed workflow bodies.


## Progress

No implementation has started. EP-1 through EP-3 are ready. EP-4 awaits the accepted completion
contract. The combined recovery run remains open.


## Surprises & Discoveries


## Decision Log

2026-12-26. Keep declaration-driven repair under the original authority and resource ceilings. Interpret
an approval as permission to proceed while preserving the failed check. This keeps a human exception
distinguishable from evidence that an upgrade is safe.


## Outcomes & Retrospective
