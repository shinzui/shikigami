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
  reviews:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:20:25Z
      verdict: "changes-requested"
      note: "Enforce evidence at store repair and finish admission, define the failed child handoff and legacy discriminator, and qualify immutable validation inputs in the worker."
  revisions:
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:26:53Z
      mode: "update"
      note: "Require immutable worker inputs, checked store transitions and a failed-child verdict that reaches status under an explicit contract."
    - model: "gpt-6.3-astra"
      harness: "codex-cli"
      at: 2026-12-26T21:41:29Z
      mode: "implement"
      note: "Add the patched playbook contract and owner-derived status."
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

- [x] (2026-12-26 21:49Z) M1. An operator can distinguish a stopped playbook from an approved exception.
- [x] (2026-12-26 22:02Z) M2 substrate. Capture materialization and the isolated validation profile passed worker and Linux checks.
- [x] (2026-12-26 23:22Z) M2. A declared validation requirement binds to the actual commit through a read-only validation fixture.
- [x] (2026-12-26 23:59Z) M3. Bounded repair and all status readers agree after restart.


## Surprises & Discoveries

The driver proposes work, but the store independently checks both repair admission and
completion. Before this change, a valid answer ruled out repair and sufficed for success.
The ordinary process profile permits writes to the workspace. An isolated checkout
alone cannot prove that a check consumed unchanged inputs.


## Decision Log

2026-12-26. Make stopped results fail for newly admitted playbooks. Keep workspace requirements opt-in.
Allow a separate bounded opportunity to repair missing evidence while a Skill is still active. A gate
approval authorizes continuation but cannot manufacture validation evidence.

2026-12-26. Commit the evidence decision with the execution transition. Use a separate
admission marker so readers can distinguish a missing mandatory verdict from a legacy run.


2026-12-26. Use an optional list of rule names named `validatedCommit`.
The initial host is the supervised central workspace. The agent journal omits
an absent field. A registration order shared by writes, Git publication and
processes lets the owner distinguish identical bytes after an edit and revert.
The public HTTP contract exposes the check results and Git object identities.
The core module surface adds the shared validation owner for the worker.
The SDK exposes the optional assignment field and a checked task failure.
Existing callers use `Nothing` until the declaration release enables opt-in.
Both agent journal corpora retained their original encodings.

## Outcomes & Retrospective

M1 introduced the permanent run outcome patch and reviewed the additive HTTP
and core module baselines. The focused PostgreSQL verdict tests compare resumed
legacy, stopped, passing and overridden runs. The 36 API and 105 server tests
passed, including missing and contradictory journal evidence. Two generations
of the OpenAPI document were identical. M2 and M3 extend this contract to workspace evidence.

M2 substrate passed six systemd and fourteen Git object/allocation tests.
A real temporary commit matched the materialized tree, including new paths and
executable mode. The arm64 Apple collector probe passed all 19 cases including
a validation process unable to overwrite, rename, delete or create source files.
It could create a scratch result and could not see the live sentinel. This
qualifies the profile independently of the coupled supervisor checks.

Migration 0059 gives new file, Git and process reservations a shared order under
the existing workspace control lock. Old rows have no order and cannot prove
validation. The migration passed 12 migration tests, 11 smoke tests and schema
isolation. The published `mori://shinzui/shikigami-schema` commit
`94037686e69a2adc530361b6fdafb1a2336cec4c` adds the optional field to
`Agent.dhall` (artifact-level URI pending). The public branch was verified
before updating the gitlink, embedded revision and flake input.

The eight-case focused Apple fixture passed. The restarted worker used one
validation launch and the parent replayed the same verdict. An independent
Git read matched one commit, its parent and tree. A missing commit, exit 74,
an intervening edit followed by a revert and a different tip all defeated
a fabricated success. One repair recovered the failed check. The payload
checks the read-only mount flag and attempts all four mutations because
ordinary access checks can also reject writes to service-owned files.

The local candidate passed EvidenceRepairRestart with a syntactically valid
reply, no commit, a forged correction, a restart after compaction and one
accepted repair before terminal failure. Redelivery preserved both the
verdict and the model call count. HTTP tests read a successful repair, an
exhausted check, a contradictory success and a wrong mode. The CLI parking
test supplies its own unused database setting so configuration reaches the
intended argument validation (FRIC-158, resolved). The 121 agent cases passed
again without environment overrides. The worker tests verified a published
commit, refusal with unresolved work, refusal of an injected validation tree
and distinct writable and read-only profiles. All 11 kernel checks passed.

The schema publication check, both declaration baselines, Keiro conformance
and all 24 API surfaces passed at `3ae1c426`. The public reader changes
were also built and tested with the prior declaration. On the published
revision all 983 core, 598 PostgreSQL, 311 worker, 121 agent, 105 server,
37 API and 13 client tests passed. Repeated HTTP reads were identical.
Three dependent packs passed another 248 tests.

Three broader Linux runs each stopped at a different unlaunched process with
one rejected authorization proof. FRIC-159 records this recurrence of
FRIC-143. With the production verifier unchanged, the full 27-case
workspace gate passed in a fresh Apple guest against the published pin.
The configured builder compiled the controller. Native arm64 payloads
ran under the guest supervisor. This qualifies the tested central profile.
It does not enable a remote machine profile or source-ref publication.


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
[ADR 53](../adr/0053-execution-lifecycle-and-protected-replay-share-an-atomic-boundary.md)
requires the execution owner to recheck facts inside the command transaction.
[ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md)
extends this boundary to evidence decisions and the parent handoff.


## Plan of Work

### M1. An operator can distinguish a stopped playbook from an approved exception.

Add a versioned, bounded `RunOutcome` in a new `shikigami-core/src/Shikigami/AgentRun/Outcome.hs`.
Derive it at the trusted behavior boundary before success-dependent delivery, recording and completion.
Use typed playbook results, including the final expanded step key, work or environment cause, and counts
of passed and overridden gates. Handle stops before any step with an absent key. Never interpret
arbitrary Skill JSON as a playbook. Preserve existing learning suppression for environmental stops.

Behind a permanent workflow patch, journal the outcome contract version and mode at
admission, before behavior execution. Use static labels `outcome-contract` and
`run-outcome`. Mark new playbooks and, when M3 enables them, required workspace
Skills. Preserve the historical branch and the original unconfigured Skill response.
Use the recorded patch branch and admission facts to identify legacy runs. Never infer
legacy from a missing verdict. Journal the bounded outcome once per run and generation
before delivery or learning. Route a stop to session failure without success outputs.
`failSession` currently records failure learning under `Always`, so explicitly suppress
that write for environmental stops as well. Test both `Always` and `OnSuccess`.

Read the admission and outcome through `gatherStoredFacts` in both public and
admitted-index paths. In `classifyRun` retain cancellation and infrastructure precedence. Return failed
with an explicit task failure kind on a stop. First demonstrate a declined nested gate through
`shikigami-server/test/Shikigami/AgentRun/HandlerSpec.hs` and the PostgreSQL agent workflow. An approved
failing gate may finish with a visible exception. Count an approved gate as overridden
only if a check failed. Distinguish a completed nonzero probe, which supplies gate facts,
from a stop. Cover a normal Tool failure, missing helper and timeout. A live run awaiting
its verdict stays running. On completed history requiring a verdict, absent evidence
prevents success, malformed or contradictory history returns HTTP 500 and an unavailable
owner returns 503. Compare a suspended pre-patch journal with a new run missing its verdict.
Introduce the optional status field and failure kinds in the API and handler in M1 so
the HTTP test checks the stopping key and cause. M3 extends that same field with evidence.

### M2. A declared validation requirement binds to the actual commit.

Add an optional completion requirement to `schema/Agent.dhall`,
`shikigami-core/src/Shikigami/Agent/Decl.hs` and `shikigami-core/src/Shikigami/Agent/Loader.hs`. Require
a commit plus a bounded nonempty set of unique validation rule names resolved against the admitted
workspace policy. Reject unsupported hosts, unknown rules and non-workspace behaviors at admission.
Omission preserves existing workspace behavior. Follow
[schema publication](../architecture/schema-publication.md) for `mori://shinzui/shikigami-schema`,
project-relative `Agent.dhall` (artifact-level URI pending). Publish the schema change separately before
updating the gitlink, embedded commit and locked input.

Pass the resolved rule identities and contract version through `SkillAssignment` in
`shikigami-core/src/Shikigami/Execution/Start.hs` into the protected `ExecutionSnapshot`
in `shikigami-core/src/Shikigami/Execution/Transcript.hs`. Resume with the retained
requirement even after a declaration or policy edit. Reject a requirement on a path
that bypasses durable checking, including a coding-agent host without equivalent receipts.

Use `shikigami-core/src/Shikigami/Workspace/GitStore.hs` and
`shikigami-core/src/Shikigami/Workspace/ProcessStore.hs` to associate applied commits and successful,
fully settled named validations with the same run, workspace, base and content tree. Validate a frozen
candidate in an isolated checkout with no concurrent writes to its inputs. Bind the exact policy rule
revision and candidate identity to the accepted operation and its receipt. Reject a missing, stale or
substituted tree, edits after validation, unresolved processes and mismatched parents.
If policy also requires a clean tree, retain a trusted clean observation at completion.
Never infer a tree from output text or read a moving worktree on status queries.
Persist new associations additively through the
repository migration process. Prove a real temporary Git commit and one named check before adding
multiple checks or hosts. Keep the new declaration disabled for production admission
until M3 enforces it at completion. Test M2 through the isolated worker fixture.

In `shikigami-workers/src/Shikigami/Workspace/Supervisor.hs`, under the workspace lock
and settled-process barrier, require fresh whole-tree read authority and path checks.
Reuse `shikigami-workers/physical/Shikigami/Workspace/GitCapture.hs` alongside
`shikigami-workers/src/Shikigami/Workspace/GitProvider.hs` to freeze parent, tree,
workspace revision and rule before reserving the launch. Materialize the exact captured
tree including new files and executable bits in a private, immutable directory outside
the writable worktree. Bind these coordinates to the process fingerprint, registration
and receipt.
Use the same coordinates for duplicate intake and recovery. A prepared commit is
insufficient until publication is verified. Check the applied tip and latest mutation
revision at completion so an edit or a later commit invalidates older evidence.
Track content changes separately from publishing an identical captured tree. Test a
passing validation followed by the matching commit, then an edit and revert, and a
newer unvalidated tip. Only the first sequence can reuse that receipt.

Add a distinct qualified profile in `shikigami-workers/physical/Shikigami/Workspace/Systemd.hs`
and `shikigami-workers/cbits/workspace-systemd-profile.h`. Mount only the candidate
read-only at the workspace path with fresh writable scratch, no alternate writable
alias, live checkout or Git metadata. Preserve existing profile identities and recovery
for older attempts. Refuse unqualified hosts and rules requiring writable source inputs.
Keep the candidate until settlement, including across a supervisor restart.

Extend `shikigami-workers/test/Shikigami/WorkspaceSupervisorSpec.hs` and
`shikigami-workers/test/Shikigami/WorkspaceSystemdSpec.hs`. Extend the real workflow
case in `tests/workspace/run-linux.sh` to attempt overwrite, rename and deletion from
the validation command, prove scratch works and independently verify the tree. Require
the original receipt after restart with one launch. Change the live input after a
passing check and prove that check cannot attest the new tree.

### M3. Bounded repair and all status readers agree after restart.

Start after [Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md)
M2 proves a format repair survives summary restart. In
`shikigami-core/src/Shikigami/Execution/Driver.hs` propose success, repair or task failure at
`NeedValidation`. In `shikigami-core/src/Shikigami/Execution/Store.hs` use one checked
decision for `checkedOperationInput`, `finishExecution` and the task failure transition.
Under the existing root and execution locks recheck the response reference, frozen
requirement, workspace revision, applied commit and settled rule receipts. Serialize
against workspace writes using the workspace owner's transaction. A changed revision
invalidates the proposal. Never perform Git or process IO inside this transaction.

Require both valid output and matching evidence for success. For repair, retain the
existing invalid-format case and admit a valid reply with unmet evidence only against
the verified decision. Use Plan 157's protected repair description in
`shikigami-core/src/Shikigami/Execution/Policy.hs` with bounded unmet rule names and
reason codes. Verify that description at both summary and repair admission. Keep one
assignment, monotonically advancing cursor, shared repair allowance, deadline and
resource root. Recheck authority on every effect. Denial, cancellation, unresolved
effects and expired limits cannot authorize repair. Missing or failed checks with no
repair remaining yield task failure. Preserve independent holds and infrastructure errors.

Persist the bounded verdict with terminal execution state in one transaction, keyed by
execution and linked to the retained run and generation. In `Execution/Start.hs` add
an owner read alongside `readExecutionResult`, which currently returns only an error
for a failed child. Check the returned child identity, phase and result reference against
stored metadata on both paths. In `runDurableSkillStep` obtain this typed verdict before
converting failures to text. Journal it through M1's parent step before selecting the
failure or success path. Resume after child settlement without rerunning the checks.

In `shikigami-core/test-postgres/Shikigami/ExecutionTranscriptSpec.hs` exercise the store
directly. A well-formed answer with a failed check must refuse finish, accept one
authorized evidence repair and reject forged feedback, stale evidence and a second
debit on replay. Name the summary-before-repair case `EvidenceRepairRestart`. Stop
after summary commit, repair admission and child settlement in separate runs. Compare
the one-rule result with an uninterrupted control before expanding to multiple rules.
Prove both successful repair and exhausted failure through the parent and HTTP.

Extend the M1 response in `shikigami-api/src/Shikigami/AgentRun/Api.hs` and
`shikigami-server/src/Shikigami/AgentRun/Handler.hs` with bounded optional outcome facts. Carry
repository, base, commit, parent, tree, rule names and exit statuses when known, including on failure.
Exclude arguments, logs and model text. Update local and operator JSON, typed client tests,
`docs/api/openapi.json` and [HTTP guide](../user/http-api.md). On acceptance finalize
[ADR 148](../adr/0148-execution-owns-evidence-for-repair-and-completion.md) with the verified
change to [ADR 49](../adr/0049-public-run-status-composes-owner-reads-and-admission-receipts.md).
Keep [Plan 160](../plans/160-report-model-usage-and-cost-by-run-and-conversation.md)'s
usage field independent when present. Check legacy omission and combined serialization.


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
cabal test shikigami-workers-test --test-show-details=direct --test-options='--num-threads=1'
bash tests/workspace/run-apple.sh --workspace-gates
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

M1 and M2 have no hard prerequisite. M3 requires
[Plan 157](../plans/157-preserve-context-coverage-and-reject-incomplete-summaries.md)
M2's accepted repair codec and replay test. This plan owns outcome fields, evidence
eligibility and verification rules.
[Plan 155](../plans/155-record-denied-tool-calls-as-refused-before-dispatch.md) is a soft dependency for
the explicit denial case. Preserve independent usage and wait views. Follow
[workflow versioning](../workflow-versioning.md) for changes under Agent or Flow. Declare a permanent
patch in `domain/shikigami` for changed step shapes, retain the old branch and test a suspended
pre-change journal alongside a fresh run. Preserve absent-field encoding and old result readers. Apply
[ADR 133](../adr/0133-the-v1-baseline-names-every-public-surface-and-a-change-obeys-its-stability-level.md)
and [the baseline policy](../architecture/api-baseline.md) to reviewed surface changes. Run the
compatibility gates on the committed candidate with a clean core tree. Use
[the schema guide](../architecture/schema-publication.md) for the separate publication and pin checks.

Revision (2026-12-26). Added immutable worker validation, transactional repair and finish
checks, and a typed failed-child handoff so replay and status use the same evidence.
