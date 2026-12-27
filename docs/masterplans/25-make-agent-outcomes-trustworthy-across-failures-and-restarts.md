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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:20:25Z
      verdict: "changes-requested"
      note: "Assign the shared model input codec and repair replay contract, and separate the standalone campaign matrix from the combined acceptance gate."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:26:53Z
      mode: "update"
      note: "Assigned the repair codec to EP-3, gated EP-2 M3 on EP-3 M2 and separated campaign acceptance from combined recovery."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:32:58Z
      mode: "implement"
      note: "Coordinate denial, repair, completion and restart qualification."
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
accounted summaries. [ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md)
defines which owner can accept repair or completion and how the parent learns the result.
A fourth child exercises these decisions across restarts using the campaign from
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
| 1 | Record denied tool calls as refused before dispatch | [docs/plans/155-record-denied-tool-calls-as-refused-before-dispatch.md](../plans/155-record-denied-tool-calls-as-refused-before-dispatch.md) | None | None | Complete |
| 2 | Verify declared outcomes before completing agent runs | [docs/plans/156-verify-declared-outcomes-before-completing-agent-runs.md](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) | M3 requires EP-3 M2 (repair input and replay) | EP-1 | Complete |
| 3 | Preserve context coverage and reject incomplete summaries | [docs/plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) | None | None | Complete |
| 4 | Exercise gated campaigns at every durable restart boundary | [docs/plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md](../plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md) | EP-2 | None | Complete |


## Dependency Graph

Start EP-1 ([Plan 155](../plans/155-record-denied-tool-calls-as-refused-before-dispatch.md)), EP-2
([Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md)) and EP-3
([Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md)) independently.
Prefer the denial fix first because the existing revoked-grant test already demonstrates the problem.
EP-2 can use a fixture for denial until EP-1 is accepted. Before EP-2 M3, accept EP-3 M2 with a
format repair that survives summary commitment and restart. EP-2 M3 then uses that same
input format and continuation for evidence repair. EP-3 M3 can proceed alongside EP-2 M3.

EP-4 ([Plan 158](../plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md)) starts when
EP-2 is Complete so it can compare authoritative outcome records in every interruption case.
Its campaign is independently acceptable then. The separate MasterPlan closure run requires
all four children Complete. Coordination with
[Plan 161](../plans/161-offer-relevant-tools-and-trusted-guidance-within-the-model-budget.md) starts
once EP-3 M3 provides the input sizing contract.


## Integration Points

EP-1 owns the guard-to-executor refusal result and proves it through a revoked remote call and
the executor's recovered-error path. EP-2 consumes that result without reclassifying
exceptions. EP-2 owns the completion requirement, verdict,
schema publication, accepted repair decision and run status additions. Check a declined nested review
through HTTP before adding Git rules.
[Plan 159](../plans/159-explain-which-dependency-is-holding-an-agent-run.md) and
[Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) consume the same owner
reads for independent wait and usage views. EP-2 owns the terminal classifier. Reconcile
its optional outcome with Plan 160's optional usage field in the status encoder, handler,
client tests and generated OpenAPI description. Check each field alone and both together.

Within `shikigami-core/src/Shikigami/Execution/`, EP-3 owns the single versioned
`ModelOperationInput` codec in `Policy.hs`, context coverage, sizing and summary validation.
It owns the repair continuation through `Driver.hs`, `Executor.hs` and `Store.hs`, including
replay of the original response reference, purpose and bounded feedback. EP-2 supplies the
trusted evidence decision and feedback, owns the completion requirement in the `Transcript.hs`
snapshot and enforces repair eligibility and terminal publication in `Store.hs`. EP-3 owns the
snapshot's selection version and bounds. Each owner freezes its fields in `Start.hs`.
EP-2 tests one evidence repair through this interface
before adding multiple rules. EP-1 owns tool dispatch in `Executor.hs`, EP-3 its model checks.

EP-3 maintains the shared summary and repair fixture in
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs`. EP-1 contributes denial
cases and EP-2 contributes evidence cases. The coordinator checks merged test registrations in
`shikigami-core/shikigami-core.cabal` and `shikigami-core/test-postgres/Main.hs` at
closure. Each child registers its own tests and reviews the surfaces it changes under
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md).
EP-4 owns the interruption runner, campaign fixtures and comparison report. A gate verdict
is recomputed from recorded inputs. Test it across the surrounding writes.

At closure the MasterPlan coordinator runs the combined checks in
[Plan 158](../plans/158-exercise-gated-campaigns-at-every-durable-restart-boundary.md), reusing the
accepted campaign, revoked Skill and summary-before-evidence-repair fixtures. Compare
stored outcomes, dispatch counts, retained reservations and approval identities with the uninterrupted
controls. Distill new task completion precedence, denial evidence and context coverage into the owning
ADRs. Apply [workflow versioning](../workflow-versioning.md) to changed workflow bodies.


## Progress

All four children and the combined acceptance run are complete. On
2026-12-27 UTC the integrated revision passed all 180 campaign cases
and all 610 PostgreSQL tests. See the [recovery report](../evidence/campaign-recovery.md).


## Surprises & Discoveries

The store independently checks proposed repairs and completion. EP-3
had to preserve the exact source and purpose through compaction before
EP-2 could use that path for evidence repair. A summary returns to
validation of the original response and leaves the repair debit unspent.

EP-4 exposed effects that can outlive a missing journal entry. The
approval child can register a token before the allocation step commits,
and a run can save its learning before the record step commits. The
owning workflows now converge on the retained token and a session-based
learning id. An answered review also retires its deadline.


## Decision Log

2026-12-26. Keep declaration-driven repair under the original authority and resource ceilings. Interpret
an approval as permission to proceed while preserving the failed check. This keeps a human exception
distinguishable from evidence that an upgrade is safe.

2026-12-26. Give EP-3 the shared input codec and prove summary-to-repair replay before
EP-2 consumes it. Separate campaign acceptance from the combined run so every child can
finish once its declared prerequisites are met.

2026-12-27. Qualify the campaign independently, then repeat it with the
full PostgreSQL suite. Compare actual sends, reservations and the protected
summary and repair inputs in the same source revision. Preserve the
future usage field as an independent extension of the status reader.

## Outcomes & Retrospective

A witnessed denial now ends the attempt without a tool send or an
invoice hold. Uncertain earlier sends keep their own reservations. A
stopped playbook fails, and an approved exception keeps its failed
checks. For opted-in Skills on the supervised central workspace, only
the required checks against the exact committed workspace tree can
satisfy the commit requirement. Source-ref publication remains outside
the contract.

The integrated run at `f70630d4` reproduced both public review ids, one
commit per repository and one logical output. A compacted repair kept
its response, purpose, feedback and budget. Both repair fixtures used
three model attempts including one summary and one repair, with one
repair debit. The missing commit still failed. The [report](../evidence/campaign-recovery.md)
names the controls, all interrupted transitions and the surviving holds.

The schema pin, 983 core tests, 38 API tests, 11 kernel checks, Keiro
conformance and 24 API baselines passed. [Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md)
records the migration, HTTP, worker, CLI, client, dependent pack and
27-case Linux qualification. The status reader tolerates the independent
usage extension. Plan 160 owns producing that data.

[ADR 54](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md)
records denial evidence. [ADR 56](../adr/0056-context-summaries-are-accepted-accounted-model-operations.md)
and [ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md)
record coverage, repair and completion ownership. [ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md)
sets reader precedence. [ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md)
and [ADR 64](../adr/0064-memory-lifecycle-preserves-session-and-retention-ownership.md)
record the approval and learning recovery rules.

FRIC-157 and FRIC-158 were resolved in the schema and CLI fixtures.
FRIC-159 recurred after FRIC-143 on the translated Linux controller.
FRIC-160 recurred after FRIC-149 under parallel fixture load. Both
were accepted with their original verification checks and deadlines
intact. Use serial suites and retain evidence of the tested Linux host.

Revision (2026-12-26). Applied the review to clarify store ownership, order the repair
handoff and separate the campaign matrix from initiative acceptance.
