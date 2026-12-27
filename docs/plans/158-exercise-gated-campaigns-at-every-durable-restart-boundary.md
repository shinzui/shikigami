---
id: 158
slug: exercise-gated-campaigns-at-every-durable-restart-boundary
title: "Exercise gated campaigns at every durable restart boundary"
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
      at: 2026-12-26T21:20:26Z
      verdict: "changes-requested"
      note: "Separate pure gate replay from durable writes, distinguish delivery retries from duplicate effects, and define which cases require Plans 155 and 157."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:26:53Z
      mode: "update"
      note: "Test gate replay across actual writes, count logical effects separately and document the combined closure run."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T23:59:27Z
      mode: "implement"
      note: "Implement and qualify the campaign interruption matrix and integrated recovery checks."
---

# Exercise gated campaigns at every durable restart boundary

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A maintainer can repeat one gated two-repository campaign with failures immediately before and after
each durable transition. A failure report identifies the transition, occurrence and side, and shows
whether resuming duplicated a review, commit, charge or output.


## Progress

- [x] (2026-12-27 00:08Z) M1. The same campaign can be stopped on either side of one committed answer.
- [x] (2026-12-27 00:39Z) M2. The standalone campaign matrix detects duplicate effects and unfinished cleanup.


## Surprises & Discoveries

Both answered approvals initially retained a scheduled deadline. A global timer
count also included unrelated memory extraction jobs. The fixture checks the
approval owner and the run's child links independently.

Rolling back the allocation journal left a registered token. A retry
originally kept two pending tokens for one child. Rolling back the
`record` journal similarly exposed two automatic learnings for the same
session. The memory owner accepts repeated writes under the same id and
checks content. A new random id on retry had bypassed this protection.

The gate computes its verdict on replay and has no separate write. An inline output
adapter can be called again if its effect succeeds before the enclosing step commits.


## Decision Log

2026-12-27. Keep one live allocation per single-generation review child.
Cancel the retained allocation on permanent notification failure. Derive
the automatic learning id from the already journaled session. Preserve
the original steps, stored result types and replay of historical ids.

2026-12-27. Intercept transactions only in the fixture. Observe a chosen
journal entry using the exported lookup inside the committing transaction.
For the before case condemn the transaction. For the after case discard its
acknowledgement. Verify visibility through a fresh pool before restarting.

2026-12-27. Retire the deadline idempotently when the approval child consumes
a decision. This preserves every declared label, branch and stored value.

2026-12-26. Use the real PostgreSQL workflow and observable effects. Keep deterministic test barriers in
fixture adapters and disposable runner processes. A separate in-memory implementation of workflow
semantics would test the wrong recovery behavior.

2026-12-26. Count adapter calls and logical effects separately. A retried callback can
recover an existing effect without creating a second output.


## Outcomes & Retrospective

M1 passed the approved control and the two first-answer interruptions. Both
worktrees each contained one README commit. Eight keyed children settled, two
failed gates were overridden and no review deadline or pending promise remained.


The learning interruption reproduced two rows before the fix. Both
sides then passed with one row matching the returned memory id. The
campaign also compares each settlement to Git HEAD and the entire
parent step index across terminal redelivery.

FRIC-160 was accepted after the default parallel core run timed out in
19 local HTTP examples under load. All 983 tests passed with one thread
and the original deadlines. The focused permanent notification failure
and both repair restarts passed. Each repair scenario settled three model
attempts with zero active work and no held model attempts.

The [standalone report](../evidence/campaign-recovery.md) records all
84 transition points, both sides and the twelve controls and adverse
cases. All 180 passed, with no skipped interruption. The ordinary suite
passed all 610 PostgreSQL cases. The 38 API tests include an older
reader receiving an opaque usage extension with and without an outcome.
The schema pin, 11 kernel checks, workflow conformance and all 24 API
surfaces passed.

At MasterPlan closure the integrated run at `f70630d4` passed all 180
campaign and 610 PostgreSQL cases again. The [report](../evidence/campaign-recovery.md)
compares refused dispatch, recorded summary, both kinds of repair,
retained capacity and the two stable reviews.

## Context and Orientation

[Plan 154](../plans/154-run-multi-repository-playbook-campaigns-with-declared-gates-preflight-and-kept-artifacts.md)
and `agents/playbooks/gated-review-agent.dhall` supply a two-repository campaign.
[ADR 128](../adr/0128-playbooks-are-the-default-extension-mechanism.md) keys child operations by their
expanded step path.
[ADR 147](../adr/0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md) keeps the
evidence for gates. In `shikigami-core/src/Shikigami/Playbook/Run.hs`, `evaluateGate`
reads finished step facts and an asking gate calls `awaitAck`.
[ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md) gives each
review a stable identity separate from its private resolution token.
[ADR 54](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md) and
[ADR 60](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md) distinguish
a safely repeatable observation from a mutation with an unknown outcome.
`shikigami-agent/test/Shikigami/Agent/CampaignSpec.hs` exercises preflight.
`shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs` and
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` show native workflow and attempt
fixtures. Start from `shikigami-core/test-postgres/Shikigami/PlaybookAdmissionSpec.hs`
for a pinned bundle and fresh driver. In
`shikigami-core/src/Shikigami/Agent/Approval/Workflow.hs` follow the child from
`ingest-approval` through notification, deadline and decision. In
`shikigami-core/src/Shikigami/Output.hs` inline delivery is idempotent by run and ordinal.
[ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md) defines
the bounded terminal outcome to compare.


## Plan of Work

### M1. The same campaign can be stopped on either side of one committed answer.

Create `shikigami-core/test-postgres/Shikigami/CampaignRecoverySpec.hs` and a test-only
`shikigami-core/test-postgres/Shikigami/RecoveryBoundary.hs`. Register a Tasty group named
CampaignRecovery. Build two scratch repositories, a private state directory and a migrated fixture
database. Substitute a deterministic launcher for the vendor CLI and keep the real
attempt and settlement paths in `shikigami-core/local-host/Shikigami/CodingAgent/Local.hs`.
Edit only `README.md` so settlement creates a real commit in each repository. Give the
branch probe a missing revision. Its completed nonzero exit supplies a failed check
and causes one ask per repository. Register a counting inline adapter as the default
output. Record a successful uninterrupted run with both reviews approved as the reference.

Identify a boundary by the owning operation, occurrence and before or after commit. Block on explicit
Haskell synchronization around the real adapter or transaction return. First interrupt review acceptance
before durable write and after acknowledged commit but before parent consumption. Reopen using a fresh
driver and the same run identity. Prove the intended side from a separate connection, resubmit the same
decision when necessary and check a single resolution. A cut never reached fails the case.

### M2. The full transition matrix detects duplicate effects and unfinished cleanup.

Enumerate the actual writes in execution order. Cover `outcome-contract` at admission,
bundle admission, each keyed tool and coding
child, launch intent, external effect before receipt, receipt publication, review notification, answer
acceptance, wake consumption, second repository, `run-outcome`, output delivery and
completion. Distinguish external side effects from database commits. For every durable write exercise
both sides, using occurrence numbers for repeated labels. If several facts commit atomically, identify
that single transaction explicitly. Use fixture-owned database barriers or a child runner when an
adapter callback alone cannot prove the side.

For each gate interrupt around the last input child's result and the approval child's
creation and resolution. Compare the recomputed check labels, verdicts, expanded step
key and review identity after restart. Include a passing branch control with no ask.
List the gate as a derived observation in the report, with links to the surrounding
commits. Do not inject a synthetic journal step for it.

Persist the fixture's effect ledger outside the interrupted process. Key notifications
by review identity and outputs by run and ordinal. Record every invocation separately.
Interrupt after the inline effect becomes visible but before `deliver-outputs` commits.
A repeat must return the same receipt for the same payload and refuse a conflicting
payload. Check both the invocation count and the independently observed files. Use
the same distinction for repeated notification callbacks and visible asks.

Add a second interruption in one resumed run, decline, timeout, revocation and lost mutation receipt
cases. Compare each to its own uninterrupted or deliberately unresolved control. Require
no second repository after a first-review decline or timeout, no launch after a refusal
and no second launch for an unresolved unsafe operation. Register a short deterministic
subset by default. When `SHIKIGAMI_CAMPAIGN_FULL=1` is set, register the complete
`CampaignRecovery` group including that subset. Retain the tested transition
list, counts and failures in `docs/evidence/campaign-recovery.md`.


## Concrete Steps

From the repository root, initialize the schema if empty and enter the development shell. Run the
relevant suite after each milestone and all suites below for acceptance. Register new test modules in
their suite’s Cabal stanza and Main module. The PostgreSQL suite uses `withShikigamiMigratedSuite` in
`shikigami-migrations/test-support/Shikigami/Migrations/TestSupport.hs` for an isolated database per
example. Use the test fixture and disposable inputs throughout.

```bash
git submodule update --init
nix develop
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1'
```

For M2 run the full standalone matrix from the same shell.

```bash
SHIKIGAMI_CAMPAIGN_FULL=1 cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1 -p CampaignRecovery'
```

Require a nonzero case count, a before and after result for each listed commit, and no skipped boundary.
Use a bounded timeout that prints the last acknowledged transition.


## Validation and Acceptance

For the approved run observe two distinct asks, one resolution per ask, one applied commit per
repository, both failed checks still visible, one logical output, identical terminal outcome and no live
timers or orphaned reservations. Compare normalized identities within each run. Ignore incidental
timestamps across fresh fixtures. Demonstrate detection by creating a second visible
output for one run and ordinal and seeing the comparison fail. A repeated callback
returning the original receipt must pass. An unresolved effect retains exactly
its documented hold. A safe retry counts as a separate actual attempt.


## Idempotence and Recovery

Use fresh fixture roots per case. Keep the database and worktrees across the simulated interruption
only. Save the exact process handle for any helper and reap only that helper in bracketed cleanup. Do
not use elapsed sleeps as evidence. Never inject faults in an operator database or modify production
journals. Rerun just the failed named Tasty case with its captured seed.


## Interfaces and Dependencies

Hard prerequisite is completion of
[Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) for the settled
campaign verdict. M1 and M2 finish on the standalone campaign. Follow
[workflow versioning](../workflow-versioning.md) if a production defect emerges. Keep
the test harness outside the public kernel and use exported workflow operations under
`mori://shinzui/keiro/okf/adrs/concepts/ADR-28`.


### MasterPlan closure after all four children are Complete

The coordinator repeats the full matrix above on the integrated tree. In the same
development shell run the integrated PostgreSQL suite, including the fixtures from
[Plan 155](../plans/155-record-denied-tool-calls-as-refused-before-dispatch.md),
[Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) and
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md).

```bash
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1'
```

Require the revoked remote invocation, recorded summary restart and
`EvidenceRepairRestart` cases to run. Compare stored outcomes, effective bounds,
attempt charges, holds and dispatch counts with their controls. Expect zero denied
sends, one summary and one repair in the compacted repair case, with a single repair
debit. Include the two campaign review identities and logical output count in the
report. A missing or failed case leaves MasterPlan closure open.

Revision (2026-12-26). Scoped M2 to real campaign writes, separated replayed callbacks
from duplicate effects and moved the combined Skill checks to MasterPlan closure.
