---
id: 159
slug: explain-which-dependency-is-holding-an-agent-run
title: "Explain which dependency is holding an agent run"
kind: exec-plan
created_at: 2026-12-26T20:41:42Z
intention: "intention_01mat1cgbkeqk9d41jqxjay1bh"
master_plan: "docs/masterplans/26-explain-agent-progress-and-model-usage-to-operators.md"
provenance:
  created_by:
    model: "gpt-6.3-astra"
    harness: "codex-cli"
    at: 2026-12-26T20:41:42Z
---

# Explain which dependency is holding an agent run

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

An operator can ask why a run is waiting, identify the responsible child and deadline, and find a safe
next action. For example, a parked review should show the public review identifier and how to inspect
it. Existing status and list output stay compatible.


## Progress

- [ ] M1. An exact parent link explains a pending review.
- [ ] M2. An operator can distinguish a child wait, timer, retry and unresolved effect.


## Surprises & Discoveries


## Decision Log

2026-12-26. Start with an on-demand local read and expose its bounded core model for inspection
consumers. Keep public approval resolution and live subscriptions separate. A missing link means the
cause is unknown.


## Outcomes & Retrospective


## Context and Orientation

`shikigami-core/src/Shikigami/AgentRun/Status.hs` maps suspended workflows to running.
`shikigami-core/src/Shikigami/AgentRun/Index.hs` can label them parked.
`shikigami-agent/src/Shikigami/Agent/Command/LocalRuns.hs` currently reads the action record for detail
and attaches a global approval count to lists. That count cannot explain a specific run.
[ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md) separates store
errors from run failure. [ADR 30](../adr/0030-an-approval-request-is-a-durable-child-workflow.md)
separates public review ids from private wake tokens.
[ADR 21](../adr/0021-operator-verbs-wrap-the-owning-library.md) and
`mori://shinzui/keiro/okf/adrs/concepts/ADR-28` require supported owner reads.
[ADR 145](../adr/0145-one-front-door-routes-planes-and-each-plane-keeps-its-executable.md) specifies the
local command grammar.


## Plan of Work

### M1. An exact parent link explains a pending review.

Introduce `shikigami-core/src/Shikigami/AgentRun/Explanation.hs` with a read-only `explainRun` and a
pure renderer-independent result. Resolve the admitted workflow and current generation with the same
agent ownership proof as the index. Join the exact parent associations in
`shikigami-core/src/Shikigami/Approval/Observation.hs` to pending reviews from
`shikigami-core/src/Shikigami/Agent/Approval/LocalInbox.hs`. Verify the child is still awaiting a
decision and obtain the recorded deadline. Link a review to its declared step only when supported by the
recorded association or keyed child. First run a two-parent fixture with one unrelated review. Assert
the result names only the requested parent's active review.

Build a bounded list of nodes with owner, stable id, state, dependency ids, reason, observed time,
optional deadline and typed allowed next action. Limit the first view to 100 nodes and eight levels.
Track visited ids, flag partial reads and suppress actions on ambiguous state. Avoid reading prompts and
resolution tokens into the output.

### M2. An operator can distinguish a child wait, timer, retry and unresolved effect.

Use exported `Keiro.Workflow.Inspection` child pages and status classes through
`mori://shinzui/keiro/packages/keiro`. Check the actual pinned dependency before invoking its API. Use
`shikigami-core/src/Shikigami/Execution/Observation.hs` for known execution ids. Add a bounded
Shikigami-owned association at admission only if a needed owner link is missing. Treat scheduled wake
time as a timer only when the owner confirms it. Show retained uncertainty as requiring reconciliation.
Include a missing implementation or exhausted capacity only with positive owner evidence. Preserve
terminal status and mark changed generations as stale. Make no queue repair, lease acquisition or
workflow command on this read.

Wire `shikigami local runs explain RUN-ID [--json]` through
`shikigami-agent/src/Shikigami/Agent/Command.hs` at `runsParser` and handle it in LocalRuns, preserving
existing show and list flags. Add parser and completion coverage, including the previous positional run
form. Update [operator usage](../user/local-operator.md). Test the pure view through the local renderer
and the supported inspection adapter without exposing raw journals.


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
cabal test shikigami-agent-test --test-show-details=direct --test-options='--num-threads=1'
just cli-bin
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Add the parked fixture to `shikigami-core/test-postgres/Shikigami/AgentRun/IndexSpec.hs` and command
cases to `shikigami-agent/test/Shikigami/Agent/CommandSpec.hs`. With a local pending run in the
configured test environment, set RUN_ID to its identifier and run from the checkout.

```bash
build/cli-bin/shikigami local runs explain "$RUN_ID"
build/cli-bin/shikigami local runs explain "$RUN_ID" --json
```

Both forms should name the same wait and review. The text view should suggest the existing local
approvals show command.


## Validation and Acceptance

Read twice and after restart, resolve the fixture approval and read again. The previous action must
disappear. Compare owner rows before and after read-only calls. Include timer, child, unresolved,
terminal, unknown historical parent, a generation change and a graph exceeding both bounds. No false
next action, hidden sibling, private token, arguments, output or model content may appear. Distinguish
an unavailable store from a missing run.


## Idempotence and Recovery

No backfill of guessed relationships. Leave old rows readable with incomplete information. Ignore stale
local inbox entries once the durable owner is terminal. Use fresh scratch directories and isolated test
databases. A failed read can be repeated safely.


## Interfaces and Dependencies

No hard prerequisite. Own the run explanation, graph limits and explain verb here.
[Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) owns separate usage
reads and the usage verb. Keep the shared parser additive. Consume any accepted
[Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) outcome without
deriving a second verdict. Follow [workflow versioning](../workflow-versioning.md) for any new admission
step and
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
for compatibility. Keep this feature independent of
[IR-30](../improvement-requests/serve-durable-approval-requests-and-resolution.md).
