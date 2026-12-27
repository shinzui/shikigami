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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:24:32Z
      verdict: "changes-requested"
      note: "Parent associations omit generation and inbox files can outlive decisions. Require current owner evidence before suggesting an action."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:29:34Z
      mode: "update"
      note: "Validate current wait paths, timer and permission expiry, stale inbox handling and read-only CLI behavior."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-27T02:09:16Z
      mode: "implement"
      note: "Implement owner-backed operator reads and verify their command and workflow boundaries."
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

- [x] 2026-12-27 UTC. M1. The parked approval exposed one verified inspection action. Metadata-only, mismatched, expired and resolved reads exposed none.
- [x] 2026-12-27 UTC. M2. The nested Skill, generation race, unresolved execution, retry, terminal, cycle and page limit fixtures passed. Both executable entry points completed offline.

The isolated PostgreSQL trial used the stub provider and a fresh local inbox. The output gate
exposed one review. Resolving it removed the action before resume. The same run then succeeded.
The combined CLI, kernel, workflow and API compatibility checks passed on the implementation
candidate. See [MasterPlan 26](../masterplans/26-explain-agent-progress-and-model-usage-to-operators.md)
for the integrated suite results.


## Surprises & Discoveries

The approval association and Keiro child page both omit the parent's generation. The inbox
notifier computes its own deadline before the child arms the durable timer. A file can remain
after a decision and its timestamp cannot establish the actual timeout.


## Decision Log

2026-12-26. Start with an on-demand local read and expose its bounded core model for inspection
consumers. Keep public approval resolution and live subscriptions separate. A missing link means the
cause is unknown.


2026-12-27. Restrict traversal to the foreground paths the owners can prove, from a run
to a review directly or through an execution. At most three nodes and two edges fit this
grammar. Scan at most 100 child rows in total, check the generation-qualified awaited
step when present and recheck each link, instance, permission and timer after local IO.
A partial or changing observation cannot supply a hint.

2026-12-27. Expose `Shikigami.AgentRun.Explanation` from the main core library so the local operator and future metadata consumers use the same owner checks. The provisional core export list gained only the three reviewed operator modules. Existing exports and the pack SDK stayed unchanged.

## Outcomes & Retrospective

The local command and metadata-only consumer share one bounded read. The real approval
fixture compared the results under a fixed clock and counted inbox reads. Only the action
differed. Replacing the parent generation during the local read discarded the path. A fresh
generation with its own admission could not inherit that action. The active permission
expired independently of the approval timer. The uncertain execution reported an unresolved
effect before recovery. The read made no dead-letter repair.

[ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md) records the
evidence boundary. A missing or ambiguous dependency stays partial. The metadata reader
is available to Plan 165. No friction entries remained for this plan.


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
local command grammar. [ADR 146](../adr/0146-shell-completion-is-offline-bounded-and-routed-through-the-front-door.md)
keeps completion offline. [ADR 149](../adr/0149-operator-reads-follow-owner-evidence-and-visibility.md)
requires evidence for every edge leading to an action.

`shikigami-core/src/Shikigami/Agent/Approval/Workflow.hs` records the parent in
`requestBoundApproval`, then awaits the child. The child sends the ask, arms a timer and waits
for a one-shot decision called an awakeable. Compare the foreground join in
`shikigami-agent/src/Shikigami/Agent/Command/Parking.hs` with `pendingChildren` in
`shikigami-agent/src/Shikigami/Agent/Command/AgentRun.hs`. The latter loads a whole generation-zero
journal and its caller can drive work. Neither behavior belongs in this read.


## Plan of Work

### M1. An exact parent link explains a pending review.

Introduce `shikigami-core/src/Shikigami/AgentRun/Explanation.hs` with a read-only `explainRun` and a
pure renderer-independent result. Add or reuse an exact lookup in `Index.hs` for the first
`run.admitted` action by run id in ascending sequence order. Return its validated agent and
principal even outside the newest page. Use `gatherAdmittedRunFacts` to check the retained
ingest job and `classifyRun` to determine lifecycle. Keep missing admission, removed instance,
invalid history and unavailable store distinct. The public `gatherRunFacts` path can write a
dead-letter receipt under [ADR 50](../adr/0050-run-status-reconciles-retained-dead-letters-through-the-released-read-api.md).

For a suspended run intersect `observeApprovalAssociations` in
`shikigami-core/src/Shikigami/Approval/Observation.hs` with running links from
`Keiro.Workflow.Inspection.listWorkflowChildrenPage` in `mori://shinzui/keiro/packages/keiro`
(0.26.0.0 in `cabal.project`). Match both workflow names and ids using `approvalWorkflowId`.
Check the current generation with `Keiro.Workflow.Schema.stepExists` for the spawn and
absence of the result using `Keiro.Workflow.Child.childSpawnStepName` and `childResultStepName`.
Only identify a blocking step when its owner awaits that child. A spawned sibling can be
running independently. Leave the declared step unnamed without a recorded mapping.

Require a suspended approval child and exactly one pending decision from
`listWorkflowAwakeablesPage`. Request one row and treat a continuation as ambiguous.
In `shikigami-core/src/Shikigami/Agent/Approval.hs` wrap the existing private
`approvalTimeoutTimerId` derivation for the child's decision step and generation. Read the
timer with `Keiro.Timer.lookupTimerInspection` and retain only the checked owner, status
and fire time. For a local inspection hint also require a scheduled, unexpired timer and a
matching ask. In `shikigami-core/src/Shikigami/Agent/Approval/LocalInbox.hs` read only the
canonical review file under a byte limit. Validate its embedded id and match the token to the
pending awakeable privately. Keep the file, token, timer payload and raw errors out of the
result. A missing or unreadable ask suppresses the local hint even for a real remote wait.

First exercise two suspended parents with different reviews using the approval workflow cases in
`shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs`. Only one matching review and its
durable deadline should appear. Resolve it through the owner, leave the file behind and read before
resuming the child. The old action must already be gone.

Build a bounded list of nodes with owner, stable id, state, dependency ids, reason, observed time,
optional deadline and typed allowed next action. Limit the first view to 100 nodes and eight levels.
Count the root as level one. Visit each workflow name, id and generation once. Bound owner work too,
using at most 100 child rows across pages and the approval reader's existing 256-row ceiling.
Return partial with no speculative actions on overflow or an ambiguous path. Recheck the instance
generation, status and pending decision before rendering. Discard stale actions if they changed.

### M2. An operator can distinguish a child wait, timer, retry and unresolved effect.

Extend the traversal through the Skill's execution child. For an ordinary assigned run use
`assignmentIdFor` in `shikigami-core/src/Shikigami/Execution/AssignmentKey.hs` and
`executionIdFor` and `executionWorkflowId` in `shikigami-core/src/Shikigami/Execution/Transcript.hs`
to locate candidates. Verify the current child link and the run id in `observeExecutionsFor` from
`shikigami-core/src/Shikigami/Execution/Observation.hs`. Match the active operation's permission
to its bound review at the execution parent. In `shikigami-core/src/Shikigami/Execution/Driver.hs`
the `ReviewTool` branch checks the permission expiry separately. Suppress the hint on resolution
or expiry and show the earlier of that expiry and the timer deadline. Recheck the execution
revision across reads. Preserve incomplete operation and attempt coverage.
Add a bounded association at admission only if a required edge
cannot be proven with existing reads. Leave historical gaps unknown.

Use `statusClassOf` for retrying and sleeping. A wake time alone cannot identify a timer's purpose.
Show an owner-confirmed timer and deadline, and distinguish an uncertain operation requiring
reconciliation from a retry. Report no live waits or actions for terminal runs.
Include a missing implementation or exhausted capacity only with positive owner evidence.
Mark changed generations as stale. Make no queue repair, lease acquisition or
workflow command on this read.

Expose one bounded observation through `explainRun`. Accept the caller's existing store, run id,
clock and optional local evidence reader. With that reader absent, skip all inbox access and
return no local action or path. Keep the verified lifecycle, root generation, coverage and
observation time separate from the nodes. Identify each node by owner kind, stable owner id
and generation where applicable. Keep mutable revisions and timestamps out of the key.
Direct each confirmed edge from the waiting node to its dependency. Sort nodes and edges by
key so repeat reads are comparable. Bound edges by the same traversal budget and include only
edges whose endpoints are present. A truncated observation cannot establish that a wait ended.

Prove this interface with two reads of the same parked run in IndexSpec. Supply the local
reader to the first and disable it for the second. Instrument file access and require zero
calls in the second case. Compare lifecycle, identities, reasons, deadlines and edges under a
fixed clock. Only the local read should offer inspection. After a generation change, verify
that an old action cannot be attached to the new node. Keep this test independent of usage
and of the watch command.

If [Plan 164](164-run-speculative-summaries-alongside-foreground-skill-work.md) is available,
hold a background summary open while a foreground tool finishes. Show a wait for that summary
only when the execution owner records a matching foreground wait for the current generation.
Clear it on release or rotation unless the new generation independently confirms the wait.

Wire `shikigami local runs explain RUN-ID [--json]` through
`shikigami-agent/src/Shikigami/Agent/Command.hs` at `runsParser` and handle it in LocalRuns, preserving
existing show and list flags. Add a distinct explain constructor to `RunsQuery` before the positional
fallback in the parser. The old detail handler rejects JSON. Add the verb to `localVerbs` in
`api-baseline/surfaces.dhall`. Cover both executables and offline completion in
`shikigami-agent/test/Shikigami/Agent/FrontDoorSpec.hs`. Update [operator usage](../user/local-operator.md).
Test the pure view through the local renderer and the supported inspection adapter without exposing
raw journals or linking the local executable to the administrative server.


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
cabal build exe:api-baseline exe:shikigami exe:shikigami-admin exe:shikigami-local exe:shikigami-machine-admin exe:shikigami-machine shikigami-core kikan-shikigami-binding exe:shikigami-migrate
just cli-bin
just user-docs-validate
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Add admission and no-write cases to `shikigami-core/test-postgres/Shikigami/AgentRun/IndexSpec.hs`
and command cases to `shikigami-agent/test/Shikigami/Agent/CommandSpec.hs`. Check the previous
positional form, list pagination, show and artifact export and reject mixed options. Review the help
diff, then refresh the affected surface and repeat the checks on a clean committed candidate.

```bash
just api-baseline-pin cli-shikigami-local
git diff -- api-baseline
just api-baseline
```

For the manual trial open a fresh Bash shell in the development environment from the checkout.
Use a private PostgreSQL socket, empty state directory and stub provider. Stop on setup failure.
This adapts the [Plan 146 trial](146-index-every-admitted-agent-run-for-the-local-operator.md#validation-and-acceptance)
to the current front door.

```bash
export PATH="$PWD/build/cli-bin:$PATH"
trial=$(mktemp -d /tmp/shikigami159.XXXXXXXX) || exit 1
echo "$trial"
export PGHOST="$trial" PGDATA="$trial/pg" PGDATABASE=postgres
export XDG_CONFIG_HOME="$trial/config" XDG_STATE_HOME="$trial/state"
export SHIKIGAMI_TRUST_LOCAL_OPERATOR_STATE_DIR="$trial/state/shikigami"
export SHIKIGAMI_BEHAVIOR_PROVIDER=stub
export PG_CONNECTION_STRING="postgresql://$(jq -rn --arg x "$PGHOST" '$x|@uri')/postgres"
export DATABASE_URL="host=$PGHOST dbname=postgres user=$(id -un)"
initdb --auth=trust --no-locale --encoding=UTF8
pg_ctl start -w -l "$trial/postgres.log" -o "-k $trial -c listen_addresses=''"
trap 'pg_ctl stop -w -m fast -D "$trial/pg"' EXIT
shikigami db up
shikigami agent run --set trust.tier=local-operator --set approval.require_outputs=local.report \
  --agent agents/proof/portable-note.dhall --payload '{"topic":"durable execution journals"}'
```

Set RUN_ID and REVIEW_ID to the printed identifiers for this trial. Compare the first two
reads, then resolve only this test ask and resume the same run.

```bash
shikigami local runs explain "$RUN_ID"
shikigami local runs explain "$RUN_ID" --json
shikigami local approvals resolve "$REVIEW_ID"
shikigami local runs explain "$RUN_ID" --json
shikigami agent run --set trust.tier=local-operator --set approval.require_outputs=local.report \
  --agent agents/proof/portable-note.dhall --resume "$RUN_ID"
shikigami local runs explain "$RUN_ID"
```

Both initial forms should name the same wait and review. The text view should suggest the local
approvals show command. Expect no action for that review immediately after resolution and a
successful run after resume. Exit the trial shell to stop its database. The disposable files
remain under the printed trial path.


## Validation and Acceptance

Read twice and after restart, resolve the fixture approval and read again. The previous action must
disappear. Compare owner rows before and after read-only calls. Include timer, child, unresolved,
retry, terminal, unknown historical parent, a generation change, a cycle and a graph exceeding both
bounds. Include an expired timer, a mismatched ask, unreadable metadata and a pending child whose
parent has already recorded the result. Exercise a declared approval before any model call.
Accept M2 after these owner, metadata-only and CLI checks pass. This releases the explanation
to [Plan 165](165-watch-a-bounded-run-graph-through-shared-streamly-updates.md), which owns
visibility filtering, graph updates and subscriptions.

For the MasterPlan integration check in
`shikigami-core/test-postgres/Shikigami/ExecutionSelectionWorkflowSpec.hs`, check the nested
tool approval before and after restart, resolution and the second model call. Run that check once
both reads exist. No false
next action, hidden sibling, private token, arguments, output or model content may appear. Distinguish
an unavailable store from a missing run.


## Idempotence and Recovery

No backfill of guessed relationships. Leave old rows readable with incomplete information. Ignore stale
local inbox entries once the durable owner is terminal. Use fresh scratch directories and isolated test
databases. A failed read can be repeated safely.


## Interfaces and Dependencies

No hard prerequisite. Own the run explanation, graph limits and explain verb here.
[Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md) owns separate usage
reads and the usage verb. Coordinate the combined admission lookup, parser, tests, Cabal registrations,
local guide and CLI goldens here. Consume any accepted
[Plan 156](../plans/156-verify-declared-outcomes-before-completing-agent-runs.md) outcome without
deriving a second verdict. Follow [workflow versioning](../workflow-versioning.md) for any new admission
step and
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
for compatibility. Keep this feature independent of
[IR-30](../improvement-requests/serve-durable-approval-requests-and-resolution.md).

2026-12-26 revision. Require generation, decision and timer checks because a retained association
and inbox file can survive resolution. Cover nested execution waits and the merged command surface.

2026-12-26 follow-up. Define the metadata-only M2 acceptance check so a downstream reader can
reuse confirmed dependencies without opening an operator's inbox or waiting for cost reporting.
