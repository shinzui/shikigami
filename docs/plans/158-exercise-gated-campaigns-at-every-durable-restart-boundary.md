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

- [ ] M1. The same campaign can be stopped on either side of one committed answer.
- [ ] M2. The full transition matrix detects duplicate effects and unfinished cleanup.


## Surprises & Discoveries


## Decision Log

2026-12-26. Use the real PostgreSQL workflow and observable effects. Keep deterministic test barriers in
fixture adapters and disposable runner processes. A separate in-memory implementation of workflow
semantics would test the wrong recovery behavior.


## Outcomes & Retrospective


## Context and Orientation

[Plan 154](../plans/154-run-multi-repository-playbook-campaigns-with-declared-gates-preflight-and-kept-artifacts.md)
and `agents/playbooks/gated-review-agent.dhall` supply a two-repository campaign.
[ADR 128](../adr/0128-playbooks-are-the-default-extension-mechanism.md) keys child operations by their
expanded step path.
[ADR 147](../adr/0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md) keeps the
evidence for gates. [ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md) gives each
review a stable identity separate from its private resolution token.
[ADR 54](../adr/0054-execution-attempts-own-dispatch-fences-and-generation-wakes.md) and
[ADR 60](../adr/0060-safe-recovery-spends-new-attempts-and-retains-independent-receipts.md) distinguish
a safely repeatable observation from a mutation with an unknown outcome.
`shikigami-agent/test/Shikigami/Agent/CampaignSpec.hs` exercises preflight.
`shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs` and
`shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` show native workflow and attempt
fixtures.


## Plan of Work

### M1. The same campaign can be stopped on either side of one committed answer.

Create `shikigami-core/test-postgres/Shikigami/CampaignRecoverySpec.hs` and a test-only
`shikigami-core/test-postgres/Shikigami/RecoveryBoundary.hs`. Register a Tasty group named
CampaignRecovery. Build two scratch repositories, a private state directory and a migrated fixture
database. Use a deterministic coding-agent stand-in that creates a real README commit, two failed probes
requiring distinct approvals and a counting local delivery adapter. Record a successful uninterrupted
run with both reviews approved as the reference.

Identify a boundary by the owning operation, occurrence and before or after commit. Block on explicit
Haskell synchronization around the real adapter or transaction return. First interrupt review acceptance
before durable write and after acknowledged commit but before parent consumption. Reopen using a fresh
driver and the same run identity. Prove the intended side from a separate connection, resubmit the same
decision when necessary and check a single resolution. A cut never reached fails the case.

### M2. The full transition matrix detects duplicate effects and unfinished cleanup.

Enumerate the actual writes in execution order. Cover bundle admission, each keyed tool and coding
child, launch intent, external effect before receipt, receipt publication, review notification, answer
acceptance, wake consumption, gate verdict, second repository, outcome recording, output delivery and
completion. Distinguish external side effects from database commits. For every durable write exercise
both sides, using occurrence numbers for repeated labels. If several facts commit atomically, identify
that single transaction explicitly. Use fixture-owned database barriers or a child runner when an
adapter callback alone cannot prove the side.

Add a second interruption in one resumed run, decline, timeout, revocation and lost mutation receipt
cases. Exercise a separate resource-backed Skill through the existing transcript fixture for the
accepted denial and summary restart. Compare actual effects to the uninterrupted case with per-attempt
accounting. An unresolved unsafe operation must stop without a second launch. Register a short
deterministic subset in normal CI and a documented full group invocation. Retain the tested transition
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

For a focused rerun from the same shell use the group name.

```bash
cabal test shikigami-core-postgres-test --test-show-details=direct --test-options='--num-threads=1 -p CampaignRecovery'
```

Require a nonzero case count, a before and after result for each listed commit, and no skipped boundary.
Use a bounded timeout that prints the last acknowledged transition.


## Validation and Acceptance

For the approved run observe two distinct asks, one resolution per ask, one applied commit per
repository, both failed checks still visible, one logical output, identical terminal outcome and no live
timers or orphaned reservations. Compare normalized identities within each run. Ignore incidental
timestamps across fresh fixtures. Demonstrate detection by making the fixture count one extra delivery
and seeing the comparison fail before restoring the normal fixture. An unresolved effect retains exactly
its documented hold. A safe retry counts as a separate actual attempt.


## Idempotence and Recovery

Use fresh fixture roots per case. Keep the database and worktrees across the simulated interruption
only. Save the exact process handle for any helper and reap only that helper in bracketed cleanup. Do
not use elapsed sleeps as evidence. Never inject faults in an operator database or modify production
journals. Rerun just the failed named Tasty case with its captured seed.


## Interfaces and Dependencies

Hard prerequisite is completion of
[Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) for the settled
campaign verdict. [Plan 155](../plans/155-record-denied-tool-calls-as-refused-before-dispatch.md) and
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md) are soft
dependencies for the reusable harness. Include their final fixtures in the integration run once
accepted. Follow [workflow versioning](../workflow-versioning.md) if a production defect emerges. Keep
the test harness outside the public kernel and use exported workflow operations under
`mori://shinzui/keiro/okf/adrs/concepts/ADR-28`.
