---
id: 156
slug: verify-declared-outcomes-before-completing-agent-runs
title: "Verify declared outcomes before completing agent runs"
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

# Verify declared outcomes before completing agent runs

This ExecPlan is a living document. The sections Progress, Surprises & Discoveries,
Decision Log, and Outcomes & Retrospective must be kept up to date as work proceeds.
If durable project context changes, update or create ADRs in docs/adr/ in the same change.
Record friction met while implementing in the friction-log bundle as it occurs (see FRICTION.md).


## Purpose / Big Picture

A caller releasing a dependency upgrade wave can rely on the terminal status. A stopped playbook fails
with its stopping step. A workspace agent that requires a validated commit succeeds only when the
recorded commit has the exact tree that passed each named check. A human override remains
distinguishable from a passing check.


## Progress

- [ ] M1. An operator can distinguish a stopped playbook from an approved exception.
- [ ] M2. A declared validation requirement binds to the actual commit.
- [ ] M3. Bounded repair and all status readers agree after restart.


## Surprises & Discoveries


## Decision Log

2026-12-26. Make stopped results fail for newly admitted playbooks. Keep workspace requirements opt-in.
Allow a separate bounded opportunity to repair missing evidence while a Skill is still active. A gate
approval authorizes continuation but cannot manufacture validation evidence.


## Outcomes & Retrospective


## Context and Orientation

[IR-22](../improvement-requests/attest-workspace-run-outcomes-in-run-status.md) defines ten acceptance
cases. `shikigami-core/src/Shikigami/Playbook/Run.hs` returns a normal value even when work stops.
`shikigami-core/src/Shikigami/Agent/Workflow.hs` uses the environmental stop for learning.
`shikigami-core/src/Shikigami/AgentRun/Status.hs` currently sees a completed workflow and a successful
completion step as success.
[ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md) defines that
precedence and treats broken reads as service errors.
[ADR 147](../adr/0147-a-gate-decides-by-declared-checks-and-asks-only-when-one-fails.md) defines gate
checks.
[Plan 154](../plans/154-run-multi-repository-playbook-campaigns-with-declared-gates-preflight-and-kept-artifacts.md)
records a real approval with a failing check.

A Git tree identifies the committed file contents. `shikigami-core/src/Shikigami/Workspace/GitTypes.hs`
holds parent, tree and result in `GitCandidate`. `shikigami-core/src/Shikigami/Workspace/Process.hs`
records exit and settlement but its `ProcessReceipt` alone does not prove which tree ran.
[ADR 51](../adr/0051-resource-roots-own-conservative-reservations-and-actual-attempts.md) binds attempts
to a finite resource envelope.
[ADR 59](../adr/0059-harness-policy-is-frozen-at-admission-and-shared-with-ephemeral-execution.md)
freezes policy at admission.
[ADR 144](../adr/0144-shikigami-schema-is-published-and-every-binary-answers-its-imports-from-the-embedded-copy.md)
governs publication of the declaration schema.


## Plan of Work

### M1. An operator can distinguish a stopped playbook from an approved exception.

Add a versioned, bounded `RunOutcome` in a new `shikigami-core/src/Shikigami/AgentRun/Outcome.hs`.
Derive it at the trusted behavior boundary before success-dependent delivery, recording and completion.
Use typed playbook results, including the final expanded step key, work or environment cause, and counts
of passed and overridden gates. Handle stops before any step with an absent key. Never interpret
arbitrary Skill JSON as a playbook. Preserve existing learning suppression for environmental stops.

Journal that decision once for new runs and read it through `gatherStoredFacts` in both public and
admitted-index paths. In `classifyRun` retain cancellation and infrastructure precedence. Return failed
with an explicit task failure kind on a stop. First demonstrate a declined nested gate through
`shikigami-server/test/Shikigami/AgentRun/HandlerSpec.hs` and the PostgreSQL agent workflow. An approved
failing gate may finish with a visible exception.

### M2. A declared validation requirement binds to the actual commit.

Add an optional completion requirement to `schema/Agent.dhall`,
`shikigami-core/src/Shikigami/Agent/Decl.hs` and `shikigami-core/src/Shikigami/Agent/Loader.hs`. Require
a commit plus a bounded nonempty set of unique validation rule names resolved against the admitted
workspace policy. Reject unsupported hosts, unknown rules and non-workspace behaviors at admission.
Omission preserves existing workspace behavior. Follow
[schema publication](../architecture/schema-publication.md) for `mori://shinzui/shikigami-schema`,
project-relative `Agent.dhall` (artifact-level URI pending). Publish the schema change separately before
updating the gitlink, embedded commit and locked input.

Use `shikigami-core/src/Shikigami/Workspace/GitStore.hs` and
`shikigami-core/src/Shikigami/Workspace/ProcessStore.hs` to associate applied commits and successful,
fully settled named validations with the same run, workspace, base and content tree. Validate a frozen
candidate in an isolated checkout with no concurrent writes to its inputs. Bind the exact policy rule
revision and candidate identity to the accepted operation and its receipt. Reject a missing, stale or
substituted tree, edits after validation, unresolved processes and mismatched parents. A clean-tree
requirement additionally needs a trusted clean observation at completion. Never infer a tree from output
text or read a moving worktree on status queries. Persist new associations additively through the
repository migration process. Prove a real temporary Git commit and one named check before adding
multiple checks or hosts.

### M3. Bounded repair and all status readers agree after restart.

At `NeedValidation` in `shikigami-core/src/Shikigami/Execution/Driver.hs` evaluate trusted requirements
before `finishExecution` for enabled Skills. Feed a bounded list of unmet rules back through an accepted
repair operation only when policy permits, distinguishing evidence repair from malformed JSON in
`shikigami-core/src/Shikigami/Execution/Policy.hs`. Retain the same assignment, operation cursor, total
repair allowance, deadline and resource root. Recheck authority on every effect. A denial, cancellation,
unresolved effect or expired limit cannot trigger repair. Freeze the final verdict before exposing
success. For coding-agent steps require the same trusted evidence when a requirement applies and reject
unsupported combinations at preflight.

Extend `shikigami-api/src/Shikigami/AgentRun/Api.hs` and
`shikigami-server/src/Shikigami/AgentRun/Handler.hs` with bounded optional outcome facts. Carry
repository, base, commit, parent, tree, rule names and exit statuses when known, including on failure.
Exclude arguments, logs and model text. Update local and operator JSON, typed client tests,
`docs/api/openapi.json` and [HTTP guide](../user/http-api.md). Record the compatibility decision
amending [ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md).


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
cabal run shikigami-openapi
git diff -- docs/api/openapi.json
cabal test shikigami-api-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-server-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-client-test --test-show-details=direct --test-options='--num-threads=1'
cabal test shikigami-agent-test --test-show-details=direct --test-options='--num-threads=1'
just schema-pin-check
just kernel-fitness
just keiro-gate api-baseline-v1
just api-baseline
```

Extend `shikigami-core/test/Shikigami/PlaybookGateSpec.hs` and
`shikigami-core/test-postgres/Shikigami/AgentWorkflowSpec.hs`. Use a scripted provider and a temporary
repository. Start with a workspace fixture that supports governed Git and process tools. For
Linux-specific checks use the disposable Apple container workflow documented in `AGENTS.md`, retaining
the configured builder as fallback. Never enable process tools on an unqualified host. From that
repository compare the returned commit and tree with Git.

```bash
git log -1 --format='%H %P %T' HEAD
```

Expect the run branch tip, its parent and its tree to match the three reported identifiers.


## Validation and Acceptance

Review the generated API changes, regenerate a second time and confirm identical bytes. Apply any
additive storage migrations twice against a fresh test database and check both current and legacy
records. Use the checked-in declaration and journal corpus for compatibility.

Exercise every IR-22 case. Fail a missing commit, failed check and edit after validation even when the
model claims success. Succeed on matching evidence. Prove one repair can fix a failed check and that
exhausting the allowance fails without another call. Compare fresh and replayed HTTP and CLI verdicts,
including environment stops with no learning, a declined approval, an approved failed check and an
ordinary successful playbook. A workspace Skill without requirements keeps its original response.
Missing required new evidence fails closed. Corrupt history remains an error.


## Idempotence and Recovery

Use disposable repositories and migrated fixture databases. Store the verdict under the run and
generation with exact replay convergence. Replaying must neither rerun checks nor create another commit.
Deploy readers before writers and retain legacy journal branches. Leave publication to a source ref
outside this work.


## Interfaces and Dependencies

No hard prerequisite. This plan owns the outcome fields and verification rules.
[Plan 155](../plans/155-record-denied-tool-calls-as-refused-before-dispatch.md) is a soft dependency for
the explicit denial case. Preserve independent usage and wait views. Follow
[workflow versioning](../workflow-versioning.md) for changes under Agent or Flow. Declare a permanent
patch in `domain/shikigami` for changed step shapes, retain the old branch and test a suspended
pre-change journal alongside a fresh run. Preserve absent-field encoding and old result readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree. Use
[the schema guide](../architecture/schema-publication.md) for the separate publication and pin checks.
